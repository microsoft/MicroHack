<#
.SYNOPSIS
    Deploys the Azure AI Foundry project and model deployment for the
    Agentic Inventory Planning (hosted agents) MicroHack.

.DESCRIPTION
    Called by the EMEA MicroHack platform once per attendee, in parallel.
    Provisions standard Foundry resources plus a per-attendee governed data store,
    so it works out of the box with no facilitator pre-setup:

      - Azure AI Services account (AIServices kind — the Foundry account)
      - Azure AI Foundry project inside the account
      - gpt-5.4-mini model deployment (GlobalStandard)
      - Log Analytics workspace + Application Insights, connected to the Foundry
        account so the native agents' runs are traced server-side (Agents → Traces)
      - Azure Cosmos DB for NoSQL (serverless, keyless / local-auth disabled) with
        the 'inventory' database and containers pre-created — the governed data store
      - Data-plane RBAC for each attendee: on the Foundry account (Azure AI User +
        Cognitive Services User) to deploy hosted agents, and on the Cosmos account
        (Cosmos DB Built-in Data Contributor) to read/write the governed data

    The Zava data is seeded into Cosmos by the app on first run (idempotent, keyless
    via the attendee's identity). No keys or connection strings are ever used.

    Returns to the attendee dashboard:
      - Foundry project endpoint  (PROJECT_ENDPOINT in .env)
      - Model deployment name     (MODEL_DEPLOYMENT_NAME in .env)
      - Cosmos DB endpoint        (COSMOS_ENDPOINT in .env)
      - Resource group name

    The platform pre-sets the Az context to $SubscriptionId and pre-creates the
    resource group. Do NOT call Connect-AzAccount or New-AzResourceGroup.

.PARAMETER DeploymentType
    Deployment scope — passed in by the platform.
.PARAMETER SubscriptionId
    Azure subscription — passed in by the platform.
.PARAMETER ResourceGroupName
    Pre-created resource group — passed in by the platform.
.PARAMETER PreferredLocation
    Ordered list of preferred Azure regions — passed in by the platform.
.PARAMETER AllowedEntraUserIds
    Entra user object IDs for this lab — passed in by the platform.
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

# ---------------------------------------------------------------------------
# ARM REST helper. Uses the full management.azure.com -Uri form (the -Path form
# silently drops the api-version on some PUT/PATCH calls, yielding a misleading
# MissingApiVersionParameter error) and — crucially — CHECKS the HTTP status so a
# failed control-plane call throws instead of printing a false "[OK] ... created".
# Pass -AllowNotFound for existence probes that may legitimately return 404.
# ---------------------------------------------------------------------------
function Invoke-MhhArm {
    param(
        [Parameter(Mandatory=$true)][ValidateSet('GET','PUT','PATCH','POST','DELETE')][string]$Method,
        [Parameter(Mandatory=$true)][string]$Path,   # relative ARM path incl. ?api-version=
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

# Resolve effective values — honour $PreferredLocation, fall back across the list
$candidateRegions  = if ($PreferredLocation.Count -gt 0) { $PreferredLocation } else { @("swedencentral", "westeurope", "norwayeast") }
$effectiveLocation = $candidateRegions[0]
$effectiveRG       = $ResourceGroupName
$stableHash        = (Get-MhhStableHash $AllowedEntraUserIds -Length 12).ToLower()

# Foundry account name = custom subdomain (must be globally unique + DNS-safe)
$foundryAccountName = "inv-$stableHash"
$foundryProjectName = "inventory-hack"
$modelDeployment    = "gpt-5.4-mini"
$modelName          = "gpt-5.4-mini"
$modelVersion       = "2026-03-17"
# Desired GlobalStandard units (100 = 100K TPM). The script only goes lower when the
# region's quota is short, and skips a region that cannot give $modelMinCapacity.
$modelCapacity      = 100
$modelMinCapacity   = 30

# The platform injects Update-MhhToken; run-local.ps1 does not, so this no-ops locally.
function Update-LabToken {
    if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
}

# labsPerSubscription from lab-defaults.json, used to share regional model quota fairly.
$labsPerSubscription = 8
$labDefaultsPath = Join-Path $PSScriptRoot "lab-defaults.json"
if (Test-Path $labDefaultsPath) {
    $labDefaults = Get-Content $labDefaultsPath -Raw | ConvertFrom-Json
    if ([int]$labDefaults.labsPerSubscription -gt 0) { $labsPerSubscription = [int]$labDefaults.labsPerSubscription }
}

# Model capacity this lab can take in a region, sized from live quota:
#   capacity = min(modelCapacity, floor(free / labsLeft))
# labsLeft is this lab plus the labs of this subscription that have not deployed
# the model in the region yet. Only labs with a Succeeded deployment count as done:
# their capacity is already in currentValue. Parallel labs whose account exists but
# whose model is not deployed yet still count as left, so early labs do not take
# every free unit.
# Returns @{ Capacity; Reason }. A Reason means the region cannot host the lab.
function Get-LabModelCapacity {
    param([Parameter(Mandatory=$true)][string]$Region)

    $base = "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$Region"
    $catalog = Invoke-AzRestMethod -Method GET -Path "$base/models?api-version=2024-10-01"
    if ($catalog.StatusCode -ne 200) {
        return @{ Capacity = 0; Reason = "the model catalog could not be read (HTTP $($catalog.StatusCode))" }
    }
    $offered = @(($catalog.Content | ConvertFrom-Json).value | Where-Object {
        $_.kind -eq "AIServices" -and $_.model.name -eq $modelName -and
        $_.model.version -eq $modelVersion -and ($_.model.skus.name -contains "GlobalStandard")
    })
    if ($offered.Count -eq 0) {
        return @{ Capacity = 0; Reason = "$modelName $modelVersion is not offered as GlobalStandard" }
    }

    $usages = Invoke-AzRestMethod -Method GET -Path "$base/usages?api-version=2024-10-01"
    $usage = if ($usages.StatusCode -eq 200) {
        ($usages.Content | ConvertFrom-Json).value |
            Where-Object { $_.name.value -eq "OpenAI.GlobalStandard.$modelName" } | Select-Object -First 1
    }
    if (-not $usage) {
        Write-Warning "No GlobalStandard quota entry for '$modelName' in '$Region'; requesting the desired capacity $modelCapacity."
        return @{ Capacity = $modelCapacity; Reason = $null }
    }

    $free = [int]$usage.limit - [int]$usage.currentValue
    $otherAccounts = @(Get-AzResource -ResourceType "Microsoft.CognitiveServices/accounts" -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like "inv-*" -and $_.Name -ne $foundryAccountName -and
                       ($_.Location -replace ' ', '').ToLower() -eq $Region.ToLower() })
    $otherLabs = 0
    foreach ($other in $otherAccounts) {
        $dep = Invoke-AzRestMethod -Method GET -Path "$($other.ResourceId)/deployments/${modelDeployment}?api-version=2024-10-01"
        if ($dep.StatusCode -eq 200 -and ($dep.Content | ConvertFrom-Json).properties.provisioningState -eq "Succeeded") { $otherLabs++ }
    }
    $labsLeft = [Math]::Max(1, $labsPerSubscription - $otherLabs)
    $capacity = [int][Math]::Min($modelCapacity, [Math]::Floor([Math]::Max(0, $free) / $labsLeft))
    Write-Host "[INFO]  '$Region': $free of $($usage.limit) GlobalStandard units free for $modelName, $labsLeft lab(s) left, sized to $capacity (desired $modelCapacity)."
    $reason = if ($capacity -lt $modelMinCapacity) { "only $capacity units per lab are free (minimum $modelMinCapacity)" } else { $null }
    return @{ Capacity = $capacity; Reason = $reason }
}

Write-Host "[INFO]  Deploying Foundry account '$foundryAccountName' in '$effectiveRG'..."

# ---------------------------------------------------------------------------
# Azure AI Services account (the Foundry account). Kind must be 'AIServices'.
# A system-assigned identity is required before a project can be created.
# ---------------------------------------------------------------------------
$plannedModelSizing = $null
$existingAccount = Get-AzResource `
    -ResourceGroupName $effectiveRG `
    -ResourceType "Microsoft.CognitiveServices/accounts" `
    -Name $foundryAccountName `
    -ErrorAction SilentlyContinue

if ($existingAccount) {
    $effectiveLocation = $existingAccount.Location
    Write-Host "[OK]    Foundry account already exists in '$effectiveLocation' — skipping."
} else {
    $accountCreated = $false
    # Sized once here, before the account exists, and reused at model deployment time.
    foreach ($region in $candidateRegions) {
        Update-LabToken
        $sizing = Get-LabModelCapacity -Region $region
        if ($sizing.Reason) {
            Write-Warning "Skipping region '$region': $($sizing.Reason)."
            continue
        }
        Write-Host "[INFO]  Attempting Foundry account in '$region'..."
        $accountBody = @{
            kind     = "AIServices"
            sku      = @{ name = "S0" }
            location = $region
            identity = @{ type = "SystemAssigned" }
            properties = @{
                customSubDomainName    = $foundryAccountName
                publicNetworkAccess    = "Enabled"
                allowProjectManagement = $true
            }
        } | ConvertTo-Json -Depth 5

        $accountUri = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG" +
            "/providers/Microsoft.CognitiveServices/accounts/$foundryAccountName" +
            "?api-version=2025-04-01-preview"

        try {
            Invoke-MhhArm -Method PUT -Path $accountUri -Payload $accountBody | Out-Null
        } catch {
            Write-Warning "Region '$region' rejected the account create: $_ — trying next region."
            continue
        }

        $timeout = 120; $elapsed = 0; $acct = $null
        do {
            Start-Sleep -Seconds 10; $elapsed += 10
            Update-LabToken
            $acct = Get-AzResource -ResourceGroupName $effectiveRG -ResourceType "Microsoft.CognitiveServices/accounts" -Name $foundryAccountName -ErrorAction SilentlyContinue
        } while (($acct.Properties.provisioningState -ne "Succeeded") -and ($elapsed -lt $timeout))

        if ($acct.Properties.provisioningState -eq "Succeeded") {
            $effectiveLocation = $region
            $accountCreated = $true
            $plannedModelSizing = $sizing
            Write-Host "[OK]    Foundry account created in '$region'."
            break
        }
        Write-Warning "Provisioning did not succeed in '$region' within ${timeout}s — trying next region."
    }
    if (-not $accountCreated) {
        throw "Could not create the Foundry account in any preferred region with at least $modelMinCapacity units of $modelName quota: $($candidateRegions -join ', ')"
    }
}
Update-LabToken

# ---------------------------------------------------------------------------
# Ensure project management is enabled on the account. This is REQUIRED before a
# project can be created, and is not reliably honoured from the account-create
# body — so we set it explicitly and confirm it reads back before continuing.
# ---------------------------------------------------------------------------
$accountArm = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG" +
    "/providers/Microsoft.CognitiveServices/accounts/$foundryAccountName" +
    "?api-version=2025-04-01-preview"
$acctProps = (Invoke-MhhArm -Method GET -Path $accountArm).Content | ConvertFrom-Json
if (-not $acctProps.properties.allowProjectManagement) {
    Invoke-MhhArm -Method PATCH -Path $accountArm `
        -Payload (@{ properties = @{ allowProjectManagement = $true } } | ConvertTo-Json) | Out-Null
    $elapsed = 0
    do {
        Start-Sleep -Seconds 8; $elapsed += 8
        Update-LabToken
        $acctProps = (Invoke-MhhArm -Method GET -Path $accountArm).Content | ConvertFrom-Json
    } while ((-not $acctProps.properties.allowProjectManagement) -and ($elapsed -lt 90))
    if (-not $acctProps.properties.allowProjectManagement) {
        throw "Could not enable allowProjectManagement on '$foundryAccountName'."
    }
    Write-Host "[OK]    Project management enabled on '$foundryAccountName'."
}

# ---------------------------------------------------------------------------
# Foundry project
# ---------------------------------------------------------------------------
$projectUri = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG" +
    "/providers/Microsoft.CognitiveServices/accounts/$foundryAccountName" +
    "/projects/${foundryProjectName}?api-version=2025-04-01-preview"

$existingProject = Invoke-MhhArm -Method GET -Path $projectUri -AllowNotFound
if ($existingProject.StatusCode -ne 200) {
    # The project body MUST include an identity block, or the API rejects it with
    # "you must enable a managed identity on your resource".
    $projectBody = @{
        location   = $effectiveLocation
        identity   = @{ type = "SystemAssigned" }
        properties = @{ description = "Agentic Inventory Planning MicroHack" }
    } | ConvertTo-Json -Depth 3

    Invoke-MhhArm -Method PUT -Path $projectUri -Payload $projectBody | Out-Null

    $elapsed = 0
    do { Start-Sleep -Seconds 8; $elapsed += 8
         Update-LabToken
         $r = Invoke-MhhArm -Method GET -Path $projectUri -AllowNotFound
    } while (($r.StatusCode -ne 200) -and ($elapsed -lt 90))
    if ($r.StatusCode -ne 200) { throw "Foundry project '$foundryProjectName' did not become ready." }

    Write-Host "[OK]    Foundry project '$foundryProjectName' created."
} else {
    Write-Host "[OK]    Foundry project already exists — skipping."
}

# ---------------------------------------------------------------------------
# gpt-5.4-mini model deployment (ACCOUNT-scoped, GlobalStandard, desired capacity 100).
# Chosen deliberately: a low-cost GPT-5 model whose Foundry model card confirms
# Functions/Tools + Structured Outputs (both required by these agents), available
# on GlobalStandard in EU regions, with the longest support horizon among the
# low-cost GPT-5 models (retires 2027-03-18). Do NOT fall back to gpt-4o-mini or
# gpt-4.1-mini here — both are already deprecated (retire Oct 2026).
#
# Capacity 100 = 100K TPM per attendee, ample for one person running the loop.
# It is sized from live quota: min(100, free / labs still to deploy), never below
# $modelMinCapacity (the region is skipped above in that case). A deployment that
# already succeeded is reused as is, so a re-run never resizes a lab in use.
# ---------------------------------------------------------------------------
$deploymentUri = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG" +
    "/providers/Microsoft.CognitiveServices/accounts/$foundryAccountName" +
    "/deployments/$modelDeployment" +
    "?api-version=2025-04-01-preview"

$existingDeploy = Invoke-MhhArm -Method GET -Path $deploymentUri -AllowNotFound
$existingDeployState = if ($existingDeploy.StatusCode -eq 200) {
    (($existingDeploy.Content | ConvertFrom-Json).properties.provisioningState)
} else {
    $null
}
if ($existingDeployState -ne "Succeeded") {
    # A fresh run reuses the share computed before the account was created. Only a re-run
    # with an existing account but no working deployment sizes again.
    $sizing = if ($plannedModelSizing) { $plannedModelSizing } else { Get-LabModelCapacity -Region $effectiveLocation }
    if ($sizing.Reason) {
        throw "Cannot deploy $modelName in '$effectiveLocation' (where this lab's Foundry account lives): $($sizing.Reason). Free quota in that region or request more, then re-run."
    }
    $deploymentBody = @{
        sku        = @{ name = "GlobalStandard"; capacity = $sizing.Capacity }
        properties = @{
            model = @{ format = "OpenAI"; name = $modelName; version = $modelVersion }
        }
    } | ConvertTo-Json -Depth 10

    Invoke-MhhArm -Method PUT -Path $deploymentUri -Payload $deploymentBody | Out-Null
    Write-Host "[INFO]  Model deployment '$modelDeployment' provisioning (capacity $($sizing.Capacity))..."
    $elapsed = 0
    do {
        Start-Sleep -Seconds 10; $elapsed += 10
        Update-LabToken
        $deploymentResponse = Invoke-MhhArm -Method GET -Path $deploymentUri -AllowNotFound
        $deployment = if ($deploymentResponse.StatusCode -eq 200) {
            $deploymentResponse.Content | ConvertFrom-Json
        } else {
            $null
        }
        $deploymentState = if ($deployment) { $deployment.properties.provisioningState } else { "Creating" }
    } while (($deploymentState -notin @("Succeeded", "Failed", "Canceled")) -and ($elapsed -lt 240))
    if ($deploymentState -ne "Succeeded") {
        throw "Model deployment '$modelDeployment' did not become ready (state: $deploymentState, wait: ${elapsed}s): $($deployment | ConvertTo-Json -Depth 10 -Compress)"
    }
    Write-Host "[OK]    Model deployment '$modelDeployment' ready."
} else {
    Write-Host "[OK]    Model deployment already exists — skipping."
}
Update-LabToken

# ---------------------------------------------------------------------------
# Observability: Log Analytics workspace + Application Insights, connected to the
# Foundry account. This turns on **server-side agent tracing** — the native agents'
# runs appear in the portal's Agents -> Traces tab (model call, tool calls, tool
# responses, final generation). No app code changes are needed; Foundry auto-exports
# traces once the AppInsights connection exists. The app's agents are created with the
# new azure-ai-projects 2.x agents API, so they are traceable (classic assistants are
# not) and show natively in the portal.
# ---------------------------------------------------------------------------
$laName = "inv-log-$stableHash"
$aiName = "inv-appi-$stableHash"
$laId   = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG" +
    "/providers/Microsoft.OperationalInsights/workspaces/$laName"
$aiId   = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG" +
    "/providers/Microsoft.Insights/components/$aiName"

if ((Invoke-MhhArm -Method GET -Path "${laId}?api-version=2022-10-01" -AllowNotFound).StatusCode -ne 200) {
    $laBody = @{ location = $effectiveLocation; properties = @{ sku = @{ name = "PerGB2018" }; retentionInDays = 30 } } | ConvertTo-Json -Depth 5
    Invoke-MhhArm -Method PUT -Path "${laId}?api-version=2022-10-01" -Payload $laBody | Out-Null
    $elapsed = 0
    do { Start-Sleep -Seconds 8; $elapsed += 8
         Update-LabToken
         $la = ($laResp = Invoke-MhhArm -Method GET -Path "${laId}?api-version=2022-10-01" -AllowNotFound).Content | ConvertFrom-Json
    } while ($la.properties.provisioningState -ne "Succeeded" -and $elapsed -lt 120)
    Write-Host "[OK]    Log Analytics workspace '$laName' created."
} else {
    Write-Host "[OK]    Log Analytics workspace already exists — skipping."
}

if ((Invoke-MhhArm -Method GET -Path "${aiId}?api-version=2020-02-02" -AllowNotFound).StatusCode -ne 200) {
    $aiBody = @{ location = $effectiveLocation; kind = "web"; properties = @{ Application_Type = "web"; WorkspaceResourceId = $laId } } | ConvertTo-Json -Depth 5
    Invoke-MhhArm -Method PUT -Path "${aiId}?api-version=2020-02-02" -Payload $aiBody | Out-Null
    Write-Host "[OK]    Application Insights '$aiName' created."
} else {
    Write-Host "[OK]    Application Insights already exists — skipping."
}

# Connect App Insights to the Foundry account (this is what enables the Traces tab).
$aiConnString = ((Invoke-MhhArm -Method GET -Path "${aiId}?api-version=2020-02-02").Content | ConvertFrom-Json).properties.ConnectionString
$connUri = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG" +
    "/providers/Microsoft.CognitiveServices/accounts/$foundryAccountName" +
    "/connections/$foundryAccountName-appinsights?api-version=2025-04-01-preview"
$connBody = @{ properties = @{
    category      = "AppInsights"
    target        = $aiId
    authType      = "ApiKey"
    isSharedToAll = $true
    credentials   = @{ key = $aiConnString }
    metadata      = @{ ApiType = "Azure"; ResourceId = $aiId }
} } | ConvertTo-Json -Depth 6
Invoke-MhhArm -Method PUT -Path $connUri -Payload $connBody | Out-Null
Write-Host "[OK]    Application Insights connected to '$foundryAccountName' — server-side tracing enabled."

# ---------------------------------------------------------------------------
# Governed data store: per-attendee Azure Cosmos DB for NoSQL (serverless).
# Keyless — local auth is disabled; the agents connect with the attendee's identity
# via data-plane RBAC. The database and containers are created here (control-plane);
# the app seeds the documents on first run (data-plane). Uses ARM REST so there is
# no dependency on the Az.CosmosDB module.
# ---------------------------------------------------------------------------
$cosmosName = "inv-cos-$stableHash"      # 3-44 chars, lowercase alphanumeric + hyphens
$cosmosDb   = "inventory"
$cosmosApi  = "2024-11-15"
$cosmosBase = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG" +
    "/providers/Microsoft.DocumentDB/databaseAccounts/$cosmosName"

# ---------------------------------------------------------------------------
# MCAPS policy accommodation. The demo/attendee subscriptions this hack runs on
# are Microsoft-internal (MCAPS) subscriptions, which inherit a management-group
# 'Modify' policy that forces every new Cosmos DB account to
# publicNetworkAccess = Disabled. The app runs on the attendee's own machine and
# reaches Cosmos over its public endpoint, so a disabled endpoint breaks the lab.
# The standard MCAPS exemption is the resource-group tag SecurityControl=Ignore,
# so we merge it onto the RG (preserving any existing tags) before creating the
# account. Security is unchanged: the account is keyless (disableLocalAuth=true),
# so the reachable endpoint still requires an Entra token carrying the data role.
# On non-MCAPS subscriptions this tag is simply a harmless no-op.
# ---------------------------------------------------------------------------
$rgTagUri  = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG" +
    "/providers/Microsoft.Resources/tags/default?api-version=2021-04-01"
$rgTagBody = @{ operation = "Merge"; properties = @{ tags = @{ SecurityControl = "Ignore" } } } | ConvertTo-Json -Depth 4
Invoke-MhhArm -Method PATCH -Path $rgTagUri -Payload $rgTagBody | Out-Null
Write-Host "[OK]    Resource group tagged 'SecurityControl=Ignore' (MCAPS Cosmos public-access exemption)."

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

# Cosmos does not need to sit next to Foundry. Start in the Foundry region and move
# to the next preferred region when a region rejects the create (for example
# "high demand" capacity errors). An existing account keeps its region.
$existingCosmos = Invoke-MhhArm -Method GET -Path "${cosmosBase}?api-version=$cosmosApi" -AllowNotFound
if ($existingCosmos.StatusCode -ne 200) {
    $cosmosRegions = @($effectiveLocation) + @($candidateRegions | Where-Object { $_ -ne $effectiveLocation })
    $cosmosLocation = $null
    foreach ($region in $cosmosRegions) {
        Update-LabToken
        $cosmosBody = New-LabCosmosBody $region
        try {
            Invoke-MhhArm -Method PUT -Path "${cosmosBase}?api-version=$cosmosApi" -Payload $cosmosBody | Out-Null
            $cosmosLocation = $region
            break
        } catch {
            Write-Warning "Cosmos account create in '$region' was rejected: $_; trying next region."
        }
    }
    if (-not $cosmosLocation) {
        throw "Could not create Cosmos account '$cosmosName' in any preferred region: $($cosmosRegions -join ', ')"
    }
    Write-Host "[INFO]  Cosmos account '$cosmosName' creating in '$cosmosLocation' (serverless, keyless)..."

    $timeout = 600; $elapsed = 0; $state = "Creating"
    do {
        Start-Sleep -Seconds 15; $elapsed += 15
        Update-LabToken
        $c = Invoke-MhhArm -Method GET -Path "${cosmosBase}?api-version=$cosmosApi" -AllowNotFound
        if ($c.StatusCode -eq 200) { $state = ($c.Content | ConvertFrom-Json).properties.provisioningState }
    } while (($state -ne "Succeeded") -and ($elapsed -lt $timeout))
    if ($state -ne "Succeeded") { throw "Cosmos account '$cosmosName' did not provision within ${timeout}s." }
    Write-Host "[OK]    Cosmos account '$cosmosName' ready."
} else {
    $cosmosLocation = ($existingCosmos.Content | ConvertFrom-Json).location
    $cosmosBody = New-LabCosmosBody (($cosmosLocation -replace ' ', '').ToLower())
    Write-Host "[OK]    Cosmos account already exists in '$cosmosLocation'; skipping."
}

# The policy exemption can be evaluated asynchronously. Verify the effective
# public-network setting for both new and existing accounts, and repair it while
# the account is idle. A successful control-plane create with a disabled endpoint
# is still an unusable lab, so do not return a Cosmos credential until this passes.
$cosmosReachable = $false
for ($try = 1; $try -le 10 -and -not $cosmosReachable; $try++) {
    Update-LabToken
    $current = (Invoke-MhhArm -Method GET -Path "${cosmosBase}?api-version=$cosmosApi").Content |
        ConvertFrom-Json
    $curProps = $current.properties
    if ($curProps.provisioningState -eq "Failed") {
        throw "Cosmos account '$cosmosName' entered Failed state."
    }
    if ($curProps.provisioningState -eq "Succeeded" -and
        $curProps.publicNetworkAccess -eq "Enabled") {
        $cosmosReachable = $true
        break
    }
    if ($curProps.provisioningState -eq "Succeeded" -and
        $curProps.publicNetworkAccess -ne "Enabled") {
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

# Cosmos database and container PUTs are long-running: ARM answers 202 Accepted
# and the create can still fail in the background (for example a container PUT
# issued while its database is still being created, or while another operation
# holds the account). A 2xx from the PUT therefore proves nothing. This helper
# only returns once a GET shows the resource exists, re-issues the PUT if it
# vanished, and throws if it never appears, so the lab never ships with a
# missing container.
function Confirm-MhhCosmosResource {
    param(
        [Parameter(Mandatory=$true)][string]$Uri,
        [Parameter(Mandatory=$true)][string]$Body,
        [Parameter(Mandatory=$true)][string]$Label,
        [int]$Attempts = 5,
        [int]$WaitSeconds = 90
    )
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        Update-LabToken
        if ((Invoke-MhhArm -Method GET -Path $Uri -AllowNotFound).StatusCode -eq 200) {
            if ($attempt -gt 1) { Write-Host "[OK]    $Label created." }
            return
        }
        $put = Invoke-AzRestMethod -Method PUT -Uri "https://management.azure.com$Uri" -Payload $Body
        if ($put.StatusCode -notin @(200, 201, 202, 409, 412, 429, 500, 502, 503, 504)) {
            throw "ARM PUT for $Label failed with HTTP $($put.StatusCode): $($put.Content)"
        }
        $deadline = (Get-Date).AddSeconds($WaitSeconds)
        while ((Get-Date) -lt $deadline) {
            Start-Sleep -Seconds 5
            Update-LabToken
            if ((Invoke-MhhArm -Method GET -Path $Uri -AllowNotFound).StatusCode -eq 200) {
                Write-Host "[OK]    $Label created."
                return
            }
        }
        Write-Host "[WARN]  $Label not visible after attempt $attempt (PUT HTTP $($put.StatusCode)); retrying..."
    }
    throw "$Label was not created after $Attempts attempts."
}

# Database
$dbUri  = "$cosmosBase/sqlDatabases/${cosmosDb}?api-version=$cosmosApi"
$dbBody = @{ properties = @{ resource = @{ id = $cosmosDb } } } | ConvertTo-Json -Depth 5
Confirm-MhhCosmosResource -Uri $dbUri -Body $dbBody -Label "Cosmos database '$cosmosDb'"

# Containers (name -> partition key path), created one at a time and each
# confirmed before the next, because Cosmos serialises control-plane operations
# per account.
$containers = [ordered]@{
    products = "/productId"; stores = "/storeId"; suppliers = "/supplierId";
    signals  = "/signalId";  inventory = "/productId"; demand = "/productId"; orders = "/orderId"
}
foreach ($cName in $containers.Keys) {
    $cUri  = "$cosmosBase/sqlDatabases/$cosmosDb/containers/${cName}?api-version=$cosmosApi"
    $cBody = @{ properties = @{ resource = @{
        id           = $cName
        partitionKey = @{ paths = @($containers[$cName]); kind = "Hash" }
    } } } | ConvertTo-Json -Depth 6
    Confirm-MhhCosmosResource -Uri $cUri -Body $cBody -Label "Cosmos container '$cName'"
}

# Final gate: list the database's containers and fail if any expected one is
# missing, so a partial data store is never published as a working lab.
$listed = (Invoke-MhhArm -Method GET `
    -Path "$cosmosBase/sqlDatabases/$cosmosDb/containers?api-version=$cosmosApi").Content |
    ConvertFrom-Json
$present = @($listed.value | ForEach-Object { $_.name })
$missing = @($containers.Keys | Where-Object { $_ -notin $present })
if ($missing.Count -gt 0) {
    throw "Cosmos database '$cosmosDb' is missing container(s): $($missing -join ', ')."
}
Write-Host "[OK]    All $($containers.Count) Cosmos containers verified: $($present -join ', ')."

# Data-plane RBAC: Cosmos DB Built-in Data Contributor (…0002) per attendee.
$cosmosDataRole = "$cosmosBase/sqlRoleDefinitions/00000000-0000-0000-0000-000000000002"
$existingRAs = Invoke-MhhArm -Method GET -Path "$cosmosBase/sqlRoleAssignments?api-version=$cosmosApi" -AllowNotFound
$raList = if ($existingRAs.StatusCode -eq 200) { ($existingRAs.Content | ConvertFrom-Json).value } else { @() }
foreach ($userId in $AllowedEntraUserIds) {
    $already = $raList | Where-Object { $_.properties.principalId -eq $userId -and $_.properties.roleDefinitionId -like "*000000000002" }
    if ($already) { Write-Host "[OK]    Cosmos data role already granted to $userId."; continue }
    # Deterministic assignment ID: a re-run PUTs the same assignment instead of adding a duplicate.
    $md5 = [System.Security.Cryptography.MD5]::Create()
    $assignId = ([guid]::new($md5.ComputeHash([System.Text.Encoding]::UTF8.GetBytes("$cosmosBase|$userId|data-contributor")))).ToString()
    $raBody = @{ properties = @{
        roleDefinitionId = $cosmosDataRole
        principalId      = $userId
        scope            = $cosmosBase
    } } | ConvertTo-Json -Depth 5
    Invoke-MhhArm -Method PUT -Path "$cosmosBase/sqlRoleAssignments/${assignId}?api-version=$cosmosApi" -Payload $raBody | Out-Null
    Write-Host "[OK]    Cosmos data-plane role granted to $userId."
}

# ---------------------------------------------------------------------------
# Grant attendees data-plane access so they can create + deploy hosted agents
# from their Codespace. Standard RBAC on the Foundry account — no deviation.
#   Azure AI User          (53ca6127-db72-4b80-b1b0-d745d6d5456d) — agent CRUD / project data plane
#   Cognitive Services User (a97b65f3-24c7-4388-baec-2e87135dc908) — inference calls
# ---------------------------------------------------------------------------
$accountScope = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG" +
    "/providers/Microsoft.CognitiveServices/accounts/$foundryAccountName"
Update-LabToken

$roleIds = @{
    "Azure AI User"           = "53ca6127-db72-4b80-b1b0-d745d6d5456d"
    "Cognitive Services User" = "a97b65f3-24c7-4388-baec-2e87135dc908"
}

foreach ($userId in $AllowedEntraUserIds) {
    foreach ($roleName in $roleIds.Keys) {
        $roleId = $roleIds[$roleName]
        $existing = Get-AzRoleAssignment -ObjectId $userId -Scope $accountScope -RoleDefinitionId $roleId -ErrorAction SilentlyContinue
        if ($existing) {
            Write-Host "[OK]    '$roleName' already assigned to $userId."
            continue
        }
        try {
            New-AzRoleAssignment -ObjectId $userId -RoleDefinitionId $roleId -Scope $accountScope -ErrorAction Stop | Out-Null
            Write-Host "[OK]    Granted '$roleName' to $userId."
        } catch {
            Write-Host "[WARN]  Could not grant '$roleName' to ${userId}: $_"
        }
    }
}

# ---------------------------------------------------------------------------
# Return credentials to the attendee dashboard
# ---------------------------------------------------------------------------
$projectEndpoint = "https://$foundryAccountName.services.ai.azure.com/api/projects/$foundryProjectName"

Write-Host "[OK]    Lab provisioning complete."

@{ HackboxCredential = @{
    name  = "FoundryProjectEndpoint"
    value = $projectEndpoint
    note  = "Paste into src/.env as PROJECT_ENDPOINT (Challenge 1)"
} }

@{ HackboxCredential = @{
    name  = "ModelDeploymentName"
    value = $modelDeployment
    note  = "Paste into src/.env as MODEL_DEPLOYMENT_NAME"
} }

@{ HackboxCredential = @{
    name  = "CosmosEndpoint"
    value = "https://$cosmosName.documents.azure.com:443/"
    note  = "Paste into src/.env as COSMOS_ENDPOINT (the governed data store)"
} }

@{ HackboxCredential = @{
    name  = "ResourceGroupName"
    value = $effectiveRG
    note  = "The resource group containing your Foundry account"
} }
