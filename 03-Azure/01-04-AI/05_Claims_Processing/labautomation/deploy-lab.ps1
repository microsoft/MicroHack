# Copyright (c) Microsoft Corporation.
# SPDX-License-Identifier: MIT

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

# Get the script directory.
$scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Definition
# On the platform only labautomation is staged next to this script (as lab/); the rest of the hack sits under
# solutions/ and challenges/. Locally it is the parent folder. Find whichever holds the hack's 'data' folder.
$hackRoot = @((Split-Path -Parent $scriptPath), (Join-Path (Split-Path -Parent $scriptPath) 'solutions'), (Join-Path (Split-Path -Parent $scriptPath) 'challenges')) |
    Where-Object { Test-Path (Join-Path $_ 'data') } | Select-Object -First 1
if (-not $hackRoot) { throw "Could not find the hack's 'data' folder next to '$scriptPath' or under solutions/ or challenges/." }
$effectiveAllowedEntraUserIds = @(
    $AllowedEntraUserIds |
    Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
    ForEach-Object { $_.Trim() } |
    Sort-Object -Unique
)

if ($effectiveAllowedEntraUserIds.Count -eq 0) {
    Write-Host "[ERROR] AllowedEntraUserIds must contain at least one participant Microsoft Entra object ID." -ForegroundColor Red
    Write-Host "The lab cannot be deployed without granting the participant the Foundry User role." -ForegroundColor Red
    exit 1
}

foreach ($entraUserId in $effectiveAllowedEntraUserIds) {
    $parsedEntraUserId = [guid]::Empty
    if (-not [guid]::TryParse($entraUserId, [ref]$parsedEntraUserId)) {
        Write-Host "[ERROR] AllowedEntraUserIds contains an invalid Microsoft Entra object ID: '$entraUserId'" -ForegroundColor Red
        exit 1
    }
}

function Publish-HackboxCredential {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,

        [Parameter(Mandatory = $true)]
        [string]$Value,

        [Parameter(Mandatory = $true)]
        [string]$Note
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return
    }

    @{
        HackboxCredential = @{
            name = $Name
            value = $Value
            note = $Note
        }
    }
}

# Regions in priority order. The platform passes the list from lab-defaults.json;
# a direct run falls back to that file. Each region is checked below for the
# gpt-5.4 and mistral-document-ai-2512 models, their quota and Azure AI Search.
$labDefaults = Get-Content (Join-Path $scriptPath 'lab-defaults.json') -Raw | ConvertFrom-Json
$candidateRegions = @($PreferredLocation | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
if ($candidateRegions.Count -eq 0) {
    $candidateRegions = @($labDefaults.preferredLocation -split ',' | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
}

Write-Host "Claims Processing Hackathon - Lab Deployment" -ForegroundColor Cyan
Write-Host "DeploymentType: $DeploymentType" -ForegroundColor Yellow
Write-Host "Subscription ID: $SubscriptionId" -ForegroundColor Yellow
Write-Host "Preferred locations: $($candidateRegions -join ', ')" -ForegroundColor Yellow
Write-Host "ResourceGroupName: $ResourceGroupName" -ForegroundColor Yellow
Write-Host ""

# Ensure all resource providers required by the lab are registered.
$requiredResourceProviders = @(
    'Microsoft.ApiManagement'
    'Microsoft.DocumentDB'
    'Microsoft.Search'
    'Microsoft.AlertsManagement'
)

foreach ($providerNamespace in $requiredResourceProviders) {
    $provider = Get-AzResourceProvider -ProviderNamespace $providerNamespace -ErrorAction Stop
    if ($provider.RegistrationState -eq 'Registered') {
        continue
    }

    Write-Host "Registering resource provider: $providerNamespace" -ForegroundColor Yellow
    try {
        Register-AzResourceProvider -ProviderNamespace $providerNamespace -ErrorAction Stop | Out-Null

        $registrationAttempts = 0
        do {
            Start-Sleep -Seconds 2
            Update-MhhToken | Out-Null
            $provider = Get-AzResourceProvider -ProviderNamespace $providerNamespace -ErrorAction Stop
            $registrationAttempts++
        } while ($provider.RegistrationState -ne 'Registered' -and $registrationAttempts -lt 30)

        if ($provider.RegistrationState -ne 'Registered') {
            throw "Registration did not complete within 60 seconds."
        }
    }
    catch {
        Write-Host "[ERROR] Could not register resource provider '$providerNamespace': $_" -ForegroundColor Red
        Write-Host "Ask a subscription Owner or Contributor with the Microsoft.Resources/subscriptions/providers/register/action permission to register it." -ForegroundColor Red
        exit 1
    }
}

# Determine effective resource group name.
$effectiveResourceGroup = $ResourceGroupName
if ($DeploymentType -eq 'subscription') {
    # Invoke-MhhDeploymentWithRegionFallback creates the group in the region it chooses.
    $stableHash = Get-MhhStableHash $effectiveAllowedEntraUserIds -Length 24
    $effectiveResourceGroup = "lab-$stableHash"
}

# Template file path.
$templateFile = Join-Path $scriptPath "azuredeploy.json"
if (-not (Test-Path $templateFile)) {
    Write-Host "[ERROR] Template file not found at $templateFile" -ForegroundColor Red
    exit 1
}

function Get-ArmJson([string]$Path) {
    $response = Invoke-AzRestMethod -Method GET -Path $Path
    if ($response.StatusCode -eq 200) { return $response.Content | ConvertFrom-Json }
    return $null
}

# Model deployments in azuredeploy.json. gpt-5.4 is in thousands of tokens per minute,
# mistral-document-ai-2512 in capacity units. Each lab gets fixed capacity tiers rather than a
# share of the live free quota: labs deploy in parallel, so a free-quota reading is out of date
# by the time it is used. The tiers are tried in order (the first tier is the target, the last
# the minimum the challenges work with); a region that cannot fit the last tier is skipped.
$models = @(
    @{ Parameter = 'gptCapacity'; Name = 'gpt-5.4'; Version = '2026-03-05'; Format = 'OpenAI'; Sku = 'GlobalStandard'; Tiers = @(200, 100, 50) }
    @{ Parameter = 'mistralCapacity'; Name = 'mistral-document-ai-2512'; Version = '1'; Format = 'Mistral AI'; Sku = 'GlobalStandard'; Tiers = @(8, 4, 2) }
)

# Regions where new Azure AI Search Basic services can be created right now. Search runs out
# of capacity in some regions, and smaller model tiers cannot fix that, so such a region is
# skipped before any deployment.
$searchOfferings = $null
try {
    $offeringsResponse = Invoke-AzRestMethod -Method POST -Path '/providers/Microsoft.Search/fetchOfferings?api-version=2026-09-01-preview' -Payload '{}'
    if ($offeringsResponse.StatusCode -eq 200) { $searchOfferings = ($offeringsResponse.Content | ConvertFrom-Json).regions }
} catch { }
if (-not $searchOfferings) { Write-Warning 'Could not read the Azure AI Search regional offerings; skipping that pre-check.' }

# Returns, for one region, the capacity tiers that currently fit, largest first. Nothing means
# the region is skipped. A model with fewer tiers keeps its last one.
$capacityVariations = {
    param($Location)
    Update-MhhToken | Out-Null
    if ($searchOfferings) {
        $offer = $searchOfferings | Where-Object { ([string]$_.regionName -replace ' ', '').ToLower() -eq $Location } | Select-Object -First 1
        if (-not $offer -or @($offer.skus | Where-Object { $_.sku.name -eq 'basic' }).Count -eq 0) {
            Write-Warning "Skipping region '$Location': no new Azure AI Search Basic services can be created there."
            return
        }
    }
    $basic = (Get-ArmJson "/subscriptions/$SubscriptionId/providers/Microsoft.Search/locations/$Location/usages?api-version=2025-05-01").value |
        Where-Object { $_.name.value -eq 'basic' } | Select-Object -First 1
    if ($basic -and [int]$basic.currentValue -ge [int]$basic.limit) {
        Write-Warning "Skipping region '$Location': the Search Basic quota is used up ($($basic.currentValue)/$($basic.limit))."
        return
    }
    $fits = @{}
    foreach ($model in $models) {
        $plan = Get-MhhFoundryModelCapacity -Location $Location -Model $model.Name -Version $model.Version -Sku $model.Sku `
            -ModelFormat $model.Format -Target $model.Tiers[0] -Minimum $model.Tiers[-1] -AccountKind AIServices
        if ($plan.Status -eq 'Blocked') {
            Write-Warning "Skipping region '$Location': $($model.Name): $($plan.Reason.Message)"
            return
        }
        # Unknown: quota could not be verified, so let the deployment try every tier.
        $fits[$model.Parameter] = if ($plan.Status -eq 'Fits') { [int]$plan.Capacity } else { $model.Tiers[0] }
    }
    $tierCount = ($models | ForEach-Object { $_.Tiers.Count } | Measure-Object -Maximum).Maximum
    for ($i = 0; $i -lt $tierCount; $i++) {
        $tier = @{}
        foreach ($model in $models) { $tier[$model.Parameter] = $model.Tiers[[Math]::Min($i, $model.Tiers.Count - 1)] }
        if (@($models | Where-Object { $tier[$_.Parameter] -gt $fits[$_.Parameter] }).Count -eq 0) { $tier }
    }
}

# One helper call for every preferred region. The stable -DeploymentName makes reruns safe: a
# lab that deployed returns its outputs without redeploying, and a failed or interrupted run
# retries in place first. The template takes its region from the resource group, so a region
# fallback really moves the lab.
Write-Host "Deploying infrastructure resources (regions: $($candidateRegions -join ', '))..." -ForegroundColor Yellow
Update-MhhToken | Out-Null
try {
    $result = Invoke-MhhDeploymentWithRegionFallback `
        -PreferredLocations      $candidateRegions `
        -ResourceGroupName       $effectiveResourceGroup `
        -RgOwnerEntraObjectIds   $effectiveAllowedEntraUserIds `
        -TemplateFile            $templateFile `
        -DeploymentName          'lab' `
        -TemplateParameterObject @{
            deployModelDeployments = $true
            allowedEntraUserIds    = $effectiveAllowedEntraUserIds
        } `
        -Variations              $capacityVariations `
        -VariationKeys           ($models | ForEach-Object { $_.Parameter })
}
catch {
    Write-Host "[ERROR] Deployment failed: $_" -ForegroundColor Red
    exit 1
}
Update-MhhToken | Out-Null
$deploymentOutputs = $result.Outputs
$effectiveLocation = $result.LocationUsed
Write-Host "Lab deployed in '$effectiveLocation' with gpt-5.4 $($result.Values.gptCapacity)K TPM, mistral-document-ai-2512 $($result.Values.mistralCapacity) units$(if ($result.Skipped) { ' (already deployed, nothing changed)' })." -ForegroundColor Green

# Confirm every participant received the Foundry data-plane role required by
# the agent SDK. Account scope is inherited by the project and covers the
# Microsoft.CognitiveServices/accounts/AIServices/agents actions.
$aiFoundryAccountName = $deploymentOutputs['aiFoundryHubName']
$aiFoundryAccountScope = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveResourceGroup/providers/Microsoft.CognitiveServices/accounts/$aiFoundryAccountName"
foreach ($entraUserId in $effectiveAllowedEntraUserIds) {
    $foundryUserAssignment = Get-AzRoleAssignment `
        -ObjectId $entraUserId `
        -RoleDefinitionName 'Foundry User' `
        -Scope $aiFoundryAccountScope `
        -ErrorAction SilentlyContinue

    if (-not $foundryUserAssignment) {
        Write-Host "Granting Foundry User to participant: $entraUserId" -ForegroundColor Yellow
        try {
            New-AzRoleAssignment `
                -ObjectId $entraUserId `
                -RoleDefinitionName 'Foundry User' `
                -Scope $aiFoundryAccountScope `
                -ErrorAction Stop | Out-Null
        }
        catch {
            # The template grants the same role; a grant that lands in between is fine.
            if ("$_" -notmatch 'RoleAssignmentExists|already exists') { throw }
        }
    }

    Write-Host "Verified Foundry User role for participant: $entraUserId" -ForegroundColor Green
}

Write-Host ""
Write-Host "Deployed Resources:" -ForegroundColor Cyan
$resources = Get-AzResource -ResourceGroupName $effectiveResourceGroup
foreach ($resource in $resources) {
    Write-Host "  - $($resource.ResourceType): $($resource.Name)" -ForegroundColor Green
}

Write-Host ""
Write-Host "Returning lab credentials to platform..." -ForegroundColor Yellow

Publish-HackboxCredential -Name "ResourceGroupName" -Value $effectiveResourceGroup -Note "Azure Resource Group containing all lab resources"
Publish-HackboxCredential -Name "DeploymentLocation" -Value $effectiveLocation -Note "Azure region where resources are deployed"
Publish-HackboxCredential -Name "AZURE_RESOURCE_GROUP" -Value $effectiveResourceGroup -Note "Resource group name for challenge scripts"

$storageAccounts = $resources | Where-Object { $_.ResourceType -eq 'Microsoft.Storage/storageAccounts' }
$searchServices = $resources | Where-Object { $_.ResourceType -eq 'Microsoft.Search/searchServices' }
$aiFoundry = $resources | Where-Object { $_.ResourceType -eq 'Microsoft.CognitiveServices/accounts' -and $_.Name -like '*aifoundry*' }
$projectResources = $resources | Where-Object { $_.ResourceType -eq 'Microsoft.CognitiveServices/accounts/projects' }

$storageAccountName = if ($storageAccounts) { $storageAccounts[0].Name } else { "" }
$searchServiceName = if ($searchServices) { $searchServices[0].Name } else { "" }
$aiFoundryName = if ($aiFoundry) { $aiFoundry[0].Name } else { "" }

$aiFoundryProjectName = if ($deploymentOutputs -and $deploymentOutputs.ContainsKey('aiFoundryProjectName')) {
    $deploymentOutputs['aiFoundryProjectName']
}
elseif ($projectResources) {
    ($projectResources[0].Name -split '/')[1]
}
else {
    ""
}

$searchIndexName = if ($deploymentOutputs -and $deploymentOutputs.ContainsKey('searchIndexName')) {
    $deploymentOutputs['searchIndexName']
}
else {
    "crash-statements"
}

$blobContainerName = if ($deploymentOutputs -and $deploymentOutputs.ContainsKey('blobContainerName')) {
    $deploymentOutputs['blobContainerName']
}
else {
    "claims-data"
}

$policiesContainerName = if ($deploymentOutputs -and $deploymentOutputs.ContainsKey('policiesContainerName')) {
    $deploymentOutputs['policiesContainerName']
}
else {
    "policies"
}

$storageAccountKey = ""
$storageConnectionString = ""
if ($storageAccountName) {
    $storageAccountKey = (Get-AzStorageAccountKey -ResourceGroupName $effectiveResourceGroup -Name $storageAccountName)[0].Value
    $storageConnectionString = "DefaultEndpointsProtocol=https;AccountName=$storageAccountName;AccountKey=$storageAccountKey;EndpointSuffix=core.windows.net"
}

$searchAdminKey = ""
if ($searchServiceName) {
    try {
        $searchKeysPath = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveResourceGroup/providers/Microsoft.Search/searchServices/$searchServiceName/listAdminKeys?api-version=2023-11-01"
        $searchKeysResponse = Invoke-AzRestMethod -Method POST -Path $searchKeysPath
        $searchKeysJson = $searchKeysResponse.Content | ConvertFrom-Json
        $searchAdminKey = $searchKeysJson.primaryKey
    }
    catch {
        Write-Host "[WARN] Could not retrieve Search admin key: $_" -ForegroundColor Yellow
    }
}

$aiFoundryKey = ""
if ($aiFoundryName) {
    try {
        $foundryKeysPath = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveResourceGroup/providers/Microsoft.CognitiveServices/accounts/$aiFoundryName/listKeys?api-version=2024-10-01"
        $foundryKeysResponse = Invoke-AzRestMethod -Method POST -Path $foundryKeysPath
        $foundryKeysJson = $foundryKeysResponse.Content | ConvertFrom-Json
        $aiFoundryKey = $foundryKeysJson.key1
    }
    catch {
        Write-Host "[WARN] Could not retrieve AI Foundry key: $_" -ForegroundColor Yellow
    }
}

$searchServiceEndpoint = if ($searchServiceName) { "https://$searchServiceName.search.windows.net" } else { "" }
$aiFoundryEndpoint = if ($aiFoundryName) { "https://$aiFoundryName.cognitiveservices.azure.com/" } else { "" }
$deployedProjectEndpoint = if ($deploymentOutputs -and $deploymentOutputs.ContainsKey('aiFoundryProjectEndpoint')) {
    $deploymentOutputs['aiFoundryProjectEndpoint']
}
else {
    ""
}
$aiFoundryProjectEndpoint = if ($deployedProjectEndpoint -like 'https://*.services.ai.azure.com/api/projects/*') {
    $deployedProjectEndpoint.TrimEnd('/')
}
elseif ($aiFoundryName -and $aiFoundryProjectName) {
    "https://$aiFoundryName.services.ai.azure.com/api/projects/$aiFoundryProjectName"
}
else {
    ""
}

Publish-HackboxCredential -Name "StorageAccountName" -Value $storageAccountName -Note "Storage account for claim data and policy documents"
Publish-HackboxCredential -Name "SearchServiceName" -Value $searchServiceName -Note "Azure AI Search service for Foundry IQ grounding"
Publish-HackboxCredential -Name "SearchIndexName" -Value $searchIndexName -Note "Azure AI Search index used for crash statement retrieval"
Publish-HackboxCredential -Name "ClaimsBlobContainerName" -Value $blobContainerName -Note "Blob container for claim images and derived artifacts"
Publish-HackboxCredential -Name "PoliciesBlobContainerName" -Value $policiesContainerName -Note "Blob container for policy markdown files"

Publish-HackboxCredential -Name "AZURE_STORAGE_ACCOUNT_NAME" -Value $storageAccountName -Note "Storage account name for .env"
Publish-HackboxCredential -Name "AZURE_STORAGE_ACCOUNT_KEY" -Value $storageAccountKey -Note "Storage account key for .env"
Publish-HackboxCredential -Name "AZURE_STORAGE_CONNECTION_STRING" -Value $storageConnectionString -Note "Storage connection string for challenge 3"
Publish-HackboxCredential -Name "AZURE_STORAGE_CONTAINER_NAME" -Value $blobContainerName -Note "Claims container name for .env"
Publish-HackboxCredential -Name "AZURE_POLICIES_CONTAINER_NAME" -Value $policiesContainerName -Note "Policies container name for challenge 3"

Publish-HackboxCredential -Name "SEARCH_SERVICE_NAME" -Value $searchServiceName -Note "Azure AI Search service name"
Publish-HackboxCredential -Name "SEARCH_SERVICE_ENDPOINT" -Value $searchServiceEndpoint -Note "Azure AI Search endpoint"
Publish-HackboxCredential -Name "SEARCH_ADMIN_KEY" -Value $searchAdminKey -Note "Azure AI Search admin key"
Publish-HackboxCredential -Name "FOUNDRY_IQ_SEARCH_ENDPOINT" -Value $searchServiceEndpoint -Note "Foundry IQ search endpoint"
Publish-HackboxCredential -Name "FOUNDRY_IQ_SEARCH_KEY" -Value $searchAdminKey -Note "Foundry IQ search key"
Publish-HackboxCredential -Name "FOUNDRY_IQ_SEARCH_INDEX_NAME" -Value $searchIndexName -Note "Foundry IQ search index name"

Publish-HackboxCredential -Name "AIFoundryName" -Value $aiFoundryName -Note "AI Foundry account for agents and models"
Publish-HackboxCredential -Name "AIFoundryProjectName" -Value $aiFoundryProjectName -Note "AI Foundry project name for agent workflow runs"

Publish-HackboxCredential -Name "AI_FOUNDRY_HUB_NAME" -Value $aiFoundryName -Note "AI Foundry hub/account name"
Publish-HackboxCredential -Name "AI_FOUNDRY_PROJECT_NAME" -Value $aiFoundryProjectName -Note "AI Foundry project name"
Publish-HackboxCredential -Name "AI_FOUNDRY_ENDPOINT" -Value $aiFoundryEndpoint -Note "AI Foundry cognitive endpoint"
Publish-HackboxCredential -Name "AI_FOUNDRY_KEY" -Value $aiFoundryKey -Note "AI Foundry key for model calls"
Publish-HackboxCredential -Name "AI_FOUNDRY_PROJECT_ENDPOINT" -Value $aiFoundryProjectEndpoint -Note "AI Foundry project endpoint for SDK"
Publish-HackboxCredential -Name "FOUNDRY_PROJECT_ENDPOINT" -Value $aiFoundryProjectEndpoint -Note "Foundry project endpoint for challenges 4-6"
Publish-HackboxCredential -Name "FOUNDRY_MODEL" -Value "gpt-5.4" -Note "Primary model deployment for challenges 4-6"
Publish-HackboxCredential -Name "FOUNDRY_QUARANTINE_MODEL" -Value "gpt-5.4" -Note "Quarantine model for challenge 5"
Publish-HackboxCredential -Name "MODEL_DEPLOYMENT_NAME" -Value "gpt-5.4" -Note "Model deployment name for challenges 2-3"

Publish-HackboxCredential -Name "MISTRAL_DOCUMENT_AI_DEPLOYMENT_NAME" -Value "mistral-document-ai-2512" -Note "Mistral OCR deployment name"
Publish-HackboxCredential -Name "MISTRAL_DOCUMENT_AI_ENDPOINT" -Value $aiFoundryEndpoint -Note "Mistral OCR endpoint"
Publish-HackboxCredential -Name "MISTRAL_DOCUMENT_AI_KEY" -Value $aiFoundryKey -Note "Mistral OCR key"
Publish-HackboxCredential -Name "MISTRAL_DOCUMENT_AI_API_VERSION" -Value "2024-05-01-preview" -Note "Mistral OCR API version used by scripts"

if ($storageAccounts) {
    Update-MhhToken | Out-Null
    Write-Host ""
    Write-Host "Uploading claim data assets to blob storage..." -ForegroundColor Yellow

    $storageAccountName = $storageAccounts[0].Name
    $uploadContainerName = if ($deploymentOutputs -and $deploymentOutputs.ContainsKey('blobContainerName')) {
        $deploymentOutputs['blobContainerName']
    }
    else {
        "claims-data"
    }

    $claimsDataRoot = Join-Path $hackRoot "data\claims"

    if (Test-Path $claimsDataRoot) {
        try {
            $storageContext = New-AzStorageContext -StorageAccountName $storageAccountName -StorageAccountKey $storageAccountKey

            $claimFiles = Get-ChildItem -Path $claimsDataRoot -Recurse -File
            foreach ($file in $claimFiles) {
                $blobName = $file.FullName.Substring($claimsDataRoot.Length + 1) -replace '\\', '/'
                Set-AzStorageBlobContent -Context $storageContext -Container $uploadContainerName -Blob $blobName -File $file.FullName -Force | Out-Null
                Write-Host "  - Uploaded $blobName" -ForegroundColor Green
            }

            Write-Host "Uploaded $($claimFiles.Count) claim data file(s) to container '$uploadContainerName'." -ForegroundColor Green
        }
        catch {
            Write-Host "[WARN] Failed to upload claim data assets: $_" -ForegroundColor Yellow
        }
    }
    else {
        Write-Host "[WARN] Claim data folder not found at $claimsDataRoot; skipping upload." -ForegroundColor Yellow
    }

    Write-Host ""
    Write-Host "Uploading policy documents to blob storage..." -ForegroundColor Yellow

    $policiesDataRoot = Join-Path $hackRoot "data\policies"

    if (Test-Path $policiesDataRoot) {
        try {
            if (-not $storageContext) {
                $storageContext = New-AzStorageContext -StorageAccountName $storageAccountName -StorageAccountKey $storageAccountKey
            }

            $policyFiles = Get-ChildItem -Path $policiesDataRoot -File -Filter '*.md'
            foreach ($file in $policyFiles) {
                Set-AzStorageBlobContent -Context $storageContext -Container $policiesContainerName -Blob $file.Name -File $file.FullName -Force | Out-Null
                Write-Host "  - Uploaded $($file.Name)" -ForegroundColor Green
            }

            Write-Host "Uploaded $($policyFiles.Count) policy document(s) to container '$policiesContainerName'." -ForegroundColor Green
        }
        catch {
            Write-Host "[WARN] Failed to upload policy documents: $_" -ForegroundColor Yellow
        }
    }
    else {
        Write-Host "[WARN] Policy data folder not found at $policiesDataRoot; skipping upload." -ForegroundColor Yellow
    }
}

Write-Host "Lab deployment complete." -ForegroundColor Green
