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

# Model deployments in main.bicep. Capacity is in units of 1K TPM.
# Desired is what a lab gets when quota allows. Minimum is the least the lab works with:
# a region that cannot give it is skipped.
$models = @(
    @{ Parameter = "chatModelCapacity"; Deployment = "gpt-5.6-luna"; Name = "gpt-5.6-luna"; Version = "2026-07-09"; Sku = "GlobalStandard"; Desired = 150; Minimum = 50 }
    @{ Parameter = "embeddingModelCapacity"; Deployment = "text-embedding-3-large"; Name = "text-embedding-3-large"; Version = "1"; Sku = "GlobalStandard"; Desired = 100; Minimum = 30 }
)

# labsPerSubscription from lab-defaults.json, used to share regional model quota fairly.
$labsPerSubscription = 5
$labDefaultsPath = Join-Path $scriptPath "lab-defaults.json"
if (Test-Path $labDefaultsPath) {
    $labDefaults = Get-Content $labDefaultsPath -Raw | ConvertFrom-Json
    if ([int]$labDefaults.labsPerSubscription -gt 0) { $labsPerSubscription = [int]$labDefaults.labsPerSubscription }
}

# Model capacity this lab can take in a region, sized from live quota:
#   capacity = min(Desired, floor(free / labsLeft))
# labsLeft is this lab plus the labs of this subscription that have not deployed the model
# in the region yet. A model this lab already deployed (in -OwnAccountId) keeps its capacity,
# so a rerun never resizes a lab in use.
# Returns @{ Capacities; Reason }. A Reason means the region cannot host the lab, or that
# the catalog, quota or deployment could not be read.
function Get-LabModelCapacity {
    param(
        [Parameter(Mandatory=$true)][string]$Region,
        [string]$OwnAccountId = ""
    )

    $base = "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$Region"
    $catalog = Invoke-AzRestMethod -Method GET -Path "$base/models?api-version=2024-10-01"
    $catalogModels = if ($catalog.StatusCode -eq 200) { ($catalog.Content | ConvertFrom-Json).value } else { $null }
    $usages = Invoke-AzRestMethod -Method GET -Path "$base/usages?api-version=2024-10-01"
    $usageValues = if ($usages.StatusCode -eq 200) { ($usages.Content | ConvertFrom-Json).value } else { $null }
    $labAccounts = @(Get-AzResource -ResourceType "Microsoft.CognitiveServices/accounts" -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like "aifraud*" -and $_.Name -ne $foundryAccountName -and
                       ($_.Location -replace ' ', '').ToLower() -eq $Region.ToLower() })

    $capacities = @{}
    foreach ($model in $models) {
        if ($OwnAccountId) {
            $own = Invoke-AzRestMethod -Method GET -Path "$OwnAccountId/deployments/$($model.Deployment)?api-version=2024-10-01"
            if ($own.StatusCode -ne 200 -and $own.StatusCode -ne 404) {
                return @{ Capacities = $null; Reason = "this lab's $($model.Deployment) deployment could not be read (HTTP $($own.StatusCode))" }
            }
            $ownContent = if ($own.StatusCode -eq 200) { $own.Content | ConvertFrom-Json } else { $null }
            if ($ownContent -and $ownContent.properties.provisioningState -eq "Succeeded") {
                Write-Host "'$Region': $($model.Name) is already deployed for this lab with capacity $($ownContent.sku.capacity); keeping it."
                $capacities[$model.Parameter] = [int]$ownContent.sku.capacity
                continue
            }
        }

        if ($null -eq $catalogModels) {
            return @{ Capacities = $null; Reason = "the model catalog could not be read (HTTP $($catalog.StatusCode))" }
        }
        $offered = @($catalogModels | Where-Object {
            $_.kind -eq "AIServices" -and $_.model.name -eq $model.Name -and
            $_.model.version -eq $model.Version -and ($_.model.skus.name -contains $model.Sku)
        })
        if ($offered.Count -eq 0) {
            return @{ Capacities = $null; Reason = "$($model.Name) $($model.Version) is not offered as $($model.Sku)" }
        }

        if ($null -eq $usageValues) {
            return @{ Capacities = $null; Reason = "the model quota could not be read (HTTP $($usages.StatusCode))" }
        }
        $otherLabs = 0
        foreach ($account in $labAccounts) {
            $dep = Invoke-AzRestMethod -Method GET -Path "$($account.ResourceId)/deployments/$($model.Deployment)?api-version=2024-10-01"
            if ($dep.StatusCode -eq 200 -and ($dep.Content | ConvertFrom-Json).properties.provisioningState -eq "Succeeded") { $otherLabs++ }
        }

        $usage = $usageValues | Where-Object { $_.name.value -eq "OpenAI.$($model.Sku).$($model.Name)" } | Select-Object -First 1
        if (-not $usage) {
            Write-Warning "No $($model.Sku) quota entry for '$($model.Name)' in '$Region'; requesting the desired capacity $($model.Desired)."
            $capacities[$model.Parameter] = $model.Desired
            continue
        }
        $free = [int]$usage.limit - [int]$usage.currentValue
        $labsLeft = [Math]::Max(1, $labsPerSubscription - $otherLabs)
        $capacity = [int][Math]::Min($model.Desired, [Math]::Floor([Math]::Max(0, $free) / $labsLeft))
        Write-Host "'$Region': $free of $($usage.limit) $($model.Sku) units free for $($model.Name), $labsLeft lab(s) left, sized to $capacity (desired $($model.Desired))."
        if ($capacity -lt $model.Minimum) {
            return @{ Capacities = $null; Reason = "only $capacity units of $($model.Name) per lab are free (minimum $($model.Minimum))" }
        }
        $capacities[$model.Parameter] = $capacity
    }
    return @{ Capacities = $capacities; Reason = $null }
}

# A rerun of an existing lab stays in its region: other regions are only for a fresh lab,
# because deploying elsewhere makes the helper delete the resource group.
$ownAccountId = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveResourceGroup/providers/Microsoft.CognitiveServices/accounts/$foundryAccountName"
$existingAccount = Invoke-AzRestMethod -Method GET -Path "${ownAccountId}?api-version=2024-10-01"
if ($existingAccount.StatusCode -ne 200 -and $existingAccount.StatusCode -ne 404) {
    throw "Could not check whether this lab already exists (HTTP $($existingAccount.StatusCode)). Re-run the deployment."
}
$labExists = $existingAccount.StatusCode -eq 200
if ($labExists) {
    $labRegion = (($existingAccount.Content | ConvertFrom-Json).location -replace ' ', '').ToLower()
    $candidateRegions = @($labRegion)
    Write-Host "This lab already exists in '$labRegion'; updating it there."
} else {
    $ownAccountId = ""
    $existingGroup = Get-AzResourceGroup -Name $effectiveResourceGroup -ErrorAction SilentlyContinue
    if ($existingGroup -and ($candidateRegions -contains $existingGroup.Location)) {
        $candidateRegions = @($existingGroup.Location) + @($candidateRegions | Where-Object { $_ -ne $existingGroup.Location })
    }
}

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
$template = Join-Path $scriptPath "main.bicep"
$deployment = $null
# One region per call, so each region gets the model capacity sized from its own quota.
foreach ($region in $candidateRegions) {
    Update-LabToken
    $sizing = Get-LabModelCapacity -Region $region -OwnAccountId $ownAccountId
    if ($sizing.Reason -and $labExists) {
        throw "This lab already exists in '$region' and cannot be updated there: $($sizing.Reason). The lab is not moved, so its resources are kept. Re-run later, or free quota in '$region'."
    }
    if ($sizing.Reason) {
        Write-Warning "Skipping region '$region': $($sizing.Reason)."
        continue
    }

    $templateParameters = @{
        location = $region
        resourceSuffix = $resourceSuffix
        userObjectId = $AllowedEntraUserIds[0]
    } + $sizing.Capacities

    try {
        $deployment = if ($labExists) {
            Invoke-LabInPlaceDeployment -ResourceGroupName $effectiveResourceGroup -Location $region `
                -TemplateFile $template -TemplateParameterObject $templateParameters -Name 'fraud'
        } else {
            Invoke-MhhDeploymentWithRegionFallback `
                -PreferredLocations @($region) `
                -ResourceGroupName $effectiveResourceGroup `
                -RgOwnerEntraObjectIds $AllowedEntraUserIds `
                -Tag @{ CostControl = "Ignore"; SecurityControl = "Ignore" } `
                -TemplateFile $template `
                -TemplateParameterObject $templateParameters
        }
        break
    } catch {
        # Fatal errors (template, RBAC, policy) are re-thrown. Capacity and quota errors move a fresh lab to the next region; an existing lab is never moved.
        if ("$_" -notlike "*RegionFallbackExhausted*" -or $labExists) { throw }
        Write-Warning "Deployment in '$region' failed on capacity or quota; trying the next region. $_"
    }
}
if (-not $deployment) {
    throw "No preferred region ($($candidateRegions -join ', ')) could host the lab with enough model quota. Free quota, lower labsPerSubscription or add a region, then re-run."
}
$effectiveLocation = $deployment.LocationUsed

@{"HackboxCredential" = @{ name = "EffectiveLocation"; value = $effectiveLocation; note = "The effective Azure region for the lab deployment" }}
