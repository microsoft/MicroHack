<#
.SYNOPSIS
Shared Challenge 5/7 platform for Sovereign Cloud events: one AKS cluster for every participant.
.DESCRIPTION
Dot-sourced by global-event-deploy.ps1 (hosted events) and resources/manual-setup/shared-platform
(self-hosted events). Deploys shared-platform.bicep once per event, then prepares the cluster for
each participant:

  lab-<id>        Challenge 5 workloads on the shared confidential node pool
  lab-<id>-azure  Challenge 7 "Azure site" virtual cluster (vCluster)
  lab-<id>-edge   Challenge 7 "edge site" virtual cluster (vCluster)

Participants get Azure RBAC Writer on their own three namespaces only, Pod Security baseline,
a quota and a network policy that blocks other labs. Challenge 5 attestation uses the
organizer-owned agent in cc-system, so no participant pod is privileged.

Compute: every pool tries the sizes in compute-candidates.json in order, region by region,
against SKU restrictions and family quota. The preflight prints why each candidate was skipped
(not offered, restricted for the subscription, quota short) before anything is deployed.
#>

$script:MhhVClusterChartVersion = '0.38.0'
$script:MhhSharedPlatformResourceGroup = 'rg-sovereign-shared'
$script:MhhSharedPlatformRoles = @{
    ClusterUser = '4abbcc35-e782-43d8-92c5-2d3f1bd2253f'   # Azure Kubernetes Service Cluster User Role
    Writer      = 'a7ffa36f-339b-4b5c-8bdf-e2c188b2c0eb'   # Azure Kubernetes Service RBAC Writer
    Reader      = 'acdd72a7-3385-48ef-bd42-f606fba81ae7'   # Reader
}

function Write-MhhPhase {
    param([Parameter(Mandatory)][string]$Message)
    Write-Host ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $Message) -ForegroundColor Cyan
}

function Get-MhhLabNamespaces {
    param([Parameter(Mandatory)][string]$ParticipantObjectId)
    $suffix = (Get-MhhStableHash -Value @($ParticipantObjectId) -Length 24).Substring(0, 8)
    [PSCustomObject]@{
        ObjectId = $ParticipantObjectId
        Suffix   = $suffix
        Lab      = "lab-$suffix"
        Azure    = "lab-$suffix-azure"
        Edge     = "lab-$suffix-edge"
    }
}

function Get-MhhComputeCandidates {
    param([string]$Path = (Join-Path $PSScriptRoot 'compute-candidates.json'))
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -ErrorAction Stop
}

function Get-MhhSharedPlatformLocations {
    param([string[]]$PreferredLocation = @(), [Parameter(Mandatory)]$Candidates)
    @(@($PreferredLocation) + @($Candidates.fallbackLocations) |
        ForEach-Object { "$_" -split ',' } |
        ForEach-Object { $_.Trim().ToLowerInvariant() } |
        Where-Object { $_ } |
        Select-Object -Unique)
}

function Get-MhhSharedPlatformSizing {
    param([Parameter(Mandatory)][ValidateRange(1, 1000)][int]$ParticipantCount)
    # Measured on the validation cluster: two idle virtual clusters with Radius request about
    # 0.7 vCPU per participant; Challenge 5 workloads request about 0.15 vCPU per participant.
    [PSCustomObject]@{
        ParticipantCount   = $ParticipantCount
        GeneralVcpus       = [Math]::Max(4, [Math]::Ceiling($ParticipantCount * 1.0))
        ConfidentialVcpus  = [Math]::Max(4, [Math]::Ceiling($ParticipantCount * 0.25))
        MinConfidentialNodes = if ($ParticipantCount -ge 10) { 2 } else { 1 }
    }
}

# Pure selection over inventory data, so it can be tested without Azure.
#   Skus:  objects with Name, Family, Restricted (bool), Reason
#   Usage: hashtable keyed by lower-case quota name -> @{ Current; Limit }
function Resolve-MhhSharedPlatformCompute {
    param(
        [Parameter(Mandatory)][string]$Location,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Skus,
        [Parameter(Mandatory)][hashtable]$Usage,
        [Parameter(Mandatory)]$Candidates,
        [Parameter(Mandatory)]$Sizing
    )
    $rows = [Collections.Generic.List[object]]::new()
    $used = @{}
    $pools = [ordered]@{}
    $shortfalls = @{}
    $ready = $true

    foreach ($poolName in @('confidential', 'system', 'general')) {
        $chosen = $null
        foreach ($candidate in @($Candidates.pools.$poolName)) {
            $size = $candidate.size
            $vcpus = [int]$candidate.vcpus
            $sku = @($Skus | Where-Object { $_.Name -ieq $size }) | Select-Object -First 1
            if (-not $sku) {
                $rows.Add([PSCustomObject]@{ Location = $Location; Pool = $poolName; Size = $size; Status = 'not offered'; Detail = 'not listed for this subscription in the region' })
                continue
            }
            if ($sku.Restricted) {
                $rows.Add([PSCustomObject]@{ Location = $Location; Pool = $poolName; Size = $size; Status = 'restricted'; Detail = "$($sku.Reason)" })
                continue
            }
            switch ($poolName) {
                'system' { $count = 2; $max = 2 }
                'general' { $max = [Math]::Max(1, [int][Math]::Ceiling($Sizing.GeneralVcpus / $vcpus)); $count = [Math]::Max(1, [int][Math]::Ceiling($max / 2)) }
                'confidential' { $count = [Math]::Max($Sizing.MinConfidentialNodes, [int][Math]::Ceiling($Sizing.ConfidentialVcpus / $vcpus)); $max = $count }
            }
            # One extra node per pool covers AKS upgrade surge.
            $need = ($max + 1) * $vcpus
            $family = "$($sku.Family)".ToLowerInvariant()
            $quota = $Usage[$family]
            $limit = if ($quota) { [int]$quota.Limit } else { 0 }
            $current = if ($quota) { [int]$quota.Current } else { 0 }
            $available = $limit - $current - [int]$used[$family]
            if ($available -lt $need) {
                $rows.Add([PSCustomObject]@{ Location = $Location; Pool = $poolName; Size = $size; Status = 'quota short'; Detail = "$($sku.Family): $available of $need vCPUs available (limit $limit)" })
                if (-not $shortfalls.ContainsKey($poolName)) {
                    $shortfalls[$poolName] = [PSCustomObject]@{ Family = $sku.Family; Size = $size; NewLimit = $current + [int]$used[$family] + $need }
                }
                continue
            }
            $used[$family] = [int]$used[$family] + $need
            $chosen = [PSCustomObject]@{ Size = $size; Vcpus = $vcpus; Count = $count; MaxCount = $max; Family = $sku.Family; Need = $need }
            $rows.Add([PSCustomObject]@{ Location = $Location; Pool = $poolName; Size = $size; Status = 'selected'; Detail = "$count to $max nodes, $need vCPUs of $($sku.Family) with surge" })
            break
        }
        if (-not $chosen) { $ready = $false }
        $pools[$poolName] = $chosen
    }

    if ($ready) {
        $total = ($pools.Values | Measure-Object -Property Need -Sum).Sum
        $regional = $Usage['cores']
        $regionalAvailable = if ($regional) { [int]$regional.Limit - [int]$regional.Current } else { 0 }
        if ($regionalAvailable -lt $total) {
            $ready = $false
            $rows.Add([PSCustomObject]@{ Location = $Location; Pool = 'all'; Size = '-'; Status = 'quota short'; Detail = "regional vCPUs: $regionalAvailable of $total available" })
        }
    }

    [PSCustomObject]@{
        Location   = $Location
        Ready      = $ready
        Pools      = $pools
        Shortfalls = $shortfalls
        Rows       = $rows.ToArray()
    }
}

function Get-MhhArmCollection {
    # Large regional SKU lists can exceed Invoke-AzRestMethod's fixed 100 second timeout, so call
    # ARM directly with a longer timeout and retry transient failures.
    param([Parameter(Mandatory)][string]$Path, [int]$TimeoutSec = 300, [int]$Attempts = 3)
    $items = [Collections.Generic.List[object]]::new()
    $next = if ($Path.StartsWith('https://')) { $Path } else { "https://management.azure.com$Path" }
    while ($next) {
        $page = $null
        for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
            Update-MhhToken | Out-Null
            $token = (Get-AzAccessToken -ResourceUrl 'https://management.azure.com/' -ErrorAction Stop).Token
            if ($token -is [securestring]) { $token = [Net.NetworkCredential]::new('', $token).Password }
            try {
                $page = Invoke-RestMethod -Method Get -Uri $next -Headers @{ Authorization = "Bearer $token" } -TimeoutSec $TimeoutSec -ErrorAction Stop
                break
            }
            catch {
                if ($attempt -eq $Attempts) { throw "GET $next failed after $Attempts attempts: $($_.Exception.Message)" }
                Start-Sleep -Seconds (10 * $attempt)
            }
        }
        @($page.value) | ForEach-Object { $items.Add($_) }
        $next = $page.nextLink
    }
    $items.ToArray()
}

function Get-MhhComputeInventory {
    # SKU restrictions and quota through ARM REST, so only Az.Accounts is needed.
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][string]$Location)
    Update-MhhToken | Out-Null
    $filter = [uri]::EscapeDataString("location eq '$Location'")
    $skus = @(Get-MhhArmCollection -Path "/subscriptions/$SubscriptionId/providers/Microsoft.Compute/skus?api-version=2021-07-01&`$filter=$filter" |
        Where-Object { $_.resourceType -ieq 'virtualMachines' } |
        ForEach-Object {
            $locationRestriction = @($_.restrictions | Where-Object { $_.type -ieq 'Location' })
            [PSCustomObject]@{
                Name       = $_.name
                Family     = $_.family
                Restricted = $locationRestriction.Count -gt 0
                Reason     = ($locationRestriction | ForEach-Object { $_.reasonCode } | Select-Object -Unique) -join ','
            }
        })
    $usage = @{}
    foreach ($item in @(Get-MhhArmCollection -Path "/subscriptions/$SubscriptionId/providers/Microsoft.Compute/locations/$Location/usages?api-version=2023-09-01")) {
        $usage["$($item.name.value)".ToLowerInvariant()] = @{ Current = [int]$item.currentValue; Limit = [int]$item.limit }
    }
    [PSCustomObject]@{ Skus = $skus; Usage = $usage }
}

function Format-MhhPreflightReport {
    param([Parameter(Mandatory)][object[]]$Rows)
    ($Rows | Format-Table Location, Pool, Size, Status, Detail -AutoSize | Out-String -Width 220).TrimEnd()
}

function Test-MhhRegionRejectedFailure {
    param([string]$Message)
    $Message -match 'RequestDisallowedByAzure|locationineligible|not accepting new customers|LocationNotAvailableForResourceType|NoRegisteredProviderFound'
}

function Get-MhhDeployerPrincipal {
    # The object ID and type of the identity running the hook, from its ARM access token.
    Update-MhhToken | Out-Null
    $tokenResult = Get-AzAccessToken -ResourceUrl 'https://management.azure.com/' -ErrorAction Stop
    $token = $tokenResult.Token
    if ($token -is [securestring]) { $token = [Net.NetworkCredential]::new('', $token).Password }
    $payload = $token.Split('.')[1].Replace('-', '+').Replace('_', '/')
    $payload = $payload.PadRight($payload.Length + (4 - $payload.Length % 4) % 4, '=')
    $claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json
    if (-not $claims.oid) { throw 'Unable to determine the object ID of the deploying identity.' }
    [PSCustomObject]@{
        ObjectId      = $claims.oid
        PrincipalType = if ($claims.idtyp -eq 'app' -or (-not $claims.upn -and -not $claims.unique_name)) { 'ServicePrincipal' } else { 'User' }
    }
}

function Set-MhhRoleAssignment {
    # Idempotent role assignment through ARM, also at Kubernetes namespace scope
    # (<cluster id>/namespaces/<name>), which New-AzRoleAssignment does not validate.
    param(
        [Parameter(Mandatory)][string]$Scope,
        [Parameter(Mandatory)][string]$PrincipalId,
        [Parameter(Mandatory)][string]$RoleDefinitionGuid,
        [string]$PrincipalType = 'User'
    )
    $subscriptionId = ($Scope -split '/')[2]
    $seed = [Text.Encoding]::UTF8.GetBytes("$Scope|$PrincipalId|$RoleDefinitionGuid".ToLowerInvariant())
    $hash = [Security.Cryptography.SHA256]::HashData($seed)[0..15]
    $name = [guid]::new([byte[]]$hash).ToString()
    $body = @{
        properties = @{
            roleDefinitionId = "/subscriptions/$subscriptionId/providers/Microsoft.Authorization/roleDefinitions/$RoleDefinitionGuid"
            principalId      = $PrincipalId
            principalType    = $PrincipalType
        }
    } | ConvertTo-Json -Depth 5
    for ($attempt = 1; $attempt -le 6; $attempt++) {
        $response = Invoke-AzRestMethod -Method PUT -Path "$Scope/providers/Microsoft.Authorization/roleAssignments/${name}?api-version=2022-04-01" -Payload $body -ErrorAction Stop
        if ($response.StatusCode -in 200, 201) { return }
        if ($response.Content -match 'RoleAssignmentExists') { return }
        if ($response.Content -match 'PrincipalNotFound' -and $attempt -lt 6) { Start-Sleep -Seconds (10 * $attempt); continue }
        throw "Role assignment $RoleDefinitionGuid for $PrincipalId on $Scope failed: HTTP $($response.StatusCode) $($response.Content)"
    }
}

function Invoke-MhhAksCommand {
    # Runs a script inside the cluster with az aks command invoke (kubectl and helm are provided there),
    # so the hook needs neither locally. Retries while the deployer's Kubernetes role propagates.
    param(
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [Parameter(Mandatory)][string]$ClusterName,
        [Parameter(Mandatory)][string]$Command,
        [Parameter(Mandatory)][string]$FileDirectory,
        [int]$Attempts = 6
    )
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        Update-MhhToken | Out-Null
        # --file accepts files or "." (the current folder), not a folder path.
        Push-Location -LiteralPath $FileDirectory
        try {
            $raw = & az aks command invoke --resource-group $ResourceGroupName --name $ClusterName `
                --command $Command --file . --output json --only-show-errors 2>&1
        }
        finally { Pop-Location }
        $text = ($raw | Where-Object { $_ -is [string] }) -join "`n"
        $jsonStart = $text.IndexOf('{')
        $result = if ($LASTEXITCODE -eq 0 -and $jsonStart -ge 0) { $text.Substring($jsonStart) | ConvertFrom-Json } else { $null }
        if ($result -and $result.exitCode -eq 0) { return $result.logs }
        $detail = if ($result) { "exit $($result.exitCode): $($result.logs)" } else { ($raw | Out-String).Trim() }
        if ($attempt -lt $Attempts -and $detail -match 'Forbidden|does not have access|Unauthorized|AuthorizationFailed|not ready|timed out|InternalServerError') {
            Write-Warning "In-cluster command attempt $attempt/$Attempts failed; retrying: $($detail.Substring(0, [Math]::Min(300, $detail.Length)))"
            Start-Sleep -Seconds (20 * $attempt)
            continue
        }
        throw "In-cluster command failed on ${ClusterName}: $detail"
    }
}

function New-MhhSharedPlatformBundle {
    # Files for az aks command invoke: manifests, the attestation app and a setup script.
    param(
        [Parameter(Mandatory)][object[]]$Labs,
        [Parameter(Mandatory)][string]$Directory,
        [switch]$Platform
    )
    # In a repo checkout the hack root is the parent folder. The MicroHack platform mounts only this
    # folder as CONTENT_ROOT/lab and the rest of the hack under CONTENT_ROOT/solutions (with walkthrough).
    $parent = Split-Path $PSScriptRoot -Parent
    $roots = @($parent, (Join-Path $parent 'solutions'), (Join-Path $parent 'challenges'))
    $hackRoot = $roots | Where-Object { Test-Path -LiteralPath (Join-Path $_ 'walkthrough/challenge-05/attestation/app.py') } | Select-Object -First 1
    if (-not $hackRoot) { throw "Challenge 5 attestation sources not found under: $($roots -join ', ')" }
    $attestation = Join-Path $hackRoot 'walkthrough/challenge-05/attestation'
    $snapshot = Join-Path $hackRoot 'walkthrough/challenge-05/resources/azure-voting-app/attestation'
    New-Item -ItemType Directory -Force -Path $Directory | Out-Null
    Copy-Item (Join-Path $PSScriptRoot 'shared-platform/*.yaml') $Directory -Force
    Copy-Item (Join-Path $attestation 'app.py') $Directory -Force
    Copy-Item (Join-Path $snapshot 'config_snp.json'), (Join-Path $snapshot 'templates/index.html') $Directory -Force

    $labLines = $Labs | ForEach-Object { "$($_.ObjectId) $($_.Lab) $($_.Azure) $($_.Edge)" }
    [IO.File]::WriteAllText((Join-Path $Directory 'labs.txt'), (($labLines -join "`n") + "`n"))

    $subjects = ($Labs | ForEach-Object { "- { apiGroup: rbac.authorization.k8s.io, kind: User, name: `"$($_.ObjectId)`" }" }) -join "`n"
    $nodeReader = @"
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata: { name: microhack-node-reader }
rules:
- { apiGroups: [""], resources: [nodes], verbs: [get, list, watch] }
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata: { name: microhack-node-reader-$($Labs[0].Suffix) }
roleRef: { apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: microhack-node-reader }
subjects:
$subjects
"@
    [IO.File]::WriteAllText((Join-Path $Directory 'node-reader.yaml'), $nodeReader)

    $platformBlock = if ($Platform) {
        @'
kubectl apply -f attestation-agent.yaml
applied=$(kubectl -n cc-system create configmap cc-attest-app --from-file=app.py --from-file=config_snp.json --from-file=index.html --dry-run=client -o yaml | kubectl apply -f -)
case "$applied" in *configured*) kubectl -n cc-system rollout restart daemonset/cc-attest-agent >/dev/null ;; esac
'@
    } else { '' }

    $script = @"
set -euo pipefail
$platformBlock
kubectl apply -f node-reader.yaml
helm repo add loft https://charts.loft.sh >/dev/null 2>&1 || true
helm repo update loft >/dev/null
while read -r oid lab azure edge; do
  [ -n "`$oid" ] || continue
  for ns in "`$lab" "`$azure" "`$edge"; do
    manifest="`$(cat lab-namespace.yaml)"; manifest="`${manifest//__NAMESPACE__/`$ns}"; manifest="`${manifest//__OBJECT_ID__/`$oid}"
    printf '%s\n' "`$manifest" | kubectl apply -f - >/dev/null
  done
  helm upgrade --install azure loft/vcluster --version $($script:MhhVClusterChartVersion) -n "`$azure" -f vcluster-values.yaml --set exportKubeConfig.server=https://127.0.0.1:16443 --set exportKubeConfig.context=site-azure >/dev/null
  helm upgrade --install edge loft/vcluster --version $($script:MhhVClusterChartVersion) -n "`$edge" -f vcluster-values.yaml --set exportKubeConfig.server=https://127.0.0.1:17443 --set exportKubeConfig.context=site-edge >/dev/null
  echo "submitted `$lab"
done < labs.txt
ready=0; total=0; failed=""
while read -r oid lab azure edge; do
  [ -n "`$oid" ] || continue
  total=`$((total + 1)); ok=1
  for site in "azure:`$azure" "edge:`$edge"; do
    name="`${site%%:*}"; ns="`${site##*:}"
    # The vCluster StatefulSet does not support rollout status; poll ready replicas and the kubeconfig secret.
    deadline=`$((SECONDS + 600)); site_ok=0
    while [ "`$SECONDS" -lt "`$deadline" ]; do
      ready_replicas="`$(kubectl -n "`$ns" get statefulset "`$name" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)"
      if [ "`$ready_replicas" = 1 ] && kubectl -n "`$ns" get secret "vc-`$name" >/dev/null 2>&1; then site_ok=1; break; fi
      sleep 10
    done
    [ "`$site_ok" = 1 ] || ok=0
  done
  if [ "`$ok" = 1 ]; then ready=`$((ready + 1)); else failed="`$failed `$lab"; fi
done < labs.txt
echo "LABS_READY `$ready/`$total"
[ -z "`$failed" ] || echo "LABS_NOT_READY`$failed"
"@
    [IO.File]::WriteAllText((Join-Path $Directory 'setup.sh'), $script.Replace("`r`n", "`n"))
}

function Get-MhhExistingPlatformSelection {
    # On a rerun keep the VM sizes of the existing cluster (a size change would recreate pools) and only
    # grow node counts for the current participant list; the quota preflight is skipped because the
    # cluster's own nodes already consume that quota.
    param([Parameter(Mandatory)][string]$ClusterId, [Parameter(Mandatory)]$Candidates, [Parameter(Mandatory)]$Sizing)
    Update-MhhToken | Out-Null
    $response = Invoke-AzRestMethod -Method GET -Path "${ClusterId}?api-version=2024-10-01" -ErrorAction Stop
    if ($response.StatusCode -ne 200) { throw "Cannot read the existing shared cluster: HTTP $($response.StatusCode)" }
    $cluster = $response.Content | ConvertFrom-Json
    $profiles = @{}
    foreach ($agentPool in @($cluster.properties.agentPoolProfiles)) { $profiles[$agentPool.name] = $agentPool }
    $vcpusOf = {
        param($size)
        $known = @($Candidates.pools.PSObject.Properties.Value | ForEach-Object { $_ } | Where-Object size -ieq $size) | Select-Object -First 1
        if ($known) { [int]$known.vcpus } elseif ($size -match '^Standard_[A-Z]+(\d+)') { [int]$Matches[1] } else { 4 }
    }
    $pools = [ordered]@{}
    $rows = [Collections.Generic.List[object]]::new()
    foreach ($entry in @(@{ Pool = 'confidential'; Name = 'cvmnodepool' }, @{ Pool = 'system'; Name = 'system' }, @{ Pool = 'general'; Name = 'general' })) {
        $agentPool = $profiles[$entry.Name]
        if (-not $agentPool) { throw "The existing shared cluster has no '$($entry.Name)' node pool; it was not created by this automation." }
        $vcpus = & $vcpusOf $agentPool.vmSize
        switch ($entry.Pool) {
            'system' { $count = 2; $max = 2 }
            'general' {
                $max = [Math]::Max([int]$agentPool.maxCount, [int][Math]::Ceiling($Sizing.GeneralVcpus / $vcpus))
                $count = [Math]::Max([int]$agentPool.minCount, [int][Math]::Ceiling($max / 2))
            }
            'confidential' {
                $count = [Math]::Max([int]$agentPool.count, [Math]::Max($Sizing.MinConfidentialNodes, [int][Math]::Ceiling($Sizing.ConfidentialVcpus / $vcpus)))
                $max = $count
            }
        }
        $pools[$entry.Pool] = [PSCustomObject]@{ Size = $agentPool.vmSize; Vcpus = $vcpus; Count = $count; MaxCount = $max; Family = ''; Need = 0 }
        $rows.Add([PSCustomObject]@{ Location = $cluster.location; Pool = $entry.Pool; Size = $agentPool.vmSize; Status = 'existing'; Detail = "$count to $max nodes (sizes kept on rerun)" })
    }
    [PSCustomObject]@{ Location = ($cluster.location -replace '\s', '').ToLowerInvariant(); Ready = $true; Pools = $pools; Shortfalls = @{}; Rows = $rows.ToArray() }
}

function Invoke-MhhSharedPlatform {
    param(
        [Parameter(Mandatory)][string]$SubscriptionId,
        [string[]]$PreferredLocation = @(),
        [Parameter(Mandatory)][string[]]$ParticipantObjectIds,
        [int]$BatchSize = 10
    )
    $participants = @($ParticipantObjectIds | Where-Object { $_ } | Sort-Object -Unique)
    if ($participants.Count -eq 0) { throw 'The shared platform needs at least one participant object ID.' }
    $candidates = Get-MhhComputeCandidates
    $sizing = Get-MhhSharedPlatformSizing -ParticipantCount $participants.Count
    $rgName = $script:MhhSharedPlatformResourceGroup
    $nameSuffix = (Get-MhhStableHash -Value @($SubscriptionId, 'sovereign-shared-platform') -Length 24).Substring(0, 8)
    $clusterName = "aks-sovereign-shared-$nameSuffix"
    $locations = Get-MhhSharedPlatformLocations -PreferredLocation $PreferredLocation -Candidates $candidates
    $deployer = Get-MhhDeployerPrincipal
    $tags = @{ workload = 'sovereign-shared-platform'; challenges = '5,7'; SecurityControl = 'Ignore'; CostControl = 'Ignore' }

    Write-MhhPhase "Shared platform for $($participants.Count) participants: $($sizing.GeneralVcpus) general and $($sizing.ConfidentialVcpus) confidential vCPUs planned."
    foreach ($providerNamespace in @('Microsoft.ContainerService', 'Microsoft.Compute', 'Microsoft.PolicyInsights', 'Microsoft.Quota')) {
        for ($attempt = 1; $attempt -le 30; $attempt++) {
            Update-MhhToken | Out-Null
            $provider = Get-AzResourceProvider -ProviderNamespace $providerNamespace -ErrorAction Stop
            if (@($provider.RegistrationState) -contains 'Registered') { break }
            if ($attempt -eq 1) { Register-AzResourceProvider -ProviderNamespace $providerNamespace -ErrorAction Stop | Out-Null }
            Start-Sleep -Seconds 10
        }
        if (-not (@($provider.RegistrationState) -contains 'Registered')) { throw "$providerNamespace did not reach Registered within 5 minutes." }
    }
    Update-MhhToken | Out-Null
    $rg = Get-AzResourceGroup -Name $rgName -ErrorAction SilentlyContinue
    $existing = if ($rg) { Get-AzResource -ResourceGroupName $rgName -ResourceType 'Microsoft.ContainerService/managedClusters' -Name $clusterName -ErrorAction SilentlyContinue }
    if ($existing) {
        $existingLocation = ($existing.Location -replace '\s', '').ToLowerInvariant()
        Write-MhhPhase "Reusing $clusterName in $existingLocation; the cluster is never relocated."
        $locations = @($existingLocation)
    }
    if (-not $rg) {
        $rg = New-AzResourceGroup -Name $rgName -Location $locations[0] -Tag $tags -ErrorAction Stop
    }
    else {
        Update-AzTag -ResourceId $rg.ResourceId -Operation Merge -Tag $tags -ErrorAction Stop | Out-Null
    }

    $templateFile = Join-Path $PSScriptRoot 'shared-platform.bicep'
    $report = [Collections.Generic.List[object]]::new()
    $selection = $null
    $quotaCandidate = $null
    if ($existing) {
        $resolved = Get-MhhExistingPlatformSelection -ClusterId $existing.ResourceId -Candidates $candidates -Sizing $sizing
        $resolved.Rows | ForEach-Object { $report.Add($_) }
        $selection = [PSCustomObject]@{ Resolved = $resolved; Parameters = (New-MhhSharedPlatformParameters -Resolved $resolved -NameSuffix $nameSuffix -Deployer $deployer) }
        $locations = @()
    }
    foreach ($location in $locations) {
        Write-MhhPhase "Preflight $location"
        try { $inventory = Get-MhhComputeInventory -SubscriptionId $SubscriptionId -Location $location }
        catch {
            $report.Add([PSCustomObject]@{ Location = $location; Pool = 'all'; Size = '-'; Status = 'error'; Detail = $_.Exception.Message })
            continue
        }
        $resolved = Resolve-MhhSharedPlatformCompute -Location $location -Skus $inventory.Skus -Usage $inventory.Usage -Candidates $candidates -Sizing $sizing
        $resolved.Rows | ForEach-Object { $report.Add($_) }
        if (-not $resolved.Ready) {
            $missing = @($resolved.Pools.Keys | Where-Object { -not $resolved.Pools[$_] })
            if (-not $quotaCandidate -and $missing.Count -gt 0 -and @($missing | Where-Object { $resolved.Shortfalls.ContainsKey($_) }).Count -eq $missing.Count) {
                $quotaCandidate = $resolved
            }
            continue
        }
        $parameters = New-MhhSharedPlatformParameters -Resolved $resolved -NameSuffix $nameSuffix -Deployer $deployer
        $validationText = try {
            $validation = Test-AzResourceGroupDeployment -ResourceGroupName $rgName -TemplateFile $templateFile -TemplateParameterObject $parameters -ErrorAction Stop
            ($validation | ForEach-Object { "$($_.Code) $($_.Message) $(($_.Details | ForEach-Object { "$($_.Code) $($_.Message)" }) -join ' ')" }) -join '; '
        }
        catch { $_.Exception.Message }
        if ($validationText -and (Test-MhhRegionRejectedFailure $validationText)) {
            $report.Add([PSCustomObject]@{ Location = $location; Pool = 'all'; Size = '-'; Status = 'region rejected'; Detail = $validationText.Substring(0, [Math]::Min(160, $validationText.Length)) })
            continue
        }
        if ($validationText) { throw "Shared platform template validation failed in ${location}: $validationText" }
        $selection = [PSCustomObject]@{ Resolved = $resolved; Parameters = $parameters }
        break
    }

    if (-not $selection -and $quotaCandidate) {
        Write-MhhPhase "No region fits the existing quota; requesting quota in $($quotaCandidate.Location)."
        $granted = $true
        foreach ($shortfall in $quotaCandidate.Shortfalls.Values) {
            $result = Request-MhhComputeQuota -SubscriptionId $SubscriptionId -Location $quotaCandidate.Location -QuotaName $shortfall.Family -NewLimit $shortfall.NewLimit
            $report.Add([PSCustomObject]@{ Location = $quotaCandidate.Location; Pool = 'quota'; Size = $shortfall.Size; Status = $(if ($result.Succeeded) { 'quota granted' } else { 'quota refused' }); Detail = "$($shortfall.Family) to $($shortfall.NewLimit): $($result.State) $($result.ErrorCode)" })
            if (-not $result.Succeeded) { $granted = $false }
        }
        if ($granted) {
            $inventory = Get-MhhComputeInventory -SubscriptionId $SubscriptionId -Location $quotaCandidate.Location
            $resolved = Resolve-MhhSharedPlatformCompute -Location $quotaCandidate.Location -Skus $inventory.Skus -Usage $inventory.Usage -Candidates $candidates -Sizing $sizing
            if ($resolved.Ready) {
                $selection = [PSCustomObject]@{ Resolved = $resolved; Parameters = (New-MhhSharedPlatformParameters -Resolved $resolved -NameSuffix $nameSuffix -Deployer $deployer) }
            }
        }
    }

    $reportText = Format-MhhPreflightReport -Rows $report.ToArray()
    Write-Host $reportText
    if (-not $selection) {
        throw "No candidate region and VM sizes can host the shared platform. Preflight:`n$reportText"
    }

    $location = $selection.Resolved.Location
    Write-MhhPhase "Deploying $clusterName in $location (typically 10 to 15 minutes)."
    Update-MhhToken | Out-Null
    $deployment = New-AzResourceGroupDeployment -ResourceGroupName $rgName -Name "shared-platform-$nameSuffix" `
        -TemplateFile $templateFile -TemplateParameterObject $selection.Parameters -ErrorAction Stop
    if ($deployment.ProvisioningState -ne 'Succeeded') { throw "Shared platform deployment ended in $($deployment.ProvisioningState)." }
    $clusterId = $deployment.Outputs.aksClusterId.Value
    Write-MhhPhase "Cluster ready. Granting participant access."

    $labs = @($participants | ForEach-Object { Get-MhhLabNamespaces -ParticipantObjectId $_ })
    foreach ($lab in $labs) {
        Set-MhhRoleAssignment -Scope $clusterId -PrincipalId $lab.ObjectId -RoleDefinitionGuid $script:MhhSharedPlatformRoles.ClusterUser
        Set-MhhRoleAssignment -Scope $rg.ResourceId -PrincipalId $lab.ObjectId -RoleDefinitionGuid $script:MhhSharedPlatformRoles.Reader
        foreach ($ns in @($lab.Lab, $lab.Azure, $lab.Edge)) {
            Set-MhhRoleAssignment -Scope "$clusterId/namespaces/$ns" -PrincipalId $lab.ObjectId -RoleDefinitionGuid $script:MhhSharedPlatformRoles.Writer
        }
    }

    $notReady = [Collections.Generic.List[string]]::new()
    $readyCount = 0
    for ($i = 0; $i -lt $labs.Count; $i += $BatchSize) {
        $batch = @($labs[$i..([Math]::Min($i + $BatchSize, $labs.Count) - 1)])
        $bundle = Join-Path ([IO.Path]::GetTempPath()) "sovereign-shared-$nameSuffix-$i"
        Remove-Item -LiteralPath $bundle -Recurse -Force -ErrorAction SilentlyContinue
        New-MhhSharedPlatformBundle -Labs $batch -Directory $bundle -Platform:($i -eq 0)
        Write-MhhPhase "Preparing namespaces and virtual clusters for participants $($i + 1) to $($i + $batch.Count) of $($labs.Count)."
        try {
            $logs = Invoke-MhhAksCommand -ResourceGroupName $rgName -ClusterName $clusterName -Command 'bash setup.sh' -FileDirectory $bundle
        }
        finally { Remove-Item -LiteralPath $bundle -Recurse -Force -ErrorAction SilentlyContinue }
        if ($logs -match 'LABS_READY (\d+)/(\d+)') { $readyCount += [int]$Matches[1] }
        if ($logs -match 'LABS_NOT_READY (.+)') { $Matches[1].Trim() -split '\s+' | ForEach-Object { $notReady.Add($_) } }
    }
    Write-MhhPhase "Shared platform ready for $readyCount of $($labs.Count) participants."
    if ($notReady.Count) { Write-Warning "Virtual clusters not ready yet (rerun the hook to converge): $($notReady -join ', ')" }

    [PSCustomObject]@{
        ClusterName      = $clusterName
        ClusterId        = $clusterId
        ResourceGroup    = $rgName
        ResourceGroupId  = $rg.ResourceId
        Location         = $location
        ConfidentialSize = $selection.Resolved.Pools.confidential.Size
        ReadyLabs        = $readyCount
        TotalLabs        = $labs.Count
        NotReadyLabs     = $notReady.ToArray()
        Report           = $reportText
    }
}

function New-MhhSharedPlatformParameters {
    param([Parameter(Mandatory)]$Resolved, [Parameter(Mandatory)][string]$NameSuffix, [Parameter(Mandatory)]$Deployer)
    @{
        location              = $Resolved.Location
        nameSuffix            = $NameSuffix
        systemVmSize          = $Resolved.Pools.system.Size
        userVmSize            = $Resolved.Pools.general.Size
        userMinCount          = $Resolved.Pools.general.Count
        userMaxCount          = $Resolved.Pools.general.MaxCount
        confidentialVmSize    = $Resolved.Pools.confidential.Size
        confidentialCount     = $Resolved.Pools.confidential.Count
        deployerObjectId      = $Deployer.ObjectId
        deployerPrincipalType = $Deployer.PrincipalType
    }
}
