<#
.SYNOPSIS
Deploys the Air-Gapped Agentic Edge AI lab resources into a participant's resource group.
.DESCRIPTION
Provisions the Edge Host VM (16 vCPU Ubuntu 24.04 with K3s, Standard_D16s_v5 or the next available equivalent size),
Azure Bastion, Schema Registry Storage Account, and Key Vault, then emits
HackboxCredential entries to the participant dashboard.
.PARAMETER DeploymentType
Defines the deployment scope; allowed values are subscription, resourcegroup, or resourcegroup-with-subscriptionowner.
.PARAMETER SubscriptionId
Specifies the Azure subscription that contains the lab resources.
.PARAMETER ResourceGroupName
In case of resourcegroup deployment, specifies the target resource group name.
.PARAMETER PreferredLocation
Specifies the preferred Azure regions (ordered by preference) for resource deployment.
.PARAMETER AllowedEntraUserIds
Optional list of Entra user object IDs permitted to access the lab resources.
#>
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('subscription', 'resourcegroup', 'resourcegroup-with-subscriptionowner')]
    [string]$DeploymentType,

    [Parameter(Mandatory = $true)]
    [string]$SubscriptionId,

    [string]$ResourceGroupName = '',

    [string[]]$PreferredLocation = @(),

    [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = 'Stop'
$scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Definition
$templatePath = Join-Path (Split-Path -Parent $scriptPath) 'resources\infra\main.bicep'

if ($DeploymentType -ne 'subscription' -and [string]::IsNullOrEmpty($ResourceGroupName)) {
    throw "ResourceGroupName must be provided when DeploymentType is '$DeploymentType'."
}

$effectiveLocation = if ($PreferredLocation.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($PreferredLocation[0])) {
    $PreferredLocation[0]
}
else {
    'swedencentral'
}

if ($DeploymentType -eq 'subscription') {
    $stableHash = Get-MhhStableHash $AllowedEntraUserIds -Length 12
    $effectiveResourceGroup = "rg-edgeai-$stableHash"
    if (-not (Get-AzResourceGroup -Name $effectiveResourceGroup -ErrorAction SilentlyContinue)) {
        New-AzResourceGroup -Name $effectiveResourceGroup -Location $effectiveLocation | Out-Null
    }
}
else {
    $effectiveResourceGroup = $ResourceGroupName
}

$adminUsername = 'edgeadmin'
# Same password on every run for this lab, so the one on the dashboard keeps working after a rerun or a region fallback.
$adminPassword = New-MhhStablePassword -Purpose 'edge-admin'
$participantObjectId = if ($AllowedEntraUserIds.Count -gt 0) { $AllowedEntraUserIds[0] } else { '' }

# Edge host sizes in order of preference. All have 16 vCPUs, 64 GiB RAM, Premium SSD and Gen2 image support,
# which is what K3s, Azure IoT Operations and the Foundry Local CPU models need. Each size uses its own vCPU quota family.
$vmSizeCandidates = @('Standard_D16s_v5', 'Standard_D16as_v5', 'Standard_D16ds_v5', 'Standard_D16s_v4', 'Standard_D16as_v4')

# Returns the candidate sizes that the region offers to this subscription without restrictions
# and that fit the free vCPU quota (regional total and size family), in order of preference.
function Get-LabVmSizesForRegion {
    param(
        [Parameter(Mandatory = $true)][string]$Location,
        [Parameter(Mandatory = $true)][string[]]$Candidates
    )
    $skus = @(Get-AzComputeResourceSku -Location $Location -ErrorAction Stop |
        Where-Object { $_.ResourceType -eq 'virtualMachines' -and $_.Name -in $Candidates })
    $usage = @(Get-AzVMUsage -Location $Location -ErrorAction Stop)
    $regional = $usage | Where-Object { $_.Name.Value -eq 'cores' } | Select-Object -First 1
    $regionalFree = if ($regional) { $regional.Limit - $regional.CurrentValue } else { [int]::MaxValue }
    $usable = @()
    foreach ($size in $Candidates) {
        $sku = $skus | Where-Object { $_.Name -eq $size } | Select-Object -First 1
        if (-not $sku) {
            Write-Warning "[$Location] $size is not offered in this region."
            continue
        }
        $restriction = @($sku.Restrictions | Where-Object { $_.Type -eq 'Location' }) | Select-Object -First 1
        if ($restriction) {
            Write-Warning "[$Location] $size is restricted for this subscription ($($restriction.ReasonCode))."
            continue
        }
        $vcpus = [int](($sku.Capabilities | Where-Object { $_.Name -eq 'vCPUs' }).Value)
        $family = $usage | Where-Object { $_.Name.Value -eq $sku.Family } | Select-Object -First 1
        $familyFree = if ($family) { $family.Limit - $family.CurrentValue } else { [int]::MaxValue }
        if ($familyFree -lt $vcpus -or $regionalFree -lt $vcpus) {
            Write-Warning "[$Location] $size needs $vcpus vCPUs; free quota is $familyFree in $($sku.Family) and $regionalFree in total."
            continue
        }
        $usable += $size
    }
    return , $usable
}

$regionsToTry = @($PreferredLocation | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })

# A rerun keeps the size and the region of an edge host that already exists, so the lab is not resized under the
# participant. Only that region is tried: in any other region the helper would recreate the resource group.
# A failed read stops the run, so an existing lab never looks new.
$groupRead = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/resourceGroups/${effectiveResourceGroup}?api-version=2021-04-01"
if ($groupRead.StatusCode -notin 200, 404) {
    throw "Could not read resource group '$effectiveResourceGroup' (HTTP $($groupRead.StatusCode)); nothing was changed, re-run."
}
$existingVm = if ($groupRead.StatusCode -eq 200) {
    Get-AzVM -ResourceGroupName $effectiveResourceGroup -ErrorAction Stop |
        Where-Object { $_.Name -like 'edgeai-host-*' } | Select-Object -First 1
}
if ($existingVm) {
    $regionsToTry = @($existingVm.Location)
}

$sizesByRegion = [ordered]@{}
foreach ($region in $regionsToTry) {
    Update-MhhToken | Out-Null
    if ($existingVm -and $existingVm.Location -eq $region) {
        $sizesByRegion[$region] = @($existingVm.HardwareProfile.VmSize)
        continue
    }
    try {
        $sizes = Get-LabVmSizesForRegion -Location $region -Candidates $vmSizeCandidates
    }
    catch {
        Write-Warning "Skipping region '$region': could not read VM sizes or vCPU quota. $($_.Exception.Message)"
        continue
    }
    if ($sizes.Count -eq 0) {
        Write-Warning "Skipping region '$region': no edge host size is available with enough free vCPU quota."
        continue
    }
    $sizesByRegion[$region] = $sizes
}
if ($sizesByRegion.Count -eq 0) {
    throw "No preferred region ($($regionsToTry -join ', ')) offers one of $($vmSizeCandidates -join ', ') with 16 free vCPUs of quota."
}

# The participant creates the Arc connected cluster, Device Registry and Azure IoT Operations resources in one
# control-plane region. Azure IoT Operations supports Arc-enabled clusters only in some regions, see
# https://learn.microsoft.com/azure/iot-operations/overview-support#supported-regions. These are the European ones,
# in order of preference. Some subscriptions are refused new resources in a region (RequestDisallowedByAzure),
# so each candidate gets a read-only preflight validation of a connected cluster. Nothing is created.
$arcLocationCandidates = @('westeurope', 'northeurope', 'germanywestcentral')

function Test-LabArcLocation {
    param(
        [Parameter(Mandatory = $true)][string]$Location,
        [Parameter(Mandatory = $true)][string]$ResourceGroupName
    )
    $template = @{
        '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentTemplate.json#'
        contentVersion = '1.0.0.0'
        resources      = @(
            @{
                type       = 'Microsoft.Kubernetes/connectedClusters'
                apiVersion = '2024-01-01'
                name       = 'edgeai-arc-region-probe'
                location   = $Location
                identity   = @{ type = 'SystemAssigned' }
                properties = @{ agentPublicKeyCertificate = '' }
            }
        )
    }
    $validation = @(Test-AzResourceGroupDeployment -ResourceGroupName $ResourceGroupName -TemplateObject $template -ErrorAction Stop)
    if ($validation.Count -eq 0) { return $true }
    $details = $validation | ConvertTo-Json -Depth 10 -Compress
    if ($details -match 'RequestDisallowedByAzure|RequestDisallowedByPolicy|LocationNotAvailableForResourceType') {
        Write-Warning "[$Location] Arc connected clusters are refused in this subscription: $($validation[0].Message)"
        return $false
    }
    # Any other validation message (for example about the dummy agent certificate) does not block the region.
    return $true
}

function Get-LabProviderLocations {
    param([string]$Namespace, [string]$ResourceType)
    $type = (Get-AzResourceProvider -ProviderNamespace $Namespace -ErrorAction Stop).ResourceTypes |
        Where-Object { $_.ResourceTypeName -eq $ResourceType } | Select-Object -First 1
    return @($type.Locations | ForEach-Object { ($_ -replace '\s', '').ToLowerInvariant() })
}

# A rerun keeps the region of a connected cluster the participant already created.
$existingArcCluster = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.Kubernetes/connectedClusters' -ErrorAction SilentlyContinue |
    Select-Object -First 1
$arcControlPlaneLocation = $null
if ($existingArcCluster) {
    $arcControlPlaneLocation = $existingArcCluster.Location
}
else {
    Update-MhhToken | Out-Null
    try {
        $arcRegions = Get-LabProviderLocations -Namespace 'Microsoft.Kubernetes' -ResourceType 'connectedClusters'
        $aioRegions = Get-LabProviderLocations -Namespace 'Microsoft.IoTOperations' -ResourceType 'instances'
    }
    catch {
        Write-Warning "Could not read the Arc and IoT Operations provider regions. $($_.Exception.Message)"
        $arcRegions = @(); $aioRegions = @()
    }
    foreach ($candidate in $arcLocationCandidates) {
        if ($arcRegions.Count -gt 0 -and $candidate -notin $arcRegions) { Write-Warning "[$candidate] Microsoft.Kubernetes/connectedClusters is not offered."; continue }
        if ($aioRegions.Count -gt 0 -and $candidate -notin $aioRegions) { Write-Warning "[$candidate] Microsoft.IoTOperations/instances is not offered."; continue }
        try {
            if (Test-LabArcLocation -Location $candidate -ResourceGroupName $effectiveResourceGroup) {
                $arcControlPlaneLocation = $candidate
                break
            }
        }
        catch {
            # The probe is best effort. If it cannot run, keep the preferred region.
            Write-Warning "[$candidate] Arc region preflight failed to run, using it anyway. $($_.Exception.Message)"
            $arcControlPlaneLocation = $candidate
            break
        }
    }
    if (-not $arcControlPlaneLocation) {
        Write-Warning "Every Arc control-plane candidate ($($arcLocationCandidates -join ', ')) was refused. Using $($arcLocationCandidates[0]); the participant must pick another supported region."
        $arcControlPlaneLocation = $arcLocationCandidates[0]
    }
}
Write-Host "Arc and Azure IoT Operations control-plane region: $arcControlPlaneLocation"

# Updates a lab that already exists, in its own region, with a plain incremental deployment. Called without
# -DeploymentName, Invoke-MhhDeploymentWithRegionFallback can delete and recreate the resource group when a
# rerun fails (its Recycle phase); this never does, so a transient error on a rerun cannot wipe a working lab.
# It returns the helper's LocationUsed and Outputs fields.
# TODO: move to one helper call with a stable -DeploymentName and -Variations (per-region sizing), available
# from MicrohackJobRunner 1.25.0, and remove this function. Adding only -DeploymentName to the per-region loop
# is not enough: the helper stops when a failed named deployment is in a region outside PreferredLocations.
function Invoke-LabInPlaceDeployment {
    param(
        [Parameter(Mandatory = $true)][string]$ResourceGroupName,
        [Parameter(Mandatory = $true)][string]$Location,
        [Parameter(Mandatory = $true)][string]$TemplateFile,
        [Parameter(Mandatory = $true)][hashtable]$TemplateParameterObject,
        [Parameter(Mandatory = $true)][string]$Name
    )
    $lastError = ''
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
        try {
            $result = New-AzResourceGroupDeployment -Name $Name -ResourceGroupName $ResourceGroupName -Mode Incremental `
                -TemplateFile $TemplateFile -TemplateParameterObject $TemplateParameterObject -ErrorAction Stop
            if ($result.ProvisioningState -eq 'Succeeded') {
                $outputs = @{}
                if ($result.Outputs) { foreach ($key in $result.Outputs.Keys) { $outputs[$key] = $result.Outputs[$key].Value } }
                return [pscustomobject]@{ Success = $true; LocationUsed = $Location; DeploymentName = $Name; Outputs = $outputs; DeploymentResult = $result }
            }
            $lastError = "deployment '$Name' ended in state '$($result.ProvisioningState)'"
        }
        catch { $lastError = $_.Exception.Message }
        if ($attempt -eq 1) {
            Write-Warning "Updating the lab in '$Location' failed; retrying once in place in 60 seconds. $lastError"
            Start-Sleep -Seconds 60
        }
    }
    throw "This lab could not be updated in '$Location'. Its resources were kept; re-run the deployment. Last error: $lastError"
}
# Round 1 deploys the first usable size of every region, with region fallback. If every region fails
# (for example AllocationFailed), the next round tries the next usable size in each region.
$deploymentResult = $null
$lastFailure = $null
for ($round = 0; $null -eq $deploymentResult; $round++) {
    $roundRegions = @($sizesByRegion.Keys | Where-Object { $sizesByRegion[$_].Count -gt $round })
    if ($roundRegions.Count -eq 0) { throw $lastFailure }
    $vmSizeByLocation = @{}
    foreach ($region in $roundRegions) { $vmSizeByLocation[$region] = $sizesByRegion[$region][$round] }
    Write-Host "Edge host size per region (round $($round + 1)): $(($roundRegions | ForEach-Object { "$_=$($vmSizeByLocation[$_])" }) -join ', ')"
    Update-MhhToken | Out-Null
    $templateParameters = @{
        edgeProfile         = 'fast-k3s'
        adminUsername       = $adminUsername
        adminPasswordOrKey  = $adminPassword
        authType            = 'password'
        deployBastion       = $true
        participantObjectId = $participantObjectId
        vmSizeByLocation    = $vmSizeByLocation
        arcControlPlaneLocation = $arcControlPlaneLocation
    }
    try {
        $deploymentResult = if ($existingVm) {
            Invoke-LabInPlaceDeployment -ResourceGroupName $effectiveResourceGroup -Location $existingVm.Location `
                -TemplateFile $templatePath -TemplateParameterObject $templateParameters -Name 'edgeai'
        }
        else {
            Invoke-MhhDeploymentWithRegionFallback `
                -PreferredLocations    $roundRegions `
                -ResourceGroupName     $effectiveResourceGroup `
                -RgOwnerEntraObjectIds $AllowedEntraUserIds `
                -TemplateFile          $templatePath `
                -TemplateParameterObject $templateParameters
        }
    }
    catch {
        if ("$($_.Exception.Message)" -notmatch 'RegionFallbackExhausted') { throw }
        Write-Warning "Every region failed with the sizes of round $($round + 1). Trying the next size in each region."
        $lastFailure = $_
    }
}
Write-Host "Edge host deployed in $($deploymentResult.LocationUsed) as $($deploymentResult.Outputs.vmSizeUsed)."

$outputs = $deploymentResult.Outputs
$tenantId = (Get-AzContext).Tenant.Id
$rgPortalUrl = "https://portal.azure.com/#@$tenantId/resource/subscriptions/$SubscriptionId/resourceGroups/$effectiveResourceGroup/overview"
$vmPortalUrl = "https://portal.azure.com/#@$tenantId/resource/subscriptions/$SubscriptionId/resourceGroups/$effectiveResourceGroup/providers/Microsoft.Compute/virtualMachines/$($outputs.edgeVmName)/connect"

@{ 'HackboxCredential' = @{ name = 'ResourceGroupName'; value = $effectiveResourceGroup; note = 'Lab Resource Group containing the Edge Host VM and supporting resources' } }
@{ 'HackboxCredential' = @{ name = 'AzurePortalResourceGroupUrl'; value = $rgPortalUrl; note = 'Direct link to your lab Resource Group in the Azure Portal' } }
@{ 'HackboxCredential' = @{ name = 'EdgeHostVmName'; value = $outputs.edgeVmName; note = 'Ubuntu 24.04 K3s Edge Host VM (connect via Azure Bastion)' } }
@{ 'HackboxCredential' = @{ name = 'AzurePortalEdgeVmUrl'; value = $vmPortalUrl; note = 'Direct link to connect to your Edge Host VM via Azure Bastion' } }
@{ 'HackboxCredential' = @{ name = 'EdgeHostAdminUsername'; value = $adminUsername; note = 'SSH / Bastion username for the Edge Host VM' } }
@{ 'HackboxCredential' = @{ name = 'EdgeHostAdminPassword'; value = $adminPassword; note = 'SSH / Bastion password for the Edge Host VM' } }
@{ 'HackboxCredential' = @{ name = 'ArcClusterName'; value = $outputs.arcClusterSuggestedName; note = 'Name to use for CLUSTER_NAME when onboarding K3s to Azure Arc in Challenge 1' } }
@{ 'HackboxCredential' = @{ name = 'ArcControlPlaneLocation'; value = $arcControlPlaneLocation; note = 'Region to use for ARC_LOCATION: the Arc cluster, Device Registry and Azure IoT Operations resources. Checked for this subscription at deploy time.' } }
@{ 'HackboxCredential' = @{ name = 'SchemaStorageAccount'; value = $outputs.schemaStorageAccountName; note = 'HNS-enabled Storage Account for Azure IoT Operations Schema Registry' } }
@{ 'HackboxCredential' = @{ name = 'EdgeManagedIdentityClientId'; value = $outputs.userAssignedIdentityClientId; note = 'Client ID of the User-Assigned Managed Identity attached to the Edge Host VM' } }
