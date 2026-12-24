<#
.SYNOPSIS
Runs once per subscription before any deploy-lab.ps1 in it, for the AI Gateway MicroHack.
.DESCRIPTION
Registers the resource providers the labs and the participants' own work need, so parallel labs do not race:
Foundry (CognitiveServices), Container Apps, Log Analytics, and AI Gateway (ApiManagement) plus the monitoring
providers that the gateway's telemetry wizard uses in challenge 7.
.PARAMETER SubscriptionId
The subscription to prepare.
.PARAMETER PreferredLocation
Regions in priority order.
.PARAMETER AllowedEntraUserIds
Object IDs of every participant who has a lab in this subscription.
#>
param(
    [Parameter(Mandatory=$true)]
    [string]$SubscriptionId,

    [Parameter(Mandatory=$true)]
    [string[]]$PreferredLocation = @(),

    [Parameter(Mandatory=$false)]
    [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = 'Stop'

$requiredProviders = @(
    'Microsoft.CognitiveServices'
    'Microsoft.App'
    'Microsoft.OperationalInsights'
    'Microsoft.ApiManagement'
    'Microsoft.Insights'
    'Microsoft.Monitor'
    'Microsoft.AlertsManagement'
)
foreach ($provider in $requiredProviders) {
    $state = (Get-AzResourceProvider -ProviderNamespace $provider -ErrorAction SilentlyContinue | Select-Object -First 1).RegistrationState
    if ($state -ne 'Registered') {
        Write-Host "[$SubscriptionId] Registering resource provider $provider"
        Register-AzResourceProvider -ProviderNamespace $provider | Out-Null
    }
}

for ($attempt = 1; $attempt -le 60; $attempt++) {
    Update-MhhToken | Out-Null
    $pending = @($requiredProviders | Where-Object {
        (Get-AzResourceProvider -ProviderNamespace $_ | Select-Object -First 1).RegistrationState -ne 'Registered'
    })
    if ($pending.Count -eq 0) { break }
    Start-Sleep -Seconds 10
}
if ($pending.Count -gt 0) {
    throw "[$SubscriptionId] Providers not registered after 10 minutes: $($pending -join ', ')"
}
