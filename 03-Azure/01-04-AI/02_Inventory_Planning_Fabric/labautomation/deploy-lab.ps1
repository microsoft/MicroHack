<#
.SYNOPSIS
    Deploys one attendee's lab for the Agentic Inventory Planning (Fabric) MicroHack.

.DESCRIPTION
    Called by the EMEA MicroHack platform once per attendee, in parallel.
    main.bicep provisions, in one region:
      - Azure AI Services account (AIServices kind, the Foundry account 'invf-<hash>')
      - Azure AI Foundry project 'inventory-hack' inside the account
      - gpt-5.4-mini model deployment (GlobalStandard, fixed capacity tiers, see ModelCapacity)
      - Application Insights (+ Log Analytics) connected to the project for agent tracing
      - A per-attendee Fabric capacity (default F4; -FabricSkuName to override), with the
        attendees set as capacity admins
      - Foundry User on the account for every attendee and for the project identity

    Each attendee gets their OWN Fabric capacity (no shared backend, no shared
    Spark contention). The attendee then creates a workspace, assigns it to their
    capacity, and Run All's the setup notebook themselves (Challenge 1) to load the
    data and publish their own Fabric Data Agent.

    Invoke-MhhDeploymentWithRegionFallback picks the first preferred region that has
    Fabric capacity quota and fits a model capacity tier, and reruns are safe: a lab
    that deployed returns its outputs without redeploying.

    Returns to the attendee dashboard:
      - Foundry project link and endpoint (https://{name}.services.ai.azure.com/api/projects/{proj})
      - Model deployment name
      - The name of their Fabric capacity (used when they create their workspace)

    The platform pre-sets the Az context to $SubscriptionId. For 'resourcegroup'
    deployments it also pre-creates the resource group; for 'subscription'
    deployments the region fallback helper creates it. Do NOT call Connect-AzAccount.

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
    Per-attendee Fabric capacity SKU (default F4). Rehearse F4 and F8 before an event.
    If you change it, ALSO adjust
    estimatedDailyCostsUsd in lab-defaults.json to match. Fabric is the dominant
    cost and each SKU step roughly doubles it.

.PARAMETER ModelName
    Model to deploy. Defaults to gpt-5.4-mini; verify regional availability and quota.

.PARAMETER ModelVersion
    Explicit model version. Change together with ModelName.

.PARAMETER ModelDeploymentName
    Deployment name shown to attendees. Use a different name for a fallback model.

.PARAMETER ModelCapacity
    Target GlobalStandard capacity units, the first fixed capacity tier. TPM and RPM
    per unit depend on the model. The tiers are ModelCapacity, half of it, and
    ModelMinCapacity; the deployment takes the largest tier that fits the region.

.PARAMETER ModelMinCapacity
    Smallest capacity the lab still works with, the last tier. A region that cannot
    fit it is skipped and the next preferred region is tried.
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

    [ValidateNotNullOrEmpty()]
    [string]$ModelName = "gpt-5.4-mini",

    [ValidateNotNullOrEmpty()]
    [string]$ModelVersion = "2026-03-17",

    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}$')]
    [string]$ModelDeploymentName = "gpt-5.4-mini",

    [ValidateRange(1, 100000)]
    [int]$ModelCapacity = 200,

    [ValidateRange(1, 100000)]
    [int]$ModelMinCapacity = 50
)

$scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Definition
$ErrorActionPreference = "Stop"
if ($ModelMinCapacity -gt $ModelCapacity) { $ModelMinCapacity = $ModelCapacity }

if ($AllowedEntraUserIds.Count -eq 0) {
    throw "At least one attendee object ID must be supplied in AllowedEntraUserIds."
}
$context = Get-AzContext
if (-not $context -or $context.Subscription.Id -ne $SubscriptionId) {
    throw "The Az context must match SubscriptionId '$SubscriptionId'."
}

# The platform injects Update-MhhToken; a local run without it skips the refresh.
function Update-LabToken {
    if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
}

# Regions in priority order. The platform passes the list from lab-defaults.json; a direct run falls back to that file.
$candidateRegions = @($PreferredLocation | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
if ($candidateRegions.Count -eq 0) {
    $labDefaults = Get-Content (Join-Path $scriptPath 'lab-defaults.json') -Raw | ConvertFrom-Json
    $candidateRegions = @($labDefaults.preferredLocation -split ',' | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
}

$stableHash = (Get-MhhStableHash $AllowedEntraUserIds -Length 12).ToLower()
if ([string]::IsNullOrWhiteSpace($ResourceGroupName)) {
    if ($DeploymentType -ne 'subscription') { throw "ResourceGroupName is required for '$DeploymentType' deployments." }
    # 'subscription' deployments get no resource group from the platform. The region fallback helper creates this
    # deterministic one in the region it chooses.
    $ResourceGroupName = "rg-inv-hack-$stableHash"
}

# Must match main.bicep. 'invf-' (Fabric) differs from the Agentic hack's 'inva-', so one person can run both hacks.
$foundryAccountName = "invf-$stableHash"
$fabricCapacityName = "invcap$stableHash"
$fabricCu = [int]$FabricSkuName.Substring(1)
$fabricApi = "api-version=2023-11-01"

# Fixed model capacity tiers, largest first: the target, half of it, and the minimum. Labs deploy in parallel, so a
# free-quota reading is out of date by the time it is used; fixed tiers keep every lab predictable.
$modelTiers = @(@($ModelCapacity, [int][Math]::Floor($ModelCapacity / 2), $ModelMinCapacity) |
    Where-Object { $_ -ge $ModelMinCapacity } | Sort-Object -Descending -Unique)

# Fabric capacity admins must be UPNs (bare object IDs are rejected). Get-MhhLabUser reads a platform-seeded cache,
# so the deploying identity needs no Microsoft Graph permission; run locally it falls back to Get-AzADUser.
$adminUpns = @()
foreach ($uid in $AllowedEntraUserIds) {
    try {
        $u = Get-MhhLabUser -UserId $uid -ErrorAction Stop
        if ($u.UserPrincipalName) { $adminUpns += $u.UserPrincipalName }
        else { Write-Warning "Attendee object ID '$uid' has no UPN; it is not made a Fabric capacity admin." }
    } catch {
        Write-Warning "Could not resolve attendee object ID '$uid' to a UPN via Get-MhhLabUser: $_"
    }
}
if ($adminUpns.Count -eq 0) {
    throw "No attendee UPNs resolved. Re-run once the lab-user cache is available; Fabric capacity is required for this lab."
}

# Regions where Fabric capacities can be created, or $null when the provider cannot be read (then no region is
# excluded for that reason).
$fabricLocations = $null
$fabricProvider = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/providers/Microsoft.Fabric?api-version=2021-04-01"
if ($fabricProvider.StatusCode -eq 200) {
    $fabricType = ($fabricProvider.Content | ConvertFrom-Json).resourceTypes | Where-Object { $_.resourceType -eq 'capacities' } | Select-Object -First 1
    if ($fabricType) { $fabricLocations = @($fabricType.locations | ForEach-Object { ($_ -replace ' ', '').ToLower() }) }
}
if (-not $fabricLocations) { Write-Warning "Could not read the Fabric capacity regions; skipping that pre-check." }

# Why a region cannot host this lab's Fabric capacity, or $null when it can (or cannot be checked).
function Get-LabFabricBlocker {
    param([Parameter(Mandatory=$true)][string]$Location)
    if ($fabricLocations -and $fabricLocations -notcontains $Location) {
        return 'Fabric capacities are not offered there'
    }
    # locations/usages is served on 2023-11-01 (GA); 2025-01-15-preview is rejected with NoRegisteredProviderFound.
    $r = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/providers/Microsoft.Fabric/locations/$Location/usages?$fabricApi"
    if ($r.StatusCode -ne 200) {
        Write-Warning "Could not read Fabric quota in '$Location' (HTTP $($r.StatusCode)); trying the region anyway."
        return $null
    }
    $quota = ($r.Content | ConvertFrom-Json).value | Where-Object { $_.name.value -eq 'CapacityQuota' } | Select-Object -First 1
    if (-not $quota) { return $null }
    $free = [int]$quota.limit - [int]$quota.currentValue
    # A retry in place finds this lab's own capacity already counted as used.
    $own = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.Fabric/capacities/${fabricCapacityName}?$fabricApi"
    if ($own.StatusCode -eq 200) {
        $ownCap = $own.Content | ConvertFrom-Json
        if (($ownCap.location -replace ' ', '').ToLower() -eq $Location) { $free += [int]([string]$ownCap.sku.name).Substring(1) }
    }
    if ($free -lt $fabricCu) {
        return "only $free CU of Fabric capacity quota free ($FabricSkuName needs $fabricCu)"
    }
    return $null
}

# Returns, for one region, the model capacity tiers that currently fit, largest first. Nothing means the region is
# skipped: no Fabric capacity there, or the model cannot fit even the last tier.
$capacityVariations = {
    param($Location)
    Update-LabToken
    $why = Get-LabFabricBlocker -Location $Location
    if ($why) {
        Write-Warning "Skipping region '$Location': $why."
        return
    }
    $plan = Get-MhhFoundryModelCapacity -Location $Location -Model $ModelName -Version $ModelVersion -Sku 'GlobalStandard' `
        -Target $modelTiers[0] -Minimum $modelTiers[-1] -AccountKind AIServices
    if ($plan.Status -eq 'Blocked') {
        Write-Warning "Skipping region '$Location': ${ModelName}: $($plan.Reason.Message)"
        return
    }
    # Unknown: quota could not be verified, so let the deployment try every tier.
    $fit = if ($plan.Status -eq 'Fits') { [int]$plan.Capacity } else { $modelTiers[0] }
    foreach ($tier in $modelTiers) {
        if ($tier -le $fit) { @{ chatCapacity = $tier } }
    }
}

# A soft-deleted account (48h retention) keeps its subdomain reserved and blocks re-creation with CustomDomainInUse.
# The name is unique to this attendee, so a deleted account with it is a leftover of their own lab: purge it.
function Clear-LabDeletedFoundryAccount {
    $api = "api-version=2025-06-01"
    $list = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/deletedAccounts?$api"
    if ($list.StatusCode -ne 200) { return }
    foreach ($d in @(($list.Content | ConvertFrom-Json).value | Where-Object { $_.name -eq $foundryAccountName })) {
        $delRg = if ($d.id -match '/resourceGroups/([^/]+)/') { $Matches[1] } else { $ResourceGroupName }
        $path = "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$($d.location)/resourceGroups/$delRg/deletedAccounts/${foundryAccountName}?$api"
        Write-Warning "Purging soft-deleted Foundry account '$foundryAccountName' ($($d.location)) so its name can be reused."
        Invoke-AzRestMethod -Method DELETE -Path $path | Out-Null
        for ($waited = 0; $waited -lt 300; $waited += 10) {
            Start-Sleep -Seconds 10
            Update-LabToken
            if ((Invoke-AzRestMethod -Method GET -Path $path).StatusCode -eq 404) { break }
        }
    }
}

# shared-deploy-lab.ps1 registers the providers; registration is asynchronous, so wait until they are ready.
$labProviders = 'Microsoft.CognitiveServices', 'Microsoft.Fabric', 'Microsoft.OperationalInsights', 'Microsoft.Insights'
for ($waited = 0; $waited -le 600; $waited += 15) {
    Update-LabToken
    $notReady = @($labProviders | Where-Object { (Get-AzResourceProvider -ProviderNamespace $_ -ErrorAction SilentlyContinue | Select-Object -First 1).RegistrationState -ne 'Registered' })
    if ($notReady.Count -eq 0) { break }
    if ($waited -ge 600) { throw "These resource providers are still not registered after 10 minutes: $($notReady -join ', '). Re-run the deployment later." }
    Write-Host "[INFO]  Waiting for resource providers to register: $($notReady -join ', ')"
    Start-Sleep -Seconds 15
}

Update-LabToken
Clear-LabDeletedFoundryAccount
Update-LabToken

# One helper call for every preferred region. The stable -DeploymentName makes reruns safe: a lab that deployed
# returns its outputs without redeploying, and a failed or interrupted run retries in place first. The template
# takes its region from the resource group, so a region fallback moves the whole lab.
Write-Host "[INFO]  Deploying lab '$foundryAccountName' into '$ResourceGroupName' (regions: $($candidateRegions -join ', '); model tiers: $($modelTiers -join ', '))..."
try {
    $deployment = Invoke-MhhDeploymentWithRegionFallback `
        -PreferredLocations      $candidateRegions `
        -ResourceGroupName       $ResourceGroupName `
        -RgOwnerEntraObjectIds   $AllowedEntraUserIds `
        -TemplateFile            (Join-Path $scriptPath 'main.bicep') `
        -DeploymentName          'lab' `
        -TemplateParameterObject @{
            stableHash           = $stableHash
            participantObjectIds = @($AllowedEntraUserIds | Sort-Object -Unique)
            fabricAdminMembers   = @($adminUpns | Sort-Object -Unique)
            fabricSkuName        = $FabricSkuName
            modelName            = $ModelName
            modelVersion         = $ModelVersion
            modelDeploymentName  = $ModelDeploymentName
        } `
        -Variations              $capacityVariations `
        -VariationKeys           @('chatCapacity')
} catch {
    if ("$_" -match 'CustomDomainInUse') {
        throw "The Foundry account name '$foundryAccountName' is already used as a custom subdomain by another Azure AI account (CustomDomainInUse). This is not a quota problem. Delete or purge that account, then re-run. Details: $_"
    }
    throw
}
Update-LabToken

# Copy into a PowerShell hashtable, whose keys are case-insensitive: ARM returns output names in camelCase.
$outputs = @{}
foreach ($key in $deployment.Outputs.Keys) {
    $value = $deployment.Outputs[$key]
    if ($null -ne $value -and $value.PSObject.Properties['Value']) { $value = $value.Value }
    $outputs[$key] = [string]$value
}
foreach ($name in @('FoundryAccountName', 'FoundryProjectName', 'FoundryProjectEndpoint', 'ModelDeploymentName', 'FabricCapacityName', 'FabricSkuName')) {
    if ([string]::IsNullOrWhiteSpace($outputs[$name])) { throw "Required template output missing: $name" }
}
Write-Host "Lab deployed in '$($deployment.LocationUsed)' with $ModelName $($deployment.Values['chatCapacity']) units and Fabric $($outputs['FabricSkuName'])$(if ($deployment.Skipped) { ' (already deployed, nothing changed)' })."

# Attendees are told to pause the capacity when idle; a rerun resumes it so the dashboard is usable again.
$capPath = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.Fabric/capacities/$($outputs['FabricCapacityName'])"
$capRead = Invoke-AzRestMethod -Method GET -Path "${capPath}?$fabricApi"
if ($capRead.StatusCode -ne 200) {
    throw "Could not read Fabric capacity '$($outputs['FabricCapacityName'])' (HTTP $($capRead.StatusCode)): $($capRead.Content)"
}
$cap = $capRead.Content | ConvertFrom-Json
if ($cap.properties.state -in 'Paused', 'Suspended') {
    Write-Host "[INFO]  Fabric capacity '$($outputs['FabricCapacityName'])' is paused; resuming it."
    $resume = Invoke-AzRestMethod -Method POST -Path "$capPath/resume?$fabricApi"
    if ($resume.StatusCode -ge 400) {
        throw "Could not resume Fabric capacity '$($outputs['FabricCapacityName'])' (HTTP $($resume.StatusCode)): $($resume.Content)"
    }
}
for ($waited = 0; $waited -le 300; $waited += 10) {
    if ($cap.properties.provisioningState -eq 'Succeeded' -and $cap.properties.state -eq 'Active') { break }
    if ($waited -ge 300) {
        throw "Fabric capacity '$($outputs['FabricCapacityName'])' is not Active (provisioning '$($cap.properties.provisioningState)', state '$($cap.properties.state)'). Re-run once it is Active."
    }
    Start-Sleep -Seconds 10
    Update-LabToken
    $capRead = Invoke-AzRestMethod -Method GET -Path "${capPath}?$fabricApi"
    if ($capRead.StatusCode -eq 200) { $cap = $capRead.Content | ConvertFrom-Json }
}
Write-Host "[OK]    Fabric $($outputs['FabricSkuName']) capacity '$($outputs['FabricCapacityName'])' is Active."

# ---------------------------------------------------------------------------
# Return credentials to the attendee dashboard
# ---------------------------------------------------------------------------
$tenantId = $context.Tenant.Id

# Clickable Foundry portal deep-link to THIS project. The ai.azure.com portal encodes the
# subscription GUID as a base64url token (in string/hex byte order, NOT Guid.ToByteArray()),
# followed by <rg>,,<account>,<project>. Giving attendees this link means they don't have to
# hunt for their project in the portal.
$subHex   = $SubscriptionId -replace '-', ''
$subBytes = for ($i = 0; $i -lt $subHex.Length; $i += 2) { [Convert]::ToByte($subHex.Substring($i, 2), 16) }
$subToken = [Convert]::ToBase64String([byte[]]$subBytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
$projectPortalUrl = "https://ai.azure.com/nextgen/r/$subToken,$ResourceGroupName,,$($outputs['FoundryAccountName']),$($outputs['FoundryProjectName'])/home?tid=$tenantId"
$fabricPortalUrl  = "https://app.fabric.microsoft.com/home?tid=$tenantId"

Write-Host "[OK]    Lab provisioning complete."

@{ HackboxCredential = @{
    name  = "FoundryProjectUrl"
    value = $projectPortalUrl
    note  = "Open your Foundry project directly (sign in with your lab user). This is where you build the agents in Challenges 2-5."
} }

@{ HackboxCredential = @{
    name  = "FoundryProjectEndpoint"
    value = $outputs['FoundryProjectEndpoint']
    note  = "SDK / API endpoint for your project (optional - the hack is done in the portal via FoundryProjectUrl)"
} }

@{ HackboxCredential = @{
    name  = "ModelDeploymentName"
    value = $outputs['ModelDeploymentName']
    note  = "Select this model when creating agents in the Foundry portal"
} }

@{ HackboxCredential = @{
    name  = "FabricCapacityName"
    value = $outputs['FabricCapacityName']
    note  = "Your own Fabric $($outputs['FabricSkuName']) capacity. In Challenge 1 you create a workspace and assign it to this capacity, then Run All the setup notebook to publish your Data Agent."
} }

@{ HackboxCredential = @{
    name  = "FabricPortalUrl"
    value = $fabricPortalUrl
    note  = "Open the Fabric portal (sign in with your lab user) to create your workspace on your FabricCapacityName in Challenge 1. Your workspace URL doesn't exist until you create it there."
} }

@{ HackboxCredential = @{
    name  = "ResourceGroupName"
    value = $ResourceGroupName
    note  = "The resource group containing your Foundry account and Fabric capacity. Find your resources here in the Azure portal."
} }
