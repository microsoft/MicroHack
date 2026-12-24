<#
.SYNOPSIS
    Deploys one attendee's lab for the Agentic Inventory Planning (hosted agents) MicroHack.

.DESCRIPTION
    Called by the EMEA MicroHack platform once per attendee, in parallel.
    main.bicep provisions standard Foundry resources plus a per-attendee governed data
    store, in one region, so the lab works out of the box with no facilitator pre-setup:

      - Azure AI Services account (AIServices kind, the Foundry account 'inva-<hash>')
      - Azure AI Foundry project 'inventory-hack' inside the account
      - gpt-5.4-mini model deployment (GlobalStandard, fixed capacity tiers 100, 60, 30)
      - Log Analytics workspace + Application Insights, connected to the Foundry
        account so the native agents' runs are traced server-side (Agents > Traces)
      - Azure Cosmos DB for NoSQL (serverless, keyless / local auth disabled) with
        the 'inventory' database and containers pre-created: the governed data store
      - Data-plane RBAC for each attendee: on the Foundry account (Azure AI User +
        Cognitive Services User) to deploy hosted agents, and on the Cosmos account
        (Cosmos DB Built-in Data Contributor) to read/write the governed data

    The Zava data is seeded into Cosmos by the app on first run (idempotent, keyless
    via the attendee's identity). No keys or connection strings are ever used.

    Invoke-MhhDeploymentWithRegionFallback picks the first preferred region that fits a
    model capacity tier, and reruns are safe: a lab that deployed returns its outputs
    without redeploying.

    Returns to the attendee dashboard:
      - Foundry project endpoint  (PROJECT_ENDPOINT in .env)
      - Model deployment name     (MODEL_DEPLOYMENT_NAME in .env)
      - Cosmos DB endpoint        (COSMOS_ENDPOINT in .env)
      - Resource group name

    The platform pre-sets the Az context to $SubscriptionId and pre-creates the
    resource group. Do NOT call Connect-AzAccount or New-AzResourceGroup.

.PARAMETER DeploymentType
    Deployment scope, passed in by the platform.
.PARAMETER SubscriptionId
    Azure subscription, passed in by the platform.
.PARAMETER ResourceGroupName
    Pre-created resource group, passed in by the platform.
.PARAMETER PreferredLocation
    Ordered list of preferred Azure regions, passed in by the platform.
.PARAMETER AllowedEntraUserIds
    Entra user object IDs for this lab, passed in by the platform.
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

$ErrorActionPreference = "Stop"

if ($AllowedEntraUserIds.Count -eq 0) {
    throw "At least one attendee object ID must be supplied in AllowedEntraUserIds."
}
if ([string]::IsNullOrWhiteSpace($ResourceGroupName)) {
    throw "ResourceGroupName is required. This lab supports the 'resourcegroup' deployment types only."
}
$context = Get-AzContext
if (-not $context -or $context.Subscription.Id -ne $SubscriptionId) {
    throw "The Az context must match SubscriptionId '$SubscriptionId'."
}

# ARM REST helper for the post-deployment checks: throws on any non-2xx status so a failed call never reads as
# success. Pass -AllowNotFound for existence probes that may return 404.
function Invoke-MhhArm {
    param(
        [Parameter(Mandatory=$true)][ValidateSet('GET','PUT','PATCH','POST','DELETE')][string]$Method,
        [Parameter(Mandatory=$true)][string]$Path,
        [string]$Payload,
        [switch]$AllowNotFound
    )
    $uri = if ($Path -like 'https://*') { $Path } else { "https://management.azure.com$Path" }
    $params = @{ Method = $Method; Uri = $uri }
    if ($Payload) { $params.Payload = $Payload }
    $resp = Invoke-AzRestMethod @params
    if (($resp.StatusCode -ge 200 -and $resp.StatusCode -lt 300) -or
        ($AllowNotFound -and $resp.StatusCode -eq 404)) {
        return $resp
    }
    throw "ARM $Method $uri failed with HTTP $($resp.StatusCode): $($resp.Content)"
}

# The platform injects Update-MhhToken; run-local.ps1 does not, so this no-ops locally.
function Update-LabToken {
    if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
}

# Regions in priority order. The platform passes the list from lab-defaults.json; a direct run falls back to that file.
$candidateRegions = @($PreferredLocation | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
if ($candidateRegions.Count -eq 0) {
    $labDefaults = Get-Content (Join-Path $PSScriptRoot 'lab-defaults.json') -Raw | ConvertFrom-Json
    $candidateRegions = @($labDefaults.preferredLocation -split ',' | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
}

$stableHash = (Get-MhhStableHash $AllowedEntraUserIds -Length 12).ToLower()
# Must match main.bicep. 'inva-' (Agentic) differs from the Fabric hack's 'invf-', so one person can run both hacks.
$foundryAccountName = "inva-$stableHash"

# gpt-5.4-mini: a low-cost GPT-5 model whose Foundry model card confirms Functions/Tools + Structured Outputs (both
# required by these agents), on GlobalStandard in EU regions, with the longest support horizon among the low-cost
# GPT-5 models (retires 2027-03-18). Do NOT fall back to gpt-4o-mini or gpt-4.1-mini: both retire Oct 2026.
$modelName    = "gpt-5.4-mini"
$modelVersion = "2026-03-17"
# Fixed GlobalStandard capacity tiers (100 = 100K TPM), largest first: the target, a middle tier and the minimum the
# agent loop works with. Labs deploy in parallel, so a free-quota reading is out of date by the time it is used.
$modelTiers = @(100, 60, 30)

# Returns, for one region, the capacity tiers that currently fit, largest first. Nothing means the region is skipped.
$capacityVariations = {
    param($Location)
    Update-LabToken
    $plan = Get-MhhFoundryModelCapacity -Location $Location -Model $modelName -Version $modelVersion -Sku 'GlobalStandard' `
        -Target $modelTiers[0] -Minimum $modelTiers[-1] -AccountKind AIServices
    if ($plan.Status -eq 'Blocked') {
        Write-Warning "Skipping region '$Location': ${modelName}: $($plan.Reason.Message)"
        return
    }
    # Unknown: quota could not be verified, so let the deployment try every tier.
    $fit = if ($plan.Status -eq 'Fits') { [int]$plan.Capacity } else { $modelTiers[0] }
    foreach ($tier in $modelTiers) {
        if ($tier -le $fit) { @{ chatCapacity = $tier } }
    }
}

# A soft-deleted account (48h retention) keeps its subdomain reserved and blocks re-creation with CustomDomainInUse.
# The name is unique to this attendee, so a deleted account with it is a leftover of their own lab: purge it.
function Clear-LabDeletedFoundryAccount {
    $api = "api-version=2025-06-01"
    $list = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/deletedAccounts?$api"
    if ($list.StatusCode -ne 200) { return }
    foreach ($d in @(($list.Content | ConvertFrom-Json).value | Where-Object { $_.name -eq $foundryAccountName })) {
        $delRg = if ($d.id -match '/resourceGroups/([^/]+)/') { $Matches[1] } else { $ResourceGroupName }
        $path = "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$($d.location)/resourceGroups/$delRg/deletedAccounts/${foundryAccountName}?$api"
        Write-Warning "Purging soft-deleted Foundry account '$foundryAccountName' ($($d.location)) so its name can be reused."
        Invoke-AzRestMethod -Method DELETE -Path $path | Out-Null
        for ($waited = 0; $waited -lt 300; $waited += 10) {
            Start-Sleep -Seconds 10
            Update-LabToken
            if ((Invoke-AzRestMethod -Method GET -Path $path).StatusCode -eq 404) { break }
        }
    }
}

# Registration is asynchronous; wait until the template's providers are ready (bounded).
$labProviders = 'Microsoft.CognitiveServices', 'Microsoft.DocumentDB', 'Microsoft.OperationalInsights', 'Microsoft.Insights'
for ($waited = 0; $waited -le 600; $waited += 15) {
    Update-LabToken
    $notReady = @($labProviders | Where-Object { (Get-AzResourceProvider -ProviderNamespace $_ -ErrorAction SilentlyContinue | Select-Object -First 1).RegistrationState -ne 'Registered' })
    if ($notReady.Count -eq 0) { break }
    if ($waited -ge 600) { throw "These resource providers are still not registered after 10 minutes: $($notReady -join ', '). Register them, then re-run." }
    foreach ($ns in $notReady) { Register-AzResourceProvider -ProviderNamespace $ns -ErrorAction SilentlyContinue | Out-Null }
    Write-Host "[INFO]  Waiting for resource providers to register: $($notReady -join ', ')"
    Start-Sleep -Seconds 15
}

Update-LabToken
Clear-LabDeletedFoundryAccount
Update-LabToken

# One helper call for every preferred region. The stable -DeploymentName makes reruns safe: a lab that deployed
# returns its outputs without redeploying, and a failed or interrupted run retries in place first. The template
# takes its region from the resource group, so a region fallback moves the whole lab.
# MCAPS subscriptions inherit a 'Modify' policy that disables public network access on new Cosmos accounts; the
# resource group tag SecurityControl=Ignore is the standard exemption (a harmless no-op elsewhere). The helper
# merges it onto the group. Security is unchanged: Cosmos stays keyless, so its endpoint still needs an Entra token.
Write-Host "[INFO]  Deploying lab '$foundryAccountName' into '$ResourceGroupName' (regions: $($candidateRegions -join ', '); model tiers: $($modelTiers -join ', '))..."
try {
    $deployment = Invoke-MhhDeploymentWithRegionFallback `
        -PreferredLocations      $candidateRegions `
        -ResourceGroupName       $ResourceGroupName `
        -RgOwnerEntraObjectIds   $AllowedEntraUserIds `
        -TemplateFile            (Join-Path $PSScriptRoot 'main.bicep') `
        -DeploymentName          'lab' `
        -Tag                     @{ SecurityControl = 'Ignore' } `
        -TemplateParameterObject @{
            stableHash           = $stableHash
            participantObjectIds = @($AllowedEntraUserIds | Sort-Object -Unique)
            modelName            = $modelName
            modelVersion         = $modelVersion
            modelDeploymentName  = $modelName
        } `
        -Variations              $capacityVariations `
        -VariationKeys           @('chatCapacity')
} catch {
    if ("$_" -match 'CustomDomainInUse') {
        throw "The Foundry account name '$foundryAccountName' is already used as a custom subdomain by another Azure AI account (CustomDomainInUse). This is not a quota problem. Delete or purge that account, then re-run. Details: $_"
    }
    throw
}
Update-LabToken

# Copy into a PowerShell hashtable, whose keys are case-insensitive: ARM returns output names in camelCase.
$outputs = @{}
foreach ($key in $deployment.Outputs.Keys) {
    $value = $deployment.Outputs[$key]
    if ($null -ne $value -and $value.PSObject.Properties['Value']) { $value = $value.Value }
    $outputs[$key] = [string]$value
}
foreach ($name in @('FoundryProjectEndpoint', 'ModelDeploymentName', 'CosmosAccountName', 'CosmosEndpoint')) {
    if ([string]::IsNullOrWhiteSpace($outputs[$name])) { throw "Required template output missing: $name" }
}
Write-Host "Lab deployed in '$($deployment.LocationUsed)' with $modelName $($deployment.Values['chatCapacity']) units$(if ($deployment.Skipped) { ' (already deployed, nothing changed)' })."

$cosmosName = $outputs['CosmosAccountName']
$cosmosDb   = "inventory"
$cosmosApi  = "2024-11-15"
$cosmosBase = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName" +
    "/providers/Microsoft.DocumentDB/databaseAccounts/$cosmosName"

function New-LabCosmosBody([string]$Location) {
    @{
        kind     = "GlobalDocumentDB"
        location = $Location
        tags     = @{ SecurityControl = "Ignore" }
        properties = @{
            databaseAccountOfferType = "Standard"
            disableLocalAuth         = $true
            publicNetworkAccess      = "Enabled"
            capabilities             = @(@{ name = "EnableServerless" })
            locations                = @(@{ locationName = $Location; failoverPriority = 0 })
        }
    } | ConvertTo-Json -Depth 6
}

# The policy can still disable public access, also asynchronously. Verify the effective setting and repair it while
# the account is idle: a keyless Cosmos with a disabled endpoint is an unusable lab, so do not return a Cosmos
# credential until this passes.
$cosmosReachable = $false
for ($try = 1; $try -le 10 -and -not $cosmosReachable; $try++) {
    Update-LabToken
    $current = (Invoke-MhhArm -Method GET -Path "${cosmosBase}?api-version=$cosmosApi").Content | ConvertFrom-Json
    $curProps = $current.properties
    if ($curProps.provisioningState -eq "Failed") {
        throw "Cosmos account '$cosmosName' entered Failed state."
    }
    if ($curProps.provisioningState -eq "Succeeded" -and $curProps.publicNetworkAccess -eq "Enabled") {
        $cosmosReachable = $true
        break
    }
    if ($curProps.provisioningState -eq "Succeeded" -and $curProps.publicNetworkAccess -ne "Enabled") {
        $cosmosBody = New-LabCosmosBody (($current.location -replace ' ', '').ToLower())
        $rec = Invoke-AzRestMethod -Method PUT `
            -Uri "https://management.azure.com${cosmosBase}?api-version=$cosmosApi" `
            -Payload $cosmosBody
        if ($rec.StatusCode -ge 200 -and $rec.StatusCode -lt 300) {
            Write-Host "[INFO]  Re-enabled Cosmos public network access; verifying..."
        } elseif ($rec.StatusCode -notin @(409, 412, 429, 500, 502, 503, 504)) {
            throw "Could not re-enable Cosmos public access (HTTP $($rec.StatusCode)): $($rec.Content)"
        }
    }
    Start-Sleep -Seconds 15
}
if (-not $cosmosReachable) {
    throw "Cosmos account '$cosmosName' did not become reachable within 150s."
}
Write-Host "[OK]    Cosmos account public endpoint verified."

# Final gate: list the database's containers and fail if any expected one is missing, so a partial data store is
# never published as a working lab.
$expectedContainers = @('products', 'stores', 'suppliers', 'signals', 'inventory', 'demand', 'orders')
Update-LabToken
$listed = (Invoke-MhhArm -Method GET `
    -Path "$cosmosBase/sqlDatabases/$cosmosDb/containers?api-version=$cosmosApi").Content |
    ConvertFrom-Json
$present = @($listed.value | ForEach-Object { $_.name })
$missing = @($expectedContainers | Where-Object { $_ -notin $present })
if ($missing.Count -gt 0) {
    throw "Cosmos database '$cosmosDb' is missing container(s): $($missing -join ', ')."
}
Write-Host "[OK]    All $($expectedContainers.Count) Cosmos containers verified: $($present -join ', ')."

# ---------------------------------------------------------------------------
# Return credentials to the attendee dashboard
# ---------------------------------------------------------------------------
Write-Host "[OK]    Lab provisioning complete."

@{ HackboxCredential = @{
    name  = "FoundryProjectEndpoint"
    value = $outputs['FoundryProjectEndpoint']
    note  = "Paste into src/.env as PROJECT_ENDPOINT (Challenge 1)"
} }

@{ HackboxCredential = @{
    name  = "ModelDeploymentName"
    value = $outputs['ModelDeploymentName']
    note  = "Paste into src/.env as MODEL_DEPLOYMENT_NAME"
} }

@{ HackboxCredential = @{
    name  = "CosmosEndpoint"
    value = $outputs['CosmosEndpoint']
    note  = "Paste into src/.env as COSMOS_ENDPOINT (the governed data store)"
} }

@{ HackboxCredential = @{
    name  = "ResourceGroupName"
    value = $ResourceGroupName
    note  = "The resource group containing your Foundry account"
} }
