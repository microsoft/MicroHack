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

# VM sizes in order of preference. All have 8 vCPUs, 32 GiB RAM, Premium SSD and Gen2 image support,
# which is what Windows 11 and the Foundry Local CPU models need. Each size uses its own vCPU quota family.
$vmSizeCandidates = @("Standard_D8s_v5", "Standard_D8as_v5", "Standard_D8ds_v5", "Standard_D8s_v4", "Standard_D8as_v4")

# Returns the candidate sizes that the region offers to this subscription without restrictions
# and that fit the free vCPU quota (regional total and size family), in order of preference.
function Get-LabVmSizesForRegion {
    param(
        [Parameter(Mandatory=$true)][string]$Location,
        [Parameter(Mandatory=$true)][string[]]$Candidates
    )
    $skus = @(Get-AzComputeResourceSku -Location $Location -ErrorAction Stop |
        Where-Object { $_.ResourceType -eq "virtualMachines" -and $_.Name -in $Candidates })
    $usage = @(Get-AzVMUsage -Location $Location -ErrorAction Stop)
    $regional = $usage | Where-Object { $_.Name.Value -eq "cores" } | Select-Object -First 1
    $regionalFree = if($regional) { $regional.Limit - $regional.CurrentValue } else { [int]::MaxValue }
    $usable = @()
    foreach($size in $Candidates) {
        $sku = $skus | Where-Object { $_.Name -eq $size } | Select-Object -First 1
        if(-not $sku) {
            Write-Warning "[$Location] $size is not offered in this region."
            continue
        }
        $restriction = @($sku.Restrictions | Where-Object { $_.Type -eq "Location" }) | Select-Object -First 1
        if($restriction) {
            Write-Warning "[$Location] $size is restricted for this subscription ($($restriction.ReasonCode))."
            continue
        }
        $vcpus = [int](($sku.Capabilities | Where-Object { $_.Name -eq "vCPUs" }).Value)
        $family = $usage | Where-Object { $_.Name.Value -eq $sku.Family } | Select-Object -First 1
        $familyFree = if($family) { $family.Limit - $family.CurrentValue } else { [int]::MaxValue }
        if($familyFree -lt $vcpus -or $regionalFree -lt $vcpus) {
            Write-Warning "[$Location] $size needs $vcpus vCPUs; free quota is $familyFree in $($sku.Family) and $regionalFree in total."
            continue
        }
        $usable += $size
    }
    return ,$usable
}

$regionsToTry = @($PreferredLocation | ForEach-Object { $_ -split "," } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })

$sizesByRegion = [ordered]@{}
$existingLabRegion = $null
if($deployVm) {
    # A rerun keeps the size and the region of a VM that already exists, so the lab is not resized under the participant.
    # Only that region is tried: in any other region the helper would recreate the resource group.
    # A failed read stops the run, so an existing lab never looks new.
    $groupRead = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/resourceGroups/${effectiveResourceGroup}?api-version=2021-04-01"
    if($groupRead.StatusCode -notin 200, 404) {
        throw "Could not read resource group '$effectiveResourceGroup' (HTTP $($groupRead.StatusCode)); nothing was changed, re-run."
    }
    $existingVm = if($groupRead.StatusCode -eq 200) {
        Get-AzVM -ResourceGroupName $effectiveResourceGroup -ErrorAction Stop |
            Where-Object { $_.Name -eq "vm-oic-$($resourceSuffix.Substring(0, 8))" } | Select-Object -First 1
    }
    if($existingVm) {
        $existingLabRegion = $existingVm.Location
        $regionsToTry = @($existingVm.Location)
    }
    foreach($region in $regionsToTry) {
        Update-MhhToken | Out-Null
        if($existingVm -and $existingVm.Location -eq $region) {
            $sizesByRegion[$region] = @($existingVm.HardwareProfile.VmSize)
            continue
        }
        try {
            $sizes = Get-LabVmSizesForRegion -Location $region -Candidates $vmSizeCandidates
        } catch {
            Write-Warning "Skipping region '$region': could not read VM sizes or vCPU quota. $($_.Exception.Message)"
            continue
        }
        if($sizes.Count -eq 0) {
            Write-Warning "Skipping region '$region': no VM size is available with enough free vCPU quota."
            continue
        }
        $sizesByRegion[$region] = $sizes
    }
    if($sizesByRegion.Count -eq 0) {
        throw "No preferred region ($($regionsToTry -join ', ')) offers one of $($vmSizeCandidates -join ', ') with 8 free vCPUs of quota. Set `$deployVm = `$false if participants bring their own laptops."
    }
} else {
    # Without a VM, the Machine Learning workspace marks an existing lab, which stays in its region.
    $workspaceRead = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/resourceGroups/$effectiveResourceGroup/providers/Microsoft.MachineLearningServices/workspaces/mlw-oic-${resourceSuffix}?api-version=2024-04-01"
    if($workspaceRead.StatusCode -notin 200, 404) {
        throw "Could not check whether this lab already exists (HTTP $($workspaceRead.StatusCode)); nothing was changed, re-run."
    }
    if($workspaceRead.StatusCode -eq 200) {
        $existingLabRegion = (($workspaceRead.Content | ConvertFrom-Json).location -replace ' ', '').ToLowerInvariant()
        $regionsToTry = @($existingLabRegion)
    }
    foreach($region in $regionsToTry) { $sizesByRegion[$region] = @("") }
}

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
$deployment = $null
$lastFailure = $null
for($round = 0; $null -eq $deployment; $round++) {
    $roundRegions = @($sizesByRegion.Keys | Where-Object { $sizesByRegion[$_].Count -gt $round })
    if($roundRegions.Count -eq 0) { throw $lastFailure }
    $vmSizeByLocation = @{}
    if($deployVm) {
        foreach($region in $roundRegions) { $vmSizeByLocation[$region] = $sizesByRegion[$region][$round] }
        Write-Host "VM size per region (round $($round + 1)): $(($roundRegions | ForEach-Object { "$_=$($vmSizeByLocation[$_])" }) -join ', ')"
    }
    $templateParameters.vmSizeByLocation = $vmSizeByLocation
    Update-MhhToken | Out-Null
    try {
        $deployment = if($existingLabRegion) {
            Invoke-LabInPlaceDeployment -ResourceGroupName $effectiveResourceGroup -Location $existingLabRegion `
                -TemplateFile $template -TemplateParameterObject $templateParameters -Name 'oic'
        } else {
            Invoke-MhhDeploymentWithRegionFallback `
                -PreferredLocations $roundRegions `
                -ResourceGroupName $effectiveResourceGroup `
                -RgOwnerEntraObjectIds $AllowedEntraUserIds `
                -Tag @{ CostControl = "Ignore"; SecurityControl = "Ignore" } `
                -TemplateFile $template `
                -TemplateParameterObject $templateParameters
        }
    } catch {
        if("$($_.Exception.Message)" -notmatch "RegionFallbackExhausted") { throw }
        Write-Warning "Every region failed with the VM sizes of round $($round + 1). Trying the next size in each region."
        $lastFailure = $_
    }
}
if($deployVm) {
    Write-Host "VM deployed in $($deployment.LocationUsed) as $($deployment.Outputs["vmSizeUsed"])."
}

@{"HackboxCredential" = @{ name = "Region"; value = $deployment.LocationUsed; note = "The Azure region the lab deployment succeeded in" }}

if($deployVm) {
    $outputs = $deployment.Outputs
    @{"HackboxCredential" = @{ name = "VmAddress"; value = $outputs["vmPublicIp"]; note = "Public IP of your Windows 11 VM (connect with Remote Desktop)" }}
    @{"HackboxCredential" = @{ name = "VmUser"; value = $outputs["vmAdminUser"]; note = "VM user name" }}
    @{"HackboxCredential" = @{ name = "VmPassword"; value = $vmPassword; note = "VM password" }}
}
