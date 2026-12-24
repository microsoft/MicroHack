# Local-only runner for labautomation/deploy-lab.ps1 (facilitators and builders; participants never run this).
# Put it OUTSIDE labautomation/ (for example dev/run-local.ps1), so the platform never picks it up.
#
# Preferred: the platform-like container from the template README, which ships the real helper stand-ins:
#   docker run -it -v '.\labautomation:/app' --rm "ghcr.io/qxsch/adminpwsh:latest"
# This script is the lightweight alternative: it defines simplified stand-ins for the platform helpers,
# runs the shared hook, pre-creates the resource group like the platform does, and passes your signed-in
# user's object ID. It is NOT identical to the platform; use it to test logic and the parameter contract.
#
# Prereqs: Connect-AzAccount and (if the lab uses the CLI) az login, both on the same subscription.

param(
    [string]$SubscriptionId = ((Get-AzContext -ErrorAction SilentlyContinue).Subscription.Id),
    [ValidateSet('resourcegroup', 'resourcegroup-with-subscriptionowner', 'subscription')]
    [string]$DeploymentType = 'resourcegroup',
    [string]$ResourceGroupName = 'rg-aigw-local',
    [string[]]$PreferredLocation = @('swedencentral'),
    [string[]]$AllowedEntraUserIds = @(),
    [switch]$SkipSharedHook
)

$ErrorActionPreference = 'Stop'
if (-not $SubscriptionId) { throw 'No subscription in context. Run Connect-AzAccount first, or pass -SubscriptionId.' }
if ((Get-AzContext).Subscription.Id -ne $SubscriptionId) { throw "Az context is not on $SubscriptionId. Select it first (locally only)." }
if ($AllowedEntraUserIds.Count -eq 0) {
    $me = (Get-AzADUser -SignedIn -ErrorAction SilentlyContinue).Id
    if (-not $me) { throw 'Could not resolve your Entra object ID. Pass -AllowedEntraUserIds.' }
    $AllowedEntraUserIds = @($me)
}

# ---- simplified stand-ins for platform helpers (only defined when the real ones are absent) ----
if (-not (Get-Command Get-MhhStableHash -ErrorAction SilentlyContinue)) {
    function global:Get-MhhStableHash {
        param([Parameter(Position = 0, ValueFromRemainingArguments = $true)][object[]]$Value, [ValidateRange(12, 64)][int]$Length = 24)
        $joined = (@($Value | ForEach-Object { $_ }) -join '|'); if (-not $joined) { $joined = 'default' }
        $bytes = [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($joined))
        (-join ($bytes | ForEach-Object { $_.ToString('x2') })).Substring(0, $Length)
    }
}
if (-not (Get-Command New-MhhStablePassword -ErrorAction SilentlyContinue)) {
    function global:New-MhhStablePassword {
        param([Parameter(Mandatory = $true)][string]$Purpose, [int]$Length = 20)
        $seed = "$SubscriptionId|$ResourceGroupName|$($AllowedEntraUserIds -join ',')|$Purpose"
        $h = [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($seed))
        $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
        $core = -join ($h[0..($Length - 5)] | ForEach-Object { $chars[$_ % $chars.Length] })
        "$core" + 'Aa7!'
    }
}
if (-not (Get-Command Update-MhhToken -ErrorAction SilentlyContinue)) {
    function global:Update-MhhToken { }
}
if (-not (Get-Command Get-MhhLabUser -ErrorAction SilentlyContinue)) {
    function global:Get-MhhLabUser {
        param([string[]]$EntraObjectIds = $AllowedEntraUserIds)
        foreach ($id in $EntraObjectIds) { $u = Get-AzADUser -ObjectId $id; [pscustomobject]@{ Id = $u.Id; UserPrincipalName = $u.UserPrincipalName; DisplayName = $u.DisplayName } }
    }
}
if (-not (Get-Command Get-MhhFoundryModelCapacity -ErrorAction SilentlyContinue)) {
    # Stand-in: reports every model as Unknown, so deploy-lab.ps1 offers every capacity tier and the
    # deployment itself shows whether the quota fits.
    function global:Get-MhhFoundryModelCapacity {
        param([string]$Location, [string]$Model, [string]$Version, [string]$Sku, [long]$Target, [long]$Minimum = 1,
            [string]$ModelFormat = 'OpenAI', [string]$AccountKind)
        return [ordered]@{ Ok = $false; Status = 'Unknown'; Capacity = $null; Reason = @{ Code = 'LocalRun'; Message = 'not checked in a local run' } }
    }
}
if (-not (Get-Command Invoke-MhhDeploymentWithRegionFallback -ErrorAction SilentlyContinue)) {
    # Stand-in: like the platform helper, a lab whose deployment already succeeded is returned as it is, and otherwise
    # each region's variations are tried in order. Unlike the platform helper it never deletes a resource group that
    # has resources: a region other than the group's own is then skipped.
    function global:Invoke-MhhDeploymentWithRegionFallback {
        param(
            [string[]]$PreferredLocations, [string]$ResourceGroupName, [string[]]$RgOwnerEntraObjectIds,
            [string]$TemplateFile, [hashtable]$TemplateParameterObject = @{}, [string]$DeploymentName = 'lab',
            [scriptblock]$Variations, [string[]]$VariationKeys = @()
        )
        $group = Get-AzResourceGroup -Name $ResourceGroupName -ErrorAction SilentlyContinue
        if ($group) {
            $previous = Get-AzResourceGroupDeployment -ResourceGroupName $ResourceGroupName -Name $DeploymentName -ErrorAction SilentlyContinue
            if ($previous -and $previous.ProvisioningState -eq 'Succeeded') {
                Write-Host "[local] SKIP '$DeploymentName' already succeeded in '$($group.Location)'."
                $values = @{}
                foreach ($key in $VariationKeys) { $values[$key] = $previous.Parameters[$key].Value }
                $outputs = @{}
                foreach ($key in $previous.Outputs.Keys) { $outputs[$key] = $previous.Outputs[$key].Value }
                return @{ Success = $true; Skipped = $true; LocationUsed = $group.Location; Values = $values; Outputs = $outputs; DeploymentResult = $previous }
            }
        }
        foreach ($region in $PreferredLocations) {
            if ($group -and $group.Location -ne $region) {
                if (Get-AzResource -ResourceGroupName $ResourceGroupName -ErrorAction SilentlyContinue | Select-Object -First 1) {
                    Write-Warning "[local] Skipping region '$region': resource group '$ResourceGroupName' has resources in '$($group.Location)'."
                    continue
                }
            }
            $choices = @(if ($Variations) { & $Variations $region } else { @{} })
            foreach ($values in $choices) {
                $group = Get-AzResourceGroup -Name $ResourceGroupName -ErrorAction SilentlyContinue
                if ($group -and $group.Location -ne $region) {
                    Remove-AzResourceGroup -Name $ResourceGroupName -Force | Out-Null
                    $group = $null
                }
                if (-not $group) { $group = New-AzResourceGroup -Name $ResourceGroupName -Location $region }
                Write-Host "[local] Deploying '$DeploymentName' in '$region' with $(($values.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ', ')."
                try {
                    $result = New-AzResourceGroupDeployment -Name $DeploymentName -ResourceGroupName $ResourceGroupName `
                        -TemplateFile $TemplateFile -TemplateParameterObject ($TemplateParameterObject + $values) -ErrorAction Stop
                    if ($result.ProvisioningState -eq 'Succeeded') {
                        $outputs = @{}
                        foreach ($key in $result.Outputs.Keys) { $outputs[$key] = $result.Outputs[$key].Value }
                        return @{ Success = $true; Skipped = $false; LocationUsed = $region; Values = $values; Outputs = $outputs; DeploymentResult = $result }
                    }
                    Write-Warning "[local] Deployment ended as '$($result.ProvisioningState)'; trying the next variation."
                } catch {
                    Write-Warning "[local] Deployment in '$region' failed; trying the next variation. $($_.Exception.Message)"
                }
            }
        }
        throw "RegionFallbackExhausted: no preferred region ($($PreferredLocations -join ', ')) could host the lab."
    }
}

$labautomation = Join-Path $PSScriptRoot '..' 'labautomation'

if (-not $SkipSharedHook -and (Test-Path (Join-Path $labautomation 'shared-deploy-lab.ps1'))) {
    Write-Host "[local] shared-deploy-lab.ps1"
    & (Join-Path $labautomation 'shared-deploy-lab.ps1') -SubscriptionId $SubscriptionId -PreferredLocation $PreferredLocation -AllowedEntraUserIds $AllowedEntraUserIds
}

if ($DeploymentType -ne 'subscription') {
    # The platform pre-creates the RG and grants the participant Owner on it.
    if (-not (Get-AzResourceGroup -Name $ResourceGroupName -ErrorAction SilentlyContinue)) {
        New-AzResourceGroup -Name $ResourceGroupName -Location $PreferredLocation[0] | Out-Null
    }
} else { $ResourceGroupName = '' }

Write-Host "[local] deploy-lab.ps1 ($DeploymentType)"
$results = & (Join-Path $labautomation 'deploy-lab.ps1') -DeploymentType $DeploymentType -SubscriptionId $SubscriptionId `
    -ResourceGroupName $ResourceGroupName -PreferredLocation $PreferredLocation -AllowedEntraUserIds $AllowedEntraUserIds

Write-Host "`n[local] Credentials the dashboard would show:"
$results | Where-Object { $_ -is [hashtable] -and $_.ContainsKey('HackboxCredential') } |
    ForEach-Object { '{0,-28} {1}' -f $_.HackboxCredential.name, $_.HackboxCredential.value }
