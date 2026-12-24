<#
.SYNOPSIS
Deploys the per-participant resources for the Offline Industrial Copilot MicroHack.
.DESCRIPTION
Deploys an Azure Machine Learning workspace (challenge 5: train in the cloud) and an optional Windows 11 VM
that participants can use instead of their own laptop. Foundry Local itself is installed by the participant in challenge 1.
.PARAMETER DeploymentType
Defines the deployment scope; allowed values are subscription or resourcegroup.
.PARAMETER SubscriptionId
Specifies the Azure subscription that contains the lab resources.
.PARAMETER ResourceGroupName
In case of resourcegroup deployment, specifies the target resource group name.
.PARAMETER PreferredLocation
Specifies the preferred Azure regions (ordered by preference) for resource deployment. An empty array indicates no preference.
.PARAMETER AllowedEntraUserIds
Entra user object IDs of the participant who owns this lab.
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

$scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Definition

# Set to $false if every participant brings a laptop that can run Foundry Local.
$deployVm = $true

if($DeploymentType -eq 'resourcegroup' -and [string]::IsNullOrEmpty($ResourceGroupName)) {
    throw "ResourceGroupName must be provided when DeploymentType is 'resourcegroup'."
}

if($PreferredLocation.Count -gt 0) {
    $effectiveLocation = $PreferredLocation[0]
} else {
    $effectiveLocation = "swedencentral"
}

if($DeploymentType -eq 'subscription') {
    $stableHash = Get-MhhStablehash $AllowedEntraUserIds -Length 24
    $effectiveResourceGroup = "lab-$stableHash"
    Write-Host "Deploying lab resources at the subscription level in subscription $SubscriptionId..."
    if(-not (Get-AzResourceGroup -Name $effectiveResourceGroup -ErrorAction SilentlyContinue)) {
        Write-Host "Creating resource group '$effectiveResourceGroup' in location '$effectiveLocation'..."
        New-AzResourceGroup -Name $effectiveResourceGroup -Location $effectiveLocation -Verbose
    } else {
        Write-Host "Resource group '$effectiveResourceGroup' already exists."
    }
} else {
    $effectiveResourceGroup = $ResourceGroupName
}

if($AllowedEntraUserIds.Count -eq 0) {
    throw "At least one AllowedEntraUserIds value is required."
}

$resourceSuffix = (Get-MhhStablehash $AllowedEntraUserIds -Length 12).ToLower()

# Same password on every run for this lab, so the one on the dashboard keeps working after a re-run or a region fallback.
$vmPassword = New-MhhStablePassword -Purpose 'vm-admin'

@{"HackboxCredential" = @{ name = "ResourceGroupName"; value = $effectiveResourceGroup; note = "The resource group of your lab" }}
@{"HackboxCredential" = @{ name = "MachineLearningWorkspace"; value = "mlw-oic-$resourceSuffix"; note = "Azure Machine Learning workspace for challenge 5" }}

$template = Join-Path $scriptPath "main.bicep"
$templateParameters = @{
    resourceSuffix  = $resourceSuffix
    deployVm        = $deployVm
    vmAdminPassword = $vmPassword
}

# The platform injects Update-MhhToken. This no-ops when it is missing, for example in local runs.
function Update-LabToken {
    if(Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
}

# VM sizes in order of preference. All have 8 vCPUs, 32 GiB RAM, Premium SSD and Gen2 image support,
# which is what Windows 11 and the Foundry Local CPU models need. Each size uses its own vCPU quota family.
$vmSizeCandidates = @("Standard_D8s_v5", "Standard_D8as_v5", "Standard_D8ds_v5", "Standard_D8s_v4", "Standard_D8as_v4")

$regionsToTry = @($PreferredLocation | ForEach-Object { $_ -split "," } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
if($regionsToTry.Count -eq 0) { $regionsToTry = @($effectiveLocation) }

# One helper call for every preferred region. The stable -DeploymentName makes reruns safe: a lab that deployed
# returns its outputs without redeploying, and a failed or interrupted run retries in place first with the VM size
# it recorded. The template takes its region from the resource group, so a region fallback really moves the lab.
$fallbackParameters = @{
    PreferredLocations      = $regionsToTry
    ResourceGroupName       = $effectiveResourceGroup
    RgOwnerEntraObjectIds   = $AllowedEntraUserIds
    Tag                     = @{ CostControl = "Ignore"; SecurityControl = "Ignore" }
    TemplateFile            = $template
    DeploymentName          = "lab"
    TemplateParameterObject = $templateParameters
}
if($deployVm) {
    # One variation per VM size that the region offers to this subscription without restrictions and that fits
    # the free vCPU quota (size family and regional total), most headroom first. Nothing skips the region.
    $fallbackParameters.VariationKeys = "vmSize"
    $fallbackParameters.Variations = {
        param($Location)
        Update-LabToken
        try {
            $sizes = Get-MhhVmSizes -Location $Location -Sizes $vmSizeCandidates -Count 1 -Order Headroom -Refresh
        } catch {
            Write-Warning "Skipping region '$Location': could not check the VM sizes. $($_.Exception.Message)"
            return
        }
        if(@($sizes).Count -eq 0) {
            Write-Warning "Skipping region '$Location': no VM size ($($vmSizeCandidates -join ', ')) is available to this subscription with 8 free vCPUs of quota. Set `$deployVm = `$false if participants bring their own laptops."
            return
        }
        Write-Host "[$Location] VM sizes to try: $(($sizes | ForEach-Object { "$($_.VmSize) ($($_.Status))" }) -join ', ')"
        foreach($size in $sizes) { @{ vmSize = [string]$size.VmSize } }
    }
}
Update-LabToken
$deployment = Invoke-MhhDeploymentWithRegionFallback @fallbackParameters
Update-LabToken
$skippedNote = if($deployment.Skipped) { " (already deployed, nothing changed)" } else { "" }
if($deployVm) {
    Write-Host "VM deployed in $($deployment.LocationUsed) as $($deployment.Values.vmSize)$skippedNote."
} else {
    Write-Host "Lab deployed in $($deployment.LocationUsed) without a VM$skippedNote."
}

@{"HackboxCredential" = @{ name = "Region"; value = $deployment.LocationUsed; note = "The Azure region the lab deployment succeeded in" }}

if($deployVm) {
    $outputs = $deployment.Outputs
    @{"HackboxCredential" = @{ name = "VmAddress"; value = $outputs["vmPublicIp"]; note = "Public IP of your Windows 11 VM (connect with Remote Desktop)" }}
    @{"HackboxCredential" = @{ name = "VmUser"; value = $outputs["vmAdminUser"]; note = "VM user name" }}
    @{"HackboxCredential" = @{ name = "VmPassword"; value = $vmPassword; note = "VM password" }}
}
