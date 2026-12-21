<#
.SYNOPSIS
Deploys the per-participant resources for the AI Gateway MicroHack ("Caldova: seven days to launch").
.DESCRIPTION
Each participant gets a Microsoft Foundry account with the models they route through AI Gateway (GPT, embeddings,
a deliberately tiny deployment for the failover challenge and, where the subscription allows it, Claude), plus a
Container App running the Caldova Ops REST API and the caldova-ops MCP server. Participants create the
AI Gateway themselves in challenge 1, so it is not deployed here.
The platform runs this script once per participant, in its own process, with the Az context already set to
$SubscriptionId.
.PARAMETER DeploymentType
Deployment scope, passed by the platform: subscription, resourcegroup or resourcegroup-with-subscriptionowner.
.PARAMETER SubscriptionId
Azure subscription, passed by the platform.
.PARAMETER ResourceGroupName
The pre-created resource group (empty in subscription mode), passed by the platform.
.PARAMETER PreferredLocation
Regions in priority order, from lab-defaults.json, passed by the platform.
.PARAMETER AllowedEntraUserIds
Entra object ID(s) of the participant who owns this lab, passed by the platform.
#>
param(
    [Parameter(Mandatory=$true)]
    [ValidateSet('subscription','resourcegroup','resourcegroup-with-subscriptionowner')]
    [string]$DeploymentType,

    [Parameter(Mandatory=$true)]
    [string]$SubscriptionId,

    [string]$ResourceGroupName = "",

    [string[]]$PreferredLocation = @(),

    [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = 'Stop'

if ($AllowedEntraUserIds.Count -eq 0) {
    throw "AllowedEntraUserIds is empty; the platform passes the participant's object ID."
}
if ($PreferredLocation.Count -eq 0) {
    throw "PreferredLocation is empty; set preferredLocation in lab-defaults.json."
}

if ($DeploymentType -eq 'subscription') {
    $ResourceGroupName = "rg-aigw-" + (Get-MhhStableHash $AllowedEntraUserIds -Length 12).ToLower()
}
elseif ([string]::IsNullOrWhiteSpace($ResourceGroupName)) {
    throw "DeploymentType '$DeploymentType' needs the pre-created ResourceGroupName from the platform."
}

# The hash includes the subscription, so the same lab user in two subscriptions never collides on global names.
$suffix = (Get-MhhStableHash (@($SubscriptionId) + $AllowedEntraUserIds) -Length 12).ToLower()

# The Caldova Ops container downloads its code from here at start. Builders can point it at a fork branch.
$sourceBaseUrl = if ($env:MH_AIGW_SOURCE_BASE_URL) { $env:MH_AIGW_SOURCE_BASE_URL } else {
    'https://raw.githubusercontent.com/microsoft/MicroHack/main/03-Azure/01-04-AI/16_AI_Gateway/src/services'
}

$deployment = Invoke-MhhDeploymentWithRegionFallback `
    -PreferredLocations      $PreferredLocation `
    -ResourceGroupName       $ResourceGroupName `
    -RgOwnerEntraObjectIds   $AllowedEntraUserIds `
    -TemplateFile            (Join-Path $PSScriptRoot 'main.bicep') `
    -TemplateParameterObject @{
        suffix        = $suffix
        userObjectId  = $AllowedEntraUserIds[0]
        sourceBaseUrl = $sourceBaseUrl
    } `
    -DeploymentNamePrefix    'lab'

$outputs = $deployment.Outputs

# Claude needs Azure Marketplace terms that some subscriptions block. The hack works without it, so do not fail.
$claude = 'Not available in this subscription: use the GPT and Mistral models'
try {
    New-AzResourceGroupDeployment -Name 'claude' -ResourceGroupName $ResourceGroupName `
        -TemplateFile (Join-Path $PSScriptRoot 'modules' 'claude.bicep') `
        -TemplateParameterObject @{
            accountName      = $outputs['foundryAccountName']
            # Lab subscriptions belong to Microsoft's tenant. Events in another tenant set these to their own organization.
            organizationName = if ($env:MH_CLAUDE_ORGANIZATION_NAME) { $env:MH_CLAUDE_ORGANIZATION_NAME } else { 'Microsoft Corporation' }
            countryCode      = if ($env:MH_CLAUDE_COUNTRY_CODE) { $env:MH_CLAUDE_COUNTRY_CODE } else { 'US' }
            industry         = if ($env:MH_CLAUDE_INDUSTRY) { $env:MH_CLAUDE_INDUSTRY } else { 'technology' }
        } | Out-Null
    $claude = 'claude-haiku-5-5, claude-sonnet-5-5'
}
catch {
    Write-Warning "Claude deployments skipped: $(($_.Exception.Message -split "`n" | Where-Object { $_ -match 'Message|error' } | Select-Object -First 1))"
}

$caldovaOps = $outputs['caldovaOpsUrl']

# OTLP ingestion puts the Data Collection Rule in a managed resource group the participant can't change. Give them
# Owner on that one rule, so the gateway's telemetry wizard in challenge 7 can grant the gateway's identity a role on it.
$appInsightsName = $outputs['appInsightsName']
$dcrId = $null
for ($attempt = 1; $attempt -le 30 -and -not $dcrId; $attempt++) {
    $component = Get-AzResource -ResourceGroupName $ResourceGroupName -ResourceType 'Microsoft.Insights/components' `
        -Name $appInsightsName -ExpandProperties -ApiVersion '2020-02-02'
    $dcrId = $component.Properties.DataCollectionRuleResourceId
    if (-not $dcrId) { Start-Sleep -Seconds 10 }
}
if (-not $dcrId) {
    throw "Application Insights $appInsightsName has no Data Collection Rule after 5 minutes."
}
foreach ($userId in $AllowedEntraUserIds) {
    if (-not (Get-AzRoleAssignment -ObjectId $userId -RoleDefinitionName 'Owner' -Scope $dcrId -ErrorAction SilentlyContinue)) {
        New-AzRoleAssignment -ObjectId $userId -RoleDefinitionName 'Owner' -Scope $dcrId | Out-Null
    }
}
@{ HackboxCredential = @{ name = 'Region'; value = $deployment.LocationUsed; note = 'Create your AI Gateway in this region' } }
if ($DeploymentType -eq 'subscription') {
    @{ HackboxCredential = @{ name = 'Lab Resource Group'; value = $ResourceGroupName; note = 'Resource group with your lab resources' } }
}
@{ HackboxCredential = @{ name = 'AI Gateway name'; value = "aigw-$suffix"; note = 'Suggested unique name for the gateway you create in challenge 1' } }
@{ HackboxCredential = @{ name = 'Foundry account'; value = $outputs['foundryAccountName']; note = 'Import its models into your gateway' } }
@{ HackboxCredential = @{ name = 'Foundry endpoint'; value = $outputs['foundryEndpoint']; note = 'Entra ID only (Foundry User role); no keys' } }
@{ HackboxCredential = @{ name = 'Foundry project endpoint'; value = $outputs['projectEndpoint']; note = 'Project for agents in challenge 5' } }
@{ HackboxCredential = @{ name = 'Claude models'; value = $claude; note = 'Claude deployments on your Foundry account' } }
@{ HackboxCredential = @{ name = 'Caldova Ops API'; value = "$caldovaOps/openapi.json"; note = 'OpenAPI document of the Caldova Ops REST API' } }
@{ HackboxCredential = @{ name = 'Application Insights'; value = $appInsightsName; note = 'Choose it as an existing resource when you configure monitoring in challenge 7' } }
@{ HackboxCredential = @{ name = 'Caldova Ops MCP server'; value = "$caldovaOps/mcp"; note = 'caldova-ops MCP server (streamable HTTP)' } }
