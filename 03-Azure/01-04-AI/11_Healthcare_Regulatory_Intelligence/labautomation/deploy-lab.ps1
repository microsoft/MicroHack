param(
    [Parameter(Mandatory=$true)]
    [ValidateSet('subscription','resourcegroup','resourcegroup-with-subscriptionowner')]
    [string]$DeploymentType,

    [Parameter(Mandatory=$true)]
    [string]$SubscriptionId,

    [string]$ResourceGroupName = "",

    [string[]]$PreferredLocation = @(),

    [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = 'Stop'
$scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Definition
# On the platform only labautomation is staged next to this script (as lab/); the rest of the hack sits under
# solutions/ and challenges/. Locally it is the parent folder. Find whichever holds the hack's 'infra' folder.
$labRoot = @((Split-Path -Parent $scriptPath), (Join-Path (Split-Path -Parent $scriptPath) 'solutions'), (Join-Path (Split-Path -Parent $scriptPath) 'challenges')) |
    Where-Object { Test-Path (Join-Path $_ 'infra') } | Select-Object -First 1
if (-not $labRoot) { throw "Could not find the hack's 'infra' folder next to '$scriptPath' or under solutions/ or challenges/." }
$context = Get-AzContext
if (-not $context -or $context.Subscription.Id -ne $SubscriptionId) {
    throw 'The platform Azure context must match SubscriptionId.'
}
if ($AllowedEntraUserIds.Count -eq 0) {
    throw 'At least one participant Entra object ID is required.'
}
foreach ($userId in $AllowedEntraUserIds) {
    $parsedId = [guid]::Empty
    if (-not [guid]::TryParse($userId, [ref]$parsedId)) {
        throw "Invalid participant Entra object ID: $userId"
    }
}

# Regions in priority order. The platform passes the list from lab-defaults.json; a direct run falls back to that file.
$labDefaults = Get-Content (Join-Path $scriptPath 'lab-defaults.json') -Raw | ConvertFrom-Json
$candidateRegions = @($PreferredLocation | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
if ($candidateRegions.Count -eq 0) {
    $candidateRegions = @($labDefaults.preferredLocation -split ',' | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
}

$identityParts = @($SubscriptionId) + @($AllowedEntraUserIds | Sort-Object -Unique)
if ($DeploymentType -eq 'subscription') {
    # Invoke-MhhDeploymentWithRegionFallback creates the group in the region it chooses.
    $groupSuffix = Get-MhhStableHash $identityParts -Length 24
    $ResourceGroupName = "regintel-$groupSuffix"
} elseif ([string]::IsNullOrWhiteSpace($ResourceGroupName)) {
    throw 'ResourceGroupName is required for resource-group deployment modes.'
}
$suffix = Get-MhhStableHash (@($SubscriptionId, $ResourceGroupName) + $identityParts) -Length 12

# The platform supplies Update-MhhToken; a local run without it skips the refresh.
function Update-LabToken {
    if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
}

function Get-ArmJson([string]$Path, [string]$Method = 'GET') {
    $resp = Invoke-AzRestMethod -Method $Method -Path $Path
    if ($resp.StatusCode -eq 200) { return $resp.Content | ConvertFrom-Json }
    return $null
}

# Model deployments in main.bicep, in thousands of tokens per minute. Each lab gets fixed capacity tiers rather than a
# share of the live free quota: labs deploy in parallel, so a free-quota reading is out of date by the time it is used.
# The tiers are tried in order (the first is the target, the last the minimum the challenges work with); a region that
# cannot fit the last tier is skipped.
$models = @(
    @{ Parameter = 'chatCapacity';      Name = 'gpt-5.4-mini';           Version = '2026-03-17'; Tiers = @(200, 100, 50) }
    @{ Parameter = 'embeddingCapacity'; Name = 'text-embedding-3-small'; Version = '1';          Tiers = @(30, 20, 10) }
)
$searchApi = '2025-05-01'

# Regions where new Azure AI Search Basic services can be created right now. Search runs out of capacity in some
# regions, and smaller model tiers cannot fix that, so such a region is skipped before any deployment.
$searchOfferings = (Get-ArmJson '/providers/Microsoft.Search/fetchOfferings?api-version=2026-09-01-preview' -Method POST).regions
if (-not $searchOfferings) { Write-Warning 'Could not read the Azure AI Search regional offerings; skipping that pre-check.' }

# Returns, for one region, the capacity tiers that currently fit, largest first. Nothing means the region is skipped.
$capacityVariations = {
    param($Location)
    Update-LabToken
    $why = $null
    if ($searchOfferings) {
        $offer = $searchOfferings | Where-Object { ([string]$_.regionName).ToLower().Replace(' ', '') -eq $Location } | Select-Object -First 1
        $why = if (-not $offer) { 'Azure AI Search is not offered there' }
        elseif (@($offer.skus | Where-Object { $_.sku.name -eq 'basic' }).Count -eq 0) { 'no new Search Basic services can be created there' }
        elseif (@($offer.features | Where-Object { $_.name -eq 'SemanticSearch' }).Count -eq 0) { 'the Search semantic ranker (needed by Foundry IQ) is not offered there' }
    }
    if (-not $why) {
        $basic = (Get-ArmJson "/subscriptions/$SubscriptionId/providers/Microsoft.Search/locations/$Location/usages?api-version=$searchApi").value |
            Where-Object { $_.name.value -eq 'basic' } | Select-Object -First 1
        if ($basic -and [int]$basic.currentValue -ge [int]$basic.limit) { $why = "the Search Basic quota is used up ($($basic.currentValue)/$($basic.limit))" }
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
    for ($i = 0; $i -lt $models[0].Tiers.Count; $i++) {
        $tier = @{}
        foreach ($model in $models) { $tier[$model.Parameter] = $model.Tiers[$i] }
        if (@($models | Where-Object { $tier[$_.Parameter] -gt $fits[$_.Parameter] }).Count -eq 0) { $tier }
    }
}

# One helper call for every preferred region. The stable -DeploymentName makes reruns safe: a lab that deployed
# returns its outputs without redeploying, and a failed or interrupted run retries in place first. The template
# takes its region from the resource group, so a region fallback really moves the lab.
Update-LabToken
# shared-deploy-lab.ps1 registers the providers; registration is asynchronous, so wait until they are ready.
$labProviders = 'Microsoft.CognitiveServices', 'Microsoft.Storage', 'Microsoft.Search', 'Microsoft.OperationalInsights', 'Microsoft.Insights'
for ($waited = 0; $waited -le 600; $waited += 15) {
    Update-LabToken
    $notReady = @($labProviders | Where-Object { (Get-AzResourceProvider -ProviderNamespace $_ -ErrorAction SilentlyContinue | Select-Object -First 1).RegistrationState -ne 'Registered' })
    if ($notReady.Count -eq 0) { break }
    if ($waited -ge 600) { throw "These resource providers are still not registered after 10 minutes: $($notReady -join ', '). Re-run the deployment later." }
    Write-Host "[INFO]  Waiting for resource providers to register: $($notReady -join ', ')"
    Start-Sleep -Seconds 15
}

$deployment = Invoke-MhhDeploymentWithRegionFallback `
    -PreferredLocations      $candidateRegions `
    -ResourceGroupName       $ResourceGroupName `
    -RgOwnerEntraObjectIds   $AllowedEntraUserIds `
    -TemplateFile            (Join-Path $labRoot 'infra\main.bicep') `
    -DeploymentName          'lab' `
    -TemplateParameterObject @{
        resourceSuffix       = $suffix
        participantObjectIds = @($AllowedEntraUserIds | Sort-Object -Unique)
    } `
    -Variations              $capacityVariations `
    -VariationKeys           ($models | ForEach-Object { $_.Parameter })
Update-LabToken
Write-Host "Lab deployed in '$($deployment.LocationUsed)' with $(($models | ForEach-Object { "$($_.Name) $($deployment.Values[$_.Parameter])K" }) -join ', ') TPM$(if ($deployment.Skipped) { ' (already deployed, nothing changed)' })."

@{ HackboxCredential = @{ name = 'ResourceGroupName'; value = $ResourceGroupName; note = 'Your lab resource group' } }
@{ HackboxCredential = @{ name = 'EffectiveLocation'; value = $deployment.LocationUsed; note = 'Azure region of your lab resources' } }
# Copy into a PowerShell hashtable, whose keys are case-insensitive: ARM returns output names in camelCase.
$outputs = @{}
foreach ($key in $deployment.Outputs.Keys) {
    $value = $deployment.Outputs[$key]
    if ($null -ne $value -and $value.PSObject.Properties['Value']) { $value = $value.Value }
    $outputs[$key] = [string]$value
}
foreach ($name in @('FoundryProjectEndpoint', 'FoundryAccountName', 'ModelDeploymentName', 'EmbeddingDeploymentName', 'StorageAccountName', 'SearchServiceName', 'SearchEndpoint', 'ApplicationInsightsName')) {
    if ([string]::IsNullOrWhiteSpace($outputs[$name])) {
        throw "Required template output missing: $name"
    }
    @{ HackboxCredential = @{ name = $name; value = $outputs[$name]; note = 'Lab resource name or endpoint; not a secret' } }
}
