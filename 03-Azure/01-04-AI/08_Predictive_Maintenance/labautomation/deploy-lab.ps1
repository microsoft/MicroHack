#!/usr/bin/env pwsh
<#
.SYNOPSIS
Deploys the lab resources scoped to a subscription or resource group, then
seeds Cosmos DB and Blob Storage with the sample factory-operations data.
.DESCRIPTION
Provides a controlled deployment flow for lab environments, optionally limited to a resource group and specific Entra user IDs.
.PARAMETER DeploymentType
Defines the deployment scope; allowed values are subscription, resourcegroup, or resourcegroup-with-subscriptionowner.
.PARAMETER SubscriptionId
Specifies the Azure subscription that contains the lab resources.
.PARAMETER ResourceGroupName
For resource group deployment, specifies the target resource group name.
.PARAMETER PreferredLocation
Specifies the preferred Azure regions, ordered by preference.
.PARAMETER AllowedEntraUserIds
Optional list of Entra user object IDs permitted to access the lab resources.
#>
param(
    [Parameter(Mandatory=$true)]
    [ValidateSet('subscription','resourcegroup', 'resourcegroup-with-subscriptionowner')]
    [string]$DeploymentType,

    [Parameter(Mandatory=$true)]
    [string]$SubscriptionId,

    [string]$ResourceGroupName = "",

    [string[]]$PreferredLocation = @(),

    [string[]]$AllowedEntraUserIds = @()
)

$scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Definition
$dataRoot = Join-Path $scriptPath "data"

# Keep seed assets inside the folder packaged by Hack Console.
# Partition key paths must match main.bicep's cosmosContainers.
$dataMappings = [ordered]@{
    "Machines"           = @{ File = "machines.json"; PartitionKeyPath = "/type" }
    "Thresholds"         = @{ File = "thresholds.json"; PartitionKeyPath = "/machineType" }
    "Telemetry"          = @{ File = "telemetry-samples.json"; PartitionKeyPath = "/machineId" }
    "KnowledgeBase"      = @{ File = "knowledge-base.json"; PartitionKeyPath = "/machineType" }
    "PartsInventory"     = @{ File = "parts-inventory.json"; PartitionKeyPath = "/category" }
    "Technicians"        = @{ File = "technicians.json"; PartitionKeyPath = "/department" }
    "WorkOrders"         = @{ File = "work-orders.json"; PartitionKeyPath = "/status" }
    "MaintenanceHistory" = @{ File = "maintenance-history.json"; PartitionKeyPath = "/machineId" }
    "MaintenanceWindows" = @{ File = "maintenance-windows.json"; PartitionKeyPath = "/isAvailable" }
    "Suppliers"          = @{ File = "suppliers.json"; PartitionKeyPath = "/category" }
}

foreach ($mapping in $dataMappings.Values) {
    $dataFile = Join-Path $dataRoot $mapping.File
    if (-not (Test-Path -LiteralPath $dataFile -PathType Leaf)) {
        throw "Required seed data file not found: '$dataFile'. Include the data folder when uploading labautomation to Hack Console."
    }
}
$kbWikiFolder = Join-Path $dataRoot "kb-wiki"
if (-not (Test-Path -LiteralPath $kbWikiFolder -PathType Container)) {
    throw "Required knowledge base folder not found: '$kbWikiFolder'. Include the data folder when uploading labautomation to Hack Console."
}
if (@(Get-ChildItem -LiteralPath $kbWikiFolder -Filter "*.md" -File).Count -eq 0) {
    throw "No knowledge base markdown files found in '$kbWikiFolder'."
}

if($DeploymentType -eq 'resourcegroup' -and [string]::IsNullOrEmpty($ResourceGroupName)) {
    throw "ResourceGroupName must be provided when DeploymentType is 'resourcegroup'."
}

if($PreferredLocation.Count -gt 0) {
    $candidateRegions = @($PreferredLocation)
} else {
    $candidateRegions = @("swedencentral")
}
$effectiveLocation = $candidateRegions[0]

if($DeploymentType -eq 'subscription') {
    $stableHash = Get-MhhStablehash $AllowedEntraUserIds -Length 24
    $effectiveResourceGroup = "lab-$stableHash"
    Write-Host "Deploying lab resources at the subscription level in subscription $SubscriptionId..."
    if(-not (Get-AzResourceGroup -Name $effectiveResourceGroup -ErrorAction SilentlyContinue)) {
        Write-Host "Creating resource group '$effectiveResourceGroup' in location '$effectiveLocation'..."
        New-AzResourceGroup -Name $effectiveResourceGroup -Location $effectiveLocation -Verbose
    } else {
        Write-Host "Resource group '$effectiveResourceGroup' already exists."
    }
} else {
    $effectiveResourceGroup = $ResourceGroupName
}

if($AllowedEntraUserIds.Count -eq 0) {
    throw "At least one AllowedEntraUserIds value is required to assign lab access."
}

$resourceSuffix = Get-MhhStablehash $AllowedEntraUserIds -Length 12
$storageAccountName = "stpdm$resourceSuffix"
$cosmosAccountName = "cosmos-pdm-$resourceSuffix"
$foundryAccountName = "aipdm$resourceSuffix"
$foundryProjectName = "predictive-maintenance"
$apimName = "apim-pdm-$resourceSuffix"

@{"HackboxCredential" = @{ name = "ResourceGroupName"; value = $effectiveResourceGroup; note = "The name of the resource group where lab resources are deployed" }}
@{"HackboxCredential" = @{ name = "StorageAccountName"; value = $storageAccountName; note = "The name of the Azure Storage account (machine-wiki blob container)" }}
@{"HackboxCredential" = @{ name = "CosmosAccountName"; value = $cosmosAccountName; note = "The name of the Azure Cosmos DB account (FactoryOpsDB database)" }}
@{"HackboxCredential" = @{ name = "FoundryAccountName"; value = $foundryAccountName; note = "The name of the Microsoft Foundry account" }}
@{"HackboxCredential" = @{ name = "FoundryProjectName"; value = $foundryProjectName; note = "The name of the Microsoft Foundry project" }}
@{"HackboxCredential" = @{ name = "ApiManagementName"; value = $apimName; note = "The name of the API Management instance (Machine API / Maintenance API)" }}

# The platform injects Update-MhhToken. This no-ops when it is missing, for example in local runs.
function Update-LabToken {
    if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
}

# Model deployments in main.bicep, in units of 1K TPM. Each lab gets fixed capacity tiers rather than a share of
# the live free quota: labs deploy in parallel, so a free-quota reading is out of date by the time it is used.
# The tiers are tried in order (the first tier is the target, the last the minimum the lab works with); a region
# that cannot fit the last tier is skipped.
$models = @(
    @{ Parameter = "gpt54MiniCapacity"; Name = "gpt-5.4-mini"; Version = "2026-03-17"; Sku = "GlobalStandard"; Tiers = @(50, 30, 20) }
    @{ Parameter = "gpt54Capacity"; Name = "gpt-5.4"; Version = "2026-03-05"; Sku = "GlobalStandard"; Tiers = @(50, 30, 20) }
    @{ Parameter = "embeddingCapacity"; Name = "text-embedding-3-large"; Version = "1"; Sku = "Standard"; Tiers = @(10) }
)

# Regions where new Azure AI Search Basic services can be created right now. Search runs out of capacity in some
# regions, and smaller model tiers cannot fix that, so such a region is skipped before any deployment.
$searchOfferings = $null
try {
    $offeringsResponse = Invoke-AzRestMethod -Method POST -Path "/providers/Microsoft.Search/fetchOfferings?api-version=2026-09-01-preview" -Payload '{}'
    if ($offeringsResponse.StatusCode -eq 200) { $searchOfferings = ($offeringsResponse.Content | ConvertFrom-Json).regions }
} catch { }
if (-not $searchOfferings) { Write-Warning "Could not read the Azure AI Search regional offerings; skipping that pre-check." }

# Returns, for one region, the capacity tiers that currently fit, largest first. Nothing means the region is skipped.
# A model with fewer tiers keeps its last one.
$capacityVariations = {
    param($Location)
    Update-LabToken
    if ($searchOfferings) {
        $offer = $searchOfferings | Where-Object { ([string]$_.regionName -replace ' ', '').ToLower() -eq $Location } | Select-Object -First 1
        if (-not $offer -or @($offer.skus | Where-Object { $_.sku.name -eq 'basic' }).Count -eq 0) {
            Write-Warning "Skipping region '$Location': no new Azure AI Search Basic services can be created there."
            return
        }
    }
    $fits = @{}
    foreach ($model in $models) {
        $plan = Get-MhhFoundryModelCapacity -Location $Location -Model $model.Name -Version $model.Version -Sku $model.Sku `
            -Target $model.Tiers[0] -Minimum $model.Tiers[-1] -AccountKind AIServices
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

# One helper call for every preferred region. The stable -DeploymentName makes reruns safe: a lab that deployed
# returns its outputs without redeploying, and a failed or interrupted run retries in place first. The template
# takes its region from the resource group, so a region fallback really moves the lab.
Update-LabToken
$deployment = Invoke-MhhDeploymentWithRegionFallback `
    -PreferredLocations $candidateRegions `
    -ResourceGroupName $effectiveResourceGroup `
    -RgOwnerEntraObjectIds $AllowedEntraUserIds `
    -Tag @{ CostControl = "Ignore"; SecurityControl = "Ignore" } `
    -TemplateFile (Join-Path $scriptPath "main.bicep") `
    -DeploymentName "lab" `
    -TemplateParameterObject @{
        resourceSuffix = $resourceSuffix
        userObjectIds = @($AllowedEntraUserIds | Sort-Object -Unique)
    } `
    -Variations $capacityVariations `
    -VariationKeys ($models | ForEach-Object { $_.Parameter })
Update-LabToken
Write-Host "Lab deployed in '$($deployment.LocationUsed)' with $(($models | ForEach-Object { "$($_.Name) $($deployment.Values[$_.Parameter])K" }) -join ', ') TPM$(if ($deployment.Skipped) { ' (already deployed, nothing changed)' })."
$effectiveLocation = $deployment.LocationUsed

@{"HackboxCredential" = @{ name = "EffectiveLocation"; value = $effectiveLocation; note = "The effective Azure region for the lab deployment" }}
@{"HackboxCredential" = @{ name = "Region"; value = $deployment.LocationUsed; note = "The Azure region the lab deployment succeeded in" }}

# =============================================================================
# Post-deployment data seeding.
# Runs once per participant, immediately after their resources are created, so
# they never have to run a manual seeding step. Uses only PowerShell + az CLI
# (both available in the provisioning runner) -- no bash, no Python.
# =============================================================================

# $deployment.Outputs is already a flattened "name -> value" hashtable (see
# Invoke-MhhDeploymentWithRegionFallback's documented return value).
$outputs = $deployment.Outputs

$cosmosEndpoint = $outputs["cosmosDbEndpoint"]
$cosmosDatabaseName = $outputs["cosmosDbDatabaseName"]
$storageAccount = $outputs["storageAccountName"]
$machineWikiContainer = $outputs["machineWikiContainerName"]

Write-Host "Seeding Cosmos DB container documents into '$cosmosAccountName / $cosmosDatabaseName'..."

# The deployment can run long (API Management), so refresh the credentials before the raw az calls.
Update-LabToken
$cosmosKey = az cosmosdb keys list --name $cosmosAccountName --resource-group $effectiveResourceGroup --query primaryMasterKey -o tsv
if([string]::IsNullOrEmpty($cosmosKey)) {
    throw "Could not retrieve the Cosmos DB primary master key for '$cosmosAccountName'."
}
$cosmosKeyBytes = [Convert]::FromBase64String($cosmosKey)

function Invoke-CosmosDocumentUpsert {
    param(
        [string]$Endpoint,
        [byte[]]$KeyBytes,
        [string]$Database,
        [string]$Collection,
        [string]$PartitionKeyPath,
        [object]$Document
    )

    $verb = "post"
    $resourceType = "docs"
    $resourceLink = "dbs/$Database/colls/$Collection"
    $date = [DateTime]::UtcNow.ToString("r")
    $stringToSign = "$verb`n$resourceType`n$resourceLink`n$($date.ToLowerInvariant())`n`n"

    $hmac = New-Object System.Security.Cryptography.HMACSHA256
    $hmac.Key = $KeyBytes
    $signatureBytes = $hmac.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($stringToSign))
    $signature = [Convert]::ToBase64String($signatureBytes)
    $authHeader = [System.Uri]::EscapeDataString("type=master&ver=1.0&sig=$signature")

    $uri = "$Endpoint$resourceLink/docs"
    $body = $Document | ConvertTo-Json -Depth 20 -Compress

    # The Cosmos DB Gateway REST API requires the partition key value(s) to be
    # supplied explicitly via x-ms-documentdb-partitionkey, even on create -
    # it is not inferred from the request body. Single-level partition key
    # paths only (matches this hack's containers, e.g. "/type" -> .type).
    $partitionKeyPropertyName = $PartitionKeyPath.TrimStart('/')
    $partitionKeyValue = $Document.$partitionKeyPropertyName
    $partitionKeyHeader = ConvertTo-Json -InputObject @($partitionKeyValue) -Compress

    Invoke-RestMethod -Uri $uri -Method Post `
        -Headers @{
            "Authorization"                              = $authHeader
            "x-ms-date"                                   = $date
            "x-ms-version"                                = "2018-12-31"
            "x-ms-documentdb-is-upsert"                   = "true"
            "x-ms-documentdb-partitionkey"                = $partitionKeyHeader
        } `
        -ContentType "application/json" `
        -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) | Out-Null
}

foreach($container in $dataMappings.Keys) {
    $mapping = $dataMappings[$container]
    $dataFile = Join-Path $dataRoot $mapping.File

    $documents = Get-Content -Raw -LiteralPath $dataFile -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $count = 0
    foreach($document in $documents) {
        try {
            Invoke-CosmosDocumentUpsert -Endpoint $cosmosEndpoint -KeyBytes $cosmosKeyBytes `
                -Database $cosmosDatabaseName -Collection $container `
                -PartitionKeyPath $mapping.PartitionKeyPath -Document $document
            $count++
        } catch {
            throw "Failed to upsert document '$($document.id)' into '$container': $($_.Exception.Message)"
        }
    }
    Write-Host "Seeded $count document(s) into '$container'."
}

Write-Host "Uploading knowledge base wiki articles to '$storageAccount / $machineWikiContainer'..."

Update-LabToken
$storageKey = az storage account keys list --account-name $storageAccount --resource-group $effectiveResourceGroup --query "[0].value" -o tsv
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($storageKey)) {
    throw "Could not retrieve the storage account key for '$storageAccount'."
}

# CLI progress is written to stderr and appears as child-job errors in Hack Console.
az storage blob upload-batch `
    --account-name $storageAccount `
    --account-key $storageKey `
    --destination $machineWikiContainer `
    --source $kbWikiFolder `
    --pattern "*.md" `
    --no-progress `
    --overwrite | Out-Null

if($LASTEXITCODE -ne 0) {
    throw "Failed to upload knowledge base wiki articles from '$kbWikiFolder' to '$storageAccount / $machineWikiContainer'."
} else {
    Write-Host "Knowledge base wiki articles uploaded successfully."
}

Write-Host "Lab deployment and data seeding complete for resource group '$effectiveResourceGroup'."
