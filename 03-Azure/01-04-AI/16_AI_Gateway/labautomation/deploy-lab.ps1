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

# Model deployments in main.bicep, in thousands of tokens per minute. Each lab gets fixed capacity tiers rather than a
# share of the live free quota: labs deploy in parallel, so a free-quota reading is out of date by the time it is used.
# The tiers are tried in order (the first is the target, the last the minimum the challenges work with); a region that
# cannot fit the last tier is skipped. gpt-5-mini-tiny stays at 1K on purpose and shares the gpt-5-mini quota (Extra).
$models = @(
    @{ Parameter = 'gpt5MiniCapacity';  Name = 'gpt-5-mini';             Version = '2025-08-07'; Format = 'OpenAI';     Extra = 1; Tiers = @(100, 50, 20) }
    @{ Parameter = 'gpt54MiniCapacity'; Name = 'gpt-5.4-mini';           Version = '2026-03-17'; Format = 'OpenAI';     Extra = 0; Tiers = @(50, 30, 10) }
    @{ Parameter = 'gpt61SolCapacity';  Name = 'gpt-6.1-sol';            Version = '2026-09-29'; Format = 'OpenAI';     Extra = 0; Tiers = @(50, 30, 10) }
    @{ Parameter = 'embeddingCapacity'; Name = 'text-embedding-3-small'; Version = '1';          Format = 'OpenAI';     Extra = 0; Tiers = @(50, 30, 10) }
    @{ Parameter = 'mistralCapacity';   Name = 'mistral-medium-3-5';     Version = '1';          Format = 'Mistral AI'; Extra = 0; Tiers = @(50, 30, 10) }
)
# Claude is deployed after the lab, on the same Foundry account, and only when its quota fits (largest tier first).
$claudeModels = @(
    @{ Name = 'claude-haiku-5-5';  Version = '2'; Tiers = @(30, 20, 10) }
    @{ Name = 'claude-sonnet-5-5'; Version = '2'; Tiers = @(50, 30, 10) }
)

# Returns, for one region, the capacity tiers that currently fit, largest first. Nothing means the region is skipped.
$capacityVariations = {
    param($Location)
    Update-MhhToken | Out-Null
    $fits = @{}
    foreach ($model in $models) {
        $plan = Get-MhhFoundryModelCapacity -Location $Location -Model $model.Name -Version $model.Version -Sku 'GlobalStandard' `
            -Target ($model.Tiers[0] + $model.Extra) -Minimum ($model.Tiers[-1] + $model.Extra) -ModelFormat $model.Format -AccountKind AIServices
        if ($plan.Status -eq 'Blocked') {
            Write-Warning "Skipping region '$Location': $($model.Name): $($plan.Reason.Message)"
            return
        }
        # Unknown: quota could not be verified, so let the deployment try every tier.
        $fits[$model.Parameter] = if ($plan.Status -eq 'Fits') { [int]$plan.Capacity - $model.Extra } else { $model.Tiers[0] }
    }
    for ($i = 0; $i -lt $models[0].Tiers.Count; $i++) {
        $tier = @{}
        foreach ($model in $models) { $tier[$model.Parameter] = $model.Tiers[$i] }
        if (@($models | Where-Object { $tier[$_.Parameter] -gt $fits[$_.Parameter] }).Count -eq 0) { $tier }
    }
}

# One helper call for every preferred region. The stable -DeploymentName makes reruns safe: a lab that deployed
# returns its outputs without redeploying, and a failed or interrupted run retries in place first. The template
# takes its region from the resource group, so a region fallback really moves the lab.
Update-MhhToken | Out-Null
$deployment = Invoke-MhhDeploymentWithRegionFallback `
    -PreferredLocations      $PreferredLocation `
    -ResourceGroupName       $ResourceGroupName `
    -RgOwnerEntraObjectIds   $AllowedEntraUserIds `
    -TemplateFile            (Join-Path $PSScriptRoot 'main.bicep') `
    -DeploymentName          'lab' `
    -TemplateParameterObject @{
        suffix        = $suffix
        userObjectIds = @($AllowedEntraUserIds | Sort-Object -Unique)
        sourceBaseUrl = $sourceBaseUrl
    } `
    -Variations              $capacityVariations `
    -VariationKeys           ($models | ForEach-Object { $_.Parameter })
Update-MhhToken | Out-Null
Write-Host "Lab deployed in '$($deployment.LocationUsed)' with $(($models | ForEach-Object { "$($_.Name) $($deployment.Values[$_.Parameter])K" }) -join ', ') TPM$(if ($deployment.Skipped) { ' (already deployed, nothing changed)' })."

$outputs = $deployment.Outputs

# Claude needs Azure Marketplace terms that some subscriptions block (internal subscriptions fail with
# UnsupportedForInternalSubscription). The hack works without it, so never fail the lab here. A Claude deployment
# that already succeeded is kept as it is.
$claude = 'Not available in this subscription: use the GPT and Mistral models'
$claudeDone = Get-AzResourceGroupDeployment -ResourceGroupName $ResourceGroupName -Name 'claude' -ErrorAction SilentlyContinue
if ($claudeDone -and $claudeDone.ProvisioningState -eq 'Succeeded') {
    $claude = ($claudeModels | ForEach-Object { $_.Name }) -join ', '
    Write-Host "Claude deployments already succeeded; nothing changed."
}
else {
    $claudeCapacities = @{}
    foreach ($model in $claudeModels) {
        $plan = Get-MhhFoundryModelCapacity -Location $deployment.LocationUsed -Model $model.Name -Version $model.Version -Sku 'GlobalStandard' `
            -Target $model.Tiers[0] -Minimum $model.Tiers[-1] -ModelFormat 'Anthropic' -AccountKind AIServices
        if ($plan.Status -eq 'Blocked') {
            Write-Warning "Claude deployments skipped: $($model.Name): $($plan.Reason.Message)"
            $claudeCapacities = $null
            break
        }
        # The largest tier that fits; Unknown tries the first tier.
        $claudeCapacities[$model.Name] = if ($plan.Status -eq 'Fits') {
            @($model.Tiers | Where-Object { $_ -le [int]$plan.Capacity })[0]
        } else { $model.Tiers[0] }
    }
    if ($claudeCapacities) {
        try {
            Update-MhhToken | Out-Null
            New-AzResourceGroupDeployment -Name 'claude' -ResourceGroupName $ResourceGroupName `
                -TemplateFile (Join-Path $PSScriptRoot 'modules' 'claude.bicep') `
                -TemplateParameterObject @{
                    deployments      = @($claudeModels | ForEach-Object { @{ name = $_.Name; version = $_.Version; capacity = $claudeCapacities[$_.Name] } })
                    accountName      = $outputs['foundryAccountName']
                    # Lab subscriptions belong to Microsoft's tenant. Events in another tenant set these to their own organization.
                    organizationName = if ($env:MH_CLAUDE_ORGANIZATION_NAME) { $env:MH_CLAUDE_ORGANIZATION_NAME } else { 'Microsoft Corporation' }
                    countryCode      = if ($env:MH_CLAUDE_COUNTRY_CODE) { $env:MH_CLAUDE_COUNTRY_CODE } else { 'US' }
                    industry         = if ($env:MH_CLAUDE_INDUSTRY) { $env:MH_CLAUDE_INDUSTRY } else { 'technology' }
                } -ErrorAction Stop | Out-Null
            $claude = ($claudeModels | ForEach-Object { $_.Name }) -join ', '
            Write-Host "Claude deployed with $(($claudeModels | ForEach-Object { "$($_.Name) $($claudeCapacities[$_.Name])K" }) -join ', ') TPM."
        }
        catch {
            Write-Warning "Claude deployments skipped: $(($_.Exception.Message -split "`n" | Where-Object { $_ -match 'Message|error' } | Select-Object -First 1))"
        }
    }
}

$caldovaOps = $outputs['caldovaOpsUrl']

# OTLP ingestion puts the Data Collection Rule in a managed resource group the participant can't change. Give them
# Owner on that one rule, so the gateway's telemetry wizard in challenge 7 can grant the gateway's identity a role on it.
$appInsightsName = $outputs['appInsightsName']
$dcrId = $null
for ($attempt = 1; $attempt -le 30 -and -not $dcrId; $attempt++) {
    Update-MhhToken | Out-Null
    $component = Get-AzResource -ResourceGroupName $ResourceGroupName -ResourceType 'Microsoft.Insights/components' `
        -Name $appInsightsName -ExpandProperties -ApiVersion '2020-02-02' -ErrorAction SilentlyContinue
    $dcrId = $component.Properties.DataCollectionRuleResourceId
    if (-not $dcrId) { Start-Sleep -Seconds 10 }
}
if (-not $dcrId) {
    throw "Application Insights $appInsightsName has no Data Collection Rule after 5 minutes."
}
foreach ($userId in $AllowedEntraUserIds) {
    if (-not (Get-AzRoleAssignment -ObjectId $userId -RoleDefinitionName 'Owner' -Scope $dcrId -ErrorAction SilentlyContinue)) {
        try { New-AzRoleAssignment -ObjectId $userId -RoleDefinitionName 'Owner' -Scope $dcrId | Out-Null }
        catch { if ($_.Exception.Message -notmatch 'already exists|Conflict') { throw } }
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
