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
$labRoot = Split-Path -Parent $scriptPath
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
$labsPerSubscription = [Math]::Max(1, [int]$labDefaults.labsPerSubscription)

# Content Understanding (Challenge 6) and Voice Live (Challenge 2) have no ARM API that lists their regions, so the
# lab region must be in both documented lists (Learn, December 2026). This only filters the preferred regions.
# https://learn.microsoft.com/azure/ai-services/content-understanding/language-region-support
# https://learn.microsoft.com/azure/ai-services/speech-service/regions?tabs=voice-live
$voiceAndAnalyticsRegions = @('uksouth', 'swedencentral', 'westus3', 'westus2', 'eastus2', 'canadacentral', 'japaneast', 'southeastasia', 'westeurope')

$identityParts = @($SubscriptionId) + @($AllowedEntraUserIds | Sort-Object -Unique)
if ($DeploymentType -eq 'subscription') {
    # Invoke-MhhDeploymentWithRegionFallback creates the group in the region it chooses.
    $groupSuffix = Get-MhhStableHash $identityParts -Length 24
    $ResourceGroupName = "contact-$groupSuffix"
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

# Reads one of this lab's own resources: $null only when it does not exist (404). Any other failure stops the run,
# so a transient error never makes an existing lab look new and move it to another region.
function Get-LabResourceJson([string]$Path) {
    $resp = Invoke-AzRestMethod -Method GET -Path $Path
    if ($resp.StatusCode -eq 404) { return $null }
    if ($resp.StatusCode -ne 200) { throw "Could not read $Path (HTTP $($resp.StatusCode)); nothing was changed, re-run. $($resp.Content)" }
    return $resp.Content | ConvertFrom-Json
}

# Model capacity in thousands of tokens per minute. Target is what a lab gets when quota allows. Minimum is the least
# the challenges still work with; a region with less free quota is skipped.
$modelSku = 'GlobalStandard'
$modelPlan = @(
    @{ Deployment = 'gpt-5.4-mini';           Model = 'gpt-5.4-mini';           Version = '2026-03-17'; Parameter = 'chatCapacity';      Target = 200; Minimum = 50 }
    @{ Deployment = 'text-embedding-3-large'; Model = 'text-embedding-3-large'; Version = '1';          Parameter = 'embeddingCapacity'; Target = 50;  Minimum = 10 }
    @{ Deployment = 'gpt-5.4';                Model = 'gpt-5.4';                Version = '2026-03-05'; Parameter = 'analysisCapacity';  Target = 30;  Minimum = 10 }
)
$cogApi = '2025-06-01'
$searchApi = '2025-05-01'
$foundryName = "aicontact$suffix"
$accountPath = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.CognitiveServices/accounts/$foundryName"

# Quota is shared by every lab in the subscription. Each lab takes at most its fair share of what is still free, so
# the labs not deployed yet still fit: capacity = min(target, floor(free / labsLeft)).
$otherLabs = @(Get-AzResource -ResourceType 'Microsoft.CognitiveServices/accounts' -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like 'aicontact*' -and $_.Name -ne $foundryName })
$labsLeft = [Math]::Max(1, $labsPerSubscription - $otherLabs.Count)

# On a rerun this lab's own deployments already count as used. Add them back, and never shrink a working deployment.
$existingAccount = Get-LabResourceJson "${accountPath}?api-version=$cogApi"
$existingRegion = if ($existingAccount) { ([string]$existingAccount.location).ToLower().Replace(' ', '') } else { $null }
$ownCapacity = @{}
if ($existingAccount) {
    foreach ($d in @((Get-LabResourceJson "$accountPath/deployments?api-version=$cogApi").value)) {
        if ($d) { $ownCapacity[$d.name] = [int]$d.sku.capacity }
    }
}

$searchOfferings = (Get-ArmJson '/providers/Microsoft.Search/fetchOfferings?api-version=2026-09-01-preview' -Method POST).regions
if (-not $searchOfferings) { Write-Warning 'Could not read the Azure AI Search regional offerings; skipping that pre-check.' }

# Returns the model capacities for this region, or a string with the reason the region cannot host the lab.
function Test-LabRegion {
    param([string]$Region)
    if ($Region -notin $voiceAndAnalyticsRegions) { return 'Content Understanding or Voice Live is not offered there' }
    if ($searchOfferings) {
        $offer = $searchOfferings | Where-Object { ([string]$_.regionName).ToLower().Replace(' ', '') -eq $Region } | Select-Object -First 1
        if (-not $offer) { return 'Azure AI Search is not offered there' }
        if (@($offer.skus | Where-Object { $_.sku.name -eq 'basic' }).Count -eq 0) { return 'no new Search Basic services can be created there' }
        if (@($offer.features | Where-Object { $_.name -eq 'SemanticSearch' }).Count -eq 0) { return 'the Search semantic ranker (needed by Foundry IQ) is not offered there' }
    }
    if ($Region -ne $existingRegion) {
        $basic = (Get-ArmJson "/subscriptions/$SubscriptionId/providers/Microsoft.Search/locations/$Region/usages?api-version=$searchApi").value |
            Where-Object { $_.name.value -eq 'basic' } | Select-Object -First 1
        if ($basic -and [int]$basic.currentValue -ge [int]$basic.limit) { return "the Search Basic quota is used up ($($basic.currentValue)/$($basic.limit))" }
    }
    $catalog = Get-ArmJson "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$Region/models?api-version=$cogApi"
    $usages = Get-ArmJson "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$Region/usages?api-version=$cogApi"
    if (-not $catalog -or -not $usages) { return 'the model catalog or quota could not be read' }
    $capacities = @{}
    foreach ($m in $modelPlan) {
        $offered = $catalog.value | Where-Object { $_.kind -eq 'AIServices' -and $_.model.name -eq $m.Model -and $_.model.version -eq $m.Version -and
            @($_.model.skus | Where-Object { $_.name -eq $modelSku }).Count -gt 0 }
        if (-not $offered) { return "$($m.Model) $($m.Version) is not offered as $modelSku" }
        $quota = "OpenAI.$modelSku.$($m.Model)"
        $usage = $usages.value | Where-Object { $_.name.value -eq $quota } | Select-Object -First 1
        if (-not $usage) { return "no '$quota' quota is listed" }
        $own = if ($Region -eq $existingRegion) { [int]$ownCapacity[$m.Deployment] } else { 0 }
        $free = [int]$usage.limit - [int]$usage.currentValue + $own
        $capacity = [Math]::Min($m.Target, [Math]::Max([Math]::Floor($free / $labsLeft), $own))
        if ($capacity -lt $m.Minimum) { return "'$quota' has $($free)K TPM free for $labsLeft lab(s), below the $($m.Minimum)K this lab needs" }
        $capacities[$m.Parameter] = [int]$capacity
    }
    return $capacities
}

# Keep the regions that pass; the region of the resource group goes first. A rerun checks only the region this lab
# already runs in and stops if that check fails: in any other region the helper would recreate the resource group
# and delete the working lab.
$regionsToCheck = if ($existingRegion) { @($existingRegion) } else { $candidateRegions }
$regionPlans = [ordered]@{}
foreach ($region in $regionsToCheck) {
    $plan = Test-LabRegion -Region $region
    if ($plan -is [string]) { Write-Warning "Skipping region '${region}': $plan."; continue }
    $regionPlans[$region] = $plan
}
if ($regionPlans.Count -eq 0) {
    if ($existingRegion) {
        throw "This lab already runs in '$existingRegion', which did not pass the checks above. The lab was left in place; re-run once they pass."
    }
    throw "None of the preferred regions ($($candidateRegions -join ', ')) can host this lab (Content Understanding, Voice Live, Search Basic with semantic ranker and model quota). Lower labsPerSubscription or request quota."
}
$rgRegion = $existingRegion
if (-not $rgRegion) { $rgRegion = (Get-AzResourceGroup -Name $ResourceGroupName -ErrorAction SilentlyContinue).Location }
$regionsToTry = @($regionPlans.Keys | Where-Object { $_ -eq $rgRegion }) + @($regionPlans.Keys | Where-Object { $_ -ne $rgRegion })

# Updates a lab that already exists, in its own region, with a plain incremental deployment. Called without
# -DeploymentName, Invoke-MhhDeploymentWithRegionFallback can delete and recreate the resource group when a
# rerun fails (its Recycle phase); this never does, so a transient error on a rerun cannot wipe a working lab.
# It returns the helper's LocationUsed and Outputs fields.
# TODO: move to one helper call with a stable -DeploymentName and -Variations (per-region sizing), available
# from MicrohackJobRunner 1.25.0, and remove this function. Adding only -DeploymentName to the per-region loop
# is not enough: the helper stops when a failed named deployment is in a region outside PreferredLocations.
function Invoke-LabInPlaceDeployment {
    param(
        [Parameter(Mandatory = $true)][string]$ResourceGroupName,
        [Parameter(Mandatory = $true)][string]$Location,
        [Parameter(Mandatory = $true)][string]$TemplateFile,
        [Parameter(Mandatory = $true)][hashtable]$TemplateParameterObject,
        [Parameter(Mandatory = $true)][string]$Name
    )
    $lastError = ''
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
        try {
            $result = New-AzResourceGroupDeployment -Name $Name -ResourceGroupName $ResourceGroupName -Mode Incremental `
                -TemplateFile $TemplateFile -TemplateParameterObject $TemplateParameterObject -ErrorAction Stop
            if ($result.ProvisioningState -eq 'Succeeded') {
                $outputs = @{}
                if ($result.Outputs) { foreach ($key in $result.Outputs.Keys) { $outputs[$key] = $result.Outputs[$key].Value } }
                return [pscustomobject]@{ Success = $true; LocationUsed = $Location; DeploymentName = $Name; Outputs = $outputs; DeploymentResult = $result }
            }
            $lastError = "deployment '$Name' ended in state '$($result.ProvisioningState)'"
        }
        catch { $lastError = $_.Exception.Message }
        if ($attempt -eq 1) {
            Write-Warning "Updating the lab in '$Location' failed; retrying once in place in 60 seconds. $lastError"
            Start-Sleep -Seconds 60
        }
    }
    throw "This lab could not be updated in '$Location'. Its resources were kept; re-run the deployment. Last error: $lastError"
}
# One helper call per region, with the capacities sized for that region. A region the helper gives up on
# (RegionFallbackExhausted) moves on to the next one; any other error stops the deployment.
$deployment = $null
foreach ($region in $regionsToTry) {
    $capacities = $regionPlans[$region]
    Write-Host "[INFO]  Deploying in '$region' with chat $($capacities.chatCapacity)K, embedding $($capacities.embeddingCapacity)K and analysis $($capacities.analysisCapacity)K TPM."
    Update-LabToken
    try {
        $templateFile = Join-Path $labRoot 'infra\main.bicep'
        $templateParameters = @{
            resourceSuffix       = $suffix
            participantObjectIds = @($AllowedEntraUserIds | Sort-Object -Unique)
            chatCapacity         = $capacities.chatCapacity
            embeddingCapacity    = $capacities.embeddingCapacity
            analysisCapacity     = $capacities.analysisCapacity
        }
        $deployment = if ($existingRegion) {
            Invoke-LabInPlaceDeployment -ResourceGroupName $ResourceGroupName -Location $region `
                -TemplateFile $templateFile -TemplateParameterObject $templateParameters -Name 'contact'
        }
        else {
            Invoke-MhhDeploymentWithRegionFallback `
                -PreferredLocations      @($region) `
                -ResourceGroupName       $ResourceGroupName `
                -RgOwnerEntraObjectIds   $AllowedEntraUserIds `
                -TemplateFile            $templateFile `
                -TemplateParameterObject $templateParameters `
                -DeploymentNamePrefix    'contact'
        }
        break
    } catch {
        if ($_.Exception.Message -notlike 'RegionFallbackExhausted*' -or $region -eq $regionsToTry[-1]) { throw }
        Write-Warning "Region '$region' failed, trying the next one: $($_.Exception.Message)"
    }
}

# Copy into a PowerShell hashtable, whose keys are case-insensitive: ARM returns output names in camelCase.
$outputs = @{}
foreach ($key in $deployment.Outputs.Keys) {
    $value = $deployment.Outputs[$key]
    if ($null -ne $value -and $value.PSObject.Properties['Value']) { $value = $value.Value }
    $outputs[$key] = [string]$value
}

# Publish the mock CRM (Azure Functions Flex Consumption): the app, its Functions entry point and each pack's
# profile and CRM seed data. Basic auth is disabled, so the zip goes to Kudu with an Entra token (requires
# Contributor or Website Contributor on the app). No remote build: the app uses only the standard library.
# A rerun publishes the same package again, which replaces the code in place.
$package = Join-Path ([IO.Path]::GetTempPath()) ("crm-" + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Path $package | Out-Null
    foreach ($file in 'app.py', 'function_app.py', 'host.json', 'requirements.txt') {
        Copy-Item (Join-Path $labRoot "crm\$file") $package
    }
    foreach ($pack in Get-ChildItem (Join-Path $labRoot 'data\packs') -Directory) {
        $target = New-Item -ItemType Directory -Path (Join-Path $package "packs\$($pack.Name)")
        Copy-Item (Join-Path $pack.FullName 'pack.json'), (Join-Path $pack.FullName 'crm.json') $target
    }
    $zip = "$package.zip"
    Compress-Archive -Path (Join-Path $package '*') -DestinationPath $zip -Force
    # No build step: the CRM uses only the standard library, and the Flex Python worker provides azure.functions.
    $scm = "https://$($outputs['CrmWebAppName']).scm.azurewebsites.net/api/publish?RemoteBuild=false"
    $published = $false
    for ($attempt = 1; $attempt -le 5 -and -not $published; $attempt++) {
        Update-LabToken
        $token = Get-AzAccessToken -ResourceUrl 'https://management.azure.com/'
        $plainToken = if ($token.Token -is [securestring]) { [Net.NetworkCredential]::new('', $token.Token).Password } else { $token.Token }
        try {
            Invoke-WebRequest -Method Post -Uri $scm -InFile $zip -ContentType 'application/zip' -TimeoutSec 600 `
                -Headers @{ Authorization = "Bearer $plainToken" } -UseBasicParsing | Out-Null
            $published = $true
        } catch {
            if ($attempt -eq 5) { throw "Could not publish the CRM web app: $_" }
            Write-Warning "CRM publish attempt $attempt failed, retrying in 30 seconds: $_"
            Start-Sleep -Seconds 30
        }
    }
} finally {
    Remove-Item -Recurse -Force $package, "$package.zip" -ErrorAction SilentlyContinue
}

$healthy = $false
for ($check = 0; $check -lt 24 -and -not $healthy; $check++) {
    Update-LabToken
    try {
        $health = Invoke-RestMethod -Uri "$($outputs['CrmUrl'])/health" -TimeoutSec 30
        $healthy = $health.status -eq 'ok' -and $health.packs.Count -eq 5
    } catch {
        $healthy = $false
    }
    if (-not $healthy) { Start-Sleep -Seconds 10 }
}
if (-not $healthy) {
    throw "The CRM web app did not become healthy at $($outputs['CrmUrl'])/health."
}

@{ HackboxCredential = @{ name = 'ResourceGroupName'; value = $ResourceGroupName; note = 'Your lab resource group' } }
@{ HackboxCredential = @{ name = 'EffectiveLocation'; value = $deployment.LocationUsed; note = 'Azure region of your lab resources' } }
foreach ($name in @('FoundryProjectEndpoint', 'FoundryAccountName', 'ModelDeploymentName', 'EmbeddingDeploymentName', 'AnalysisModelDeploymentName', 'StorageAccountName', 'SearchServiceName', 'SearchEndpoint', 'CrmUrl', 'ApplicationInsightsName')) {
    if ([string]::IsNullOrWhiteSpace($outputs[$name])) {
        throw "Required template output missing: $name"
    }
    @{ HackboxCredential = @{ name = $name; value = $outputs[$name]; note = 'Lab resource name or endpoint; not a secret' } }
}
