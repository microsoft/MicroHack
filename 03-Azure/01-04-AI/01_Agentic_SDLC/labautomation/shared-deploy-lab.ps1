<#
.SYNOPSIS
Runs once per subscription before deploy-lab.ps1: registers the resource providers the hack needs.
#>
param(
    [Parameter(Mandatory=$true)]
    [string]$SubscriptionId,

    [Parameter(Mandatory=$true)]
    [string[]]$PreferredLocation = @(),

    [Parameter(Mandatory=$false)]
    [string[]]$AllowedEntraUserIds = @()
)

$requiredProviders = @(
    "Microsoft.App",
    "Microsoft.ContainerRegistry",
    "Microsoft.OperationalInsights",
    "Microsoft.Insights",
    "Microsoft.ManagedIdentity",
    "Microsoft.AlertsManagement"
)

foreach($provider in $requiredProviders) {
    $state = (Get-AzResourceProvider -ProviderNamespace $provider -ErrorAction Stop | Select-Object -First 1).RegistrationState
    if($state -eq "Registered") {
        Write-Host "[$SubscriptionId] Resource provider $provider is already registered."
        continue
    }
    Write-Host "[$SubscriptionId] Registering resource provider: $provider"
    Register-AzResourceProvider -ProviderNamespace $provider -ErrorAction Stop | Out-Null
}
