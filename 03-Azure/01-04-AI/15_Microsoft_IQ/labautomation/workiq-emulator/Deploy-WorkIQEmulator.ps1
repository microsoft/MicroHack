#Requires -Version 7.2
<#
.SYNOPSIS
    Deploys the Work IQ emulator to Azure Functions Flex Consumption (Python 3.12).

.DESCRIPTION
    Dot-source this file, then call Deploy-WorkIQEmulator. It uses only Az PowerShell
    (Invoke-AzRestMethod and Get-AzAccessToken) against the current Az context. It never
    calls Connect-AzAccount, Set-AzContext, az login or az account set.

    Steps (all idempotent; each one reads first and writes only what is missing or different):
      1. Tag the resource group with SecurityControl=Ignore (creates the group if missing).
      2. Storage account for deployment packages and AzureWebJobsStorage. Shared key access
         is disabled; the function app uses its system-assigned identity.
      3. Flex Consumption plan (FC1) and function app (python 3.12, 2048 MB, max 1 instance).
         The app is only updated when its 'workiq-config' tag or its app settings differ, as an
         update restarts it and resets the in-memory story.
      4. Role assignments: Storage Blob Data Owner on the storage account, and optionally
         Cognitive Services OpenAI User on the Foundry account (for ask) and Foundry User on the
         Kolvo project (for the procurement board's Run 02:13 button).
      5. Zip the emulator (without tests, .venv, caches) and publish it with remote build
         through the Flex "one deploy" endpoint. Poll until the deployment succeeds. Skipped
         when the site's 'workiq-package' tag matches the package content and /healthz answers.
      6. Probe https://<host>/healthz until it returns 200.

.EXAMPLE
    . ./Deploy-WorkIQEmulator.ps1
    $result = Deploy-WorkIQEmulator -SubscriptionId $sub -ResourceGroupName rg-lab01 -Location swedencentral `
        -Name func-workiq-lab01 -Keys @{ alex = $alexKey; sam = $samKey } -AdminKey $adminKey `
        -KolvoProjectEndpoint 'https://<account>.services.ai.azure.com/api/projects/kolvo' `
        -KolvoProjectResourceId $kolvoProjectId -Tags @{ project = 'microhack' }
    $result.McpEndpoint; $result.ViewerUrl; $result.BoardUrl
#>

Set-StrictMode -Version Latest

$script:WorkIQEmulatorRoot = $PSScriptRoot
$script:WorkIQRoleStorageBlobDataOwner = 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b'
$script:WorkIQRoleOpenAIUser = '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd'
$script:WorkIQRoleFoundryUser = '53ca6127-db72-4b80-b1b0-d745d6d5456d'
$script:WorkIQPackageExclude = @('.venv', '__pycache__', '.pytest_cache', 'tests', 'scripts', '.vscode', '.git')
$script:WorkIQFileExclude = @('*.pyc', '*.zip', 'local.settings.json', 'requirements-dev.txt', 'Deploy-WorkIQEmulator.ps1', 'README.md', '.gitignore')

function Invoke-WorkIQArm {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('GET', 'PUT', 'PATCH', 'POST', 'DELETE')][string]$Method,
        [Parameter(Mandatory)][string]$Path,
        [object]$Body,
        [int[]]$AllowStatus = @()
    )
    $params = @{ Method = $Method; Path = $Path }
    if ($null -ne $Body) { $params.Payload = ($Body | ConvertTo-Json -Depth 30 -Compress) }
    $resp = Invoke-AzRestMethod @params
    $code = [int]$resp.StatusCode
    if (($code -lt 200 -or $code -ge 300) -and ($AllowStatus -notcontains $code)) {
        $detail = $resp.Content
        if ($detail -and $detail.Length -gt 1500) { $detail = $detail.Substring(0, 1500) }
        $cleanPath = $Path -replace '\?.*$', ''
        throw "ARM $Method $cleanPath failed with HTTP $code. $detail"
    }
    [pscustomobject]@{
        StatusCode = $code
        Json       = if ($resp.Content) { try { $resp.Content | ConvertFrom-Json -Depth 50 } catch { $null } } else { $null }
    }
}

function Wait-WorkIQProvisioned {
    param([Parameter(Mandatory)][string]$Path, [int]$TimeoutSeconds = 300)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        $r = Invoke-WorkIQArm -Method GET -Path $Path -AllowStatus 404
        $state = $null
        if ($r.StatusCode -eq 200 -and $r.Json -and $r.Json.PSObject.Properties['properties']) {
            # Some resource types (for example Microsoft.Web/sites) do not report provisioningState.
            if (-not $r.Json.properties.PSObject.Properties['provisioningState']) { return $r.Json }
            $state = $r.Json.properties.provisioningState
        }
        if ($state -eq 'Succeeded') { return $r.Json }
        if ($state -in @('Failed', 'Canceled')) { throw "Provisioning of $($Path -replace '\?.*$','') ended in state $state." }
        if ((Get-Date) -gt $deadline) { throw "Timed out waiting for $($Path -replace '\?.*$','') to provision (last state: $state)." }
        Start-Sleep -Seconds 5
    }
}

function Get-WorkIQBearerToken {
    $tok = Get-AzAccessToken -ResourceUrl 'https://management.azure.com/' -WarningAction SilentlyContinue
    if ($tok.Token -is [System.Security.SecureString]) {
        return [System.Net.NetworkCredential]::new('', $tok.Token).Password
    }
    return [string]$tok.Token
}

function Get-WorkIQStableGuid {
    param([Parameter(Mandatory)][string]$Seed)
    $bytes = [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($Seed))
    return ([guid]::new([byte[]]$bytes[0..15])).ToString()
}

function New-WorkIQRoleAssignment {
    param(
        [Parameter(Mandatory)][string]$SubscriptionId,
        [Parameter(Mandatory)][string]$Scope,
        [Parameter(Mandatory)][string]$RoleDefinitionId,
        [Parameter(Mandatory)][string]$PrincipalId
    )
    $name = Get-WorkIQStableGuid "$Scope|$RoleDefinitionId|$PrincipalId"
    $body = @{
        properties = @{
            roleDefinitionId = "/subscriptions/$SubscriptionId/providers/Microsoft.Authorization/roleDefinitions/$RoleDefinitionId"
            principalId      = $PrincipalId
            principalType    = 'ServicePrincipal'
        }
    }
    $path = "$Scope/providers/Microsoft.Authorization/roleAssignments/$($name)?api-version=2022-04-01"
    if ((Invoke-WorkIQArm -Method GET -Path $path -AllowStatus 404).StatusCode -eq 200) { return }
    # A new managed identity can take a short while to replicate; retry PrincipalNotFound.
    for ($i = 1; $i -le 10; $i++) {
        $resp = Invoke-AzRestMethod -Method PUT -Path $path -Payload ($body | ConvertTo-Json -Depth 5 -Compress)
        $code = [int]$resp.StatusCode
        if ($code -in 200, 201) { return }
        if ($code -eq 409 -and $resp.Content -match 'RoleAssignmentExists') { return }
        if ($code -eq 400 -and $resp.Content -match 'PrincipalNotFound' -and $i -lt 10) { Start-Sleep -Seconds 10; continue }
        throw "Role assignment $RoleDefinitionId on $Scope failed with HTTP $code. $($resp.Content)"
    }
}

function Get-WorkIQPackageFiles {
    param([Parameter(Mandatory)][string]$SourceDir)
    $root = (Resolve-Path $SourceDir).Path.TrimEnd('\', '/')
    Get-ChildItem -Path $root -Recurse -File -Force | ForEach-Object {
        $rel = $_.FullName.Substring($root.Length + 1)
        $parts = $rel -split '[\\/]'
        if ($parts | Where-Object { $script:WorkIQPackageExclude -contains $_ }) { return }
        foreach ($pattern in $script:WorkIQFileExclude) { if ($_.Name -like $pattern) { return } }
        # Zip entries must use forward slashes for the Linux remote build.
        [pscustomobject]@{ FullName = $_.FullName; Entry = ($parts -join '/') }
    }
}

function New-WorkIQPackage {
    param([Parameter(Mandatory)][string]$SourceDir, [Parameter(Mandatory)][string]$ZipPath)
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    if (Test-Path $ZipPath) { Remove-Item $ZipPath -Force }
    $zip = [System.IO.Compression.ZipFile]::Open($ZipPath, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        Get-WorkIQPackageFiles -SourceDir $SourceDir | ForEach-Object {
            [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $_.FullName, $_.Entry, [System.IO.Compression.CompressionLevel]::Optimal)
        }
    }
    finally { $zip.Dispose() }
    return $ZipPath
}

function Get-WorkIQHash {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $bytes = [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($Text))
    return ([Convert]::ToHexString($bytes)).Substring(0, 32).ToLowerInvariant()
}

# Fingerprint of the package content (entry names and file hashes, not zip timestamps).
function Get-WorkIQPackageHash {
    param([Parameter(Mandatory)][string]$SourceDir)
    $lines = @(Get-WorkIQPackageFiles -SourceDir $SourceDir | Sort-Object Entry | ForEach-Object {
        "$($_.Entry):$((Get-FileHash -Algorithm SHA256 -LiteralPath $_.FullName).Hash)"
    })
    return Get-WorkIQHash ($lines -join "`n")
}

# Hashtables enumerate in a different order in each process: sort keys so equal bodies hash equally.
function ConvertTo-WorkIQCanonical {
    param($Value)
    if ($Value -is [System.Collections.IDictionary]) {
        $ordered = [ordered]@{}
        foreach ($k in @($Value.Keys | Sort-Object)) { $ordered[[string]$k] = ConvertTo-WorkIQCanonical $Value[$k] }
        return $ordered
    }
    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
        return , @($Value | ForEach-Object { ConvertTo-WorkIQCanonical $_ })
    }
    return $Value
}

# Value of a tag on an ARM resource read through Invoke-WorkIQArm, or $null (strict mode safe).
function Get-WorkIQTag {
    param($Resource, [Parameter(Mandatory)][string]$Name)
    if (-not $Resource -or -not $Resource.PSObject.Properties['tags'] -or -not $Resource.tags) { return $null }
    $tag = $Resource.tags.PSObject.Properties[$Name]
    if ($tag) { return [string]$tag.Value }
    return $null
}

function ConvertTo-WorkIQAppSettings {
    param([hashtable]$Settings)
    return @($Settings.GetEnumerator() | Sort-Object Name | ForEach-Object { @{ name = $_.Name; value = [string]$_.Value } })
}

function Deploy-WorkIQEmulator {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SubscriptionId,
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [Parameter(Mandatory)][string]$Location,
        [Parameter(Mandatory)][ValidatePattern('^[a-z0-9][a-z0-9-]{1,40}[a-z0-9]$')][string]$Name,
        [string]$AppInsightsConnectionString = '',
        [string]$FoundryOpenAIEndpoint = '',
        [string]$FoundryChatDeployment = '',
        [string]$FoundryAccountResourceId = '',
        [Parameter(Mandatory)][hashtable]$Keys,
        [Parameter(Mandatory)][string]$AdminKey,
        [hashtable]$Tags = @{},
        [int]$DeployTimeoutSeconds = 600,
        [ValidatePattern('^[a-z][a-z0-9-]{0,40}$')][string]$Seed = 'strandvik',
        [bool]$AutoSam = $false,
        [string]$KolvoProjectEndpoint = '',
        [string]$MariaAgentName = 'maria-procurement',
        [string]$KolvoProjectResourceId = '',
        [hashtable]$ExtraAppSettings = @{}
    )
    $ErrorActionPreference = 'Stop'
    $rgPath = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName"
    $allTags = @{}
    foreach ($k in $Tags.Keys) { $allTags[$k] = [string]$Tags[$k] }
    $allTags['SecurityControl'] = 'Ignore'

    # -- validate secrets (never printed) ---------------------------------------
    if ($AdminKey.Length -lt 16) { throw 'AdminKey must be at least 16 characters.' }
    $appSettings = @{}
    foreach ($persona in $Keys.Keys) {
        if ($persona -notmatch '^[a-z][a-z0-9-]{1,30}$') { throw "Invalid persona id '$persona'." }
        $value = [string]$Keys[$persona]
        if ($value.Length -lt 16) { throw "The key for persona '$persona' must be at least 16 characters." }
        $appSettings['WORKIQ_KEY_' + $persona.ToUpperInvariant().Replace('-', '_')] = $value
    }
    if ($appSettings.Count -eq 0) { throw 'Keys must contain at least one persona key.' }

    # -- 1. resource group --------------------------------------------------------
    Write-Verbose "Resource group $ResourceGroupName"
    $rg = Invoke-WorkIQArm -Method GET -Path "$($rgPath)?api-version=2021-04-01" -AllowStatus 404
    if ($rg.StatusCode -eq 404) {
        Invoke-WorkIQArm -Method PUT -Path "$($rgPath)?api-version=2021-04-01" -Body @{ location = $Location; tags = $allTags } | Out-Null
    }
    else {
        Invoke-WorkIQArm -Method PATCH -Path "$rgPath/providers/Microsoft.Resources/tags/default?api-version=2021-04-01" -Body @{ operation = 'Merge'; properties = @{ tags = @{ SecurityControl = 'Ignore' } } } | Out-Null
    }

    # -- 2. storage account -------------------------------------------------------
    $clean = ($Name -replace '[^a-z0-9]', '')
    $suffix = (Get-WorkIQStableGuid "$SubscriptionId|$ResourceGroupName|$Name").Replace('-', '').Substring(0, 6)
    $storageName = ('stwiq' + $clean)
    if ($storageName.Length -gt 18) { $storageName = $storageName.Substring(0, 18) }
    $storageName = $storageName + $suffix
    $storagePath = "$rgPath/providers/Microsoft.Storage/storageAccounts/$storageName"
    Write-Verbose "Storage account $storageName"
    $existingStorage = Invoke-WorkIQArm -Method GET -Path "$($storagePath)?api-version=2023-05-01" -AllowStatus 404
    $storageProps = if ($existingStorage.StatusCode -eq 200) { $existingStorage.Json.properties } else { $null }
    $storageOk = $storageProps -and $storageProps.provisioningState -eq 'Succeeded' -and
        $storageProps.PSObject.Properties['publicNetworkAccess'] -and $storageProps.publicNetworkAccess -eq 'Enabled'
    if (-not $storageOk) {
        Invoke-WorkIQArm -Method PUT -Path "$($storagePath)?api-version=2023-05-01" -Body @{
            location   = $Location
            kind       = 'StorageV2'
            sku        = @{ name = 'Standard_LRS' }
            tags       = $allTags
            properties = @{
                allowSharedKeyAccess     = $false
                allowBlobPublicAccess    = $false
                publicNetworkAccess      = 'Enabled'
                minimumTlsVersion        = 'TLS1_2'
                supportsHttpsTrafficOnly = $true
                networkAcls              = @{ defaultAction = 'Allow'; bypass = 'AzureServices' }
            }
        } | Out-Null
    }
    Wait-WorkIQProvisioned -Path "$($storagePath)?api-version=2023-05-01" | Out-Null
    $container = 'app-package-' + $clean
    if ($container.Length -gt 63) { $container = $container.Substring(0, 63) }
    $container = $container.TrimEnd('-')
    $containerPath = "$storagePath/blobServices/default/containers/$($container)?api-version=2023-05-01"
    if ((Invoke-WorkIQArm -Method GET -Path $containerPath -AllowStatus 404).StatusCode -eq 404) {
        Invoke-WorkIQArm -Method PUT -Path $containerPath -Body @{ properties = @{ publicAccess = 'None' } } | Out-Null
    }

    # -- 3. plan and function app -------------------------------------------------
    $planName = "plan-$Name"
    $planPath = "$rgPath/providers/Microsoft.Web/serverfarms/$planName"
    Write-Verbose "Flex Consumption plan $planName"
    if ((Invoke-WorkIQArm -Method GET -Path "$($planPath)?api-version=2024-04-01" -AllowStatus 404).StatusCode -eq 404) {
        Invoke-WorkIQArm -Method PUT -Path "$($planPath)?api-version=2024-04-01" -Body @{
            location   = $Location
            kind       = 'functionapp'
            sku        = @{ name = 'FC1'; tier = 'FlexConsumption' }
            tags       = $allTags
            properties = @{ reserved = $true }
        } | Out-Null
    }
    Wait-WorkIQProvisioned -Path "$($planPath)?api-version=2024-04-01" | Out-Null

    # Derived from the admin key so a redeploy keeps viewer sessions valid.
    $hmac = [System.Security.Cryptography.HMACSHA256]::new([Text.Encoding]::UTF8.GetBytes($AdminKey))
    $sessionBytes = $hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes('workiq-viewer-session'))
    $hmac.Dispose()
    $appSettings['WORKIQ_ADMIN_KEY'] = $AdminKey
    $appSettings['WORKIQ_SESSION_SECRET'] = [Convert]::ToBase64String($sessionBytes)
    $appSettings['AzureWebJobsStorage__accountName'] = $storageName
    if ($AppInsightsConnectionString) { $appSettings['APPLICATIONINSIGHTS_CONNECTION_STRING'] = $AppInsightsConnectionString }
    if ($FoundryOpenAIEndpoint) { $appSettings['FOUNDRY_OPENAI_ENDPOINT'] = $FoundryOpenAIEndpoint }
    if ($FoundryChatDeployment) { $appSettings['FOUNDRY_CHAT_DEPLOYMENT'] = $FoundryChatDeployment }
    $appSettings['WORKIQ_SEED'] = $Seed
    $appSettings['WORKIQ_AUTO_SAM'] = if ($AutoSam) { 'true' } else { 'false' }
    $appSettings['MARIA_AGENT_NAME'] = $MariaAgentName
    if ($KolvoProjectEndpoint) { $appSettings['KOLVO_PROJECT_ENDPOINT'] = $KolvoProjectEndpoint.TrimEnd('/') }
    # Behind the Functions front end the app sees http; links, cookies and the Origin check need the public https URL.
    $appSettings['WORKIQ_PUBLIC_BASE_URL'] = "https://$Name.azurewebsites.net"
    foreach ($k in $ExtraAppSettings.Keys) { $appSettings[[string]$k] = [string]$ExtraAppSettings[$k] }

    $sitePath = "$rgPath/providers/Microsoft.Web/sites/$Name"
    Write-Verbose "Function app $Name"
    $siteBody = @{
        location   = $Location
        kind       = 'functionapp,linux'
        tags       = $allTags
        identity   = @{ type = 'SystemAssigned' }
        properties = @{
            serverFarmId      = $planPath
            httpsOnly         = $true
            siteConfig        = @{
                appSettings     = ConvertTo-WorkIQAppSettings $appSettings
                minTlsVersion   = '1.2'
                ftpsState       = 'Disabled'
                http20Enabled   = $true
                cors            = @{ allowedOrigins = @() }
            }
            functionAppConfig = @{
                deployment          = @{
                    storage = @{
                        type           = 'blobContainer'
                        value          = "https://$storageName.blob.core.windows.net/$container"
                        authentication = @{ type = 'SystemAssignedIdentity' }
                    }
                }
                runtime             = @{ name = 'python'; version = '3.12' }
                # Python defaults to 1 concurrent request per instance. With a single instance that
                # makes requests queue behind each other; the ASGI app handles concurrency itself.
                # State is in memory: one always-ready instance stops scale to zero from wiping the story.
                scaleAndConcurrency = @{
                    alwaysReady          = @(@{ name = 'http'; instanceCount = 1 })
                    maximumInstanceCount = 1
                    instanceMemoryMB     = 2048
                    triggers             = @{ http = @{ perInstanceConcurrency = 16 } }
                }
            }
        }
    }
    # A re-run leaves a working emulator alone: a site PUT or a new package restarts the app,
    # and its story state lives in memory. Tags on the site record what was last applied.
    $configHash = Get-WorkIQHash (ConvertTo-WorkIQCanonical $siteBody | ConvertTo-Json -Depth 30 -Compress)
    $existingSite = Invoke-WorkIQArm -Method GET -Path "$($sitePath)?api-version=2024-04-01" -AllowStatus 404
    $priorSite = if ($existingSite.StatusCode -eq 200) { $existingSite.Json } else { $null }
    $siteCurrent = $false
    if ((Get-WorkIQTag $priorSite 'workiq-config') -eq $configHash) {
        $current = (Invoke-WorkIQArm -Method POST -Path "$sitePath/config/appsettings/list?api-version=2024-04-01").Json.properties
        $siteCurrent = $true
        foreach ($k in $appSettings.Keys) {
            if (-not $current.PSObject.Properties[$k] -or [string]$current.$k -ne [string]$appSettings[$k]) { $siteCurrent = $false; break }
        }
    }
    if ($siteCurrent) {
        Write-Verbose "Function app $Name is already configured; not updating it"
    }
    else {
        $siteTags = @{}
        foreach ($k in $allTags.Keys) { $siteTags[$k] = $allTags[$k] }
        $siteTags['workiq-config'] = $configHash
        $priorPackage = Get-WorkIQTag $priorSite 'workiq-package'
        if ($priorPackage) { $siteTags['workiq-package'] = $priorPackage }
        $siteBody.tags = $siteTags
        Invoke-WorkIQArm -Method PUT -Path "$($sitePath)?api-version=2024-04-01" -Body $siteBody | Out-Null
    }
    $site = Wait-WorkIQProvisioned -Path "$($sitePath)?api-version=2024-04-01"
    $principalId = $site.identity.principalId
    if (-not $principalId) { throw "Function app $Name has no system-assigned identity." }

    # Basic auth publishing is not needed; deployments use Entra tokens.
    foreach ($kind in 'scm', 'ftp') {
        $policyPath = "$sitePath/basicPublishingCredentialsPolicies/$($kind)?api-version=2024-04-01"
        $policy = Invoke-WorkIQArm -Method GET -Path $policyPath -AllowStatus 404
        if ($policy.StatusCode -eq 200 -and $policy.Json.properties.allow -eq $false) { continue }
        Invoke-WorkIQArm -Method PUT -Path $policyPath -Body @{ properties = @{ allow = $false } } | Out-Null
    }

    # -- 4. role assignments ------------------------------------------------------
    Write-Verbose 'Role assignments'
    New-WorkIQRoleAssignment -SubscriptionId $SubscriptionId -Scope $storagePath -RoleDefinitionId $script:WorkIQRoleStorageBlobDataOwner -PrincipalId $principalId
    if ($FoundryAccountResourceId) {
        $foundrySub = ($FoundryAccountResourceId -split '/')[2]
        New-WorkIQRoleAssignment -SubscriptionId $foundrySub -Scope $FoundryAccountResourceId.TrimEnd('/') -RoleDefinitionId $script:WorkIQRoleOpenAIUser -PrincipalId $principalId
    }
    if ($KolvoProjectResourceId) {
        # Lets the board call Maria's agent through the Responses API with the app's managed identity.
        $kolvoSub = ($KolvoProjectResourceId -split '/')[2]
        New-WorkIQRoleAssignment -SubscriptionId $kolvoSub -Scope $KolvoProjectResourceId.TrimEnd('/') -RoleDefinitionId $script:WorkIQRoleFoundryUser -PrincipalId $principalId
    }

    # -- 5. package and one deploy ------------------------------------------------
    $hostName = $site.properties.defaultHostName
    $scmHost = @($site.properties.hostNameSslStates | Where-Object { $_.hostType -eq 'Repository' } | Select-Object -ExpandProperty name -First 1)
    $scmHost = if ($scmHost) { $scmHost[0] } else { "$Name.scm.azurewebsites.net" }
    $packageHash = Get-WorkIQPackageHash -SourceDir $script:WorkIQEmulatorRoot
    $packageCurrent = $false
    if ((Get-WorkIQTag $site 'workiq-package') -eq $packageHash) {
        try { $packageCurrent = [int](Invoke-WebRequest -Uri "https://$hostName/healthz" -SkipHttpErrorCheck -TimeoutSec 60).StatusCode -eq 200 }
        catch { $packageCurrent = $false }
    }
    if ($packageCurrent) {
        Write-Verbose "Package $packageHash is already deployed and healthy; not publishing it again"
    }
    else {
        # Build the package in the system temp folder: the lab platform mounts the hack content read-only.
        $zipPath = Join-Path ([System.IO.Path]::GetTempPath()) "workiq-emulator-$([guid]::NewGuid().ToString('N')).zip"
        try {
            New-WorkIQPackage -SourceDir $script:WorkIQEmulatorRoot -ZipPath $zipPath | Out-Null
            $bytes = [System.IO.File]::ReadAllBytes($zipPath)
            Write-Verbose "Publishing $($bytes.Length) bytes to $scmHost"
            $publishUri = "https://$scmHost/api/publish?RemoteBuild=true&Deployer=microhack"
            $deploymentId = $null
            $locationHeader = $null
            # The storage role assignment can take a few minutes to apply; retry the upload.
            for ($attempt = 1; $attempt -le 8; $attempt++) {
                $headers = @{ Authorization = "Bearer $(Get-WorkIQBearerToken)" }
                try {
                    $resp = Invoke-WebRequest -Uri $publishUri -Method POST -Headers $headers -ContentType 'application/zip' -Body $bytes -SkipHttpErrorCheck -TimeoutSec 300
                }
                catch {
                    $resp = $null
                    $err = $_.Exception.Message
                }
                $code = if ($resp) { [int]$resp.StatusCode } else { 0 }
                if ($code -ge 200 -and $code -lt 300) {
                    $content = if ($resp.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($resp.Content) } else { [string]$resp.Content }
                    if ($content -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') { $deploymentId = $Matches[1] }
                    if ($resp.Headers['Location']) { $locationHeader = @($resp.Headers['Location'])[0] }
                    break
                }
                if ($attempt -eq 8) {
                    $detail = if ($resp) { [string]$resp.Content } else { $err }
                    throw "Publish to $scmHost failed with HTTP $code after $attempt attempts. $detail"
                }
                Write-Verbose "Publish attempt $attempt returned HTTP $code; retrying in 30 seconds"
                Start-Sleep -Seconds 30
            }

            $statusUri = if ($deploymentId) { "https://$scmHost/api/deployments/$deploymentId" } elseif ($locationHeader) { $locationHeader } else { "https://$scmHost/api/deployments/latest" }
            $deadline = (Get-Date).AddSeconds($DeployTimeoutSeconds)
            while ($true) {
                Start-Sleep -Seconds 10
                if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
                $headers = @{ Authorization = "Bearer $(Get-WorkIQBearerToken)" }
                $s = Invoke-WebRequest -Uri $statusUri -Headers $headers -SkipHttpErrorCheck -TimeoutSec 60
                $code = [int]$s.StatusCode
                $info = $null
                if ($s.Content) { try { $info = $s.Content | ConvertFrom-Json -Depth 20 } catch { $info = $null } }
                $status = if ($info -and $info.PSObject.Properties['status']) { $info.status } else { $null }
                $statusText = if ($info -and $info.PSObject.Properties['status_text']) { $info.status_text } else { '' }
                $complete = if ($info -and $info.PSObject.Properties['complete']) { [bool]$info.complete } else { $false }
                Write-Verbose "Deployment status HTTP $code status=$status $statusText"
                if ($code -eq 200 -and ($status -eq 4 -or "$status" -eq 'Success' -or ($complete -and $status -ne 3))) { break }
                if ($status -eq 3 -or "$status" -eq 'Failed' -or ($code -ge 400 -and $code -ne 404)) {
                    throw "Deployment to $Name failed (HTTP $code, status $status). $statusText Check https://$scmHost/api/deployments/$deploymentId/log"
                }
                if ((Get-Date) -gt $deadline) { throw "Timed out after $DeployTimeoutSeconds seconds waiting for the deployment to $Name." }
            }
        }
        finally {
            if (Test-Path $zipPath) { Remove-Item $zipPath -Force -ErrorAction SilentlyContinue }
        }
        Invoke-WorkIQArm -Method PATCH -Path "$sitePath/providers/Microsoft.Resources/tags/default?api-version=2021-04-01" `
            -Body @{ operation = 'Merge'; properties = @{ tags = @{ 'workiq-package' = $packageHash } } } | Out-Null
    }

    # -- 6. health probe ----------------------------------------------------------
    $healthUri = "https://$hostName/healthz"
    $deadline = (Get-Date).AddSeconds(300)
    while ($true) {
        try {
            $h = Invoke-WebRequest -Uri $healthUri -SkipHttpErrorCheck -TimeoutSec 60
            if ([int]$h.StatusCode -eq 200) { break }
            $last = "HTTP $([int]$h.StatusCode)"
        }
        catch { $last = $_.Exception.Message }
        if ((Get-Date) -gt $deadline) { throw "Health probe $healthUri did not return 200 within 5 minutes (last: $last)." }
        Start-Sleep -Seconds 10
    }

    [pscustomobject]@{
        McpEndpoint     = "https://$hostName/mcp"
        ViewerUrl       = "https://$hostName/viewer"
        BoardUrl        = "https://$hostName/board"
        FunctionAppName = $Name
        PrincipalId     = $principalId
    }
}
