<#
.SYNOPSIS
Deploys the lab resources scoped to a subscription or resource group.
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
$applicationInsightsName = "appi-fraud-$resourceSuffix"
$cosmosAccountName = "cosmosfraud$resourceSuffix"
$foundryAccountName = "aifraud$resourceSuffix"
$foundryProjectName = "fraud-intelligence"

@{"HackboxCredential" = @{ name = "ResourceGroupName"; value = $effectiveResourceGroup; note = "The name of the resource group where lab resources are deployed" }}
@{"HackboxCredential" = @{ name = "ApplicationInsightsName"; value = $applicationInsightsName; note = "The name of the Application Insights resource" }}
@{"HackboxCredential" = @{ name = "CosmosAccountName"; value = $cosmosAccountName; note = "The name of the Azure Cosmos DB account" }}
@{"HackboxCredential" = @{ name = "FoundryAccountName"; value = $foundryAccountName; note = "The name of the Microsoft Foundry account" }}
@{"HackboxCredential" = @{ name = "FoundryProjectName"; value = $foundryProjectName; note = "The name of the Microsoft Foundry project" }}

# The platform injects Update-MhhToken. This no-ops when it is missing, for example in local runs.
function Update-LabToken {
    if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
}

# Model deployments in main.bicep, in units of 1K TPM. Each lab gets fixed capacity tiers rather than a share of
# the live free quota: labs deploy in parallel, so a free-quota reading is out of date by the time it is used.
# The tiers are tried in order (the first tier is the target, the last the minimum the lab works with); a region
# that cannot fit the last tier is skipped.
$models = @(
    @{ Parameter = "chatModelCapacity"; Name = "gpt-5.6-luna"; Version = "2026-07-09"; Sku = "GlobalStandard"; Tiers = @(150, 100, 50) }
    @{ Parameter = "embeddingModelCapacity"; Name = "text-embedding-3-large"; Version = "1"; Sku = "GlobalStandard"; Tiers = @(100, 60, 30) }
)

# Returns, for one region, the capacity tiers that currently fit, largest first. Nothing means the region is skipped.
# A model with fewer tiers keeps its last one.
$capacityVariations = {
    param($Location)
    Update-LabToken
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
