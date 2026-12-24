# Local-only wrapper to run deploy-lab.ps1 outside the MicroHack platform.
# Loads the platform helper module (MicrohackJobRunner: Get-MhhStableHash,
# Get-MhhFoundryModelCapacity, Invoke-MhhDeploymentWithRegionFallback; it ships in the
# ghcr.io/qxsch/adminpwsh image used by the platform), pre-creates the resource group,
# and passes the current signed-in user's Entra object ID.
# NOT part of the hack deliverable, for local end-to-end verification only.

param(
    # Defaults to the current Az context subscription; pass to override.
    [string]$SubscriptionId = ((Get-AzContext -ErrorAction SilentlyContinue).Subscription.Id),
    [string]$ResourceGroupName = "rg-inventory-hack-local",
    [string]$Location = "swedencentral",
    # Defaults to the current signed-in user's Entra object ID (resolved below).
    [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = "Stop"

if (-not $SubscriptionId) {
    throw "No subscription in context. Run Connect-AzAccount first, or pass -SubscriptionId."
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

# Pre-create the resource group (the platform does this for 'resourcegroup' type).
if (-not (Get-AzResourceGroup -Name $ResourceGroupName -ErrorAction SilentlyContinue)) {
    Write-Host "[INFO]  Creating resource group '$ResourceGroupName' in '$Location'..."
    New-AzResourceGroup -Name $ResourceGroupName -Location $Location | Out-Null
    Write-Host "[OK]    Resource group created."
} else {
    Write-Host "[OK]    Resource group already exists."
}

& "$PSScriptRoot\deploy-lab.ps1" `
    -DeploymentType 'resourcegroup' `
    -SubscriptionId $SubscriptionId `
    -ResourceGroupName $ResourceGroupName `
    -PreferredLocation (@($Location) + @("swedencentral", "westeurope", "norwayeast" | Where-Object { $_ -ne $Location })) `
    -AllowedEntraUserIds $AllowedEntraUserIds
