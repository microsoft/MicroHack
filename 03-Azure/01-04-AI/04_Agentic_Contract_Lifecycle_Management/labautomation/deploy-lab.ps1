<#
  deploy-lab.ps1 — EMEA MicroHack platform entry point for the Foundry CLM microhack.

  The microsoft/MicroHack platform invokes THIS script (never deploy.ps1/.sh) to
  provision a team's environment. It passes the parameter block below verbatim and
  SILENTLY SKIPS the script if the contract does not match exactly. The platform:
    - has already set the Az context to $SubscriptionId  -> do NOT Connect-AzAccount
    - for 'resourcegroup' modes: pre-created the RG and granted Owner -> do NOT New-AzResourceGroup
    - for 'subscription' mode: granted Owner on the subscription -> we create the RG ourselves
      with a deterministic per-user name via Get-MhhStableHash
    - imported Az.Accounts and Az.Resources for us

  Provisioning engine:
    - Deploys infra/resources.bicep (resource-group-scoped) through
      Invoke-MhhDeploymentWithRegionFallback. The template takes its region from the
      resource group.

  Robustness:
    - Region fallback: one helper call for every region in $PreferredLocation (or
      lab-defaults.json for a direct run). A region that cannot host the three models or
      a new Search Basic service is skipped before any deployment.
    - Capacity tiers: each model asks for 25K TPM, then 15K, then 10K. Only the tiers that
      fit the region's quota are tried.
    - Safe reruns: the stable deployment name 'lab' returns a deployed lab as is and
      retries a failed or interrupted run in place first.
    - Multi-user RBAC: every id in $AllowedEntraUserIds is granted the data-plane
      roles (not just the first), so team labs work for all members. Idempotent.
    - Grounding RBAC: the Foundry account AND project managed identities are granted
      Search Index Data Reader + Search Service Contributor so Foundry IQ agentic
      retrieval works. The Search identity receives Cognitive Services User on Foundry
      for query planning (all grants are idempotent and remediate older labs).
    - Console output: [INFO]/[OK]/[WARN] progress plus @{ HackboxCredential = ... }
      records that surface every endpoint / model name to the team dashboard.

  deploy.ps1 / deploy.sh remain the local path; this script is the platform path.
#>
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('subscription', 'resourcegroup', 'resourcegroup-with-subscriptionowner')]
    [string]$DeploymentType,

    [Parameter(Mandatory = $true)]
    [string]$SubscriptionId,

    [string]$ResourceGroupName = "",

    [string[]]$PreferredLocation = @(),

    [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = 'Stop'

# --- Helpers ----------------------------------------------------------------
function Get-OutVal {
    param($Outputs, [string]$Key)
    if (-not $Outputs) { return '' }
    # Some Az.Resources versions change the casing of output names (azurE_AI_PROJECT_ENDPOINT), and the
    # Outputs dictionary is case-sensitive, so match the key case-insensitively. Values may be raw
    # deployment outputs (with .Value) or already flattened by Invoke-MhhDeploymentWithRegionFallback.
    foreach ($name in $Outputs.Keys) {
        if ($name -ieq $Key) {
            $v = $Outputs[$name]
            if ($null -ne $v -and $v.PSObject.Properties['Value']) { return "$($v.Value)" }
            return "$v"
        }
    }
    return ''
}

function Get-ArmJson {
    param([string]$Path)
    $resp = Invoke-AzRestMethod -Method GET -Path $Path
    if ($resp.StatusCode -eq 200) { return $resp.Content | ConvertFrom-Json }
    return $null
}

function Grant-MhhRole {
    param([string]$ObjectId, [string]$RoleId, [string]$RoleName, [string]$Scope)
    if ([string]::IsNullOrWhiteSpace($ObjectId) -or [string]::IsNullOrWhiteSpace($Scope)) { return }
    $existing = Get-AzRoleAssignment -ObjectId $ObjectId -Scope $Scope -RoleDefinitionId $RoleId -ErrorAction SilentlyContinue
    if ($existing) { Write-Host "[OK]    '$RoleName' already granted to $ObjectId."; return }
    try {
        New-AzRoleAssignment -ObjectId $ObjectId -RoleDefinitionId $RoleId -Scope $Scope -ErrorAction Stop | Out-Null
        Write-Host "[OK]    Granted '$RoleName' to $ObjectId."
    }
    catch {
        if ("$_" -match 'RoleAssignmentExists') { Write-Host "[OK]    '$RoleName' already granted to $ObjectId."; return }
        Write-Host "[WARN]  Could not grant '$RoleName' to ${ObjectId}: $_"
    }
}

function Get-MhhIdentityPrincipalId {
    param([string]$ResourceId)
    if ([string]::IsNullOrWhiteSpace($ResourceId)) { return '' }
    try {
        $res = Get-AzResource -ResourceId $ResourceId -ExpandProperties -ErrorAction Stop
        return "$($res.Identity.PrincipalId)"
    }
    catch {
        Write-Host "[WARN]  Could not resolve managed identity for ${ResourceId}: $_"
        return ''
    }
}

# --- Region list -------------------------------------------------------------
# Honour the platform's ordered preference. A direct run without -PreferredLocation
# uses lab-defaults.json, so no region is hard-coded here. Every region is still
# checked for the gpt-5.4 / gpt-5.4-nano / gpt-5.6-sol models and quota below.
$scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Definition
$bicepFile  = Join-Path $scriptPath 'infra/resources.bicep'
$labDefaults = Get-Content (Join-Path $scriptPath 'lab-defaults.json') -Raw | ConvertFrom-Json
$candidateRegions = @($PreferredLocation | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
if ($candidateRegions.Count -eq 0) {
    $candidateRegions = @($labDefaults.preferredLocation -split ',' | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
}

# Primary RBAC principal — passed into the template (which grants the first user).
# The multi-user loop below covers every remaining member of a team lab.
$primaryPrincipalId = if ($AllowedEntraUserIds.Count -gt 0) { $AllowedEntraUserIds[0] } else { '' }
$tags = @{ project = 'foundry-clm-microhack'; 'lab-deployment-type' = $DeploymentType }

# Guard: ALL participant data-plane RBAC is keyed off $AllowedEntraUserIds — both the
# template's first-user grant (via principalId) and the multi-user loop after provisioning.
# An empty list therefore leaves participants with ZERO data-plane roles, so Challenge 1
# corpus seeding fails on BOTH paths: the SharePoint indexer and the local-PDF fallback each
# need 'Search Index Data Contributor'. The MicroHack platform always passes the lab's
# participant object id(s) here (one job per lab); warn loudly if a manual/misconfigured run
# did not, since the deploy otherwise "succeeds" while leaving the user unable to seed.
if ($AllowedEntraUserIds.Count -eq 0) {
    Write-Host "[WARN]  AllowedEntraUserIds is EMPTY — no participant will receive data-plane RBAC"
    Write-Host "[WARN]  (Search Index Data Contributor, Azure AI Developer, Cognitive Services User,"
    Write-Host "[WARN]  Search Service Contributor). Challenge 1 corpus seeding will fail for BOTH the"
    Write-Host "[WARN]  SharePoint indexer and the local-PDF fallback until a user holds those roles."
    Write-Host "[WARN]  The platform normally sets this per lab; for a manual run pass"
    Write-Host "[WARN]  -AllowedEntraUserIds <entraObjectId> (comma-separate ids for a team lab)."
}

# --- Resource providers -----------------------------------------------------
# Subscription-scoped resource-provider registration (e.g. 'Microsoft.BotService' for the
# Challenge 5 Teams / M365 publish) is handled ONCE PER SUBSCRIPTION by shared-deploy-lab.ps1,
# which the platform runs before this per-participant fan-out. It does NOT belong here: in a
# 'resourcegroup' lab this script runs with only subscription-Reader (RG-Owner), so it could not
# register a provider anyway, and running it in every parallel lab job would just race. See
# labautomation/shared-deploy-lab.ps1.

$deployOutputs          = $null
$effectiveResourceGroup = $null
$effectiveLocation      = $null

# --- Deploy the resource-group-scoped Bicep template ------------------------
Write-Host "[INFO]  Engine: Bicep (infra/resources.bicep), resource-group-scoped."

# Resolve the resource group per the platform contract (once).
if ($DeploymentType -eq 'subscription') {
    # Invoke-MhhDeploymentWithRegionFallback creates the group in the region it chooses.
    $hashInput = if ($AllowedEntraUserIds.Count -gt 0) { $AllowedEntraUserIds } else { @($SubscriptionId) }
    $stableHash = Get-MhhStableHash $hashInput -Length 24
    $effectiveResourceGroup = "rg-clm-microhack-$stableHash"
}
else {
    # 'resourcegroup' / 'resourcegroup-with-subscriptionowner': RG pre-created, we hold Owner.
    $effectiveResourceGroup = $ResourceGroupName
}

# Deterministic token for globally-unique resource names (RG-name based, so it is
# stable across region retries). resources.bicep names Search/Foundry as clm*${token}.
$resourceToken = (Get-MhhStableHash "$SubscriptionId-$effectiveResourceGroup" -Length 13).ToLower()

# --- Model throughput per lab ------------------------------------------------
# GlobalStandard capacity is expressed in thousands of tokens per minute (TPM). Each lab gets
# fixed capacity tiers rather than a share of the live free quota: labs deploy in parallel, so
# a free-quota reading is out of date by the time it is used. The tiers are tried in order (the
# first tier is the target, the last the minimum the challenges work with); a region that
# cannot fit the last tier is skipped. Some 429 throttling is expected and part of the exercise.
$models = @(
    @{ Parameter = 'orchestratorCapacity'; Name = 'gpt-5.4';      Version = '2026-03-05'; Sku = 'GlobalStandard'; Tiers = @(25, 15, 10) }
    @{ Parameter = 'clauseRiskCapacity';   Name = 'gpt-5.6-sol';  Version = '2026-07-09'; Sku = 'GlobalStandard'; Tiers = @(25, 15, 10) }
    @{ Parameter = 'miniCapacity';         Name = 'gpt-5.4-nano'; Version = '2026-03-17'; Sku = 'GlobalStandard'; Tiers = @(25, 15, 10) }
)

# Regions where new Azure AI Search Basic services (with the semantic ranker the template
# enables) can be created right now. Search runs out of capacity in some regions, and smaller
# model tiers cannot fix that, so such a region is skipped before any deployment.
$searchOfferings = $null
try {
    $offeringsResponse = Invoke-AzRestMethod -Method POST -Path '/providers/Microsoft.Search/fetchOfferings?api-version=2026-09-01-preview' -Payload '{}'
    if ($offeringsResponse.StatusCode -eq 200) { $searchOfferings = ($offeringsResponse.Content | ConvertFrom-Json).regions }
} catch { }
if (-not $searchOfferings) { Write-Warning 'Could not read the Azure AI Search regional offerings; skipping that pre-check.' }

# Returns, for one region, the capacity tiers that currently fit, largest first. Nothing means
# the region is skipped. A model with fewer tiers keeps its last one.
$capacityVariations = {
    param($Location)
    Update-MhhToken | Out-Null
    if ($searchOfferings) {
        $offer = $searchOfferings | Where-Object { ([string]$_.regionName -replace ' ', '').ToLower() -eq $Location } | Select-Object -First 1
        if (-not $offer -or @($offer.skus | Where-Object { $_.sku.name -eq 'basic' }).Count -eq 0) {
            Write-Warning "Skipping region '$Location': no new Azure AI Search Basic services can be created there."
            return
        }
        if (@($offer.features | Where-Object { $_.name -eq 'SemanticSearch' }).Count -eq 0) {
            Write-Warning "Skipping region '$Location': Azure AI Search there does not offer the semantic ranker."
            return
        }
    }
    $basic = (Get-ArmJson "/subscriptions/$SubscriptionId/providers/Microsoft.Search/locations/$Location/usages?api-version=2025-05-01").value |
        Where-Object { $_.name.value -eq 'basic' } | Select-Object -First 1
    if ($basic -and [int]$basic.currentValue -ge [int]$basic.limit) {
        Write-Warning "Skipping region '$Location': the Search Basic quota is used up ($($basic.currentValue)/$($basic.limit))."
        return
    }
    $fits = @{}
    foreach ($model in $models) {
        $plan = Get-MhhFoundryModelCapacity -Location $Location -Model $model.Name -Version $model.Version -Sku $model.Sku `
            -Target $model.Tiers[0] -Minimum $model.Tiers[-1] -AccountKind AIServices
        if ($plan.Status -eq 'Blocked') {
            Write-Warning "Skipping region '$Location': $($model.Name): $($plan.Reason.Message)"
            return
        }
        # Unknown: quota could not be verified, so let the deployment try every tier.
        $fits[$model.Parameter] = if ($plan.Status -eq 'Fits') { [int]$plan.Capacity } else { $model.Tiers[0] }
    }
    $tierCount = ($models | ForEach-Object { $_.Tiers.Count } | Measure-Object -Maximum).Maximum
    for ($i = 0; $i -lt $tierCount; $i++) {
        $tier = @{}
        foreach ($model in $models) { $tier[$model.Parameter] = $model.Tiers[[Math]::Min($i, $model.Tiers.Count - 1)] }
        if (@($models | Where-Object { $tier[$_.Parameter] -gt $fits[$_.Parameter] }).Count -eq 0) { $tier }
    }
}

# One helper call for every preferred region. The stable -DeploymentName makes reruns safe: a
# lab that deployed returns its outputs without redeploying, and a failed or interrupted run
# retries in place first. The template takes its region from the resource group, so a region
# fallback really moves the lab.
Write-Host "[INFO]  Deploying Bicep -> RG '$effectiveResourceGroup' (token '$resourceToken'), regions: $($candidateRegions -join ', ')."
Update-MhhToken | Out-Null
$deployment = Invoke-MhhDeploymentWithRegionFallback `
    -PreferredLocations      $candidateRegions `
    -ResourceGroupName       $effectiveResourceGroup `
    -RgOwnerEntraObjectIds   $AllowedEntraUserIds `
    -TemplateFile            $bicepFile `
    -DeploymentName          'lab' `
    -TemplateParameterObject @{
        resourceToken = $resourceToken
        principalId   = $primaryPrincipalId
        principalType = 'User'
        deploySql     = 'false'
        deployBing    = 'false'
        tags          = $tags
    } `
    -Variations              $capacityVariations `
    -VariationKeys           ($models | ForEach-Object { $_.Parameter })
Update-MhhToken | Out-Null
Write-Host "[OK]    Lab deployed in '$($deployment.LocationUsed)' with $(($models | ForEach-Object { "$($_.Name) $($deployment.Values[$_.Parameter])K" }) -join ', ') TPM$(if ($deployment.Skipped) { ' (already deployed, nothing changed)' })."
$deployOutputs     = $deployment.Outputs
$effectiveLocation = $deployment.LocationUsed

Write-Host "[OK]    Provisioning complete in '$effectiveLocation' (resource group '$effectiveResourceGroup')."

# --- Multi-user data-plane RBAC ---------------------------------------------
# The template grants roles to the first user; re-granting is idempotent and — by
# looping every id — extends access to the whole team. Resources are discovered from
# the RG so this works identically for the Bicep and ARM engines.
if ($AllowedEntraUserIds.Count -gt 0 -and $effectiveResourceGroup) {
    $account = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.CognitiveServices/accounts' -ErrorAction SilentlyContinue | Select-Object -First 1
    $search  = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.Search/searchServices' -ErrorAction SilentlyContinue | Select-Object -First 1
    $appInsightsRes  = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.Insights/components' -ErrorAction SilentlyContinue | Select-Object -First 1
    $logAnalyticsRes = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.OperationalInsights/workspaces' -ErrorAction SilentlyContinue | Select-Object -First 1

    # Built-in role definition ids (match infra/resources.bicep).
    $accountRoles = [ordered]@{
        'Azure AI Developer'      = '64702f94-c441-49e6-a78b-ef80e0188fee'
        'Cognitive Services User' = 'a97b65f3-24c7-4388-baec-2e87135dc908'
    }
    $searchRoles = [ordered]@{
        'Search Index Data Contributor' = '8ebe5a00-799e-43f5-93ac-243d3dce84a7'
        'Search Service Contributor'    = '7ca78c08-252a-4471-8644-bb5ff32d4ba0'
    }
    # Monitoring read access so the Foundry portal Monitor dashboard (Challenge 3)
    # passes its "Verifying access" check. Missing before → users saw a permanent
    # "Setup incomplete" banner even though App Insights was connected.
    $monitorAppInsightsRoles = [ordered]@{
        'Monitoring Reader' = '43d0d8ad-25c7-4714-9337-8ba259a9fe05'
    }
    $monitorLogAnalyticsRoles = [ordered]@{
        'Log Analytics Reader' = '73c42c96-874c-492b-b04d-ab87d138a893'
    }

    foreach ($userId in $AllowedEntraUserIds) {
        if ($account) {
            foreach ($roleName in $accountRoles.Keys) { Grant-MhhRole -ObjectId $userId -RoleId $accountRoles[$roleName] -RoleName $roleName -Scope $account.ResourceId }
        }
        if ($search) {
            foreach ($roleName in $searchRoles.Keys) { Grant-MhhRole -ObjectId $userId -RoleId $searchRoles[$roleName] -RoleName $roleName -Scope $search.ResourceId }
        }
        if ($appInsightsRes) {
            foreach ($roleName in $monitorAppInsightsRoles.Keys) { Grant-MhhRole -ObjectId $userId -RoleId $monitorAppInsightsRoles[$roleName] -RoleName $roleName -Scope $appInsightsRes.ResourceId }
        }
        if ($logAnalyticsRes) {
            foreach ($roleName in $monitorLogAnalyticsRoles.Keys) { Grant-MhhRole -ObjectId $userId -RoleId $monitorLogAnalyticsRoles[$roleName] -RoleName $roleName -Scope $logAnalyticsRes.ResourceId }
        }
    }
}

# --- Grounding managed-identity RBAC (Foundry IQ agentic retrieval) ----------
# Foundry agentic retrieval runs under the Foundry account AND/OR project managed
# identity and needs BOTH Search Index Data Reader (query the index) and Search
# Service Contributor (read the index / semantic-config definition). The template
# grants these at deploy time; re-granting here is idempotent and — critically —
# remediates labs provisioned before this fix WITHOUT a full redeploy. A missing
# grant surfaces at runtime as:
#   400 tool_user_error ... Access denied, check managed identity access to search service
if ($effectiveResourceGroup) {
    $account = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.CognitiveServices/accounts' -ErrorAction SilentlyContinue | Select-Object -First 1
    $project = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.CognitiveServices/accounts/projects' -ErrorAction SilentlyContinue | Select-Object -First 1
    $search  = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.Search/searchServices' -ErrorAction SilentlyContinue | Select-Object -First 1

    if ($search) {
        $searchMiRoles = [ordered]@{
            'Search Index Data Reader'   = '1407120a-92aa-4202-b7e9-c0e197c71c8f'
            'Search Service Contributor' = '7ca78c08-252a-4471-8644-bb5ff32d4ba0'
        }
        $groundingPrincipals = @()
        if ($account) { $groundingPrincipals += Get-MhhIdentityPrincipalId $account.ResourceId }
        if ($project) { $groundingPrincipals += Get-MhhIdentityPrincipalId $project.ResourceId }

        foreach ($mi in ($groundingPrincipals | Where-Object { $_ })) {
            foreach ($roleName in $searchMiRoles.Keys) {
                Grant-MhhRole -ObjectId $mi -RoleId $searchMiRoles[$roleName] -RoleName $roleName -Scope $search.ResourceId
            }

            if ($account) {
                $searchPrincipalId = Get-MhhIdentityPrincipalId $search.ResourceId
                Grant-MhhRole -ObjectId $searchPrincipalId `
                    -RoleId 'a97b65f3-24c7-4388-baec-2e87135dc908' `
                    -RoleName 'Cognitive Services User' `
                    -Scope $account.ResourceId
            }
        }
    }

    # Challenge 3: rubric generation and "Existing traces" evaluations read App Insights
    # as the project identity (portal: "Setup incomplete: ... Monitoring Reader role").
    # The template grants it; re-granting here remediates older labs.
    $appInsightsForProject = Get-AzResource -ResourceGroupName $effectiveResourceGroup -ResourceType 'Microsoft.Insights/components' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($project -and $appInsightsForProject) {
        Grant-MhhRole -ObjectId (Get-MhhIdentityPrincipalId $project.ResourceId) `
            -RoleId '43d0d8ad-25c7-4714-9337-8ba259a9fe05' `
            -RoleName 'Monitoring Reader' `
            -Scope $appInsightsForProject.ResourceId
    }
}

# --- Return credentials / endpoints to the user dashboard -------------------
# The platform captures every @{ HackboxCredential = ... } written to the output stream.
$projectEndpoint = Get-OutVal $deployOutputs 'AZURE_AI_PROJECT_ENDPOINT'
$searchEndpoint  = Get-OutVal $deployOutputs 'AZURE_SEARCH_ENDPOINT'
$searchIndex     = Get-OutVal $deployOutputs 'AZURE_SEARCH_INDEX'
$iqSource        = Get-OutVal $deployOutputs 'FOUNDRY_IQ_KNOWLEDGE_SOURCE'
$iqBase          = Get-OutVal $deployOutputs 'FOUNDRY_IQ_KNOWLEDGE_BASE'
$iqConnection    = Get-OutVal $deployOutputs 'FOUNDRY_IQ_CONNECTION_NAME'
$iqApiVersion    = Get-OutVal $deployOutputs 'FOUNDRY_IQ_API_VERSION'
$modelOrch       = Get-OutVal $deployOutputs 'MODEL_ORCHESTRATOR'
$modelDraft      = Get-OutVal $deployOutputs 'MODEL_DRAFTING'
$modelClauseRisk = Get-OutVal $deployOutputs 'MODEL_CLAUSE_RISK'
$modelRenewal    = Get-OutVal $deployOutputs 'MODEL_RENEWAL'
$appInsights     = Get-OutVal $deployOutputs 'APPLICATIONINSIGHTS_CONNECTION_STRING'

Write-Host ""
Write-Host "==================== Your CLM microhack environment ===================="
Write-Host "  Resource group          : $effectiveResourceGroup ($effectiveLocation)"
Write-Host "  Foundry project endpoint: $projectEndpoint"
Write-Host "  Azure AI Search endpoint: $searchEndpoint (index '$searchIndex')"
Write-Host "  Foundry IQ              : source=$iqSource, knowledge-base=$iqBase, connection=$iqConnection"
Write-Host "  Models                  : orchestrator=$modelOrch, drafting=$modelDraft, clause-risk=$modelClauseRisk, renewal=$modelRenewal"
Write-Host "  App Insights            : $(if ($appInsights) { 'connection string ready' } else { '(none)' })"
Write-Host "  Next                    : paste these into the repo-root .env (see Challenge 1)."
Write-Host "========================================================================"

@{ HackboxCredential = @{ name = 'ResourceGroup'; value = $effectiveResourceGroup; note = 'Resource group holding your CLM microhack resources' } }

if ($projectEndpoint) {
    @{ HackboxCredential = @{ name = 'FoundryProjectEndpoint'; value = $projectEndpoint; note = 'Microsoft Foundry project endpoint -> AZURE_AI_PROJECT_ENDPOINT in .env' } }
}
if ($searchEndpoint) {
    @{ HackboxCredential = @{ name = 'SearchEndpoint'; value = $searchEndpoint; note = 'Azure AI Search endpoint -> AZURE_SEARCH_ENDPOINT in .env' } }
}
if ($searchIndex) {
    @{ HackboxCredential = @{ name = 'SearchIndex'; value = $searchIndex; note = 'Azure AI Search index name -> AZURE_SEARCH_INDEX in .env' } }
}
if ($iqSource) {
    @{ HackboxCredential = @{ name = 'FoundryIQKnowledgeSource'; value = $iqSource; note = 'Created by seed_corpus.py -> FOUNDRY_IQ_KNOWLEDGE_SOURCE in .env' } }
}
if ($iqBase) {
    @{ HackboxCredential = @{ name = 'FoundryIQKnowledgeBase'; value = $iqBase; note = 'Foundry IQ knowledge base -> FOUNDRY_IQ_KNOWLEDGE_BASE in .env' } }
}
if ($iqConnection) {
    @{ HackboxCredential = @{ name = 'FoundryIQConnection'; value = $iqConnection; note = 'Foundry project RemoteTool connection -> FOUNDRY_IQ_CONNECTION_NAME in .env' } }
}
if ($iqApiVersion) {
    @{ HackboxCredential = @{ name = 'FoundryIQApiVersion'; value = $iqApiVersion; note = 'Azure AI Search knowledge API -> FOUNDRY_IQ_API_VERSION in .env' } }
}
if ($modelOrch) {
    @{ HackboxCredential = @{ name = 'ModelOrchestrator'; value = $modelOrch; note = 'Orchestrator model deployment -> MODEL_ORCHESTRATOR in .env' } }
}
if ($modelDraft) {
    @{ HackboxCredential = @{ name = 'ModelDrafting'; value = $modelDraft; note = 'Drafting model deployment -> MODEL_DRAFTING in .env' } }
}
if ($modelClauseRisk) {
    @{ HackboxCredential = @{ name = 'ModelClauseRisk'; value = $modelClauseRisk; note = 'Clause & Risk model deployment -> MODEL_CLAUSE_RISK in .env' } }
}
if ($modelRenewal) {
    @{ HackboxCredential = @{ name = 'ModelRenewal'; value = $modelRenewal; note = 'Renewal model deployment -> MODEL_RENEWAL in .env' } }
}
if ($appInsights) {
    @{ HackboxCredential = @{ name = 'AppInsightsConnectionString'; value = $appInsights; note = 'Application Insights connection string -> APPLICATIONINSIGHTS_CONNECTION_STRING in .env (Challenge 3)' } }
}
