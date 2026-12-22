<#
.SYNOPSIS
Deploys the lab resources scoped to a subscription or resource group.
.DESCRIPTION
Provides a controlled deployment flow for lab environments, optionally limited to a resource group and specific Entra user IDs.
.PARAMETER DeploymentType
Defines the deployment scope; allowed values are subscription or resourcegroup.
.PARAMETER SubscriptionId
Specifies the Azure subscription that contains the lab resources.
.PARAMETER ResourceGroupName
In case of resourcegroup deployment, specifies the target resource group name.
.PARAMETER PreferredLocation
Specifies the preferred Azure regions (ordered by preference) for resource deployment. An empty array indicates no preference.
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

$ErrorActionPreference = 'Stop'

$scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Definition
Write-Host "[$SubscriptionId] Running deploy-lab.ps1 in $scriptPath"

# Lab environment configuration
$environmentName = "sqlhack"
$sharedResourceGroupName = "rg-sqlhack-shared"
$adminUsername = "DemoUser"
$adminPassword = New-MhhStablePassword -Purpose 'vm-admin' -SubscriptionId $SubscriptionId -ResourceGroupName "Default"
$sqlMiAdminUsername = "DemoUser"
$sqlMiAdminPassword = New-MhhStablePassword -Purpose 'sqlmi-admin' -SubscriptionId $SubscriptionId -ResourceGroupName "Default"

# Template file path
$templatePath = Join-Path $scriptPath "infra"
$template = Join-Path $templatePath "main.bicep"
Write-Host "[$SubscriptionId] Deploying lab resources from template $template"

#if ($AllowedEntraUserIds.Count -eq 0) {
#    throw "No Entra user object ID was provided. The MicroHack platform must pass at least one value in AllowedEntraUserIds."
#}

# The team VM joins the shared VNet, so it must be deployed in the region the shared deployment ended up in
$sharedVnet = Get-AzVirtualNetwork -ResourceGroupName $sharedResourceGroupName -Name 'SQLHACK-SHARED-VNET' -ErrorAction Stop
$effectiveLocation = ($sharedVnet.Location -replace '\s', '').ToLowerInvariant()
$deploymentLocations = @($effectiveLocation)
Write-Host "[$SubscriptionId] Team VM region is pinned to the shared VNet region '$effectiveLocation'."

# set the effective resource group based on deployment type (example)
if($DeploymentType -eq 'subscription') {
    $stableHash = Get-MhhStableHash -Value $AllowedEntraUserIds -Length 24
    $effectiveResourceGroup = "lab-$stableHash"
    Write-Host "Deploying lab resources at the subscription level in subscription $SubscriptionId..."
    if(-not (Get-AzResourceGroup -Name $effectiveResourceGroup -ErrorAction SilentlyContinue)) {
        Write-Host "Creating resource group '$effectiveResourceGroup' in location '$effectiveLocation'..."
        New-AzResourceGroup -Name $effectiveResourceGroup -Location $effectiveLocation -Verbose
    } else {
        Write-Host "Resource group '$effectiveResourceGroup' already exists."
    }
}
else {
    if ([string]::IsNullOrWhiteSpace($ResourceGroupName)) {
        throw "ResourceGroupName is empty for deployment type '$DeploymentType'. The MicroHack platform must provide the participant resource group."
    }
    $effectiveResourceGroup = $ResourceGroupName
}

Write-Host "[$SubscriptionId] Deploying to user: $($AllowedEntraUserIds[0])"

$me = Get-MhhLabUser -UserId @($AllowedEntraUserIds)[0]
Write-Host "Deploying for $($me.UserPrincipalName) ($($me.ShortName))"
$vmPostfix = "$(($me.ShortName -split "\.")[0])"
if ($vmPostfix.Length -gt 12) {
    $vmPostfix = $vmPostfix.Substring(0,12)
}
$vmPostfix = $vmPostfix -replace "_", "-"
$vmName = "VM-$vmPostfix"
$TeamName = $me.ShortName
$TeamName = $TeamName.ToUpper()
$SqlMiSysadminUser = $me.UserPrincipalName

# feed the effective resource group back to the console
#@{"HackboxCredential" = @{ name = "ResourceGroupName" ; value = $effectiveResourceGroup; note = "The name of the resource group where lab resources are deployed" }}
@{"HackboxCredential" = @{ name = "Team VM Name" ; value = $vmName; note = "The name of the Team VM"; group = 'Lab-General'}}
@{"HackboxCredential" = @{ name = "Team / Link Name" ; value = $TeamName; note = "Name of the Team (Prefix for DBs and to use as Link Name for SQLMI)"; group = 'Lab-General'}}
@{"HackboxCredential" = @{ name = "Local SQL Server Name" ; value = "legacySQL2017"; note = "SQL Alias for the SQL Server 2017 Developer Edition (localhost) on the Team VM (Windows Authentication)"; group = 'Lab-General'}}

$storageAccountName = Get-AzStorageAccount -ResourceGroupName $sharedResourceGroupName -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty StorageAccountName
$managedInstanceFQDN = Get-AzSqlInstance -ResourceGroupName $sharedResourceGroupName -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullyQualifiedDomainName

Write-Host "[$SubscriptionId] Using storage account: $storageAccountName"
Write-Host "[$SubscriptionId] Using managed instance FQDN: $managedInstanceFQDN"
Write-Host "[$SubscriptionId] Using Computer Name: $vmName"

# VM sizes in order of preference. The helper passes the parameter hashtable by reference and runs the PreDeployHook after the
# resource group was (re)created, so the hook can set the first size that is available in the region.
$teamVmSizes = @('Standard_D2s_v5', 'Standard_D2s_v4', 'Standard_D2as_v5')

$labDeploymentParameters = @{
    environmentName           = $environmentName
    location                  = $effectiveLocation
    sharedResourceGroupName   = $sharedResourceGroupName
    adminUsername             = $adminUsername
    adminPassword             = $adminPassword
    storageAccountName        = $storageAccountName
    managedInstanceFQDN       = $managedInstanceFQDN
    vmName                    = $vmName
    teamVmSize                = $teamVmSizes[0]
    TeamName                  = $TeamName
    sqlMiAdminUsername        = $sqlMiAdminUsername
    sqlMiAdminPassword        = $sqlMiAdminPassword
    SqlMiSysadminUser         = $SqlMiSysadminUser
}

# Deploy lab resources using Invoke-MhhDeploymentWithRegionFallback
$result = Invoke-MhhDeploymentWithRegionFallback `
    -PreferredLocations      $deploymentLocations `
    -ResourceGroupName       $effectiveResourceGroup `
    -RgOwnerEntraObjectIds   $AllowedEntraUserIds `
    -TemplateFile            $template `
    -TemplateParameterObject $labDeploymentParameters `
    -PreDeployHook {
        param($Location)

        $vmSkus = @(Get-AzComputeResourceSku -Location $Location | Where-Object { $_.ResourceType -eq 'virtualMachines' -and $_.Name -in $teamVmSizes })
        $vmUsages = @(Get-AzVMUsage -Location $Location)
        $totalCores = $vmUsages | Where-Object { $_.Name.Value -eq 'cores' }

        $chosenSize = $null
        foreach ($size in $teamVmSizes) {
            $sku = $vmSkus | Where-Object { $_.Name -eq $size } | Select-Object -First 1
            if (-not $sku -or ($sku.Restrictions | Where-Object { $_.Type -eq 'Location' })) { continue }

            $vCpus = [int](($sku.Capabilities | Where-Object { $_.Name -eq 'vCPUs' }).Value)
            $family = $vmUsages | Where-Object { $_.Name.Value -eq $sku.Family }
            if ($family -and ($family.Limit - $family.CurrentValue) -lt $vCpus) { continue }
            if ($totalCores -and ($totalCores.Limit - $totalCores.CurrentValue) -lt $vCpus) { continue }

            $chosenSize = $size
            break
        }

        if ($chosenSize) {
            $labDeploymentParameters.teamVmSize = $chosenSize
            Write-Host "[$SubscriptionId] $Location`: Team VM size $chosenSize."
        }
        else {
            Write-Warning "[$SubscriptionId] $Location`: none of the VM sizes ($($teamVmSizes -join ', ')) is available with enough quota; the deployment will fail."
        }
    }

Write-Host "[$SubscriptionId] Lab deployment completed successfully"
Write-Host "[$SubscriptionId] Lab Resource Group: $effectiveResourceGroup"
Write-Host "[$SubscriptionId] Shared Resource Group: $sharedResourceGroupName"
Write-Host "[$SubscriptionId] Result: $($result)"
