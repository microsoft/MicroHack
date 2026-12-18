<#
  deploy-lab.ps1 — EMEA MicroHack platform entry point for the Foundry CLM microhack.

  The microsoft/MicroHack platform invokes THIS script (never deploy.ps1/.sh) to
  provision a team's environment. It passes the parameter block below verbatim and
  SILENTLY SKIPS the script if the contract does not match exactly. The platform:
    - has already set the Az context to $SubscriptionId  -> do NOT Connect-AzAccount
    - for 'resourcegroup' modes: pre-created the RG and granted Owner -> do NOT New-AzResourceGroup
    - for 'subscription' mode: granted Owner on the subscription -> we create the RG ourselves
      with a deterministic per-user name via Get-MhhStableHash
    - imported Az.Accounts and Az.Resources for us

  Provisioning engine:
    - Deploys infra/resources.bicep (resource-group-scoped) via
      New-AzResourceGroupDeployment. This is the path used by the platform and by `azd up`.

  Robustness:
    - Region fallback: each region in $PreferredLocation (or lab-defaults.json for a
      direct run) is checked for the three models and free quota first, then the
      deployment goes through Invoke-MhhDeploymentWithRegionFallback, one region at a time.
    - Quota-aware model capacity: each model gets min(25K, fair share of the free TPM)
      in the chosen region, so the labs of one subscription all fit.
    - Multi-user RBAC: every id in $AllowedEntraUserIds is granted the data-plane
      roles (not just the first), so team labs work for all members. Idempotent.
    - Grounding RBAC: the Foundry account AND project managed identities are granted
      Search Index Data Reader + Search Service Contributor so Foundry IQ agentic
      retrieval works. The Search identity receives Cognitive Services User on Foundry
      for query planning (all grants are idempotent and remediate older labs).
    - Console output: [INFO]/[OK]/[WARN] progress plus @{ HackboxCredential = ... }
      records that surface every endpoint / model name to the team dashboard.

  deploy.ps1 / deploy.sh remain the local path; this script is the platform path.
#>
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('subscription', 'resourcegroup', 'resourcegroup-with-subscriptionowner')]
    [string]$DeploymentType,

    [Parameter(Mandatory = $true)]
    [string]$SubscriptionId,

    [string]$ResourceGroupName = "",

    [string[]]$PreferredLocation = @(),

    [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = 'Stop'

# --- Helpers ----------------------------------------------------------------
function Get-OutVal {
    param($Outputs, [string]$Key)
    if (-not $Outputs) { return '' }
    # Some Az.Resources versions change the casing of output names (azurE_AI_PROJECT_ENDPOINT), and the
    # Outputs dictionary is case-sensitive, so match the key case-insensitively. Values may be raw
    # deployment outputs (with .Value) or already flattened by Invoke-MhhDeploymentWithRegionFallback.
    foreach ($name in $Outputs.Keys) {
        if ($name -ieq $Key) {
            $v = $Outputs[$name]
            if ($null -ne $v -and $v.PSObject.Properties['Value']) { return "$($v.Value)" }
            return "$v"
        }
    }
    return ''
}

function Get-ArmJson {
    param([string]$Path)
    $resp = Invoke-AzRestMethod -Method GET -Path $Path
    if ($resp.StatusCode -eq 200) { return $resp.Content | ConvertFrom-Json }
    return $null
}

function Grant-MhhRole {
    param([string]$ObjectId, [string]$RoleId, [string]$RoleName, [string]$Scope)
    if ([string]::IsNullOrWhiteSpace($ObjectId) -or [string]::IsNullOrWhiteSpace($Scope)) { return }
    $existing = Get-AzRoleAssignment -ObjectId $ObjectId -Scope $Scope -RoleDefinitionId $RoleId -ErrorAction SilentlyContinue
    if ($existing) { Write-Host "[OK]    '$RoleName' already granted to $ObjectId."; return }
    try {
        New-AzRoleAssignment -ObjectId $ObjectId -RoleDefinitionId $RoleId -Scope $Scope -ErrorAction Stop | Out-Null
        Write-Host "[OK]    Granted '$RoleName' to $ObjectId."
    }
    catch {
        if ("$_" -match 'RoleAssignmentExists') { Write-Host "[OK]    '$RoleName' already granted to $ObjectId."; return }
        Write-Host "[WARN]  Could not grant '$RoleName' to ${ObjectId}: $_"
    }
}

function Get-MhhIdentityPrincipalId {
    param([string]$ResourceId)
    if ([string]::IsNullOrWhiteSpace($ResourceId)) { return '' }
    try {
        $res = Get-AzResource -ResourceId $ResourceId -ExpandProperties -ErrorAction Stop
        return "$($res.Identity.PrincipalId)"
    }
    catch {
        Write-Host "[WARN]  Could not resolve managed identity for ${ResourceId}: $_"
        return ''
    }
}

# --- Region list -------------------------------------------------------------
# Honour the platform's ordered preference. A direct run without -PreferredLocation
# uses lab-defaults.json, so no region is hard-coded here. Every region is still
# checked for the gpt-5.4 / gpt-5.4-nano / gpt-5.6-sol models and quota below.
$scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Definition
$bicepFile  = Join-Path $scriptPath 'infra/resources.bicep'
$labDefaults = Get-Content (Join-Path $scriptPath 'lab-defaults.json') -Raw | ConvertFrom-Json
$candidateRegions = @($PreferredLocation | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
if ($candidateRegions.Count -eq 0) {
    $candidateRegions = @($labDefaults.preferredLocation -split ',' | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
}
$labsPerSubscription = [Math]::Max(1, [int]$labDefaults.labsPerSubscription)

# Primary RBAC principal — passed into the template (which grants the first user).
# The multi-user loop below covers every remaining member of a team lab.
$primaryPrincipalId = if ($AllowedEntraUserIds.Count -gt 0) { $AllowedEntraUserIds[0] } else { '' }
$tags = @{ project = 'foundry-clm-microhack'; 'lab-deployment-type' = $DeploymentType }

# Guard: ALL participant data-plane RBAC is keyed off $AllowedEntraUserIds — both the
# template's first-user grant (via principalId) and the multi-user loop after provisioning.
# An empty list therefore leaves participants with ZERO data-plane roles, so Challenge 1
# corpus seeding fails on BOTH paths: the SharePoint indexer and the local-PDF fallback each
# need 'Search Index Data Contributor'. The MicroHack platform always passes the lab's
# participant object id(s) here (one job per lab); warn loudly if a manual/misconfigured run
# did not, since the deploy otherwise "succeeds" while leaving the user unable to seed.
if ($AllowedEntraUserIds.Count -eq 0) {
    Write-Host "[WARN]  AllowedEntraUserIds is EMPTY — no participant will receive data-plane RBAC"
    Write-Host "[WARN]  (Search Index Data Contributor, Azure AI Developer, Cognitive Services User,"
    Write-Host "[WARN]  Search Service Contributor). Challenge 1 corpus seeding will fail for BOTH the"
    Write-Host "[WARN]  SharePoint indexer and the local-PDF fallback until a user holds those roles."
    Write-Host "[WARN]  The platform normally sets this per lab; for a manual run pass"
    Write-Host "[WARN]  -AllowedEntraUserIds <entraObjectId> (comma-separate ids for a team lab)."
}

# --- Resource providers -----------------------------------------------------
# Subscription-scoped resource-provider registration (e.g. 'Microsoft.BotService' for the
# Challenge 5 Teams / M365 publish) is handled ONCE PER SUBSCRIPTION by shared-deploy-lab.ps1,
# which the platform runs before this per-participant fan-out. It does NOT belong here: in a
# 'resourcegroup' lab this script runs with only subscription-Reader (RG-Owner), so it could not
# register a provider anyway, and running it in every parallel lab job would just race. See
# labautomation/shared-deploy-lab.ps1.

$deployOutputs          = $null
$effectiveResourceGroup = $null
$effectiveLocation      = $null

# --- Deploy the resource-group-scoped Bicep template ------------------------
Write-Host "[INFO]  Engine: Bicep (infra/resources.bicep), resource-group-scoped."

# Resolve the resource group per the platform contract (once).
if ($DeploymentType -eq 'subscription') {
    # Invoke-MhhDeploymentWithRegionFallback creates the group in the region it chooses.
    $hashInput = if ($AllowedEntraUserIds.Count -gt 0) { $AllowedEntraUserIds } else { @($SubscriptionId) }
    $stableHash = Get-MhhStableHash $hashInput -Length 24
    $effectiveResourceGroup = "rg-clm-microhack-$stableHash"
}
else {
    # 'resourcegroup' / 'resourcegroup-with-subscriptionowner': RG pre-created, we hold Owner.
    $effectiveResourceGroup = $ResourceGroupName
}

# Deterministic token for globally-unique resource names (RG-name based, so it is
# stable across region retries). resources.bicep names Search/Foundry as clm*${token}.
$resourceToken = (Get-MhhStableHash "$SubscriptionId-$effectiveResourceGroup" -Length 13).ToLower()

# --- Model throughput per lab ------------------------------------------------
# GlobalStandard capacity is expressed in thousands of tokens per minute (TPM).
# Target is what a lab gets when quota allows. Minimum is the least the challenges
# still work with; a region with less free quota is skipped.
$modelPlan = @(
    @{ Deployment = 'gpt-5.4';      Model = 'gpt-5.4';      Version = '2026-03-05'; Parameter = 'orchestratorCapacity'; Target = 25; Minimum = 10 }
    @{ Deployment = 'gpt-5.6-sol';  Model = 'gpt-5.6-sol';  Version = '2026-07-09'; Parameter = 'clauseRiskCapacity';   Target = 25; Minimum = 10 }
    @{ Deployment = 'gpt-5.4-nano'; Model = 'gpt-5.4-nano'; Version = '2026-03-17'; Parameter = 'miniCapacity';         Target = 25; Minimum = 10 }
)
$cogApi = '2025-06-01'
$foundryName = "clmfoundry$resourceToken"
$accountPath = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveResourceGroup/providers/Microsoft.CognitiveServices/accounts/$foundryName"

# On a rerun this lab's own deployments already count as used. Add them back, and never
# shrink a working deployment.
# A read that fails for any reason other than 404 stops the run: treating an existing lab
# as new could move it to another region and wipe it.
Update-MhhToken | Out-Null
$accountResponse = Invoke-AzRestMethod -Method GET -Path "${accountPath}?api-version=$cogApi"
if ($accountResponse.StatusCode -notin 200, 404) {
    throw "Could not check whether this lab already exists (HTTP $($accountResponse.StatusCode) for '$foundryName'). Rerun later."
}
$existingAccount = if ($accountResponse.StatusCode -eq 200) { $accountResponse.Content | ConvertFrom-Json } else { $null }
$existingRegion = if ($existingAccount) { ([string]$existingAccount.location).ToLower().Replace(' ', '') } else { $null }
$ownCapacity = @{}
if ($existingAccount) {
    $ownDeployments = Get-ArmJson "$accountPath/deployments?api-version=$cogApi"
    if (-not $ownDeployments) { throw "Could not read the model deployments of the existing lab '$foundryName'. Rerun later." }
    foreach ($dep in @($ownDeployments.value)) {
        if ($dep) { $ownCapacity[$dep.name] = [int]$dep.sku.capacity }
    }
}
$otherAccounts = @(Get-AzResource -ResourceType 'Microsoft.CognitiveServices/accounts' -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like 'clmfoundry*' -and $_.Name -ne $foundryName })

# Returns the model capacities for this region, or a string with the reason the region
# cannot host the lab. Quota is shared by every lab in the subscription, so each lab takes
# at most its fair share of what is still free: capacity = min(target, floor(free / labsLeft)).
# labsLeft is this lab plus the labs that have not deployed the model in the region yet.
function Test-LabRegion {
    param([string]$Region)
    $base = "/subscriptions/$SubscriptionId/providers"
    if ($Region -ne $existingRegion) {
        $basic = (Get-ArmJson "$base/Microsoft.Search/locations/$Region/usages?api-version=2025-05-01").value |
            Where-Object { $_.name.value -eq 'basic' } | Select-Object -First 1
        if ($basic -and [int]$basic.currentValue -ge [int]$basic.limit) { return "the Search Basic quota is used up ($($basic.currentValue)/$($basic.limit))" }
    }
    $catalog = Get-ArmJson "$base/Microsoft.CognitiveServices/locations/$Region/models?api-version=$cogApi"
    $usages  = Get-ArmJson "$base/Microsoft.CognitiveServices/locations/$Region/usages?api-version=$cogApi"
    if (-not $catalog -or -not $usages) { return 'the model catalog or quota could not be read' }

    # Model deployments of the other labs in this region, read once per account.
    $otherDeployments = @(foreach ($other in @($otherAccounts | Where-Object { ($_.Location -replace ' ', '').ToLower() -eq $Region })) {
        @((Get-ArmJson "$($other.ResourceId)/deployments?api-version=$cogApi").value)
    })

    $capacities = @{}
    foreach ($m in $modelPlan) {
        $offered = $catalog.value | Where-Object { $_.kind -eq 'AIServices' -and $_.model.name -eq $m.Model -and $_.model.version -eq $m.Version -and
            @($_.model.skus | Where-Object { $_.name -eq 'GlobalStandard' }).Count -gt 0 }
        if (-not $offered) { return "$($m.Model) $($m.Version) is not offered as GlobalStandard" }
        $quota = "OpenAI.GlobalStandard.$($m.Model)"
        $usage = $usages.value | Where-Object { $_.name.value -eq $quota } | Select-Object -First 1
        if (-not $usage) { return "no '$quota' quota is listed" }
        $own = if ($Region -eq $existingRegion) { [int]$ownCapacity[$m.Deployment] } else { 0 }
        $free = [int]$usage.limit - [int]$usage.currentValue + $own
        $doneLabs = @($otherDeployments | Where-Object { $_ -and $_.name -eq $m.Deployment -and $_.properties.provisioningState -eq 'Succeeded' }).Count
        $labsLeft = [Math]::Max(1, $labsPerSubscription - $doneLabs)
        $capacity = [Math]::Min($m.Target, [Math]::Max([Math]::Floor([Math]::Max(0, $free) / $labsLeft), $own))
        if ($capacity -lt $m.Minimum) { return "'$quota' has $($free)K TPM free for $labsLeft lab(s), below the $($m.Minimum)K this lab needs" }
        $capacities[$m.Parameter] = [int]$capacity
    }
    return $capacities
}

function New-LabTemplateParameters {
    param([string]$Region, [hashtable]$Capacities)
    @{
        location             = $Region
        resourceToken        = $resourceToken
        principalId          = $primaryPrincipalId
        principalType        = 'User'
        deploySql            = 'false'
        deployBing           = 'false'
        orchestratorCapacity = $Capacities.orchestratorCapacity
        clauseRiskCapacity   = $Capacities.clauseRiskCapacity
        miniCapacity         = $Capacities.miniCapacity
        tags                 = $tags
    }
}

if ($existingAccount) {
    # Rerun of an existing lab: it stays in its region. Moving it would delete it (and the
    # seeded index), so a region problem here stops the run instead of trying other regions.
    $capacities = @{}
    foreach ($m in $modelPlan) {
        if ($ownCapacity[$m.Deployment] -gt 0) { $capacities[$m.Parameter] = $ownCapacity[$m.Deployment] }
    }
    if ($capacities.Count -lt $modelPlan.Count) {
        # A model is missing (an earlier run stopped half way), so size it from live quota.
        Update-MhhToken | Out-Null
        $plan = Test-LabRegion -Region $existingRegion
        if ($plan -is [string]) {
            throw "This lab already exists in '$existingRegion' but cannot be completed there: $plan. It is not moved to another region because that would delete it. Rerun later, or remove the resource group with Remove-MhhResourceGroup to rebuild it from scratch."
        }
        $capacities = $plan
    }
    Write-Host "[INFO]  Existing lab in '$existingRegion': gpt-5.4 $($capacities.orchestratorCapacity)K, gpt-5.6-sol $($capacities.clauseRiskCapacity)K, gpt-5.4-nano $($capacities.miniCapacity)K."
    Write-Host "[INFO]  Updating Bicep deployment in RG '$effectiveResourceGroup' (token '$resourceToken')..."
    Update-MhhToken | Out-Null
    # A plain incremental deployment: unlike the region-fallback helper it never deletes
    # the resource group on a retryable error.
    $d = New-AzResourceGroupDeployment `
        -Name                    'clm-lab' `
        -ResourceGroupName       $effectiveResourceGroup `
        -TemplateFile            $bicepFile `
        -TemplateParameterObject (New-LabTemplateParameters -Region $existingRegion -Capacities $capacities) `
        -ErrorAction             Stop
    $deployOutputs     = $d.Outputs
    $effectiveLocation = $existingRegion
}
else {
    # New lab: keep the regions that pass. The resource group's region goes first.
    $regionPlans = [ordered]@{}
    foreach ($region in $candidateRegions) {
        Update-MhhToken | Out-Null
        $plan = Test-LabRegion -Region $region
        if ($plan -is [string]) { Write-Warning "Skipping region '${region}': $plan."; continue }
        $regionPlans[$region] = $plan
    }
    if ($regionPlans.Count -eq 0) {
        throw "None of the preferred regions ($($candidateRegions -join ', ')) offer gpt-5.4, gpt-5.6-sol and gpt-5.4-nano with enough free GlobalStandard quota and a Search Basic service. Lower labsPerSubscription or request quota."
    }
    $rgRegion = (Get-AzResourceGroup -Name $effectiveResourceGroup -ErrorAction SilentlyContinue).Location
    $regionsToTry = @($regionPlans.Keys | Where-Object { $_ -eq $rgRegion }) + @($regionPlans.Keys | Where-Object { $_ -ne $rgRegion })

    # One helper call per region, with the capacities sized for that region. A region the
    # helper gives up on (RegionFallbackExhausted) moves on to the next one; any other error
    # stops the run.
    foreach ($region in $regionsToTry) {
        $capacities = $regionPlans[$region]
        Write-Host "[INFO]  Model TPM per lab in '$region': gpt-5.4 $($capacities.orchestratorCapacity)K, gpt-5.6-sol $($capacities.clauseRiskCapacity)K, gpt-5.4-nano $($capacities.miniCapacity)K."
        Write-Host "[INFO]  Deploying Bicep -> RG '$effectiveResourceGroup' in '$region' (token '$resourceToken')..."
        Update-MhhToken | Out-Null
        try {
            $d = Invoke-MhhDeploymentWithRegionFallback `
                -PreferredLocations      @($region) `
                -ResourceGroupName       $effectiveResourceGroup `
                -RgOwnerEntraObjectIds   $AllowedEntraUserIds `
                -TemplateFile            $bicepFile `
                -TemplateParameterObject (New-LabTemplateParameters -Region $region -Capacities $capacities) `
                -DeploymentNamePrefix    'clm'
            $deployOutputs     = $d.Outputs
            $effectiveLocation = $d.LocationUsed
            break
        }
        catch {
            if ($_.Exception.Message -notlike 'RegionFallbackExhausted*' -or $region -eq $regionsToTry[-1]) { throw }
            Write-Warning "Region '$region' failed, trying the next one: $($_.Exception.Message)"
        }
    }
}
Update-MhhToken | Out-Null

Write-Host "[OK]    Provisioning complete in '$effectiveLocation' (resource group '$effectiveResourceGroup')."

# --- Multi-user data-plane RBAC ---------------------------------------------
# The template grants roles to the first user; re-granting is idempotent and — by
# looping every id — extends access to the whole team. Resources are discovered from
# the RG so this works identically for the Bicep and ARM engines.
if ($AllowedEntraUserIds.Count -gt 0 -and $effectiveResourceGroup) {
    $account = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.CognitiveServices/accounts' -ErrorAction SilentlyContinue | Select-Object -First 1
    $search  = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.Search/searchServices' -ErrorAction SilentlyContinue | Select-Object -First 1
    $appInsightsRes  = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.Insights/components' -ErrorAction SilentlyContinue | Select-Object -First 1
    $logAnalyticsRes = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.OperationalInsights/workspaces' -ErrorAction SilentlyContinue | Select-Object -First 1

    # Built-in role definition ids (match infra/resources.bicep).
    $accountRoles = [ordered]@{
        'Azure AI Developer'      = '64702f94-c441-49e6-a78b-ef80e0188fee'
        'Cognitive Services User' = 'a97b65f3-24c7-4388-baec-2e87135dc908'
    }
    $searchRoles = [ordered]@{
        'Search Index Data Contributor' = '8ebe5a00-799e-43f5-93ac-243d3dce84a7'
        'Search Service Contributor'    = '7ca78c08-252a-4471-8644-bb5ff32d4ba0'
    }
    # Monitoring read access so the Foundry portal Monitor dashboard (Challenge 3)
    # passes its "Verifying access" check. Missing before → users saw a permanent
    # "Setup incomplete" banner even though App Insights was connected.
    $monitorAppInsightsRoles = [ordered]@{
        'Monitoring Reader' = '43d0d8ad-25c7-4714-9337-8ba259a9fe05'
    }
    $monitorLogAnalyticsRoles = [ordered]@{
        'Log Analytics Reader' = '73c42c96-874c-492b-b04d-ab87d138a893'
    }

    foreach ($userId in $AllowedEntraUserIds) {
        if ($account) {
            foreach ($roleName in $accountRoles.Keys) { Grant-MhhRole -ObjectId $userId -RoleId $accountRoles[$roleName] -RoleName $roleName -Scope $account.ResourceId }
        }
        if ($search) {
            foreach ($roleName in $searchRoles.Keys) { Grant-MhhRole -ObjectId $userId -RoleId $searchRoles[$roleName] -RoleName $roleName -Scope $search.ResourceId }
        }
        if ($appInsightsRes) {
            foreach ($roleName in $monitorAppInsightsRoles.Keys) { Grant-MhhRole -ObjectId $userId -RoleId $monitorAppInsightsRoles[$roleName] -RoleName $roleName -Scope $appInsightsRes.ResourceId }
        }
        if ($logAnalyticsRes) {
            foreach ($roleName in $monitorLogAnalyticsRoles.Keys) { Grant-MhhRole -ObjectId $userId -RoleId $monitorLogAnalyticsRoles[$roleName] -RoleName $roleName -Scope $logAnalyticsRes.ResourceId }
        }
    }
}

# --- Grounding managed-identity RBAC (Foundry IQ agentic retrieval) ----------
# Foundry agentic retrieval runs under the Foundry account AND/OR project managed
# identity and needs BOTH Search Index Data Reader (query the index) and Search
# Service Contributor (read the index / semantic-config definition). The template
# grants these at deploy time; re-granting here is idempotent and — critically —
# remediates labs provisioned before this fix WITHOUT a full redeploy. A missing
# grant surfaces at runtime as:
#   400 tool_user_error ... Access denied, check managed identity access to search service
if ($effectiveResourceGroup) {
    $account = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.CognitiveServices/accounts' -ErrorAction SilentlyContinue | Select-Object -First 1
    $project = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.CognitiveServices/accounts/projects' -ErrorAction SilentlyContinue | Select-Object -First 1
    $search  = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.Search/searchServices' -ErrorAction SilentlyContinue | Select-Object -First 1

    if ($search) {
        $searchMiRoles = [ordered]@{
            'Search Index Data Reader'   = '1407120a-92aa-4202-b7e9-c0e197c71c8f'
            'Search Service Contributor' = '7ca78c08-252a-4471-8644-bb5ff32d4ba0'
        }
        $groundingPrincipals = @()
        if ($account) { $groundingPrincipals += Get-MhhIdentityPrincipalId $account.ResourceId }
        if ($project) { $groundingPrincipals += Get-MhhIdentityPrincipalId $project.ResourceId }

        foreach ($mi in ($groundingPrincipals | Where-Object { $_ })) {
            foreach ($roleName in $searchMiRoles.Keys) {
                Grant-MhhRole -ObjectId $mi -RoleId $searchMiRoles[$roleName] -RoleName $roleName -Scope $search.ResourceId
            }

            if ($account) {
                $searchPrincipalId = Get-MhhIdentityPrincipalId $search.ResourceId
                Grant-MhhRole -ObjectId $searchPrincipalId `
                    -RoleId 'a97b65f3-24c7-4388-baec-2e87135dc908' `
                    -RoleName 'Cognitive Services User' `
                    -Scope $account.ResourceId
            }
        }
    }

    # Challenge 3: rubric generation and "Existing traces" evaluations read App Insights
    # as the project identity (portal: "Setup incomplete: ... Monitoring Reader role").
    # The template grants it; re-granting here remediates older labs.
    $appInsightsForProject = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.Insights/components' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($project -and $appInsightsForProject) {
        Grant-MhhRole -ObjectId (Get-MhhIdentityPrincipalId $project.ResourceId) `
            -RoleId '43d0d8ad-25c7-4714-9337-8ba259a9fe05' `
            -RoleName 'Monitoring Reader' `
            -Scope $appInsightsForProject.ResourceId
    }
}

# --- Return credentials / endpoints to the user dashboard -------------------
# The platform captures every @{ HackboxCredential = ... } written to the output stream.
$projectEndpoint = Get-OutVal $deployOutputs 'AZURE_AI_PROJECT_ENDPOINT'
$searchEndpoint  = Get-OutVal $deployOutputs 'AZURE_SEARCH_ENDPOINT'
$searchIndex     = Get-OutVal $deployOutputs 'AZURE_SEARCH_INDEX'
$iqSource        = Get-OutVal $deployOutputs 'FOUNDRY_IQ_KNOWLEDGE_SOURCE'
$iqBase          = Get-OutVal $deployOutputs 'FOUNDRY_IQ_KNOWLEDGE_BASE'
$iqConnection    = Get-OutVal $deployOutputs 'FOUNDRY_IQ_CONNECTION_NAME'
$iqApiVersion    = Get-OutVal $deployOutputs 'FOUNDRY_IQ_API_VERSION'
$modelOrch       = Get-OutVal $deployOutputs 'MODEL_ORCHESTRATOR'
$modelDraft      = Get-OutVal $deployOutputs 'MODEL_DRAFTING'
$modelClauseRisk = Get-OutVal $deployOutputs 'MODEL_CLAUSE_RISK'
$modelRenewal    = Get-OutVal $deployOutputs 'MODEL_RENEWAL'
$appInsights     = Get-OutVal $deployOutputs 'APPLICATIONINSIGHTS_CONNECTION_STRING'

Write-Host ""
Write-Host "==================== Your CLM microhack environment ===================="
Write-Host "  Resource group          : $effectiveResourceGroup ($effectiveLocation)"
Write-Host "  Foundry project endpoint: $projectEndpoint"
Write-Host "  Azure AI Search endpoint: $searchEndpoint (index '$searchIndex')"
Write-Host "  Foundry IQ              : source=$iqSource, knowledge-base=$iqBase, connection=$iqConnection"
Write-Host "  Models                  : orchestrator=$modelOrch, drafting=$modelDraft, clause-risk=$modelClauseRisk, renewal=$modelRenewal"
Write-Host "  App Insights            : $(if ($appInsights) { 'connection string ready' } else { '(none)' })"
Write-Host "  Next                    : paste these into the repo-root .env (see Challenge 1)."
Write-Host "========================================================================"

@{ HackboxCredential = @{ name = 'ResourceGroup'; value = $effectiveResourceGroup; note = 'Resource group holding your CLM microhack resources' } }

if ($projectEndpoint) {
    @{ HackboxCredential = @{ name = 'FoundryProjectEndpoint'; value = $projectEndpoint; note = 'Microsoft Foundry project endpoint -> AZURE_AI_PROJECT_ENDPOINT in .env' } }
}
if ($searchEndpoint) {
    @{ HackboxCredential = @{ name = 'SearchEndpoint'; value = $searchEndpoint; note = 'Azure AI Search endpoint -> AZURE_SEARCH_ENDPOINT in .env' } }
}
if ($searchIndex) {
    @{ HackboxCredential = @{ name = 'SearchIndex'; value = $searchIndex; note = 'Azure AI Search index name -> AZURE_SEARCH_INDEX in .env' } }
}
if ($iqSource) {
    @{ HackboxCredential = @{ name = 'FoundryIQKnowledgeSource'; value = $iqSource; note = 'Created by seed_corpus.py -> FOUNDRY_IQ_KNOWLEDGE_SOURCE in .env' } }
}
if ($iqBase) {
    @{ HackboxCredential = @{ name = 'FoundryIQKnowledgeBase'; value = $iqBase; note = 'Foundry IQ knowledge base -> FOUNDRY_IQ_KNOWLEDGE_BASE in .env' } }
}
if ($iqConnection) {
    @{ HackboxCredential = @{ name = 'FoundryIQConnection'; value = $iqConnection; note = 'Foundry project RemoteTool connection -> FOUNDRY_IQ_CONNECTION_NAME in .env' } }
}
if ($iqApiVersion) {
    @{ HackboxCredential = @{ name = 'FoundryIQApiVersion'; value = $iqApiVersion; note = 'Azure AI Search knowledge API -> FOUNDRY_IQ_API_VERSION in .env' } }
}
if ($modelOrch) {
    @{ HackboxCredential = @{ name = 'ModelOrchestrator'; value = $modelOrch; note = 'Orchestrator model deployment -> MODEL_ORCHESTRATOR in .env' } }
}
if ($modelDraft) {
    @{ HackboxCredential = @{ name = 'ModelDrafting'; value = $modelDraft; note = 'Drafting model deployment -> MODEL_DRAFTING in .env' } }
}
if ($modelClauseRisk) {
    @{ HackboxCredential = @{ name = 'ModelClauseRisk'; value = $modelClauseRisk; note = 'Clause & Risk model deployment -> MODEL_CLAUSE_RISK in .env' } }
}
if ($modelRenewal) {
    @{ HackboxCredential = @{ name = 'ModelRenewal'; value = $modelRenewal; note = 'Renewal model deployment -> MODEL_RENEWAL in .env' } }
}
if ($appInsights) {
    @{ HackboxCredential = @{ name = 'AppInsightsConnectionString'; value = $appInsights; note = 'Application Insights connection string -> APPLICATIONINSIGHTS_CONNECTION_STRING in .env (Challenge 3)' } }
}
