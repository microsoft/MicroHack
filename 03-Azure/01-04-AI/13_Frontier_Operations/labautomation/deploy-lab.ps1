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

# The Copilot harness (preview) has no ARM API that lists its regions, so the lab region must be in the documented
# list (Learn, December 2026). This only filters the preferred regions.
# https://learn.microsoft.com/azure/foundry/agents/concepts/limits-quotas-regions#microsoft-copilot-harness-preview
$harnessRegions = @('australiaeast', 'brazilsouth', 'canadacentral', 'canadaeast', 'centralus', 'eastus', 'francecentral',
    'germanywestcentral', 'italynorth', 'japaneast', 'koreacentral', 'northcentralus', 'norwayeast', 'polandcentral',
    'southeastasia', 'southindia', 'spaincentral', 'swedencentral', 'uksouth', 'westeurope', 'westus', 'westus3')

$identityParts = @($SubscriptionId) + @($AllowedEntraUserIds | Sort-Object -Unique)
if ($DeploymentType -eq 'subscription') {
    # Invoke-MhhDeploymentWithRegionFallback creates the group in the region it chooses.
    $groupSuffix = Get-MhhStableHash $identityParts -Length 24
    $ResourceGroupName = "frontier-$groupSuffix"
} elseif ([string]::IsNullOrWhiteSpace($ResourceGroupName)) {
    throw 'ResourceGroupName is required for resource-group deployment modes.'
}
$suffix = Get-MhhStableHash (@($SubscriptionId, $ResourceGroupName) + $identityParts) -Length 12
# One ERP API key per lab, stable across re-runs so the Foundry connection and the app keep matching.
# New-MhhStablePassword is keyed by the platform, so the key cannot be worked out from the lab's IDs.
# It is a training credential for fictional data; it is passed as a secure parameter and never output.
$erpApiKey = 'erp-' + (New-MhhStablePassword -Purpose 'erp-api-key' -Length 32)

# The platform supplies Update-MhhToken; a local run without it skips the refresh.
function Update-LabToken {
    if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
}

# Model deployments in main.bicep, in thousands of tokens per minute. Each lab gets fixed capacity tiers rather than a
# share of the live free quota: labs deploy in parallel, so a free-quota reading is out of date by the time it is used.
# The tiers are tried in order (the first is the target, the last the minimum the challenges work with); a region that
# cannot fit the last tier is skipped. At 50K, gpt-5.4 hit the rate limit on one partner in Challenge 7.
$models = @(
    @{ Parameter = 'chatCapacity';    Name = 'gpt-5.4-mini'; Version = '2026-03-17'; Tiers = @(200, 150, 100) }
    @{ Parameter = 'compareCapacity'; Name = 'gpt-5.4';      Version = '2026-03-05'; Tiers = @(150, 120, 100) }
)

# Playwright Workspaces (Browser Automation, Challenge 5) are offered in fewer regions than Foundry, so the browser
# workspace may sit in another preferred region.
$playwrightRegions = @((Get-AzResourceProvider -ProviderNamespace 'Microsoft.LoadTestService').ResourceTypes |
    Where-Object { $_.ResourceTypeName -eq 'playwrightWorkspaces' } | ForEach-Object { $_.Locations } |
    ForEach-Object { $_.ToLower().Replace(' ', '') })

# Returns, for one region, the capacity tiers that currently fit, largest first. Nothing means the region is skipped.
# The browser workspace region depends on the lab region, so it is part of each variation and is kept on a resume.
$capacityVariations = {
    param($Location)
    Update-LabToken
    if ($Location -notin $harnessRegions) {
        Write-Warning "Skipping region '$Location': the Copilot harness is not offered there."
        return
    }
    $browserLocation = if ($Location -in $playwrightRegions) { $Location } else {
        $candidateRegions | Where-Object { $_ -in $playwrightRegions } | Select-Object -First 1
    }
    if (-not $browserLocation) {
        Write-Warning "Skipping region '$Location': no preferred region offers Playwright Workspaces ($($playwrightRegions -join ', '))."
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
        $tier = @{ browserLocation = [string]$browserLocation }
        foreach ($model in $models) { $tier[$model.Parameter] = $model.Tiers[$i] }
        if (@($models | Where-Object { $tier[$_.Parameter] -gt $fits[$_.Parameter] }).Count -eq 0) { $tier }
    }
}

# One helper call for every preferred region. The stable -DeploymentName makes reruns safe: a lab that deployed
# returns its outputs without redeploying, and a failed or interrupted run retries in place first. The template
# takes its region from the resource group, so a region fallback really moves the lab. The ERP key is a secret, so it
# is a common parameter, never part of a variation.
Update-LabToken
$deployment = Invoke-MhhDeploymentWithRegionFallback `
    -PreferredLocations      $candidateRegions `
    -ResourceGroupName       $ResourceGroupName `
    -RgOwnerEntraObjectIds   $AllowedEntraUserIds `
    -TemplateFile            (Join-Path $labRoot 'infra\main.bicep') `
    -DeploymentName          'lab' `
    -TemplateParameterObject @{
        resourceSuffix       = $suffix
        participantObjectIds = @($AllowedEntraUserIds | Sort-Object -Unique)
        erpApiKey            = $erpApiKey
    } `
    -Variations              $capacityVariations `
    -VariationKeys           (@($models | ForEach-Object { $_.Parameter }) + 'browserLocation')
Update-LabToken
Write-Host "Lab deployed in '$($deployment.LocationUsed)' (browser workspace in '$($deployment.Values.browserLocation)') with $(($models | ForEach-Object { "$($_.Name) $($deployment.Values[$_.Parameter])K" }) -join ', ') TPM$(if ($deployment.Skipped) { ' (already deployed, nothing changed)' })."

# Copy into a PowerShell hashtable, whose keys are case-insensitive: ARM returns output names in camelCase.
$outputs = @{}
foreach ($key in $deployment.Outputs.Keys) {
    $value = $deployment.Outputs[$key]
    if ($null -ne $value -and $value.PSObject.Properties['Value']) { $value = $value.Value }
    $outputs[$key] = [string]$value
}

# Publish the back-office app (Azure Functions Flex Consumption): the ERP API and partner portal, its Functions
# entry point and every industry pack. Basic auth is disabled, so the zip goes to Kudu with an Entra token
# (requires Contributor or Website Contributor on the app). No remote build: the app uses only the standard library.
# A rerun publishes the same package again, which replaces the code in place.
$package = Join-Path ([IO.Path]::GetTempPath()) ("ops-" + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Path $package | Out-Null
    foreach ($file in 'app.py', 'function_app.py', 'host.json', 'requirements.txt') {
        Copy-Item (Join-Path $labRoot "app\$file") $package
    }
    foreach ($pack in Get-ChildItem (Join-Path $labRoot 'data\packs') -Directory) {
        $target = New-Item -ItemType Directory -Path (Join-Path $package "packs\$($pack.Name)")
        Copy-Item (Join-Path $pack.FullName 'pack.json'), (Join-Path $pack.FullName 'ledger.csv') $target
    }
    $zip = "$package.zip"
    Compress-Archive -Path (Join-Path $package '*') -DestinationPath $zip -Force
    # No build step: the app uses only the standard library, and the Flex Python worker provides azure.functions.
    $scm = "https://$($outputs['BackOfficeAppName']).scm.azurewebsites.net/api/publish?RemoteBuild=false"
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
            if ($attempt -eq 5) { throw "Could not publish the back-office app: $_" }
            Write-Warning "App publish attempt $attempt failed, retrying in 30 seconds: $_"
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
        $health = Invoke-RestMethod -Uri "$($outputs['BackOfficeUrl'])/health" -TimeoutSec 30
        $healthy = $health.status -eq 'ok' -and $health.packs.Count -eq 5
    } catch {
        $healthy = $false
    }
    if (-not $healthy) { Start-Sleep -Seconds 10 }
}
if (-not $healthy) {
    throw "The back-office app did not become healthy at $($outputs['BackOfficeUrl'])/health."
}

@{ HackboxCredential = @{ name = 'ResourceGroupName'; value = $ResourceGroupName; note = 'Your lab resource group' } }
@{ HackboxCredential = @{ name = 'EffectiveLocation'; value = $deployment.LocationUsed; note = 'Azure region of your lab resources' } }
foreach ($name in @('FoundryProjectEndpoint', 'FoundryAccountName', 'FoundryProjectResourceId', 'ModelDeploymentName', 'CompareModelDeploymentName', 'StorageAccountName', 'BackOfficeUrl', 'PlaywrightWorkspaceName', 'BrowserConnectionName', 'ErpConnectionName', 'ApplicationInsightsName')) {
    if ([string]::IsNullOrWhiteSpace($outputs[$name])) {
        throw "Required template output missing: $name"
    }
    @{ HackboxCredential = @{ name = $name; value = $outputs[$name]; note = 'Lab resource name or endpoint; not a secret' } }
}
