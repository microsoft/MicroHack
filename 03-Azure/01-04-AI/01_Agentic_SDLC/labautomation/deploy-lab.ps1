<#
.SYNOPSIS
Prepares one Agentic SDLC lab: an empty resource group the team owns.
.DESCRIPTION
The hack deploys nothing up front. Participants deploy the app themselves in Challenge 5
(Container Apps, Container Registry, Log Analytics) and create an Azure SRE Agent in Challenge 6.
Both create role assignments, so the lab users get Owner on the resource group.
.PARAMETER DeploymentType
Defines the deployment scope; allowed values are subscription, resourcegroup, or resourcegroup-with-subscriptionowner.
.PARAMETER SubscriptionId
Specifies the Azure subscription that contains the lab resources.
.PARAMETER ResourceGroupName
For resource group deployment, specifies the target resource group name.
.PARAMETER PreferredLocation
Specifies the preferred Azure regions, ordered by preference. The defaults are regions where Azure SRE Agent is offered.
.PARAMETER AllowedEntraUserIds
Entra user object IDs of the lab users.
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

if($DeploymentType -ne 'subscription' -and [string]::IsNullOrEmpty($ResourceGroupName)) {
    throw "ResourceGroupName must be provided when DeploymentType is '$DeploymentType'."
}

$effectiveLocation = if($PreferredLocation.Count -gt 0) { $PreferredLocation[0] } else { "swedencentral" }

if($DeploymentType -eq 'subscription') {
    $effectiveResourceGroup = "rg-agentic-sdlc-$(Get-MhhStablehash $AllowedEntraUserIds -Length 12)"
} else {
    $effectiveResourceGroup = $ResourceGroupName
}

$rg = Get-AzResourceGroup -Name $effectiveResourceGroup -ErrorAction SilentlyContinue
if(-not $rg) {
    Write-Host "Creating resource group '$effectiveResourceGroup' in '$effectiveLocation'..."
    $rg = New-AzResourceGroup -Name $effectiveResourceGroup -Location $effectiveLocation -Tag @{ microhack = "01_Agentic_SDLC" }
}

foreach($userId in $AllowedEntraUserIds) {
    if([string]::IsNullOrWhiteSpace($userId)) { continue }
    $existing = Get-AzRoleAssignment -ObjectId $userId -RoleDefinitionName "Owner" -Scope $rg.ResourceId -ErrorAction SilentlyContinue
    if(-not $existing) {
        Write-Host "Granting Owner on '$effectiveResourceGroup' to $userId..."
        New-AzRoleAssignment -ObjectId $userId -RoleDefinitionName "Owner" -Scope $rg.ResourceId -ErrorAction Stop | Out-Null
    }
}

@{"HackboxCredential" = @{ name = "ResourceGroupName"; value = $effectiveResourceGroup; note = "Resource group for Challenge 5 (deploy) and Challenge 6 (Azure SRE Agent). You are Owner." }}
@{"HackboxCredential" = @{ name = "AzureRegion"; value = $rg.Location; note = "Region for the deployment and the SRE Agent." }}
