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

# Model capacity in thousands of tokens per minute. Target is what a lab gets when quota allows (the defaults in
# modules/foundry.bicep). Minimum is the least the challenges still work with. The tiny deployment stays at 1 on purpose.
$modelPlan = @(
    @{ Deployment = 'gpt-5-mini';             Model = 'gpt-5-mini';             Version = '2025-08-07'; Quota = 'OpenAI.GlobalStandard.gpt-5-mini';             Target = 100; Minimum = 20 }
    @{ Deployment = 'gpt-5-mini-tiny';        Model = 'gpt-5-mini';             Version = '2025-08-07'; Quota = 'OpenAI.GlobalStandard.gpt-5-mini';             Target = 1;   Minimum = 1 }
    @{ Deployment = 'gpt-5.4-mini';           Model = 'gpt-5.4-mini';           Version = '2026-03-17'; Quota = 'OpenAI.GlobalStandard.gpt-5.4-mini';           Target = 50;  Minimum = 10 }
    @{ Deployment = 'gpt-6.1-sol';            Model = 'gpt-6.1-sol';            Version = '2026-09-29'; Quota = 'OpenAI.GlobalStandard.gpt-6.1-sol';            Target = 50;  Minimum = 10 }
    @{ Deployment = 'text-embedding-3-small'; Model = 'text-embedding-3-small'; Version = '1';          Quota = 'OpenAI.GlobalStandard.text-embedding-3-small'; Target = 50;  Minimum = 10 }
    @{ Deployment = 'mistral-medium-3-5';     Model = 'mistral-medium-3-5';     Version = '1';          Quota = 'AIServices.GlobalStandard.mistral-medium-3-5'; Target = 50;  Minimum = 10 }
)
$claudePlan = @(
    @{ Deployment = 'claude-haiku-5-5';  Quota = 'AIServices.GlobalStandard.claude-haiku-5-5';  Version = '2'; Target = 30; Minimum = 10 }
    @{ Deployment = 'claude-sonnet-5-5'; Quota = 'AIServices.GlobalStandard.claude-sonnet-5-5'; Version = '2'; Target = 50; Minimum = 10 }
)
$cogApi = '2025-06-01'
$accountName = "aif-$suffix"
$accountPath = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.CognitiveServices/accounts/$accountName"

function Get-ArmJson([string]$Path) {
    $resp = Invoke-AzRestMethod -Method GET -Path $Path
    if ($resp.StatusCode -eq 200) { return $resp.Content | ConvertFrom-Json }
    return $null
}

# Reads one of this lab's own resources: $null only when it does not exist (404). Any other failure stops the run,
# so a transient error never makes an existing lab look new and move it to another region.
function Get-LabResourceJson([string]$Path) {
    $resp = Invoke-AzRestMethod -Method GET -Path $Path
    if ($resp.StatusCode -eq 404) { return $null }
    if ($resp.StatusCode -ne 200) { throw "Could not read $Path (HTTP $($resp.StatusCode)); nothing was changed, re-run. $($resp.Content)" }
    return $resp.Content | ConvertFrom-Json
}

# Quota is shared by every lab in the subscription. Each lab takes at most its fair share of what is still free,
# so the labs that are not deployed yet still fit: capacity = min(target, floor(free / labsLeft)).
$labsPerSubscription = 8
try { $labsPerSubscription = [int](Get-Content (Join-Path $PSScriptRoot 'lab-defaults.json') -Raw | ConvertFrom-Json).labsPerSubscription } catch { }
$otherLabs = @(Get-AzResource -ResourceType 'Microsoft.CognitiveServices/accounts' -ErrorAction SilentlyContinue |
    Where-Object { $_.Tags -and $_.Tags['hack'] -eq 'ai-gateway' -and $_.Name -ne $accountName })
$labsLeft = [Math]::Max(1, $labsPerSubscription - $otherLabs.Count)

# On a rerun this lab's own deployments already count as used. Add them back, and never shrink a working deployment.
$existingAccount = Get-LabResourceJson "${accountPath}?api-version=$cogApi"
$existingRegion = if ($existingAccount) { ([string]$existingAccount.location).ToLower().Replace(' ', '') } else { $null }
$ownCapacity = @{}
if ($existingAccount) {
    foreach ($d in @((Get-LabResourceJson "$accountPath/deployments?api-version=$cogApi").value)) {
        if ($d) { $ownCapacity[$d.name] = [int]$d.sku.capacity }
    }
}

# Returns the capacity per deployment name for the plan in this region, or a string with the reason it does not fit.
function Get-LabCapacity {
    param([string]$Region, [object[]]$Plan, [object]$Usages)
    $capacities = @{}
    foreach ($group in ($Plan | Group-Object { $_.Quota })) {
        $items = @($group.Group)
        $own = 0
        if ($Region -eq $existingRegion) { foreach ($m in $items) { $own += [int]$ownCapacity[$m.Deployment] } }
        $usage = $Usages.value | Where-Object { $_.name.value -eq $group.Name } | Select-Object -First 1
        $budget = [int]::MaxValue
        if ($usage) { $budget = [Math]::Floor(([int]$usage.limit - [int]$usage.currentValue + $own) / $labsLeft) }
        $minimum = ($items | Measure-Object -Property Minimum -Sum).Sum
        if ($budget -lt $minimum -and $own -eq 0) {
            return "'$($group.Name)' has $([int]$usage.limit - [int]$usage.currentValue)K TPM free for $labsLeft lab(s), below the $($minimum)K this lab needs"
        }
        $extra = [Math]::Max(0, $budget - $minimum)
        foreach ($m in $items) {
            $add = [Math]::Min($m.Target - $m.Minimum, $extra)
            $extra -= $add
            $capacities[$m.Deployment] = [Math]::Max($m.Minimum + $add, [Math]::Min($m.Target, [int]$ownCapacity[$m.Deployment]))
        }
    }
    return $capacities
}

# Keep only regions that offer every model and have the minimum quota; the region of the resource group goes first.
# A rerun checks only the region this lab already runs in and stops if that check fails: in any other region the
# helper would recreate the resource group and delete the working lab.
$regionsToCheck = if ($existingRegion) { @($existingRegion) } else { $PreferredLocation }
$regionPlans = [ordered]@{}
foreach ($region in $regionsToCheck) {
    $catalog = Get-ArmJson "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$region/models?api-version=$cogApi"
    $usages = Get-ArmJson "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$region/usages?api-version=$cogApi"
    if (-not $catalog -or -not $usages) { Write-Warning "Skipping region '${region}': could not read the model catalog or quota."; continue }
    $missing = @($modelPlan | Where-Object {
        $m = $_
        -not ($catalog.value | Where-Object { $_.kind -eq 'AIServices' -and $_.model.name -eq $m.Model -and $_.model.version -eq $m.Version -and
            @($_.model.skus | Where-Object { $_.name -eq 'GlobalStandard' }).Count -gt 0 })
    } | ForEach-Object { $_.Model } | Select-Object -Unique)
    if ($missing) { Write-Warning "Skipping region '${region}': $($missing -join ', ') not offered as GlobalStandard."; continue }
    $capacities = Get-LabCapacity -Region $region -Plan $modelPlan -Usages $usages
    if ($capacities -is [string]) { Write-Warning "Skipping region '${region}': $capacities."; continue }
    $regionPlans[$region] = @{ Capacities = $capacities; Usages = $usages }
}
if ($regionPlans.Count -eq 0) {
    if ($existingRegion) {
        throw "This lab already runs in '$existingRegion', which did not pass the checks above. The lab was left in place; re-run once they pass."
    }
    throw "None of the preferred regions ($($PreferredLocation -join ', ')) offers every model with the minimum quota. Lower labsPerSubscription or request quota."
}
$rgRegion = $existingRegion
if (-not $rgRegion) { $rgRegion = (Get-AzResourceGroup -Name $ResourceGroupName -ErrorAction SilentlyContinue).Location }
$regionsToTry = @($regionPlans.Keys | Where-Object { $_ -eq $rgRegion }) + @($regionPlans.Keys | Where-Object { $_ -ne $rgRegion })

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
# One helper call per region, each with the capacities sized for that region. A region the helper gives up on
# (RegionFallbackExhausted) moves on to the next one; any other error stops the deployment.
$deployment = $null
foreach ($region in $regionsToTry) {
    $capacities = $regionPlans[$region].Capacities
    Write-Host "Deploying in '$region' with capacities (K TPM): $(($capacities.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ', ')"
    Update-MhhToken | Out-Null
    try {
        $templateFile = Join-Path $PSScriptRoot 'main.bicep'
        $templateParameters = @{
            suffix          = $suffix
            userObjectId    = $AllowedEntraUserIds[0]
            sourceBaseUrl   = $sourceBaseUrl
            modelCapacities = $capacities
        }
        $deployment = if ($existingRegion) {
            Invoke-LabInPlaceDeployment -ResourceGroupName $ResourceGroupName -Location $region `
                -TemplateFile $templateFile -TemplateParameterObject $templateParameters -Name 'lab'
        }
        else {
            Invoke-MhhDeploymentWithRegionFallback `
                -PreferredLocations      @($region) `
                -ResourceGroupName       $ResourceGroupName `
                -RgOwnerEntraObjectIds   $AllowedEntraUserIds `
                -TemplateFile            $templateFile `
                -TemplateParameterObject $templateParameters `
                -DeploymentNamePrefix    'lab'
        }
        break
    }
    catch {
        if ($_.Exception.Message -notlike 'RegionFallbackExhausted*' -or $region -eq $regionsToTry[-1]) { throw }
        Write-Warning "Region '$region' failed, trying the next one: $($_.Exception.Message)"
    }
}

$outputs = $deployment.Outputs
Update-MhhToken | Out-Null

# Claude needs Azure Marketplace terms that some subscriptions block. The hack works without it, so do not fail.
$claude = 'Not available in this subscription: use the GPT and Mistral models'
$claudeCapacities = Get-LabCapacity -Region $deployment.LocationUsed -Plan $claudePlan -Usages $regionPlans[$deployment.LocationUsed].Usages
if ($claudeCapacities -is [string]) {
    Write-Warning "Claude deployments skipped: $claudeCapacities."
}
else {
    try {
        New-AzResourceGroupDeployment -Name 'claude' -ResourceGroupName $ResourceGroupName `
            -TemplateFile (Join-Path $PSScriptRoot 'modules' 'claude.bicep') `
            -TemplateParameterObject @{
                deployments      = @($claudePlan | ForEach-Object { @{ name = $_.Deployment; version = $_.Version; capacity = $claudeCapacities[$_.Deployment] } })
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
}

$caldovaOps = $outputs['caldovaOpsUrl']

# OTLP ingestion puts the Data Collection Rule in a managed resource group the participant can't change. Give them
# Owner on that one rule, so the gateway's telemetry wizard in challenge 7 can grant the gateway's identity a role on it.
$appInsightsName = $outputs['appInsightsName']
$dcrId = $null
for ($attempt = 1; $attempt -le 30 -and -not $dcrId; $attempt++) {
    Update-MhhToken | Out-Null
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
