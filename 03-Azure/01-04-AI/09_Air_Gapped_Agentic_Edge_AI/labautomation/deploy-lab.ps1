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
# On the platform only labautomation is staged next to this script (as lab/); the rest of the hack sits under
# solutions/ and challenges/. Locally it is the parent folder. Find whichever holds the hack's 'resources' folder.
$hackRoot = @((Split-Path -Parent $scriptPath), (Join-Path (Split-Path -Parent $scriptPath) 'solutions'), (Join-Path (Split-Path -Parent $scriptPath) 'challenges')) |
    Where-Object { Test-Path (Join-Path $_ 'resources') } | Select-Object -First 1
if (-not $hackRoot) { throw "Could not find the hack's 'resources' folder next to '$scriptPath' or under solutions/ or challenges/." }
$templatePath = Join-Path $hackRoot 'resources\infra\main.bicep'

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
$participantObjectIds = @($AllowedEntraUserIds | Sort-Object -Unique)

# The platform injects Update-MhhToken. This no-ops when it is missing, for example in local runs.
function Update-LabToken {
    if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
}

# Edge host sizes in order of preference. All have 16 vCPUs, 64 GiB RAM, Premium SSD and Gen2 image support,
# which is what K3s, Azure IoT Operations and the Foundry Local CPU models need. Each size uses its own vCPU quota family.
$vmSizeCandidates = @('Standard_D16s_v5', 'Standard_D16as_v5', 'Standard_D16ds_v5', 'Standard_D16s_v4', 'Standard_D16as_v4')

$regionsToTry = @($PreferredLocation | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
if ($regionsToTry.Count -eq 0) { $regionsToTry = @($effectiveLocation) }

# The participant creates the Arc connected cluster, Device Registry and Azure IoT Operations resources in one
# control-plane region. Azure IoT Operations supports Arc-enabled clusters only in some regions, see
# https://learn.microsoft.com/azure/iot-operations/overview-support#supported-regions. These are the European ones,
# in order of preference. Some subscriptions are refused new resources in a region (RequestDisallowedByAzure),
# so each candidate gets a read-only preflight validation of a connected cluster. Nothing is created.
# This region does not depend on the edge host region.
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

# A rerun keeps the region of a connected cluster the participant already created, or else the region the lab
# deployment recorded, so the credential always matches the ArcControlPlaneLocation tag on the edge host.
Update-LabToken
$arcControlPlaneLocation = $null
$existingArcCluster = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.Kubernetes/connectedClusters' -ErrorAction SilentlyContinue |
    Select-Object -First 1
if ($existingArcCluster) {
    $arcControlPlaneLocation = $existingArcCluster.Location
}
else {
    $labRecord = try { Get-AzResourceGroupDeployment -ResourceGroupName $effectiveResourceGroup -Name 'lab' -ErrorAction Stop } catch { $null }
    if ($labRecord -and $labRecord.Parameters) {
        $recorded = $labRecord.Parameters.GetEnumerator() | Where-Object { $_.Key -eq 'arcControlPlaneLocation' } | Select-Object -First 1
        if ($recorded -and -not [string]::IsNullOrWhiteSpace([string]$recorded.Value.Value)) {
            $arcControlPlaneLocation = [string]$recorded.Value.Value
        }
    }
}
if (-not $arcControlPlaneLocation) {
    try {
        $arcRegions = Get-LabProviderLocations -Namespace 'Microsoft.Kubernetes' -ResourceType 'connectedClusters'
        $aioRegions = Get-LabProviderLocations -Namespace 'Microsoft.IoTOperations' -ResourceType 'instances'
    }
    catch {
        Write-Warning "Could not read the Arc and IoT Operations provider regions. $($_.Exception.Message)"
        $arcRegions = @(); $aioRegions = @()
    }
    # The preflight validates against the lab resource group. The platform creates it before this script runs;
    # if it does not exist (yet), the check is skipped and the first offered candidate is used.
    $canProbe = [bool](Get-AzResourceGroup -Name $effectiveResourceGroup -ErrorAction SilentlyContinue)
    if (-not $canProbe) {
        Write-Warning "Resource group '$effectiveResourceGroup' does not exist yet, so the Arc region preflight is skipped."
    }
    foreach ($candidate in $arcLocationCandidates) {
        if ($arcRegions.Count -gt 0 -and $candidate -notin $arcRegions) { Write-Warning "[$candidate] Microsoft.Kubernetes/connectedClusters is not offered."; continue }
        if ($aioRegions.Count -gt 0 -and $candidate -notin $aioRegions) { Write-Warning "[$candidate] Microsoft.IoTOperations/instances is not offered."; continue }
        if (-not $canProbe) {
            $arcControlPlaneLocation = $candidate
            break
        }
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

# Returns one variation per edge host size that the region offers to this subscription without restrictions
# and that fits the free vCPU quota (size family and regional total), most headroom first. Nothing skips the region.
$vmSizeVariations = {
    param($Location)
    Update-LabToken
    try {
        $sizes = Get-MhhVmSizes -Location $Location -Sizes $vmSizeCandidates -Count 1 -Order Headroom -Refresh
    }
    catch {
        Write-Warning "Skipping region '$Location': could not check the edge host sizes. $($_.Exception.Message)"
        return
    }
    if (@($sizes).Count -eq 0) {
        Write-Warning "Skipping region '$Location': no edge host size ($($vmSizeCandidates -join ', ')) is available to this subscription with 16 free vCPUs of quota."
        return
    }
    Write-Host "[$Location] Edge host sizes to try: $(($sizes | ForEach-Object { "$($_.VmSize) ($($_.Status))" }) -join ', ')"
    foreach ($size in $sizes) { @{ vmSize = [string]$size.VmSize } }
}

# One helper call for every preferred region. The stable -DeploymentName makes reruns safe: a lab that deployed
# returns its outputs without redeploying, and a failed or interrupted run retries in place first with the size it
# recorded. The template takes its region from the resource group, so a region fallback really moves the lab.
Update-LabToken
$deploymentResult = Invoke-MhhDeploymentWithRegionFallback `
    -PreferredLocations    $regionsToTry `
    -ResourceGroupName     $effectiveResourceGroup `
    -RgOwnerEntraObjectIds $AllowedEntraUserIds `
    -TemplateFile          $templatePath `
    -DeploymentName        'lab' `
    -TemplateParameterObject @{
        edgeProfile             = 'fast-k3s'
        adminUsername           = $adminUsername
        adminPasswordOrKey      = $adminPassword
        authType                = 'password'
        deployBastion           = $true
        participantObjectIds    = $participantObjectIds
        arcControlPlaneLocation = $arcControlPlaneLocation
    } `
    -Variations    $vmSizeVariations `
    -VariationKeys 'vmSize'
Update-LabToken
Write-Host "Edge host deployed in $($deploymentResult.LocationUsed) as $($deploymentResult.Values.vmSize)$(if ($deploymentResult.Skipped) { ' (already deployed, nothing changed)' })."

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
