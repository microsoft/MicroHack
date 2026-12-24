<#
.SYNOPSIS
    Deploys the per-lab environment for the "Microsoft IQ" MicroHack v2
    (Strandvik Drives, the Microsoft IQ hackathon).

.DESCRIPTION
    Called by the MicroHack platform once per lab (one team or one solo hacker), in
    parallel. Each run builds one complete, isolated lab in the lab resource group.

    infra/main.bicep holds every Azure resource and is deployed by ONE
    Invoke-MhhDeploymentWithRegionFallback call (deployment name 'lab'):

      - Log Analytics workspace + workspace-based Application Insights, connected to
        both Foundry projects (connections 'appinsights-strandvik', 'appinsights-kolvo')
      - Foundry account (AIServices, S0, keyless) with two projects:
          strandvik  empty, the participants build every Strandvik agent here
          kolvo      pre-built by setup-kolvo.ps1 (see below)
      - Model deployments (GlobalStandard): gpt-5.4-mini (agents), gpt-5.6-luna (judge,
        graph extraction), text-embedding-3-large (Foundry IQ knowledge sources)
      - Azure AI Search (Foundry IQ), Basic tier, Entra auth + semantic ranker
      - Storage account with an EMPTY 'documents' container (participants upload)
      - Fabric capacity (default F4) with the lab users as capacity admins
      - RBAC for every lab user and every service identity

    After the template, these steps use its outputs (all idempotent, bounded waits):

      - Fabric: capacity Active (resumed if paused), the deployment identity as capacity
        admin (service principal only), and a Fabric workspace for the lab users on the
        capacity with a 1-node Spark starter pool (Fabric REST API, best effort)
      - Kolvo pre-build (setup-kolvo.ps1, Foundry data plane): 'maria-procurement' plus the
        rival suppliers 'nordic-drive-parts' and 'hallberg-repair' (incoming A2A enabled)
        and A2A connections to the rivals and to Strandvik
      - Work IQ emulator (Deploy-WorkIQEmulator.ps1: Azure Functions Flex Consumption with
        its code package; MCP server, viewer and Kolvo's procurement board) with the
        persona keys 'alex' and 'sam'

    Everything lives in one region: the first preferred region that offers Search Basic
    with the semantic ranker, the Fabric SKU and enough model quota. A rerun of a lab that
    deployed returns the recorded template outputs without redeploying, then re-checks the
    steps above, which change nothing that is already right.

    The platform pre-sets the Az context and pre-creates the resource group.
    This script never calls Connect-AzAccount, Set-AzContext, az login or az account set.

.PARAMETER DeploymentType
    Deployment scope, passed in by the platform.
.PARAMETER SubscriptionId
    Azure subscription, passed in by the platform.
.PARAMETER ResourceGroupName
    Pre-created resource group, passed in by the platform.
.PARAMETER PreferredLocation
    Ordered list of preferred Azure regions, passed in by the platform.
.PARAMETER AllowedEntraUserIds
    Entra user object IDs for this lab, passed in by the platform.
.PARAMETER FabricSkuName
    Per-lab Fabric capacity SKU. Default F4 (F2 left the data agent with empty answers when an evaluation sends 15 requests at once). If you change it, also change
    estimatedDailyCostsUsd and labsPerSubscription in lab-defaults.json.
.PARAMETER ChatModelCapacity
    gpt-5.4-mini GlobalStandard capacity in thousands of tokens per minute. Default 200 (rubric generation and evaluations send long prompts in bursts; 100 was rate limited in testing).
.PARAMETER GraphModelCapacity
    gpt-5.6-luna GlobalStandard capacity in thousands of tokens per minute. Default 100 (the evaluation judge).
.PARAMETER EmbeddingModelCapacity
    text-embedding-3-large GlobalStandard capacity in thousands of tokens per minute. Default 50.

    The three model capacities are targets. Each lab tries three fixed tiers: the target,
    about three quarters of it and half of it (defaults 200/150/100, 100/75/50, 50/40/25).
    A region that cannot fit the smallest tier is skipped.
#>
param(
    [Parameter(Mandatory=$true)]
    [ValidateSet('subscription','resourcegroup','resourcegroup-with-subscriptionowner')]
    [string]$DeploymentType,

    [Parameter(Mandatory=$true)]
    [string]$SubscriptionId,

    [string]$ResourceGroupName = "",

    [string[]]$PreferredLocation = @(),

    [string[]]$AllowedEntraUserIds = @(),

    [ValidateSet('F2','F4','F8','F16','F32','F64')]
    [string]$FabricSkuName = "F4",

    [ValidateRange(10, 1000)]
    [int]$ChatModelCapacity = 200,

    [ValidateRange(10, 1000)]
    [int]$GraphModelCapacity = 100,

    [ValidateRange(10, 1000)]
    [int]$EmbeddingModelCapacity = 50
)

$ErrorActionPreference = "Stop"

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------
$searchApi   = "2025-05-01"
$storageApi  = "2023-05-01"
$fabricApi   = "2023-11-01"
$appiApi     = "2020-02-02"

$labTags = @{ SecurityControl = "Ignore"; microhack = "15_Microsoft_IQ" }

$chatModel      = "gpt-5.4-mini"
$graphModel     = "gpt-5.6-luna"
$embeddingModel = "text-embedding-3-large"
$strandvikProject = "strandvik"
$kolvoProject     = "kolvo"

# Fixed capacity tiers in thousands of tokens per minute: the target, about three quarters of
# it and half of it. Labs deploy in parallel, so a live free-quota reading is out of date by
# the time it is used; fixed tiers keep every lab predictable. The versions must match
# infra/main.bicep.
function Get-CapacityTiers([int]$Target) {
    $minimum = [Math]::Max(10, [int][Math]::Ceiling($Target / 2))
    $middle  = [int]([Math]::Round($Target * 0.75 / 5, [MidpointRounding]::AwayFromZero) * 5)
    @($Target, [Math]::Max($minimum, [Math]::Min($Target, $middle)), $minimum)
}
$models = @(
    @{ Parameter = 'chatCapacity';      Name = $chatModel;      Version = '2026-03-17'; Tiers = @(Get-CapacityTiers $ChatModelCapacity) }
    @{ Parameter = 'judgeCapacity';     Name = $graphModel;     Version = '2026-07-09'; Tiers = @(Get-CapacityTiers $GraphModelCapacity) }
    @{ Parameter = 'embeddingCapacity'; Name = $embeddingModel; Version = '1';          Tiers = @(Get-CapacityTiers $EmbeddingModelCapacity) }
)

# ---------------------------------------------------------------------------
# Validate inputs and derive names
# ---------------------------------------------------------------------------
if ($AllowedEntraUserIds.Count -eq 0) {
    throw "At least one attendee object ID must be supplied in AllowedEntraUserIds."
}
$userIds = @($AllowedEntraUserIds | ForEach-Object { ([string]$_).Trim().ToLower() } | Where-Object { $_ } | Select-Object -Unique)
foreach ($userId in $userIds) {
    $parsedId = [guid]::Empty
    if (-not [guid]::TryParse($userId, [ref]$parsedId)) { throw "Invalid attendee Entra object ID: $userId" }
}

# The platform may pass PreferredLocation as one comma-separated string; a direct run falls back to lab-defaults.json.
$candidateRegions = @($PreferredLocation | ForEach-Object { $_ -split ',' } |
    ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
$defaultsFile = Join-Path $PSScriptRoot 'lab-defaults.json'
if ($candidateRegions.Count -eq 0 -and (Test-Path $defaultsFile)) {
    $candidateRegions = @(((Get-Content $defaultsFile -Raw | ConvertFrom-Json).preferredLocation -split ',') |
        ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
}
if ($candidateRegions.Count -eq 0) { $candidateRegions = @("swedencentral", "francecentral", "switzerlandnorth") }

$userHash = (Get-MhhStableHash -Value $AllowedEntraUserIds -Length 12).ToLower()
$effectiveRG = $ResourceGroupName
if ([string]::IsNullOrWhiteSpace($effectiveRG)) {
    # 'subscription' deployments get no resource group from the platform; the region fallback
    # helper creates this one in the region it chooses.
    $effectiveRG = "rg-iq-lab-$userHash"
}

# Refresh platform credentials between long phases. The platform supplies
# Update-MhhToken; run-local.ps1 supplies a no-op stand-in.
function Update-LabToken {
    if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
}

# ARM REST call that throws on a non-2xx answer and retries throttling and gateway errors.
function Invoke-LabArm {
    param(
        [Parameter(Mandatory=$true)][ValidateSet('GET','PUT','PATCH','POST','DELETE')][string]$Method,
        [Parameter(Mandatory=$true)][string]$Path,
        [string]$Payload,
        [int[]]$AllowStatus = @()
    )
    $params = @{ Method = $Method; Uri = "https://management.azure.com$Path" }
    if ($Payload) { $params.Payload = $Payload }
    $resp = $null
    for ($attempt = 1; $attempt -le 4; $attempt++) {
        $resp = Invoke-AzRestMethod @params
        if ($resp.StatusCode -in @(429, 502, 503, 504) -and $attempt -lt 4) { Start-Sleep -Seconds (10 * $attempt); continue }
        break
    }
    if (($resp.StatusCode -ge 200 -and $resp.StatusCode -lt 300) -or $resp.StatusCode -in $AllowStatus) { return $resp }
    throw "ARM $Method $($Path -replace '\?.*$', '') failed with HTTP $($resp.StatusCode): $($resp.Content)"
}

# ARM GET that returns $null instead of throwing (not found, no access, transient error).
function Get-ArmJson {
    param([Parameter(Mandatory=$true)][string]$Path, [string]$Method = 'GET')
    try {
        $resp = Invoke-AzRestMethod -Method $Method -Uri "https://management.azure.com$Path"
        if ($resp.StatusCode -eq 200) { return ($resp.Content | ConvertFrom-Json) }
    } catch { }
    return $null
}

# Object id and type of the identity running this script, from its ARM token claims.
function Get-DeployerPrincipal {
    try {
        $tok = Get-AzAccessToken -ResourceUrl "https://management.azure.com/" -WarningAction SilentlyContinue -ErrorAction Stop
        $raw = $tok.Token
        if ($raw -is [System.Security.SecureString]) { $raw = [System.Net.NetworkCredential]::new('', $raw).Password }
        $payload = $raw.Split('.')[1].Replace('-', '+').Replace('_', '/')
        switch ($payload.Length % 4) { 2 { $payload += '==' } 3 { $payload += '=' } }
        $claims = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json
        if (-not $claims.oid) { return $null }
        $type = if ($claims.idtyp -eq 'app' -or -not ($claims.upn -or $claims.unique_name)) { 'ServicePrincipal' } else { 'User' }
        return [pscustomobject]@{ Id = ([string]$claims.oid).ToLower(); Type = $type }
    } catch {
        Write-Host "[WARN]  Could not read the deployment identity from its token: $_"
        return $null
    }
}

# Globally unique names (Search, storage, capacity, emulator) must differ per lab, also when the
# same attendee gets a second lab in the same subscription.
$stableHash = (Get-MhhStableHash -Value (@($AllowedEntraUserIds) + "sub:$SubscriptionId|rg:$effectiveRG") -Length 12).ToLower()

# The Foundry account name (its custom subdomain) also depends on the resource group's creation
# time, the region and the capacity tier: a deleted, purged and re-created subdomain can hang in
# 'Creating' and its A2A endpoint keeps answering "Project not found" for a long time. So a new
# resource group, and every region or tier the fallback tries, gets a fresh subdomain.
$rgCreated = [string](Get-ArmJson -Path "/subscriptions/$SubscriptionId/resourcegroups/${effectiveRG}?api-version=2021-04-01&`$expand=createdTime").createdTime
if (-not $rgCreated -and $DeploymentType -ne 'subscription') {
    Write-Warning "Could not read the creation time of '$effectiveRG'; the Foundry subdomain does not change with a re-created group."
}
function Get-FoundryAccountName([string]$Location, [hashtable]$Tier) {
    $seed = "rg:$effectiveRG|$rgCreated|$Location|$($Tier.chatCapacity)-$($Tier.judgeCapacity)-$($Tier.embeddingCapacity)"
    "iq-" + (Get-MhhStableHash -Value (@($AllowedEntraUserIds) + $seed) -Length 12).ToLower()
}

Write-Host "[INFO]  Deploying Microsoft IQ lab into '$effectiveRG' (hash $stableHash)."
Write-Host "[INFO]  Candidate regions: $($candidateRegions -join ', ')."

# ---------------------------------------------------------------------------
# Phase 1: resource providers (registration is asynchronous, so wait for it)
# ---------------------------------------------------------------------------
$requiredProviders = @(
    'Microsoft.CognitiveServices', 'Microsoft.Search', 'Microsoft.Storage',
    'Microsoft.OperationalInsights', 'Microsoft.Insights', 'Microsoft.Web', 'Microsoft.Fabric'
)
foreach ($ns in $requiredProviders) {
    $prov = Get-ArmJson -Path "/subscriptions/$SubscriptionId/providers/${ns}?api-version=2021-04-01"
    if (-not $prov -or $prov.registrationState -ne 'Registered') {
        Invoke-LabArm -Method POST -Path "/subscriptions/$SubscriptionId/providers/$ns/register?api-version=2021-04-01" | Out-Null
        Write-Host "[INFO]  Registering resource provider '$ns'..."
    }
}
$deadline = (Get-Date).AddMinutes(10)
do {
    Update-LabToken
    $notReady = @($requiredProviders | Where-Object {
        (Get-ArmJson -Path "/subscriptions/$SubscriptionId/providers/${_}?api-version=2021-04-01").registrationState -ne 'Registered' })
    if ($notReady.Count -eq 0) { break }
    Start-Sleep -Seconds 15
} while ((Get-Date) -lt $deadline)
if ($notReady.Count -gt 0) {
    throw "These resource providers are still not registered after 10 minutes: $($notReady -join ', '). Re-run the deployment later."
}
Write-Host "[OK]    Resource providers registered."

# ---------------------------------------------------------------------------
# Phase 2: inputs of the template
# Fabric capacity admins must be UPNs: resolve the object IDs with the platform helper
# Get-MhhLabUser (platform-seeded cache, no Graph permission needed). Without any UPN the
# capacity is skipped and a coach creates it by hand.
# ---------------------------------------------------------------------------
$adminUpns = @()
foreach ($uid in $userIds) {
    try {
        $u = Get-MhhLabUser -UserId $uid -ErrorAction Stop
        if ($u.UserPrincipalName) { $adminUpns += [string]$u.UserPrincipalName }
    } catch {
        Write-Host "[WARN]  Could not resolve attendee '$uid' to a UPN via Get-MhhLabUser: $_"
    }
}
if ($adminUpns.Count -eq 0) {
    Write-Host "[WARN]  No attendee UPNs resolved; skipping the Fabric capacity. Create it by hand and add the attendee as capacity admin."
}

# The identity running this script builds the Kolvo agents through the Foundry data plane,
# which needs a data role (Owner alone has no data actions).
$deployer = Get-DeployerPrincipal
$deployerObjectId = if ($deployer -and $userIds -notcontains $deployer.Id) { $deployer.Id } else { '' }

# Regional offerings read once. A region that cannot host the lab is skipped before any deployment.
$searchOfferings = (Get-ArmJson -Path '/providers/Microsoft.Search/fetchOfferings?api-version=2026-09-01-preview' -Method POST).regions
if (-not $searchOfferings) { Write-Warning 'Could not read the Azure AI Search regional offerings; skipping that pre-check.' }
$fabricCu = [int]$FabricSkuName.Substring(1)
$fabricSkuRegions = @((Get-ArmJson -Path "/subscriptions/$SubscriptionId/providers/Microsoft.Fabric/skus?api-version=$fabricApi").value |
    Where-Object { $_.name -eq $FabricSkuName } | ForEach-Object { $_.locations } | ForEach-Object { ([string]$_).ToLower().Replace(' ', '') })
if ($adminUpns.Count -gt 0 -and $fabricSkuRegions.Count -eq 0) { Write-Warning 'Could not read the Fabric SKU offerings; skipping that pre-check.' }

# Returns, for one region, the capacity tiers that currently fit, largest first. Nothing means
# the region is skipped.
$capacityVariations = {
    param($Location)
    Update-LabToken
    $why = $null
    if ($searchOfferings) {
        $offer = $searchOfferings | Where-Object { ([string]$_.regionName).ToLower().Replace(' ', '') -eq $Location } | Select-Object -First 1
        $why = if (-not $offer) { 'Azure AI Search is not offered there' }
        elseif (@($offer.skus | Where-Object { $_.sku.name -eq 'basic' }).Count -eq 0) { 'no new dedicated Search Basic services can be created there (high demand)' }
        elseif (@($offer.features | Where-Object { $_.name -eq 'SemanticSearch' }).Count -eq 0) { 'the Search semantic ranker (needed by agentic retrieval) is not available there' }
    }
    if (-not $why) {
        $basic = (Get-ArmJson -Path "/subscriptions/$SubscriptionId/providers/Microsoft.Search/locations/$Location/usages?api-version=$searchApi").value |
            Where-Object { $_.name.value -eq 'basic' } | Select-Object -First 1
        if ($basic -and [int]$basic.currentValue -ge [int]$basic.limit) { $why = "the Search Basic service quota is used up ($($basic.currentValue)/$($basic.limit))" }
    }
    if (-not $why -and $adminUpns.Count -gt 0) {
        if ($fabricSkuRegions.Count -gt 0 -and $fabricSkuRegions -notcontains $Location) { $why = "Fabric $FabricSkuName is not offered there" }
        else {
            $cu = (Get-ArmJson -Path "/subscriptions/$SubscriptionId/providers/Microsoft.Fabric/locations/$Location/usages?api-version=$fabricApi").value |
                Where-Object { $_.name.value -eq 'CapacityQuota' } | Select-Object -First 1
            if ($cu -and ([int]$cu.limit - [int]$cu.currentValue) -lt $fabricCu) {
                $why = "the Fabric capacity quota has only $([int]$cu.limit - [int]$cu.currentValue) CU left (needs $fabricCu)"
            }
        }
    }
    if ($why) {
        Write-Warning "Skipping region '$Location': $why."
        return
    }
    $fits = @{}
    foreach ($model in $models) {
        $plan = Get-MhhFoundryModelCapacity -Location $Location -Model $model.Name -Version $model.Version -Sku 'GlobalStandard' `
            -Target $model.Tiers[0] -Minimum $model.Tiers[-1] -AccountKind AIServices
        if ($plan.Status -eq 'Blocked') {
            Write-Warning "Skipping region '$Location': $($model.Name): $($plan.Reason.Message)"
            return
        }
        # Unknown: quota could not be verified, so let the deployment try every tier.
        $fits[$model.Parameter] = if ($plan.Status -eq 'Fits') { [int]$plan.Capacity } else { $model.Tiers[0] }
    }
    $seen = @{}
    for ($i = 0; $i -lt $models[0].Tiers.Count; $i++) {
        $tier = @{}
        foreach ($model in $models) { $tier[$model.Parameter] = [int]$model.Tiers[$i] }
        $key = "$($tier.chatCapacity)-$($tier.judgeCapacity)-$($tier.embeddingCapacity)"
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        if (@($models | Where-Object { $tier[$_.Parameter] -gt $fits[$_.Parameter] }).Count -eq 0) {
            $tier.foundryAccountName = Get-FoundryAccountName -Location $Location -Tier $tier
            $tier
        }
    }
}

# ---------------------------------------------------------------------------
# Phase 3: one helper call deploys infra/main.bicep. The stable -DeploymentName makes reruns
# safe: a lab that deployed returns its outputs without redeploying, and a failed or
# interrupted run resumes in place first. The template takes its region from the resource
# group, so a region fallback really moves the lab.
# ---------------------------------------------------------------------------
Update-LabToken
$deployment = Invoke-MhhDeploymentWithRegionFallback `
    -PreferredLocations      $candidateRegions `
    -ResourceGroupName       $effectiveRG `
    -RgOwnerEntraObjectIds   $userIds `
    -TemplateFile            (Join-Path $PSScriptRoot 'infra\main.bicep') `
    -DeploymentName          'lab' `
    -Tag                     $labTags `
    -TemplateParameterObject @{
        resourceSuffix        = $stableHash
        participantObjectIds  = $userIds
        deployerObjectId      = $deployerObjectId
        deployerPrincipalType = if ($deployer) { $deployer.Type } else { 'ServicePrincipal' }
        fabricSkuName         = $FabricSkuName
        fabricAdminMembers    = @($adminUpns)
        tags                  = $labTags
    } `
    -Variations              $capacityVariations `
    -VariationKeys           (@($models | ForEach-Object { $_.Parameter }) + 'foundryAccountName')
Update-LabToken

# Copy into a PowerShell hashtable, whose keys are case-insensitive: ARM returns output names in camelCase.
$out = @{}
foreach ($key in $deployment.Outputs.Keys) {
    $value = $deployment.Outputs[$key]
    if ($null -ne $value -and $value.PSObject.Properties['Value']) { $value = $value.Value }
    $out[$key] = [string]$value
}
foreach ($name in 'FoundryAccountName', 'SearchServiceName', 'SearchEndpoint', 'StorageAccountName', 'DocumentsContainer', 'ApplicationInsightsName') {
    if ([string]::IsNullOrWhiteSpace($out[$name])) { throw "Required template output missing: $name" }
}
$labRegion          = ([string]$deployment.LocationUsed).ToLower().Replace(' ', '')
$foundryAccountName = $out.FoundryAccountName
$labSuffix          = $out.SearchServiceName.Substring('iq-srch-'.Length)
$searchName         = $out.SearchServiceName
$storageName        = $out.StorageAccountName
$storageContainer   = $out.DocumentsContainer
$appiName           = $out.ApplicationInsightsName
$fabricCapacityName = $out.FabricCapacityName
$fabricWorkspaceName = "strandvik-$labSuffix"
$emulatorName       = "iq-wiq-$labSuffix"

$rgPath    = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG"
$accountId = "$rgPath/providers/Microsoft.CognitiveServices/accounts/$foundryAccountName"
$kolvoProjectId = "$accountId/projects/$kolvoProject"
$searchId  = "$rgPath/providers/Microsoft.Search/searchServices/$searchName"
$storageId = "$rgPath/providers/Microsoft.Storage/storageAccounts/$storageName"
$appiId    = "$rgPath/providers/Microsoft.Insights/components/$appiName"
$fabricId  = "$rgPath/providers/Microsoft.Fabric/capacities/$fabricCapacityName"

$capacities = ($models | ForEach-Object { "$($_.Name) $($deployment.Values[$_.Parameter])K" }) -join ', '
Write-Host "Lab deployed in '$labRegion' with $capacities TPM$(if ($deployment.Skipped) { ' (already deployed, nothing changed)' })."

# ---------------------------------------------------------------------------
# Phase 4: public endpoints. MCAPS management-group 'Modify' policies can flip
# publicNetworkAccess to Disabled after create, although the resource group carries the
# SecurityControl=Ignore exemption tag. The attendee works from the browser and Cloud Shell,
# so verify the effective settings and repair them. Every service stays keyless or Entra-first.
# ---------------------------------------------------------------------------
$storageReachable = $false
for ($try = 1; $try -le 10 -and -not $storageReachable; $try++) {
    Update-LabToken
    $p = (Get-ArmJson -Path "${storageId}?api-version=$storageApi").properties
    if ($p.provisioningState -eq 'Succeeded' -and $p.publicNetworkAccess -eq 'Enabled' -and $p.networkAcls.defaultAction -eq 'Allow') {
        $storageReachable = $true
        break
    }
    if ($p.provisioningState -eq 'Succeeded') {
        $fix = @{ properties = @{ publicNetworkAccess = "Enabled"; networkAcls = @{ defaultAction = "Allow"; bypass = "AzureServices" } } } | ConvertTo-Json -Depth 4
        Invoke-LabArm -Method PATCH -Path "${storageId}?api-version=$storageApi" -Payload $fix -AllowStatus @(409, 412, 429, 500, 502, 503, 504) | Out-Null
        Write-Host "[INFO]  Re-enabled storage public network access; verifying..."
    }
    Start-Sleep -Seconds 15
}
if (-not $storageReachable) { throw "Storage account '$storageName' public endpoint could not be enabled (policy?)." }
Write-Host "[OK]    Storage account '$storageName' ready (public endpoint verified, shared key off)."

$search = Get-ArmJson -Path "${searchId}?api-version=$searchApi"
if ($search.properties.publicNetworkAccess -ne 'enabled' -or -not $search.properties.authOptions.aadOrApiKey -or $search.properties.semanticSearch -ne 'free') {
    Write-Host "[INFO]  Re-applying Search settings (public access, Entra auth, semantic ranker)..."
    $fix = @{ properties = @{
        publicNetworkAccess = "enabled"; disableLocalAuth = $false; semanticSearch = "free"
        authOptions = @{ aadOrApiKey = @{ aadAuthFailureMode = "http401WithBearerChallenge" } }
    } } | ConvertTo-Json -Depth 5
    Invoke-LabArm -Method PATCH -Path "${searchId}?api-version=$searchApi" -Payload $fix | Out-Null
    $deadline = (Get-Date).AddMinutes(15)
    do {
        Start-Sleep -Seconds 20
        Update-LabToken
        $search = Get-ArmJson -Path "${searchId}?api-version=$searchApi"
    } while ((Get-Date) -lt $deadline -and -not ($search.properties.status -eq 'running' -and $search.properties.publicNetworkAccess -eq 'enabled'))
    if ($search.properties.publicNetworkAccess -ne 'enabled') { throw "Search service '$searchName' public endpoint could not be enabled (policy?)." }
}
Write-Host "[OK]    Azure AI Search '$searchName' running (Basic, Entra + key auth, semantic ranker free)."

# ---------------------------------------------------------------------------
# Phase 5: Kolvo pre-build (maria-procurement, the two rival suppliers, A2A connections and
# Maria's Foundry Agent Consumer role on the kolvo project). Foundry data plane, so not ARM.
# ---------------------------------------------------------------------------
Update-LabToken
$kolvoScript = Join-Path $PSScriptRoot 'setup-kolvo.ps1'
if (-not (Test-Path $kolvoScript)) { throw "Kolvo setup script not found: $kolvoScript" }
$kolvoArgs = @{
    SubscriptionId = $SubscriptionId; ResourceGroupName = $effectiveRG; AccountName = $foundryAccountName
    KolvoProject = $kolvoProject; StrandvikProject = $strandvikProject; Model = $chatModel
}
# The public A2A endpoint of a brand-new project takes a while to come up; do not wait
# here, the final check at the end of this script waits for the agent cards.
$kolvo = & $kolvoScript @kolvoArgs -CardWaitSeconds 0
$kolvo = @($kolvo) | Where-Object { $_ -and $_.PSObject.Properties.Name -contains 'MariaPrincipalId' } | Select-Object -Last 1
if (-not $kolvo) { throw "setup-kolvo.ps1 did not return a result." }
Write-Host "[OK]    Kolvo project pre-built (maria-procurement identity $($kolvo.MariaPrincipalId))."

# ---------------------------------------------------------------------------
# Phase 6: Fabric capacity state. A coach may have paused the capacity to save money; the
# lab needs it Active. Then the deployment identity (service principal only) becomes a
# capacity admin, so it can see the capacity in the Fabric API and put the workspace on it.
# Best effort: the Foundry, Search and Work IQ parts work without Fabric.
# ---------------------------------------------------------------------------
$fabricReady = $false
if ($fabricCapacityName) {
    Update-LabToken
    $deadline = (Get-Date).AddMinutes(10)
    do {
        $cap = Get-ArmJson -Path "${fabricId}?api-version=$fabricApi"
        $capState = [string]$cap.properties.state
        if ($capState -eq 'Active') { $fabricReady = $true; break }
        if ($capState -in @('Paused', 'Suspended')) {
            Write-Host "[INFO]  Fabric capacity is '$capState'; resuming..."
            Invoke-LabArm -Method POST -Path "${fabricId}/resume?api-version=$fabricApi" -AllowStatus @(409) | Out-Null
        }
        Start-Sleep -Seconds 15
        Update-LabToken
    } while ((Get-Date) -lt $deadline)
    if ($fabricReady) {
        Write-Host "[OK]    Fabric capacity '$fabricCapacityName' is Active."
        # Capacity admins accept a service principal object id.
        $capMembers = @($cap.properties.administration.members)
        if ($deployer -and $deployer.Type -eq 'ServicePrincipal' -and $capMembers -notcontains $deployer.Id) {
            try {
                $patch = @{ properties = @{ administration = @{ members = @(@($capMembers) + $deployer.Id) } } } | ConvertTo-Json -Depth 6
                Invoke-LabArm -Method PATCH -Path "${fabricId}?api-version=$fabricApi" -Payload $patch | Out-Null
                $capWait = (Get-Date).AddMinutes(3)
                do {
                    Start-Sleep -Seconds 10
                    Update-LabToken
                    $capState = [string](Get-ArmJson -Path "${fabricId}?api-version=$fabricApi").properties.state
                } while ($capState -ne 'Active' -and (Get-Date) -lt $capWait)
                Write-Host "[OK]    Deployment identity added as Fabric capacity admin (capacity '$capState')."
            } catch {
                Write-Host "[WARN]  Could not add the deployment identity as Fabric capacity admin: $_"
            }
        }
    } else {
        Write-Host "[WARN]  Fabric capacity '$fabricCapacityName' is '$capState', not Active. Resume it in the Azure portal."
    }
}

# ---------------------------------------------------------------------------
# Phase 7: Fabric workspace for the lab users, on the lab capacity (best effort).
# Created with the deployment identity through the Fabric REST API; the lab users
# become workspace Admin. If the tenant does not let this identity call Fabric
# APIs, the lab user creates the workspace in the Fabric portal (challenge 1).
# ---------------------------------------------------------------------------
$fabricWorkspaceId = $null
$tenantId = (Get-AzContext).Tenant.Id
$fabricPortalUrl = "https://app.fabric.microsoft.com/home?tid=$tenantId"
function Invoke-LabFabric {
    param([string]$Method, [string]$Path, $Body, [int[]]$Ok = @(200, 201, 202))
    $raw = $null
    try {
        $tok = Get-AzAccessToken -ResourceUrl "https://api.fabric.microsoft.com" -WarningAction SilentlyContinue -ErrorAction Stop
        $raw = $tok.Token
        if ($raw -is [System.Security.SecureString]) { $raw = [System.Net.NetworkCredential]::new('', $raw).Password }
    } catch {
        # An Az context made from an access token cannot mint other audiences: fall back to the Azure CLI sign-in.
        if (Get-Command az -ErrorAction SilentlyContinue) {
            Update-LabToken
            $raw = az account get-access-token --resource https://api.fabric.microsoft.com --query accessToken -o tsv 2>$null
        }
        if (-not $raw) { throw }
    }
    $params = @{ Method = $Method; Uri = "https://api.fabric.microsoft.com/v1$Path"; Headers = @{ Authorization = "Bearer $raw" }
                 ContentType = 'application/json'; SkipHttpErrorCheck = $true }
    if ($null -ne $Body) { $params.Body = ($Body | ConvertTo-Json -Depth 6) }
    for ($attempt = 1; $attempt -le 6; $attempt++) {
        $r = Invoke-WebRequest @params
        if ([int]$r.StatusCode -in @(429, 430, 500, 502, 503) -and $attempt -lt 6) { Start-Sleep -Seconds (10 * $attempt); continue }
        break
    }
    if ([int]$r.StatusCode -notin $Ok) { throw "Fabric $Method $Path failed with HTTP $([int]$r.StatusCode): $($r.Content)" }
    if ($r.Content) { return ($r.Content | ConvertFrom-Json) }
    return $null
}
if ($fabricReady) {
    Update-LabToken
    try {
        $ws = @((Invoke-LabFabric -Method GET -Path "/workspaces").value | Where-Object { $_.displayName -eq $fabricWorkspaceName }) | Select-Object -First 1
        # A new capacity admin can take a minute to see the capacity in the Fabric API.
        $capGuid = $null
        for ($i = 0; $i -lt 6 -and -not $capGuid; $i++) {
            if ($i) { Start-Sleep -Seconds 20; Update-LabToken }
            $capGuid = @((Invoke-LabFabric -Method GET -Path "/capacities").value | Where-Object { $_.displayName -eq $fabricCapacityName }) |
                Select-Object -First 1 -ExpandProperty id
        }
        if (-not $ws) {
            $wsBody = @{ displayName = $fabricWorkspaceName; description = "Strandvik Drives lakehouse, ontology and data agent (Microsoft IQ MicroHack)" }
            if ($capGuid) { $wsBody.capacityId = $capGuid }
            try {
                $ws = Invoke-LabFabric -Method POST -Path "/workspaces" -Body $wsBody
            } catch {
                if (-not $capGuid) { throw }
                Write-Host "[WARN]  Creating the workspace on the capacity failed, creating it without: $_"
                $wsBody.Remove('capacityId'); $capGuid = $null
                $ws = Invoke-LabFabric -Method POST -Path "/workspaces" -Body $wsBody
            }
            Write-Host "[OK]    Fabric workspace '$fabricWorkspaceName' created."
        } elseif ($capGuid -and $ws.capacityId -ne $capGuid) {
            Invoke-LabFabric -Method POST -Path "/workspaces/$($ws.id)/assignToCapacity" -Body @{ capacityId = $capGuid } | Out-Null
        }
        if (-not $capGuid) { Write-Host "[WARN]  The deployment identity cannot see capacity '$fabricCapacityName'; the lab user assigns the workspace to it in workspace settings." }
        $fabricWorkspaceId = [string]$ws.id
        foreach ($uid in $userIds) {
            try {
                Invoke-LabFabric -Method POST -Path "/workspaces/$fabricWorkspaceId/roleAssignments" -Ok @(200, 201, 409) `
                    -Body @{ principal = @{ id = $uid; type = "User" }; role = "Admin" } | Out-Null
            } catch {
                # The creator already holds Admin; Fabric rejects a duplicate assignment.
                if ("$_" -notmatch 'AlreadyHas|already') { throw }
            }
        }
        $fabricPortalUrl = "https://app.fabric.microsoft.com/groups/$fabricWorkspaceId/list?experience=fabric-developer&tid=$tenantId"
        if ($capGuid) {
            # Each Load to Tables is a Spark job. The default starter pool lets one job take up
            # to 3 medium nodes, the whole burst of a small capacity, so the next load queues or
            # hangs. One node per job leaves room for parallel loads; idle sessions end sooner.
            try {
                Invoke-LabFabric -Method PATCH -Path "/workspaces/$fabricWorkspaceId/spark/settings" `
                    -Body @{ pool = @{ starterPool = @{ maxNodeCount = 1; maxExecutors = 1 } }; job = @{ sessionTimeoutInMinutes = 10 } } | Out-Null
                Write-Host "[OK]    Workspace Spark starter pool set to 1 node, idle sessions end after 10 minutes."
            } catch {
                Write-Host "[WARN]  Could not tune the workspace Spark settings (table loads may queue): $_"
            }
        }
        Write-Host "[OK]    Fabric workspace '$fabricWorkspaceName' ($fabricWorkspaceId) ready, lab user is Admin."
    } catch {
        $fabricWorkspaceId = $null
        Write-Host "[WARN]  Could not create the Fabric workspace (the lab user creates it in the Fabric portal): $_"
    }
}

# ---------------------------------------------------------------------------
# Phase 8: Work IQ emulator (Azure Functions Flex Consumption MCP server, viewer
# and Kolvo's procurement board). Deploy-WorkIQEmulator creates its app and publishes the
# code package; it leaves a working emulator alone, so a rerun keeps its in-memory story.
# Keys are derived with New-MhhStablePassword ([A-Za-z0-9] only, safe in HTTP headers) so
# a rerun keeps the same values. 'alex' is the participant key; 'sam' is for whoever plays Sam.
# ---------------------------------------------------------------------------
Update-LabToken
$emulatorScript = Join-Path $PSScriptRoot 'workiq-emulator\Deploy-WorkIQEmulator.ps1'
if (-not (Test-Path $emulatorScript)) {
    throw "Work IQ emulator deployment script not found: $emulatorScript"
}
. $emulatorScript
# The emulator script enables strict mode at file level; keep this script's own mode.
Set-StrictMode -Off

$personaKeys = [ordered]@{
    'alex' = New-MhhStablePassword -Purpose 'workiq-alex' -Length 48
    'sam'  = New-MhhStablePassword -Purpose 'workiq-sam' -Length 48
}
$adminKey = New-MhhStablePassword -Purpose 'workiq-admin' -Length 48
$kolvoEndpoint = "https://$foundryAccountName.services.ai.azure.com/api/projects/$kolvoProject"
$appiConnString = (Get-ArmJson -Path "${appiId}?api-version=$appiApi").properties.ConnectionString
if (-not $appiConnString) { throw "Application Insights '$appiName' has no connection string." }

Write-Host "[INFO]  Deploying the Work IQ emulator '$emulatorName'..."
$emuParams = @{
    SubscriptionId              = $SubscriptionId
    ResourceGroupName           = $effectiveRG
    Location                    = $labRegion
    Name                        = $emulatorName
    AppInsightsConnectionString = $appiConnString
    FoundryOpenAIEndpoint       = "https://$foundryAccountName.openai.azure.com/"
    FoundryChatDeployment       = $chatModel
    FoundryAccountResourceId    = $accountId
    Keys                        = [hashtable]$personaKeys
    AdminKey                    = $adminKey
    Tags                        = $labTags
    Seed                        = 'strandvik'
    AutoSam                     = $false
    KolvoProjectEndpoint        = $kolvoEndpoint
    MariaAgentName              = 'maria-procurement'
    # The board's "Run 02:13" button calls maria-procurement with the app's managed identity:
    # Deploy-WorkIQEmulator grants it Foundry User on the kolvo project.
    KolvoProjectResourceId      = $kolvoProjectId
}
# Keep only the result object; the function may also write other output.
$emulator = @(Deploy-WorkIQEmulator @emuParams) | Where-Object {
    $_ -and $_.PSObject.Properties.Name -contains 'McpEndpoint' } | Select-Object -Last 1
if (-not $emulator -or -not $emulator.McpEndpoint) {
    throw "Deploy-WorkIQEmulator did not return an McpEndpoint."
}
Write-Host "[OK]    Work IQ emulator ready at $($emulator.McpEndpoint)."

# ---------------------------------------------------------------------------
# Final check: re-run the (idempotent) Kolvo setup and wait until the rivals' A2A
# agent cards are served, so Maria's calls work when the lab is handed over.
# ---------------------------------------------------------------------------
Update-LabToken
$kolvoFinal = @(& $kolvoScript @kolvoArgs -CardWaitSeconds 900) | Where-Object { $_ -and $_.PSObject.Properties.Name -contains 'CardsReady' } | Select-Object -Last 1
if ($kolvoFinal -and $kolvoFinal.CardsReady) {
    Write-Host "[OK]    Kolvo rivals answer on their A2A endpoints."
} else {
    Write-Host "[WARN]  Kolvo rivals' A2A cards are not served yet; they normally appear shortly. Re-run setup-kolvo.ps1 to check."
}

# ---------------------------------------------------------------------------
# Credentials for the lab dashboard (emitted only after everything is ready)
# ---------------------------------------------------------------------------
# Foundry portal deep link: the subscription GUID as base64url (string byte order),
# then <rg>,,<account>,<project>.
$subHex   = $SubscriptionId -replace '-', ''
$subBytes = for ($i = 0; $i -lt $subHex.Length; $i += 2) { [Convert]::ToByte($subHex.Substring($i, 2), 16) }
$subToken = [Convert]::ToBase64String([byte[]]$subBytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
function Get-ProjectPortalUrl([string]$Project) {
    "https://ai.azure.com/nextgen/r/$subToken,$effectiveRG,,$foundryAccountName,$Project/home?tid=$tenantId"
}

Write-Host "[OK]    Lab provisioning complete."

@{ HackboxCredential = @{ name = "StrandvikProjectUrl"; value = (Get-ProjectPortalUrl $strandvikProject)
    note = "Strandvik's Foundry project in the portal. Build all your agents here." } }
@{ HackboxCredential = @{ name = "KolvoProjectUrl"; value = (Get-ProjectPortalUrl $kolvoProject)
    note = "Kolvo's Foundry project (pre-built: maria-procurement and the rival suppliers). Look, do not change." } }
@{ HackboxCredential = @{ name = "StrandvikProjectEndpoint"; value = "https://$foundryAccountName.services.ai.azure.com/api/projects/$strandvikProject"
    note = "Strandvik project endpoint (PROJECT_ENDPOINT_STRANDVIK)." } }
@{ HackboxCredential = @{ name = "KolvoProjectEndpoint"; value = $kolvoEndpoint
    note = "Kolvo project endpoint (PROJECT_ENDPOINT_KOLVO)." } }
@{ HackboxCredential = @{ name = "FoundryAccountName"; value = $foundryAccountName
    note = "Foundry resource name (Azure portal > Access control (IAM) lives here)." } }
@{ HackboxCredential = @{ name = "ModelDeploymentName"; value = $chatModel
    note = "Chat model for your agents." } }
@{ HackboxCredential = @{ name = "JudgeModelDeploymentName"; value = $graphModel
    note = "Judge model for evaluations and knowledge graph extraction." } }
@{ HackboxCredential = @{ name = "EmbeddingDeploymentName"; value = $embeddingModel
    note = "Embedding model for the Foundry IQ knowledge source." } }
@{ HackboxCredential = @{ name = "SearchEndpoint"; value = $out.SearchEndpoint
    note = "Foundry IQ (Azure AI Search) endpoint." } }
@{ HackboxCredential = @{ name = "StorageAccountName"; value = $storageName
    note = "Storage account for the Strandvik documents (Entra auth only)." } }
@{ HackboxCredential = @{ name = "DocumentsContainer"; value = $storageContainer
    note = "Upload the Strandvik documents into this container." } }
if ($fabricReady) {
    @{ HackboxCredential = @{ name = "FabricCapacityName"; value = $fabricCapacityName
        note = "Your own Fabric $FabricSkuName capacity." } }
    @{ HackboxCredential = @{ name = "FabricPortalUrl"; value = $fabricPortalUrl
        note = "Fabric portal (sign in with your lab user)." } }
}
if ($fabricWorkspaceId) {
    @{ HackboxCredential = @{ name = "FabricWorkspaceId"; value = $fabricWorkspaceId
        note = "Your Fabric workspace '$fabricWorkspaceName' on your capacity." } }
}
@{ HackboxCredential = @{ name = "WorkIQEmulatorEndpoint"; value = [string]$emulator.McpEndpoint
    note = "Work IQ (emulated) MCP endpoint. Header 'Authorization: Bearer <WorkIQKey>'." } }
@{ HackboxCredential = @{ name = "WorkIQViewerUrl"; value = [string]$emulator.ViewerUrl
    note = "See the Strandvik Microsoft 365 content and the thread; play Sam here." } }
@{ HackboxCredential = @{ name = "WorkIQBoardUrl"; value = [string]$emulator.BoardUrl
    note = "Kolvo's procurement board: the 02:13 replay." } }
@{ HackboxCredential = @{ name = "WorkIQKey"; value = $personaKeys['alex']
    note = "Work IQ key for Alex's agent (and the viewer)." } }
@{ HackboxCredential = @{ name = "WorkIQKeySam"; value = $personaKeys['sam']
    note = "Work IQ key for whoever plays Sam in the viewer." } }
@{ HackboxCredential = @{ name = "ApplicationInsightsName"; value = $appiName
    note = "Application Insights connected to both projects (traces)." } }
@{ HackboxCredential = @{ name = "LabRegion"; value = $labRegion
    note = "Azure region of your lab resources." } }
