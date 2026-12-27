#Requires -Version 7.0
<#
.SYNOPSIS
Health checks for the shared Challenge 5/7 platform of a Sovereign Cloud event.
.DESCRIPTION
Runs tests/shared-platform.health.tests.ps1 from this checkout with the caller's Azure CLI login.
ControlPlane mode reads ARM only. Full mode also needs an organizer kubeconfig for the shared
cluster (Azure Kubernetes Service RBAC Cluster Admin), converted with
'kubelogin convert-kubeconfig --login azurecli'. Never changes or provisions resources.
.EXAMPLE
./test-shared-platform.ps1 -SubscriptionId <id> -ClusterName aks-sovereign-shared-<suffix> -Mode ControlPlane
.EXAMPLE
./test-shared-platform.ps1 -SubscriptionId <id> -ClusterName aks-sovereign-shared-<suffix> -Kubeconfig ./shared-aks.yaml -ParticipantCount 50
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SubscriptionId,
    [string]$ResourceGroupName = 'rg-sovereign-shared',
    [Parameter(Mandatory)][string]$ClusterName,
    [ValidateSet('ControlPlane', 'Full')][string]$Mode = 'Full',
    [string]$Kubeconfig,
    [int]$ParticipantCount = 0,
    [ValidateRange(1, 120)][int]$TimeoutMinutes = 15,
    [string]$OutputDirectory = './health-results'
)

$ErrorActionPreference = 'Stop'
if ($Mode -eq 'Full' -and -not $Kubeconfig) { throw 'Full mode requires -Kubeconfig (organizer, converted with kubelogin).' }
Import-Module Pester -MinimumVersion 5.7.1 -MaximumVersion 5.999.999 -ErrorAction Stop
$platform = @{
    SubscriptionId    = $SubscriptionId
    ResourceGroupName = $ResourceGroupName
    ClusterName       = $ClusterName
    Kubeconfig        = if ($Kubeconfig) { (Resolve-Path -LiteralPath $Kubeconfig).Path } else { $null }
    ParticipantCount  = $ParticipantCount
}
$data = @{ Platform = $platform; Mode = $Mode; TimeoutSeconds = $TimeoutMinutes * 60; ResourceRoot = $PSScriptRoot }
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$configuration = New-PesterConfiguration
$configuration.Run.Container = New-PesterContainer -Path (Join-Path $PSScriptRoot 'tests/shared-platform.health.tests.ps1') -Data $data
$configuration.Run.PassThru = $true
$configuration.Output.Verbosity = 'Detailed'
$configuration.TestResult.Enabled = $true
$configuration.TestResult.OutputFormat = 'NUnitXml'
$configuration.TestResult.OutputPath = Join-Path $OutputDirectory 'shared-platform-health.xml'
$result = Invoke-Pester -Configuration $configuration
if ($result.FailedCount) { exit 1 }
if ($Mode -eq 'ControlPlane') { Write-Warning 'Control-plane checks passed. Runtime health has NOT been verified.' }
