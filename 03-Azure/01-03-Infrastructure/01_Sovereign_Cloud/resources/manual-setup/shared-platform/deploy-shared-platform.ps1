#Requires -Version 7.0
<#
.SYNOPSIS
Deploys the shared Challenge 5/7 AKS platform for a self-hosted Sovereign Cloud event.
.DESCRIPTION
Runs the same automation as the hosted Console path (labautomation/shared-platform.ps1):
compute preflight across compute-candidates.json, one AKS cluster with a confidential node
pool, the organizer-owned attestation agent and, per participant, three namespaces with
Azure RBAC, Pod Security baseline, quotas, network isolation and two virtual clusters.
Prints each participant's namespaces at the end; give participants their row.

Requires Az PowerShell and Azure CLI signed in to the same subscription, with Owner (or
User Access Administrator plus Contributor) on it. Rerun safely to add participants or to
converge after a failure; the cluster is never relocated.
.PARAMETER ParticipantObjectIds
Microsoft Entra object IDs of every participant (and coach who wants a lab namespace).
.PARAMETER PreferredLocation
Regions to try first; compute-candidates.json adds EU/EEA and UK fallbacks.
.EXAMPLE
./deploy-shared-platform.ps1 -ParticipantObjectIds (Get-Content ./participants.txt) -PreferredLocation swedencentral
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string[]]$ParticipantObjectIds,
    [string[]]$PreferredLocation = @('swedencentral', 'spaincentral')
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw 'Azure CLI is required. Sign in with az login first.' }
$context = Get-AzContext
if (-not $context) { throw 'Sign in with Connect-AzAccount first.' }
$cliSubscription = (& az account show --query id --output tsv --only-show-errors)
if ($LASTEXITCODE -ne 0 -or $cliSubscription -ne $context.Subscription.Id) {
    throw "Azure CLI and Az PowerShell must target the same subscription. Run: az account set --subscription $($context.Subscription.Id)"
}
foreach ($id in $ParticipantObjectIds) {
    $guid = [guid]::Empty
    if (-not [guid]::TryParse($id, [ref]$guid)) { throw "'$id' is not a Microsoft Entra object ID." }
}

# Stand-ins for the Console helpers (same contract as the hosted platform).
if (-not (Get-Command Get-MhhStableHash -ErrorAction SilentlyContinue)) {
    function global:Get-MhhStableHash {
        param([Parameter(Mandatory, Position = 0)][string[]]$Value, [ValidateRange(12, 64)][int]$Length = 24)
        $joined = (@($Value | ForEach-Object { $_.ToLowerInvariant() } | Sort-Object) -join '|')
        $bytes = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($joined))
        (-join ($bytes | ForEach-Object { $_.ToString('x2') })).Substring(0, $Length)
    }
}
if (-not (Get-Command Update-MhhToken -ErrorAction SilentlyContinue)) {
    function global:Update-MhhToken { }
}

$labautomation = Join-Path $PSScriptRoot '../../../labautomation'
. (Join-Path $labautomation 'quota-helpers.ps1')
. (Join-Path $labautomation 'shared-platform.ps1')

Write-Host "Deploying the shared platform for $($ParticipantObjectIds.Count) participants in subscription $($context.Subscription.Name)." -ForegroundColor Cyan
$platform = Invoke-MhhSharedPlatform -SubscriptionId $context.Subscription.Id -PreferredLocation $PreferredLocation -ParticipantObjectIds $ParticipantObjectIds

Write-Host ''
Write-Host "Shared AKS cluster : $($platform.ClusterName)"
Write-Host "Resource group     : $($platform.ResourceGroup) ($($platform.Location))"
Write-Host "Subscription       : $($context.Subscription.Id)"
Write-Host "Ready              : $($platform.ReadyLabs) of $($platform.TotalLabs) participants"
$ParticipantObjectIds | Sort-Object -Unique | ForEach-Object { Get-MhhLabNamespaces -ParticipantObjectId $_ } |
    Select-Object ObjectId, @{ n = 'Challenge5'; e = { $_.Lab } }, @{ n = 'AzureSite'; e = { $_.Azure } }, @{ n = 'EdgeSite'; e = { $_.Edge } } |
    Format-Table -AutoSize
