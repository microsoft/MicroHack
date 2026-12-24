# Local-only wrapper to run labautomation/deploy-lab.ps1 outside the MicroHack platform.
# Supplies the platform helpers (Get-MhhStableHash, New-MhhStablePassword, Get-MhhFoundryModelCapacity,
# Invoke-MhhDeploymentWithRegionFallback), creates the resource group (the platform does this for
# 'resourcegroup' labs) and passes your signed-in user's Entra object ID.
# For facilitators verifying the lab end to end; attendees never run this.
# Needs the Bicep CLI; if only the Azure CLI's copy is installed, the wrapper uses it.

param(
    [string]$SubscriptionId = ((Get-AzContext -ErrorAction SilentlyContinue).Subscription.Id),
    [string]$ResourceGroupName = "rg-decision-hack-local",
    [string]$Location = "swedencentral",
    [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = "Stop"

if (-not $SubscriptionId) {
    throw "No subscription in context. Run Connect-AzAccount first, or pass -SubscriptionId."
}
Set-AzContext -Subscription $SubscriptionId | Out-Null

if ($AllowedEntraUserIds.Count -eq 0) {
    $signedInId = (Get-AzADUser -SignedIn -ErrorAction SilentlyContinue).Id
    if (-not $signedInId) {
        throw "Could not resolve your Entra object ID. Pass -AllowedEntraUserIds <object-id> explicitly."
    }
    $AllowedEntraUserIds = @($signedInId)
}

# Platform-provided helper shim: deterministic, DNS-safe, lowercase hash.
function Get-MhhStableHash {
    param([Parameter(ValueFromRemainingArguments = $true)][object[]]$InputValues, [int]$Length = 12)
    $joined = (@($InputValues | ForEach-Object { $_ }) -join '|')
    if ([string]::IsNullOrEmpty($joined)) { $joined = "default" }
    $bytes = [System.Security.Cryptography.SHA256]::Create().ComputeHash([System.Text.Encoding]::UTF8.GetBytes($joined))
    return (-join ($bytes | ForEach-Object { $_.ToString('x2') })).Substring(0, $Length)
}

# Platform-provided helper shim: the same password on every run for this resource group and purpose.
# The platform keys it with a secret per lab; locally a random secret kept in your profile does the same job.
function New-MhhStablePassword {
    param([string]$Purpose = 'default', [int]$Length = 16)
    $secretFile = Join-Path $HOME '.mhh-local-password-secret'
    if (-not (Test-Path $secretFile)) { [Convert]::ToBase64String([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(32)) | Set-Content $secretFile -NoNewline }
    $hmac = [System.Security.Cryptography.HMACSHA256]::new([Convert]::FromBase64String((Get-Content $secretFile -Raw)))
    $chars = 'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789'
    $password = ''
    for ($i = 0; $password.Length -lt $Length; $i++) {
        $bytes = $hmac.ComputeHash([System.Text.Encoding]::UTF8.GetBytes("$SubscriptionId|$ResourceGroupName|$Purpose|$i"))
        $password += -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
    }
    return $password.Substring(0, $Length)
}

# Platform-provided helper shim: reports every model as Unknown, so deploy-lab.ps1 offers every capacity tier and
# the deployment itself shows whether the quota fits.
function Get-MhhFoundryModelCapacity {
    param([string]$Location, [string]$Model, [string]$Version, [string]$Sku, [long]$Target, [long]$Minimum = 1,
        [string]$ModelFormat = 'OpenAI', [string]$AccountKind)
    return [ordered]@{ Ok = $false; Status = 'Unknown'; Capacity = $null; Reason = @{ Code = 'LocalRun'; Message = 'not checked in a local run' } }
}

# Platform-provided helper shim: like the platform helper, a lab whose deployment already succeeded is returned as
# it is, and otherwise each region's variations are tried in order. Unlike the platform helper it never deletes a
# resource group that has resources: a region other than the group's own is then skipped.
function Invoke-MhhDeploymentWithRegionFallback {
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

# Az PowerShell compiles .bicep with the Bicep CLI on PATH; reuse the Azure CLI's copy if that is the only one.
if (-not (Get-Command bicep -ErrorAction SilentlyContinue)) {
    $cliBicep = Join-Path $HOME '.azure/bin'
    if (Test-Path (Join-Path $cliBicep 'bicep*')) {
        $env:PATH = "$cliBicep$([IO.Path]::PathSeparator)$env:PATH"
    } else {
        throw 'Bicep CLI not found. Run "az bicep install" or see https://aka.ms/bicep-install.'
    }
}

if (-not (Get-AzResourceGroup -Name $ResourceGroupName -ErrorAction SilentlyContinue)) {
    Write-Host "[INFO]  Creating resource group '$ResourceGroupName' in '$Location'..."
    New-AzResourceGroup -Name $ResourceGroupName -Location $Location | Out-Null
}

& "$PSScriptRoot\..\labautomation\deploy-lab.ps1" `
    -DeploymentType 'resourcegroup' `
    -SubscriptionId $SubscriptionId `
    -ResourceGroupName $ResourceGroupName `
    -PreferredLocation @($Location, "westeurope", "germanywestcentral") `
    -AllowedEntraUserIds $AllowedEntraUserIds