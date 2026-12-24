<#
.SYNOPSIS
    Deploys the per-attendee lab for "Decision Models for a Retail Marketplace".

.DESCRIPTION
    Called by the EMEA MicroHack platform once per attendee, in parallel.

    One Invoke-MhhDeploymentWithRegionFallback call deploys ../infra/main.bicep:
      - a Foundry (AIServices) resource 'dm-<hash>', keyless (disableLocalAuth = true), with
          Microsoft-Decision-1.1  deployment "decision"    (the gate's decision model, and the
                                                          judge in Foundry evaluations)
          gpt-6-luna              deployment "gpt-6-luna"  (Decisions API + generative baseline)
        and a Foundry project, so attendees can open the models in the Foundry portal
      - the Launch Day console (the Listing Gate) as an Azure web app (App Service B1, Linux) that
        calls the models with its managed identity; attendees open it with an access code
      - a storage account with a 'cloudshell' file share for the optional Build track, so Azure
        Cloud Shell keeps attendees' files when the session times out
      - roles for every attendee: Cognitive Services User + Foundry User on the Foundry resource,
        Storage Account Contributor on the storage account; the same two model roles for the web app
    Each region gets fixed model capacity tiers as variations. After the deployment the script
    publishes the console from ../src (ARM cannot do that) and tests the lab.

    The script fails loudly instead of publishing a half-working lab. It only returns dashboard
    credentials after the deployment succeeded, a live call to each API (including an image, as
    the challenges send photos) has returned a valid typed answer, AND the web app has answered a
    health check that calls Microsoft-Decision-1.1 with its own identity.

    The platform pre-sets the Az context to $SubscriptionId and pre-creates the resource group.
    Do NOT call Connect-AzAccount or New-AzResourceGroup.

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
#>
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

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($ResourceGroupName)) { throw "ResourceGroupName is required: this lab deploys into the resource group the platform creates." }
if ($AllowedEntraUserIds.Count -eq 0) { throw "At least one attendee Entra object ID is required." }

# ---------------------------------------------------------------------------
# Sizing. One capacity unit = 1 request/min + 1,000 tokens/min for both models.
# Each lab gets fixed capacity tiers, tried in order: the first is the target, the last the minimum
# the challenges work with. Labs deploy in parallel, so a reading of the free quota is out of date by
# the time it is used. Data Zone quota is shared by every lab in the subscription:
#   gpt-6-luna             DataZoneStandard quota 333  -> 8 labs x 40  = 320
#   Microsoft-Decision-1.1 DataZoneStandard quota 4500 -> 8 labs x 500 = 4000
# Azure's rate limiter counts request SIZE (a base64 photo counts in full), so the gate's image
# requests cost ~4-5K tokens of rate limit each; 500 units ~= 100 listings/min. The client paces
# itself to the capacity it gets (DecisionCapacity, LunaCapacity), so a smaller tier is slower, not broken.
# ---------------------------------------------------------------------------
$models = @(
    @{ Parameter = "decisionCapacity"; Name = "Microsoft-Decision-1.1"; Format = "Microsoft"; Version = "1";          Tiers = @(500, 300, 200) },
    @{ Parameter = "lunaCapacity";     Name = "gpt-6-luna";             Format = "OpenAI";    Version = "2026-09-22"; Tiers = @(40, 30, 20) }
)
$skuName      = "DataZoneStandard"
$apiVersion   = "2025-06-01"
$webApiVersion = "2024-04-01"
$scriptPath   = Split-Path -Parent $MyInvocation.MyCommand.Definition
# On the platform only labautomation is staged next to this script (as lab/); the rest of the hack sits under
# solutions/ and challenges/. Locally it is the parent folder. Find whichever holds the hack's 'infra' folder.
$labRoot = @((Split-Path -Parent $scriptPath), (Join-Path (Split-Path -Parent $scriptPath) 'solutions'), (Join-Path (Split-Path -Parent $scriptPath) 'challenges')) |
    Where-Object { Test-Path (Join-Path $_ 'infra') } | Select-Object -First 1
if (-not $labRoot) { throw "Could not find the hack's 'infra' folder next to '$scriptPath' or under solutions/ or challenges/." }
$appSource    = Join-Path $labRoot "src"

if (-not (Test-Path (Join-Path $appSource "ui/app.py"))) {
    throw "Console source not found at '$appSource'. The script must run from the hack folder (labautomation/ next to src/)."
}

function Get-PlainToken([string]$ResourceUrl) {
    $t = (Get-AzAccessToken -ResourceUrl $ResourceUrl).Token
    if ($t -is [System.Security.SecureString]) { $t = ConvertFrom-SecureString -SecureString $t -AsPlainText }
    return $t
}

function Get-TokenObjectId([string]$Token) {
    $payload = $Token.Split('.')[1].Replace('-', '+').Replace('_', '/')
    switch ($payload.Length % 4) { 2 { $payload += '==' } 3 { $payload += '=' } }
    return ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json).oid
}

# Refresh the platform credential between long phases and in every wait loop. The platform
# supplies Update-MhhToken; a local run may not, so this is a no-op there.
function Update-LabToken {
    if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
}

# ARM REST call that THROWS on any non-2xx, so a failed control-plane call never prints a false "[OK]".
# -AllowNotFound for existence probes.
function Invoke-LabArm {
    param(
        [Parameter(Mandatory=$true)][ValidateSet('GET','POST')][string]$Method,
        [Parameter(Mandatory=$true)][string]$Path,
        [switch]$AllowNotFound
    )
    $resp = Invoke-AzRestMethod -Method $Method -Uri "https://management.azure.com$Path"
    if (($resp.StatusCode -ge 200 -and $resp.StatusCode -lt 300) -or ($AllowNotFound -and $resp.StatusCode -eq 404)) { return $resp }
    throw "ARM $Method $Path failed with HTTP $($resp.StatusCode): $($resp.Content)"
}

$candidateRegions = @($PreferredLocation | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
if ($candidateRegions.Count -eq 0) { $candidateRegions = @("swedencentral", "westeurope", "germanywestcentral") }
# Same names as earlier versions of the lab, so existing labs and the docs match.
$stableHash   = (Get-MhhStableHash $AllowedEntraUserIds -Length 12).ToLower()
$participants = @($AllowedEntraUserIds | ForEach-Object { $_.ToLower() } | Sort-Object -Unique)
$siteBase     = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.Web/sites/dmgate-$stableHash"

Update-LabToken
$deployerId = ([string](Get-TokenObjectId (Get-PlainToken "https://management.azure.com/"))).ToLower()

# The access code stays the same across re-runs: a lab that already has a console keeps its code;
# otherwise it is derived from New-MhhStablePassword (keyed by the platform, so it cannot be worked out
# from the lab's IDs), in the easy-to-type alphabet of earlier versions.
$accessCode = $null
if ((Invoke-LabArm -Method GET -Path "${siteBase}?api-version=$webApiVersion" -AllowNotFound).StatusCode -eq 200) {
    $accessCode = ((Invoke-LabArm -Method POST -Path "$siteBase/config/appsettings/list?api-version=$webApiVersion").Content | ConvertFrom-Json).properties.GATE_ACCESS_CODE
}
if (-not $accessCode) {
    $alphabet = "abcdefghjkmnpqrstuvwxyz23456789"
    $seed = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes((New-MhhStablePassword -Purpose 'gate-access-code' -Length 32)))
    $accessCode = -join ($seed[0..7] | ForEach-Object { $alphabet[$_ % $alphabet.Length] })
}

# ---------------------------------------------------------------------------
# 1. Deploy the lab. For each region: the capacity tiers that currently fit, largest first.
#    Get-MhhFoundryModelCapacity checks the model catalog (DataZoneStandard, exact version) and quota.
#    Nothing returned means the region is skipped.
# ---------------------------------------------------------------------------
$capacityVariations = {
    param($Location)
    Update-LabToken
    $fits = @{}
    foreach ($model in $models) {
        $plan = Get-MhhFoundryModelCapacity -Location $Location -Model $model.Name -Version $model.Version -Sku $skuName `
            -ModelFormat $model.Format -AccountKind AIServices -Target $model.Tiers[0] -Minimum $model.Tiers[-1]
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

# The stable -DeploymentName makes re-runs safe: a lab that deployed returns its outputs without
# redeploying, and a failed or interrupted run retries in place first. The access code is a secret,
# so it is a common parameter, never part of a variation.
Update-LabToken
$deployment = Invoke-MhhDeploymentWithRegionFallback `
    -PreferredLocations      $candidateRegions `
    -ResourceGroupName       $ResourceGroupName `
    -RgOwnerEntraObjectIds   $AllowedEntraUserIds `
    -TemplateFile            (Join-Path $labRoot "infra\main.bicep") `
    -DeploymentName          'lab' `
    -TemplateParameterObject @{
        resourceSuffix       = $stableHash
        participantObjectIds = $participants
        deployerObjectId     = $deployerId
        accessCode           = $accessCode
    } `
    -Variations              $capacityVariations `
    -VariationKeys           @($models | ForEach-Object { $_.Parameter })
Update-LabToken
$effectiveLocation = $deployment.LocationUsed
$decisionCapacity  = [int]$deployment.Values['decisionCapacity']
$lunaCapacity      = [int]$deployment.Values['lunaCapacity']
Write-Host "Lab deployed in '$effectiveLocation' with Microsoft-Decision-1.1 x$decisionCapacity and gpt-6-luna x$lunaCapacity ($skuName)$(if ($deployment.Skipped) { ' (already deployed, nothing changed)' })."

# Copy into a PowerShell hashtable, whose keys are case-insensitive.
$outputs = @{}
foreach ($key in $deployment.Outputs.Keys) {
    $value = $deployment.Outputs[$key]
    if ($null -ne $value -and $value.PSObject.Properties['Value']) { $value = $value.Value }
    $outputs[$key] = [string]$value
}
foreach ($name in 'accountName', 'decisionEndpoint', 'openaiEndpoint', 'projectEndpoint', 'storageName', 'webName', 'consoleUrl') {
    if ([string]::IsNullOrWhiteSpace($outputs[$name])) { throw "Required template output missing: $name" }
}
$accountName      = $outputs['accountName']
$decisionEndpoint = $outputs['decisionEndpoint']
$openaiEndpoint   = $outputs['openaiEndpoint']
$storageName      = $outputs['storageName']
$webName          = $outputs['webName']
$rgBase           = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers"

# A policy can change a resource after the deployment: check what the attendees depend on.
$acct = ((Invoke-LabArm -Method GET -Path "$rgBase/Microsoft.CognitiveServices/accounts/${accountName}?api-version=$apiVersion").Content | ConvertFrom-Json).properties
if ($acct.publicNetworkAccess -ne "Enabled") { throw "Foundry resource '$accountName' has publicNetworkAccess '$($acct.publicNetworkAccess)' (a policy may have changed it)." }
Write-Host "[OK]    Foundry resource '$accountName' ready (keyless, public endpoint)."

# Cloud Shell mounts the share with the account key. Optional Build track only: don't fail the lab,
# but don't advertise storage that can't mount.
$saProps = ((Invoke-LabArm -Method GET -Path "$rgBase/Microsoft.Storage/storageAccounts/${storageName}?api-version=2023-05-01").Content | ConvertFrom-Json).properties
$cloudShellReady = $saProps.allowSharedKeyAccess -ne $false
if ($cloudShellReady) {
    Write-Host "[OK]    Cloud Shell storage '$storageName' (file share 'cloudshell') ready."
} else {
    Write-Warning "A policy disabled shared-key access on '$storageName'; Cloud Shell can't mount it. Attendees fall back to an ephemeral session."
}

# ---------------------------------------------------------------------------
# 2. Readiness: call every API the challenges use, with the deployer's identity, and retry
#    while the new role assignment propagates (it can take several minutes).
# ---------------------------------------------------------------------------
# A 300 x 300 JPEG (red disc on grey): Decision-1.1 rejects images under 280 px per side.
$probeImage = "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"

$probes = @(
    @{ name = "Microsoft-Decision-1.1 (text)"; url = "$decisionEndpoint/providers/microsoft/v1/systemone"
       body = @{ model = "decision"; state = "Garden hose 25 m with brass fittings"
                 questions = @{ ok = @{ type = "noul"; instructions = "Is this a garden product?" } } }
       check = { param($r) $null -ne $r.answers.ok.noul } },
    @{ name = "Microsoft-Decision-1.1 (image)"; url = "$decisionEndpoint/providers/microsoft/v1/systemone"
       body = @{ model = "decision"; state = "Product photo: image:probe.jpg"
                 assets = @{ "probe.jpg" = @{ type = "image"; format = "jpeg"; data_base64 = $probeImage } }
                 questions = @{ ok = @{ type = "noul"; instructions = "Is the main shape in the photo red?" } } }
       check = { param($r) $null -ne $r.answers.ok.noul } },
    @{ name = "gpt-6-luna Decisions API"; url = "$openaiEndpoint/openai/v1/decisions"
       body = @{ model = "gpt-6-luna"; input = "Garden hose 25 m with brass fittings"
                 questions = @(@{ type = "predicate"; name = "ok"; instructions = "Is this a garden product?" }) }
       check = { param($r) $r.answers.Count -ge 1 } },
    @{ name = "gpt-6-luna Responses API"; url = "$openaiEndpoint/openai/v1/responses"
       body = @{ model = "gpt-6-luna"; input = "Reply with the single word: ready" }
       check = { param($r) $r.status -eq "completed" } }
)

foreach ($p in $probes) {
    $json = $p.body | ConvertTo-Json -Depth 10 -Compress
    $deadline = (Get-Date).AddMinutes(12)
    $lastError = ""
    while ($true) {
        Update-LabToken
        $token = Get-PlainToken "https://cognitiveservices.azure.com"
        $resp = Invoke-WebRequest -Method POST -Uri $p.url -Body $json -ContentType "application/json" `
            -Headers @{ Authorization = "Bearer $token" } -SkipHttpErrorCheck -TimeoutSec 60
        if ($resp.StatusCode -eq 200) {
            $parsed = $resp.Content | ConvertFrom-Json
            if (& $p.check $parsed) { Write-Host "[OK]    Probe: $($p.name) answered."; break }
            $lastError = "HTTP 200 but no typed answer: $($resp.Content)"
        } else {
            $lastError = "HTTP $($resp.StatusCode): $($resp.Content)"
        }
        # 401/403 while the role assignment propagates, 429/5xx while the deployment warms up.
        if ($resp.StatusCode -notin @(200, 401, 403, 404, 408, 429, 500, 502, 503, 504)) { break }
        if ((Get-Date) -gt $deadline) { break }
        Start-Sleep -Seconds 20
    }
    if (-not ($resp.StatusCode -eq 200 -and (& $p.check ($resp.Content | ConvertFrom-Json)))) {
        throw "Readiness probe '$($p.name)' failed in '$effectiveLocation': $lastError"
    }
}
Write-Host "[OK]    Models ready."

# ---------------------------------------------------------------------------
# 3. Publish the Launch Day console. App Service builds src/requirements.txt (Oryx) and runs uvicorn.
#    Code is published with an Entra token (no basic-auth publishing credentials). A re-run publishes
#    the same package again, which replaces the code in place.
# ---------------------------------------------------------------------------
Update-LabToken
$siteBase = "$rgBase/Microsoft.Web/sites/$webName"

# Package src/ (without local environments, caches and secrets), with forward-slash entry names.
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$zipPath = Join-Path ([IO.Path]::GetTempPath()) "$webName-$([guid]::NewGuid().ToString('N')).zip"
$zip = [IO.Compression.ZipFile]::Open($zipPath, [IO.Compression.ZipArchiveMode]::Create)
try {
    $root = (Resolve-Path $appSource).Path
    Get-ChildItem $root -Recurse -File | Where-Object {
        $rel = $_.FullName.Substring($root.Length + 1) -replace '\\', '/'
        -not ($rel -match '^(\.venv|runs|state)/' -or $rel -match '(^|/)__pycache__/' -or $rel -in @('.env', 'uv.lock'))
    } | ForEach-Object {
        $rel = $_.FullName.Substring($root.Length + 1) -replace '\\', '/'
        [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $_.FullName, $rel, [IO.Compression.CompressionLevel]::Optimal) | Out-Null
    }
} finally { $zip.Dispose() }

# Prefer the host names App Service reports (newer apps can get unique default host names).
$siteProps = ((Invoke-LabArm -Method GET -Path "${siteBase}?api-version=$webApiVersion").Content | ConvertFrom-Json).properties
$scmHost = ($siteProps.hostNameSslStates | Where-Object { $_.hostType -eq "Repository" } | Select-Object -First 1).name
$scm = if ($scmHost) { "https://$scmHost" } else { "https://$webName.scm.azurewebsites.net" }

# Network calls to a brand-new site can fail briefly (DNS, TLS): treat them as "not yet", not fatal.
function Invoke-LabWeb([hashtable]$Params) {
    try { return Invoke-WebRequest @Params -SkipHttpErrorCheck }
    catch { Write-Host "[WAIT]  $($Params.Uri): $($_.Exception.Message)"; return $null }
}

try {
    $publish = $null
    for ($attempt = 1; $attempt -le 6; $attempt++) {
        Update-LabToken
        $publish = Invoke-LabWeb @{ Method = "POST"; Uri = "$scm/api/publish?type=zip&isAsync=true"; InFile = $zipPath
            ContentType = "application/zip"; Headers = @{ Authorization = "Bearer $(Get-PlainToken 'https://management.azure.com/')" }; TimeoutSec = 300 }
        if ($publish -and $publish.StatusCode -in @(200, 202)) { break }
        Start-Sleep -Seconds 20   # the SCM site can need a moment after the app is created
    }
    if (-not $publish -or $publish.StatusCode -notin @(200, 202)) { throw "Publishing the console failed, HTTP $($publish.StatusCode): $($publish.Content)" }
} finally {
    Remove-Item $zipPath -Force -ErrorAction SilentlyContinue
}

# Wait for the build (Oryx installs the Python packages; several minutes on B1).
$deadline = (Get-Date).AddMinutes(25)
do {
    Start-Sleep -Seconds 20
    Update-LabToken
    $dep = Invoke-LabWeb @{ Uri = "$scm/api/deployments/latest"; Headers = @{ Authorization = "Bearer $(Get-PlainToken 'https://management.azure.com/')" }; TimeoutSec = 60 }
    $depState = if ($dep -and $dep.StatusCode -eq 200) { ($dep.Content | ConvertFrom-Json) } else { $null }
} while ((-not $depState -or $depState.status -notin @(3, 4)) -and (Get-Date) -lt $deadline)
if (-not $depState -or $depState.status -ne 4) { throw "Building the console did not succeed: $($dep.Content)" }
# On a re-run the site is already running the previous build: restart it onto the new one.
Update-LabToken
Invoke-LabArm -Method POST -Path "$siteBase/restart?api-version=$webApiVersion" | Out-Null
Write-Host "[OK]    Console published."

# Health: the app is up AND its identity can call Microsoft-Decision-1.1 (role propagation can
# take several minutes).
$consoleUrl = $outputs['consoleUrl']
$deadline = (Get-Date).AddMinutes(15)
$health = $null
do {
    $health = Invoke-LabWeb @{ Uri = "$consoleUrl/api/health"; TimeoutSec = 120 }
    if ($health -and $health.StatusCode -eq 200 -and ($health.Content | ConvertFrom-Json).ok) { break }
    Start-Sleep -Seconds 20
    Update-LabToken
} while ((Get-Date) -lt $deadline)
if (-not ($health -and $health.StatusCode -eq 200 -and ($health.Content | ConvertFrom-Json).ok)) {
    throw "The console did not become healthy: HTTP $($health.StatusCode) $($health.Content)"
}
Write-Host "[OK]    Console healthy at $consoleUrl."
Write-Host "[OK]    Lab ready."

# ---------------------------------------------------------------------------
# 4. Dashboard credentials, only reached when everything above succeeded.
# ---------------------------------------------------------------------------
@{ HackboxCredential = @{ name = "ConsoleUrl";         value = $consoleUrl;       note = "Open this in your browser: the Launch Day console" } }
@{ HackboxCredential = @{ name = "AccessCode";         value = $accessCode;       note = "Enter it when the console asks" } }
@{ HackboxCredential = @{ name = "DecisionEndpoint";   value = $decisionEndpoint; note = "Build track: src/.env DECISION_ENDPOINT (Microsoft-Decision-1.1)" } }
@{ HackboxCredential = @{ name = "OpenAIEndpoint";     value = $openaiEndpoint;   note = "Build track: src/.env OPENAI_ENDPOINT (gpt-6-luna)" } }
@{ HackboxCredential = @{ name = "DecisionCapacity";   value = "$decisionCapacity"; note = "Build track: src/.env DECISION_CAPACITY" } }
@{ HackboxCredential = @{ name = "LunaCapacity";       value = "$lunaCapacity";   note = "Build track: src/.env LUNA_CAPACITY" } }
@{ HackboxCredential = @{ name = "FoundryProjectEndpoint"; value = $outputs['projectEndpoint']; note = "Optional: src/.env PROJECT_ENDPOINT" } }
@{ HackboxCredential = @{ name = "ResourceGroupName";  value = $ResourceGroupName; note = "Where your Foundry resource and console live" } }
if ($cloudShellReady) {
    @{ HackboxCredential = @{ name = "CloudShellStorage"; value = $storageName; note = "Build track: Cloud Shell > Mount storage account > Select existing; file share 'cloudshell'" } }
}
