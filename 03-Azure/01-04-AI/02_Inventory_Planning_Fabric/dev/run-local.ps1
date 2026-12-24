# Local-only wrapper to run deploy-lab.ps1 outside the MicroHack platform.
# Loads the platform helper module (MicrohackJobRunner: Get-MhhStableHash, Get-MhhLabUser,
# Get-MhhFoundryModelCapacity, Invoke-MhhDeploymentWithRegionFallback), pre-creates the
# resource group, and passes the current signed-in user's Entra object ID.
# NOT part of the hack deliverable, for local end-to-end verification only.
#
# Prereqs: Connect-AzAccount (Az) to the intended subscription, and the MicrohackJobRunner
# module (it ships in the ghcr.io/qxsch/adminpwsh image used by the platform).
# deploy-lab.ps1 provisions the signed-in user's Foundry project + their own Fabric
# capacity; you then build your workspace + Data Agent by running
# setup/Setup-InventoryDataAgent.ipynb (see Challenge 1).
param(
    # Defaults to the current Az context subscription; pass to override.
    [string]$SubscriptionId = ((Get-AzContext -ErrorAction SilentlyContinue).Subscription.Id),
    [string]$ResourceGroupName = "rg-inventory-hack-local",
    [string]$Location = "swedencentral",
    [ValidateSet('F2','F4','F8','F16','F32','F64')]
    [string]$FabricSkuName = "F4",
    [string]$ModelName = "gpt-5.4-mini",
    [string]$ModelVersion = "2026-03-17",
    [string]$ModelDeploymentName = "gpt-5.4-mini",
    [int]$ModelCapacity = 200,
    # Defaults to the current signed-in user's Entra object ID (resolved below).
    [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = "Stop"

if (-not $SubscriptionId) {
    throw "No subscription in context. Run Connect-AzAccount first, or pass -SubscriptionId."
}
if ((Get-AzContext).Subscription.Id -ne $SubscriptionId) {
    throw "Az context does not match SubscriptionId. Select the intended subscription before running."
}

# The platform passes the lab's attendee object IDs here. Run locally, this defaults
# to the signed-in user so the RBAC grants target you.
if ($AllowedEntraUserIds.Count -eq 0) {
    $signedInId = (Get-AzADUser -SignedIn -ErrorAction SilentlyContinue).Id
    if (-not $signedInId) {
        throw "Could not resolve your Entra object ID. Pass -AllowedEntraUserIds <object-id> explicitly."
    }
    $AllowedEntraUserIds = @($signedInId)
}

if (-not (Get-Command Invoke-MhhDeploymentWithRegionFallback -ErrorAction SilentlyContinue)) {
    Import-Module MicrohackJobRunner -ErrorAction Stop
}

& "$PSScriptRoot\..\labautomation\shared-deploy-lab.ps1" `
    -SubscriptionId $SubscriptionId -PreferredLocation @($Location) `
    -AllowedEntraUserIds $AllowedEntraUserIds

# Pre-create the resource group (the platform does this for 'resourcegroup' type).
if (-not (Get-AzResourceGroup -Name $ResourceGroupName -ErrorAction SilentlyContinue)) {
    Write-Host "[INFO]  Creating resource group '$ResourceGroupName' in '$Location'..."
    New-AzResourceGroup -Name $ResourceGroupName -Location $Location | Out-Null
    Write-Host "[OK]    Resource group created."
} else {
    Write-Host "[OK]    Resource group already exists."
}

& "$PSScriptRoot\..\labautomation\deploy-lab.ps1" `
    -DeploymentType 'resourcegroup' `
    -SubscriptionId $SubscriptionId `
    -ResourceGroupName $ResourceGroupName `
    -PreferredLocation (@($Location) + @("swedencentral", "norwayeast", "francecentral" | Where-Object { $_ -ne $Location })) `
    -AllowedEntraUserIds $AllowedEntraUserIds `
    -FabricSkuName $FabricSkuName `
    -ModelName $ModelName -ModelVersion $ModelVersion `
    -ModelDeploymentName $ModelDeploymentName -ModelCapacity $ModelCapacity
