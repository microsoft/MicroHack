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

. (Join-Path $PSScriptRoot 'shared-platform.ps1')

# Validate parameters
if($DeploymentType -in @('resourcegroup', 'resourcegroup-with-subscriptionowner') -and [string]::IsNullOrEmpty($ResourceGroupName)) {
    throw "ResourceGroupName must be provided for a resource-group deployment."
}

if($AllowedEntraUserIds.Count -eq 0) {
    throw "AllowedEntraUserIds must contain at least one participant object ID."
}

$PreferredLocation = @($PreferredLocation | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$effectiveLocation = if($PreferredLocation.Count -gt 0) { $PreferredLocation[0] } else { 'swedencentral' }

$stableHash = Get-MhhStableHash -Value $AllowedEntraUserIds -Length 24
if($DeploymentType -eq 'subscription') {
    $ResourceGroupName = "rg-sovereign-$($stableHash.Substring(0, 8))"
    Update-MhhToken | Out-Null
    if(-not (Get-AzResourceGroup -Name $ResourceGroupName -ErrorAction SilentlyContinue)) {
        New-AzResourceGroup -Name $ResourceGroupName -Location $effectiveLocation -Tag @{ workload = 'sovereign-lab' } -ErrorAction Stop | Out-Null
    }
}

# Participant labs deploy no compute. Challenges 1 to 4 create their own resources in this resource
# group; Challenges 5 and 7 use namespaces on the event's shared AKS cluster, which
# global-event-deploy.ps1 deploys once and prepares for every participant.
@{"HackboxCredential" = @{ name = "Resource Group Name"; value = $ResourceGroupName; note = "Your dedicated resource group (you have Owner)" }}

# Subscription deployments outlive the lab, and Azure pins a deployment name to its first location.
# The platform reuses lab users and subscriptions across events, so the name includes the location.
$deploymentName = "lab-$stableHash-$effectiveLocation"
Write-Host "Assigning lab RBAC to participant $($AllowedEntraUserIds[0])..."
Update-MhhToken | Out-Null
$securityReaderScope = "/subscriptions/$SubscriptionId"
$securityReaderRoleId = '39bc4728-0917-49c7-9d2c-d95423bc2eb4'
$existingSecurityReader = @(Get-AzRoleAssignment `
    -ObjectId $AllowedEntraUserIds[0] `
    -RoleDefinitionId $securityReaderRoleId `
    -Scope $securityReaderScope `
    -ErrorAction Stop | Where-Object {
        $_.ObjectId -ieq $AllowedEntraUserIds[0] -and
        $_.Scope -ieq $securityReaderScope -and
        $_.RoleDefinitionId -ieq $securityReaderRoleId
    })
if ($existingSecurityReader.Count -gt 0) {
    Write-Host 'Reusing the existing subscription Security Reader assignment without changing its ID.'
}
New-AzSubscriptionDeployment `
    -Name                    $deploymentName `
    -Location                $effectiveLocation `
    -TemplateFile            (Join-Path $PSScriptRoot 'main.bicep') `
    -TemplateParameterObject @{
        userObjectId = $AllowedEntraUserIds[0]
        resourceGroupName = $ResourceGroupName
        assignSecurityReader = ($existingSecurityReader.Count -eq 0)
    } | Out-Null

$labNamespaces = Get-MhhLabNamespaces -ParticipantObjectId $AllowedEntraUserIds[0]
@{"HackboxCredential" = @{ name = "Challenge 5 Namespace"; value = $labNamespaces.Lab; note = "Your namespace on the Shared AKS Cluster (Azure RBAC Writer)" }}
@{"HackboxCredential" = @{ name = "Challenge 7 Azure Site Namespace"; value = $labNamespaces.Azure; note = "Hosts your 'azure' virtual cluster (local port 16443)" }}
@{"HackboxCredential" = @{ name = "Challenge 7 Edge Site Namespace"; value = $labNamespaces.Edge; note = "Hosts your 'edge' virtual cluster (local port 17443)" }}