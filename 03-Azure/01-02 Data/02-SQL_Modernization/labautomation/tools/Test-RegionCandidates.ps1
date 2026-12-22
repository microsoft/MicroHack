<#
.SYNOPSIS
Checks candidate regions for the SQL Modernization MicroHack (read-only, for Azure Cloud Shell / PowerShell with Az).

.DESCRIPTION
For every region it checks the prerequisites of the shared and the lab deployment:
  - SQL Managed Instance: vCore quota left of the subscription and, if the capabilities API reports it, whether
    General Purpose / Gen5 with the required vCores is offered to the subscription
  - Microsoft.SqlVirtualMachine/sqlVirtualMachines is available (SQL IaaS extension for the ModernSQL VM)
  - Azure Arc-enabled SQL Server is supported in the region (static list from the Microsoft documentation)
  - VM sizes: no location restriction and enough vCPU quota (size family and regional total) for the ModernSQL VM and the lab VMs
Nothing is created. The result says what is possible on paper: SQL MI "General Purpose next-gen" (isGeneralPurposeV2) has no
capability flag that can be queried here, and a busy region can still reject a deployment.

.EXAMPLE
./Test-RegionCandidates.ps1
./Test-RegionCandidates.ps1 -RequireArc
./Test-RegionCandidates.ps1 -Locations southafricanorth, francecentral -LabCount 20
#>
[CmdletBinding()]
param(
    [string[]] $Locations = @(
        # Regions with Azure Arc-enabled SQL Server support
        'southafricanorth', 'francecentral', 'italynorth', 'switzerlandnorth', 'uaenorth', 'ukwest', 'uksouth', 'norwayeast', 'swedencentral',
        # Further EMEA regions with SQL Managed Instance but without Arc-enabled SQL Server (only matters with -RequireArc)
        'polandcentral', 'austriaeast', 'belgiumcentral', 'denmarkeast', 'israelcentral', 'qatarcentral'
    ),

    # Also require the Arc-enabled SQL Server region for the Ready column. Not needed by default: participants can choose any
    # supported region for the Arc resource when they onboard the ModernSQL VM, whatever region the VM is in.
    [switch] $RequireArc,

    # VM sizes in order of preference (same as the deployment scripts)
    [string[]] $VmSizes = @('Standard_D2s_v5', 'Standard_D2s_v4', 'Standard_D2as_v5'),

    # vCores of the managed instance (managedInstanceVCores in main-shared.bicep)
    [int] $RequiredVCores = 8,

    # Number of labs per subscription; every lab VM has 2 vCPUs, the ModernSQL VM 2 more
    [int] $LabCount = 40,

    [string] $SubscriptionId = (Get-AzContext).Subscription.Id
)

$ErrorActionPreference = 'Stop'
$requiredVmVCpus = 2 * ($LabCount + 1)

# Regions in which SQL Server enabled by Azure Arc is supported (Microsoft Learn: SQL Server enabled by Azure Arc, supported regions)
$arcSqlRegions = @('francecentral', 'germanywestcentral', 'italynorth', 'northeurope', 'norwayeast', 'southafricanorth', 'swedencentral',
    'switzerlandnorth', 'uaenorth', 'uksouth', 'ukwest', 'westeurope',
    'brazilsouth', 'canadacentral', 'canadaeast', 'centralus', 'eastus', 'eastus2', 'northcentralus', 'southcentralus', 'westcentralus', 'westus', 'westus2', 'westus3',
    'australiaeast', 'centralindia', 'japaneast', 'koreacentral', 'southeastasia')

Write-Host "Subscription: $SubscriptionId | MI vCores: $RequiredVCores | labs: $LabCount (need $requiredVmVCpus vCPUs for VMs)" -ForegroundColor Cyan

$sqlVmRegions = $null
try {
    $response = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/providers/Microsoft.SqlVirtualMachine?api-version=2021-04-01"
    $type = ($response.Content | ConvertFrom-Json).resourceTypes | Where-Object { $_.resourceType -eq 'sqlVirtualMachines' } | Select-Object -First 1
    $sqlVmRegions = @($type.locations | ForEach-Object { ($_ -replace '\s', '').ToLowerInvariant() })
}
catch { Write-Warning "Microsoft.SqlVirtualMachine regions could not be read: $($_.Exception.Message)" }

function Get-MiQuotaLeft([string] $Location) {
    $response = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/providers/Microsoft.Sql/locations/$Location/usages?api-version=2021-11-01"
    if ($response.StatusCode -ne 200) { return $null }
    $usage = ($response.Content | ConvertFrom-Json).value | Where-Object { $_.name -eq 'SubscriptionSQLManagedInstanceStandardSeriesVCoreQuota' } | Select-Object -First 1
    if (-not $usage) { return $null }
    [double]$usage.properties.limit - [double]$usage.properties.currentValue
}

# $true / $false when the capabilities API answers clearly, otherwise $null (unknown)
function Test-MiCapability([string] $Location) {
    $response = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/providers/Microsoft.Sql/locations/$Location/capabilities?include=supportedManagedInstanceVersions&api-version=2021-11-01"
    if ($response.StatusCode -ne 200) { return $null }

    $capabilities = $response.Content | ConvertFrom-Json
    $values = @($capabilities.supportedManagedInstanceVersions.supportedEditions |
        Where-Object { $_.name -eq 'GeneralPurpose' } |
        ForEach-Object { $_.supportedFamilies } | Where-Object { $_.name -eq 'Gen5' } |
        ForEach-Object { $_.supportedVcoresValues } | Where-Object { $_.value -eq $RequiredVCores })
    if ($values.Count -eq 0) { return $null }
    [bool]($values | Where-Object { $_.status -in 'Available', 'Default' })
}

function Get-VmSizeState([string] $Location, [object[]] $Skus, [object[]] $Usages) {
    $totalCores = $Usages | Where-Object { $_.Name.Value -eq 'cores' }
    foreach ($size in $VmSizes) {
        $sku = $Skus | Where-Object { $_.Name -eq $size } | Select-Object -First 1
        if (-not $sku) { [pscustomobject]@{ Size = $size; Fits = $false; Info = 'not offered' }; continue }
        if ($sku.Restrictions | Where-Object { $_.Type -eq 'Location' }) { [pscustomobject]@{ Size = $size; Fits = $false; Info = 'restricted' }; continue }

        $family = $Usages | Where-Object { $_.Name.Value -eq $sku.Family }
        $freeFamily = if ($family) { $family.Limit - $family.CurrentValue } else { $null }
        $freeTotal = if ($totalCores) { $totalCores.Limit - $totalCores.CurrentValue } else { $null }
        $fits = ($null -eq $freeFamily -or $freeFamily -ge $requiredVmVCpus) -and ($null -eq $freeTotal -or $freeTotal -ge $requiredVmVCpus)
        [pscustomobject]@{ Size = $size; Fits = $fits; Info = "free family $freeFamily / total $freeTotal" }
    }
}

$results = foreach ($location in $Locations) {
    $location = ($location -replace '\s', '').ToLowerInvariant()
    Write-Host "Checking $location ..." -ForegroundColor DarkGray

    $miQuota = $null; $miCapability = $null; $sizeStates = @()
    try { $miQuota = Get-MiQuotaLeft $location } catch { Write-Warning "$location`: MI quota: $($_.Exception.Message)" }
    try { $miCapability = Test-MiCapability $location } catch { Write-Warning "$location`: MI capabilities: $($_.Exception.Message)" }
    try {
        $skus = @(Get-AzComputeResourceSku -Location $location | Where-Object { $_.ResourceType -eq 'virtualMachines' -and $_.Name -in $VmSizes })
        $usages = @(Get-AzVMUsage -Location $location)
        $sizeStates = @(Get-VmSizeState -Location $location -Skus $skus -Usages $usages)
    }
    catch { Write-Warning "$location`: VM sizes: $($_.Exception.Message)" }

    $firstFit = $sizeStates | Where-Object { $_.Fits } | Select-Object -First 1
    $miQuotaOk = ($null -ne $miQuota -and $miQuota -ge $RequiredVCores)
    $sqlVmOk = ($null -eq $sqlVmRegions) -or ($sqlVmRegions -contains $location)
    $arcOk = $arcSqlRegions -contains $location

    [pscustomobject]@{
        Region       = $location
        MiQuotaLeft  = if ($null -eq $miQuota) { '?' } else { $miQuota }
        MiOffered    = if ($null -eq $miCapability) { '?' } else { $miCapability }
        SqlVmRp      = $sqlVmOk
        ArcSql       = $arcOk
        FirstVmSize  = if ($firstFit) { $firstFit.Size } else { '-' }
        Ready        = ($miQuotaOk -and $miCapability -ne $false -and $sqlVmOk -and ($arcOk -or -not $RequireArc) -and [bool]$firstFit)
        Details      = ($sizeStates | ForEach-Object { "$($_.Size): $(if ($_.Fits) { 'ok' } else { 'no' }) ($($_.Info))" }) -join '; '
    }
}

$results | Format-Table Region, MiQuotaLeft, MiOffered, SqlVmRp, ArcSql, FirstVmSize, Ready -AutoSize
Write-Host 'VM size details:' -ForegroundColor Cyan
$results | ForEach-Object { Write-Host ("  {0,-18} {1}" -f $_.Region, $_.Details) }
Write-Host "`nReady = MI quota >= $RequiredVCores, SQL IaaS extension, $(if ($RequireArc) { 'Arc SQL region' } else { 'Arc SQL region not required' }) and at least one VM size with quota for $LabCount labs." -ForegroundColor Cyan
Write-Host 'MiQuotaLeft 0: the subscription has no SQL Managed Instance vCore quota in this region; choose another region.' -ForegroundColor DarkGray
