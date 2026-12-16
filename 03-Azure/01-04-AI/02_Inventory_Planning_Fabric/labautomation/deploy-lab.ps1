<#
.SYNOPSIS
    Deploys the Azure AI Foundry project and model deployment for the
    Agentic Inventory Planning MicroHack.

.DESCRIPTION
    Called by the EMEA MicroHack platform once per attendee, in parallel.
    Provisions:
      - Azure AI Services account (AIServices kind — this is the Foundry account)
      - Azure AI Foundry project inside the account
      - gpt-5.4-mini model deployment (GlobalStandard, desired capacity 200 = 200K TPM,
        sized down from live quota when the region is short)
      - A per-attendee Fabric capacity (default F4; -FabricSkuName to override), with the attendee set as capacity admin,
        in the first preferred region with enough Fabric CU quota
      - Application Insights (+ Log Analytics) connected to the project for agent tracing
    
    Each attendee gets their OWN Fabric capacity (no shared backend, no shared
    Spark contention). The attendee then creates a workspace, assigns it to their
    capacity, and Run All's the setup notebook themselves (Challenge 1) to load the
    data and publish their own Fabric Data Agent.

    Returns to the attendee dashboard:
      - Foundry project endpoint (format: https://{name}.services.ai.azure.com/api/projects/{proj})
      - Model deployment name
      - The name of their Fabric capacity (used when they create their workspace)

    The platform pre-sets the Az context to $SubscriptionId. For 'resourcegroup'
    deployments it also pre-creates the resource group; for 'subscription'
    deployments this script creates the resource group itself. Do NOT call
    Connect-AzAccount.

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

.PARAMETER FabricSkuName
    Per-attendee Fabric capacity SKU (default F4). Rehearse F4 and F8 before an event.
    If you change it, ALSO adjust
    estimatedDailyCostsUsd in lab-defaults.json to match — Fabric is the dominant
    cost and each SKU step roughly doubles it.

.PARAMETER ModelName
    Model to deploy. Defaults to gpt-5.4-mini; verify regional availability and quota.

.PARAMETER ModelVersion
    Explicit model version. Change together with ModelName.

.PARAMETER ModelDeploymentName
    Deployment name shown to attendees. Use a different name for a fallback model.

.PARAMETER ModelCapacity
    Desired GlobalStandard capacity units. TPM and RPM per unit depend on the model.
    The script deploys min(ModelCapacity, free regional quota / labs still to deploy),
    so it only goes lower when the region's quota is short.

.PARAMETER ModelMinCapacity
    Smallest capacity the lab still works with. A region that cannot give at least
    this much is skipped and the next preferred region is tried.
#>
param(
    [Parameter(Mandatory=$true)]
    [ValidateSet('subscription','resourcegroup','resourcegroup-with-subscriptionowner')]
    [string]$DeploymentType,

    [Parameter(Mandatory=$true)]
    [string]$SubscriptionId,

    [string]$ResourceGroupName = "",

    [string[]]$PreferredLocation = @(),

    [string[]]$AllowedEntraUserIds = @(),

    [ValidateSet('F2','F4','F8','F16','F32','F64')]
    [string]$FabricSkuName = "F4",

    [ValidateNotNullOrEmpty()]
    [string]$ModelName = "gpt-5.4-mini",

    [ValidateNotNullOrEmpty()]
    [string]$ModelVersion = "2026-03-17",

    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}$')]
    [string]$ModelDeploymentName = "gpt-5.4-mini",

    [ValidateRange(1, 100000)]
    [int]$ModelCapacity = 200,

    [ValidateRange(1, 100000)]
    [int]$ModelMinCapacity = 50
)

$scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Definition
$ErrorActionPreference = "Stop"
if ($ModelMinCapacity -gt $ModelCapacity) { $ModelMinCapacity = $ModelCapacity }

# The platform injects Update-MhhToken; dev/run-local.ps1 does not, so this no-ops locally.
function Update-LabToken {
    if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
}

# Resolve effective values — honour $PreferredLocation, fall back across the list
$candidateRegions   = if ($PreferredLocation.Count -gt 0) { $PreferredLocation } else { @("swedencentral", "norwayeast", "francecentral") }
$effectiveLocation  = $candidateRegions[0]
$effectiveRG        = $ResourceGroupName

if ($AllowedEntraUserIds.Count -eq 0) {
    throw "At least one attendee object ID must be supplied in AllowedEntraUserIds."
}
$stableHash = (Get-MhhStableHash $AllowedEntraUserIds -Length 12).ToLower()

# For 'subscription' deployments the platform does NOT pre-create a resource group
# ($ResourceGroupName arrives empty). Create one ourselves with a deterministic,
# per-attendee name so the rest of this (RG-scoped) script works unchanged.
if ([string]::IsNullOrWhiteSpace($effectiveRG)) {
    $effectiveRG = "rg-inv-hack-$stableHash"
    if (-not (Get-AzResourceGroup -Name $effectiveRG -ErrorAction SilentlyContinue)) {
        New-AzResourceGroup -Name $effectiveRG -Location $effectiveLocation | Out-Null
        Write-Host "[OK]    Created resource group '$effectiveRG' (subscription deployment)."
    }
}

# Foundry account name = custom subdomain name (must be globally unique)
# Pattern: inv-{12-char hash} keeps it short and DNS-safe (Get-MhhStableHash minimum length is 12)
$foundryAccountName = "inv-$stableHash"
$foundryProjectName = "inventory-hack"
$modelDeployment    = $ModelDeploymentName

# Per-attendee Fabric capacity name (lowercase alphanumeric, 3-63 chars).
$fabricCapacityName = "invcap$stableHash"

# labsPerSubscription from lab-defaults.json, used to share regional model quota fairly.
$labsPerSubscription = 5
$labDefaultsPath = Join-Path $scriptPath "lab-defaults.json"
if (Test-Path $labDefaultsPath) {
    $labDefaults = Get-Content $labDefaultsPath -Raw | ConvertFrom-Json
    if ([int]$labDefaults.labsPerSubscription -gt 0) { $labsPerSubscription = [int]$labDefaults.labsPerSubscription }
}

# Model capacity this lab can take in a region, sized from live quota:
#   capacity = min(ModelCapacity, floor(free / labsLeft))
# labsLeft is this lab plus the labs of this subscription that have not deployed
# the model in the region yet. Only labs with a Succeeded deployment count as done:
# their capacity is already in currentValue. Parallel labs whose account exists but
# whose model is not deployed yet still count as left, so early labs do not take
# every free unit.
# Returns @{ Capacity; Reason }. Capacity 0 means the model is not offered there.
function Get-LabModelCapacity {
    param([Parameter(Mandatory=$true)][string]$Region)

    $base = "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$Region"
    $catalog = Invoke-AzRestMethod -Method GET -Path "$base/models?api-version=2024-10-01"
    if ($catalog.StatusCode -ne 200) {
        return @{ Capacity = 0; Reason = "the model catalog could not be read (HTTP $($catalog.StatusCode))" }
    }
    $offered = @(($catalog.Content | ConvertFrom-Json).value | Where-Object {
        $_.kind -eq "AIServices" -and $_.model.name -eq $ModelName -and
        $_.model.version -eq $ModelVersion -and ($_.model.skus.name -contains "GlobalStandard")
    })
    if ($offered.Count -eq 0) {
        return @{ Capacity = 0; Reason = "$ModelName $ModelVersion is not offered as GlobalStandard" }
    }

    $usages = Invoke-AzRestMethod -Method GET -Path "$base/usages?api-version=2024-10-01"
    $usage = if ($usages.StatusCode -eq 200) {
        ($usages.Content | ConvertFrom-Json).value |
            Where-Object { $_.name.value -eq "OpenAI.GlobalStandard.$ModelName" } | Select-Object -First 1
    }
    if (-not $usage) {
        Write-Warning "No GlobalStandard quota entry for '$ModelName' in '$Region'; requesting the desired capacity $ModelCapacity."
        return @{ Capacity = $ModelCapacity; Reason = $null }
    }

    $free = [int]$usage.limit - [int]$usage.currentValue
    $otherAccounts = @(Get-AzResource -ResourceType "Microsoft.CognitiveServices/accounts" -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like "inv-*" -and $_.Name -ne $foundryAccountName -and
                       ($_.Location -replace ' ', '').ToLower() -eq $Region.ToLower() })
    $otherLabs = 0
    foreach ($other in $otherAccounts) {
        $dep = Invoke-AzRestMethod -Method GET -Path "$($other.ResourceId)/deployments/${ModelDeploymentName}?api-version=2024-10-01"
        if ($dep.StatusCode -eq 200 -and ($dep.Content | ConvertFrom-Json).properties.provisioningState -eq "Succeeded") { $otherLabs++ }
    }
    $labsLeft = [Math]::Max(1, $labsPerSubscription - $otherLabs)
    $capacity = [int][Math]::Min($ModelCapacity, [Math]::Floor([Math]::Max(0, $free) / $labsLeft))
    Write-Host "[INFO]  '$Region': $free of $($usage.limit) GlobalStandard units free for $ModelName, $labsLeft lab(s) left, sized to $capacity (desired $ModelCapacity)."
    $reason = if ($capacity -lt $ModelMinCapacity) { "only $capacity units per lab are free (minimum $ModelMinCapacity)" } else { $null }
    return @{ Capacity = $capacity; Reason = $reason }
}

Write-Host "[INFO]  Deploying Foundry account '$foundryAccountName' in '$effectiveRG'..."

# ---------------------------------------------------------------------------
# Azure AI Services account (this is the Foundry Hub)
# Kind must be 'AIServices' — 'AIFoundry' is not a valid kind.
# customSubDomainName = account name → enables {name}.services.ai.azure.com endpoint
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
        # A system-assigned identity is REQUIRED before a project can be created
        # ("To create projects, you must enable a managed identity on your resource").
        $accountBody = @{
            kind     = "AIServices"
            sku      = @{ name = "S0" }
            location = $region
            identity = @{ type = "SystemAssigned" }
            properties = @{
                customSubDomainName = $foundryAccountName
                publicNetworkAccess = "Enabled"
                allowProjectManagement = $true
            }
        } | ConvertTo-Json -Depth 5

        $accountUri = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG" +
            "/providers/Microsoft.CognitiveServices/accounts/$foundryAccountName" +
            "?api-version=2025-04-01-preview"

        # Invoke-AzRestMethod does NOT throw on non-2xx — inspect the status code.
        $resp = Invoke-AzRestMethod -Method PUT -Path $accountUri -Payload $accountBody

        # A soft-deleted account (48h retention) reserves the subdomain globally and
        # blocks re-creation with HTTP 409 CustomDomainInUse. This is common when a lab
        # is torn down and re-provisioned for the same attendee. Purge it and retry.
        if ($resp.StatusCode -eq 409 -and $resp.Content -match 'CustomDomainInUse') {
            Write-Warning "Subdomain '$foundryAccountName' is held by a soft-deleted account — purging and retrying."
            $listResp = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/deletedAccounts?api-version=2025-04-01-preview"
            if ($listResp.StatusCode -eq 200) {
                foreach ($d in (($listResp.Content | ConvertFrom-Json).value | Where-Object { $_.name -eq $foundryAccountName })) {
                    $delRg = if ($d.id -match '/resourceGroups/([^/]+)/deletedAccounts/') { $Matches[1] } else { $effectiveRG }
                    Invoke-AzRestMethod -Method DELETE -Path "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$($d.location)/resourceGroups/$delRg/deletedAccounts/${foundryAccountName}?api-version=2025-04-01-preview" | Out-Null
                }
                Start-Sleep -Seconds 5
            }
            $resp = Invoke-AzRestMethod -Method PUT -Path $accountUri -Payload $accountBody
        }

        if ($resp.StatusCode -ge 400) {
            Write-Warning "Region '$region' rejected the account create (HTTP $($resp.StatusCode)): $($resp.Content) — trying next region."
            continue
        }

        # Wait for provisioning (AIServices accounts can take several minutes).
        $timeout = 300; $elapsed = 0; $acct = $null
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
        throw "Could not create the Foundry account in any preferred region with at least $ModelMinCapacity units of $ModelName quota: $($candidateRegions -join ', ')"
    }
}

Update-LabToken

# ---------------------------------------------------------------------------
# Foundry project
# ---------------------------------------------------------------------------
$accountScope = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG" +
    "/providers/Microsoft.CognitiveServices/accounts/$foundryAccountName"
$projectUri = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG" +
    "/providers/Microsoft.CognitiveServices/accounts/$foundryAccountName" +
    "/projects/${foundryProjectName}?api-version=2025-04-01-preview"

$projectBody = @{
    location = $effectiveLocation
    identity = @{ type = "SystemAssigned" }
    properties = @{
        description = "Agentic Inventory Planning MicroHack"
        displayName = "Inventory Planning MicroHack"
    }
} | ConvertTo-Json -Depth 4

$projectResponse = Invoke-AzRestMethod -Method PUT -Path $projectUri -Payload $projectBody
if ($projectResponse.StatusCode -ge 400) {
    throw "Foundry project create or update failed (HTTP $($projectResponse.StatusCode)): $($projectResponse.Content)"
}

$projectResource = $null
$elapsed = 0
do {
    Start-Sleep -Seconds 8
    $elapsed += 8
    Update-LabToken
    $projectResponse = Invoke-AzRestMethod -Method GET -Path $projectUri -ErrorAction SilentlyContinue
    if ($projectResponse.StatusCode -eq 200) {
        $projectResource = $projectResponse.Content | ConvertFrom-Json
        if ($projectResource.properties.provisioningState -eq "Failed") {
            throw "Foundry project provisioning failed: $($projectResponse.Content)"
        }
    }
} while (
    ($projectResponse.StatusCode -ne 200 -or
     $projectResource.properties.provisioningState -ne "Succeeded" -or
     -not $projectResource.identity.principalId) -and
    ($elapsed -lt 180)
)

if ($projectResponse.StatusCode -ne 200 -or
    $projectResource.properties.provisioningState -ne "Succeeded" -or
    -not $projectResource.identity.principalId) {
    throw "Foundry project did not reach Succeeded with a managed identity within 180 seconds. Last response: $($projectResponse.Content)"
}
Write-Host "[OK]    Foundry project '$foundryProjectName' is ready."

# Foundry User (formerly Azure AI User) enables project access and agent operations.
$foundryUserRoleId = "53ca6127-db72-4b80-b1b0-d745d6d5456d"

function Grant-FoundryUserRole {
    param(
        [Parameter(Mandatory=$true)]
        [string]$PrincipalId,

        [Parameter(Mandatory=$true)]
        [string]$PrincipalDescription
    )

    $existingAssignment = Get-AzRoleAssignment `
        -ObjectId $PrincipalId `
        -Scope $accountScope `
        -RoleDefinitionId $foundryUserRoleId `
        -ErrorAction SilentlyContinue
    if ($existingAssignment) {
        Write-Host "[OK]    Foundry User already assigned to $PrincipalDescription."
        return
    }

    $lastError = $null
    for ($attempt = 1; $attempt -le 6; $attempt++) {
        try {
            New-AzRoleAssignment `
                -ObjectId $PrincipalId `
                -RoleDefinitionId $foundryUserRoleId `
                -Scope $accountScope `
                -ErrorAction Stop | Out-Null
            Write-Host "[OK]    Granted Foundry User to $PrincipalDescription."
            return
        } catch {
            $lastError = $_
            # A parallel or earlier run may have created it between the check and the create.
            if ("$_" -match 'Conflict|already exists|RoleAssignmentExists') {
                Write-Host "[OK]    Foundry User already assigned to $PrincipalDescription."
                return
            }
            if ($attempt -lt 6) {
                Start-Sleep -Seconds 10
            }
        }
    }

    throw "Could not grant Foundry User to $PrincipalDescription after 6 attempts: $lastError"
}

foreach ($userId in $AllowedEntraUserIds) {
    Grant-FoundryUserRole -PrincipalId $userId -PrincipalDescription "attendee '$userId'"
}
Grant-FoundryUserRole `
    -PrincipalId $projectResource.identity.principalId `
    -PrincipalDescription "project managed identity '$($projectResource.identity.principalId)'"

# ---------------------------------------------------------------------------
# Application Insights for agent tracing (per attendee).
# The Foundry portal Traces tab (and server-side tracing) only lights up once the
# project is connected to an Application Insights resource. We create a
# workspace-based App Insights and add it as an 'AppInsights' project connection so
# attendees see agent + Fabric Data Agent traces in Challenges 3-5 with no manual
# setup. Non-fatal: a failure here doesn't block the rest of the lab (attendees can
# still connect one via Agents -> Traces -> Connect).
# ---------------------------------------------------------------------------
try {
    foreach ($ns in 'Microsoft.OperationalInsights', 'Microsoft.Insights') {
        $prov = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/providers/$ns`?api-version=2021-04-01"
        if ($prov.StatusCode -eq 200 -and ($prov.Content | ConvertFrom-Json).registrationState -ne 'Registered') {
            Invoke-AzRestMethod -Method POST -Path "/subscriptions/$SubscriptionId/providers/$ns/register?api-version=2021-04-01" | Out-Null
        }
    }

    $laName = "inv-la-$stableHash"
    $aiName = "inv-appi-$stableHash"
    $laId   = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG/providers/Microsoft.OperationalInsights/workspaces/$laName"
    $aiId   = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG/providers/Microsoft.Insights/components/$aiName"

    $laBody = @{ location = $effectiveLocation; properties = @{ sku = @{ name = 'PerGB2018' }; retentionInDays = 30 } } | ConvertTo-Json -Depth 5
    $laResp = Invoke-AzRestMethod -Method PUT -Path "$laId`?api-version=2023-09-01" -Payload $laBody
    if ($laResp.StatusCode -ge 400) { throw "Log Analytics workspace create failed (HTTP $($laResp.StatusCode)): $($laResp.Content)" }

    # Workspace-based App Insights (classic is retired); WorkspaceResourceId links it to the Log Analytics workspace.
    $aiBody = @{ location = $effectiveLocation; kind = 'web'; properties = @{ Application_Type = 'web'; WorkspaceResourceId = $laId } } | ConvertTo-Json -Depth 5
    $aiResp = Invoke-AzRestMethod -Method PUT -Path "$aiId`?api-version=2020-02-02" -Payload $aiBody
    if ($aiResp.StatusCode -ge 400) { throw "Application Insights create failed (HTTP $($aiResp.StatusCode)): $($aiResp.Content)" }

    # ConnectionString populates asynchronously — poll briefly.
    $aiConnString = $null
    for ($i = 0; $i -lt 6 -and -not $aiConnString; $i++) {
        Start-Sleep -Seconds 5
        Update-LabToken
        $aiConnString = ((Invoke-AzRestMethod -Method GET -Path "$aiId`?api-version=2020-02-02").Content | ConvertFrom-Json).properties.ConnectionString
    }
    if (-not $aiConnString) { throw "Application Insights connection string not available yet." }

    # Connect App Insights to the project (category 'AppInsights') — same as the portal's Traces -> Connect.
    $aiConnUri  = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG/providers/Microsoft.CognitiveServices/accounts/$foundryAccountName/projects/$foundryProjectName/connections/appinsights?api-version=2025-04-01-preview"
    $aiConnBody = @{ properties = @{
        category      = 'AppInsights'
        target        = $aiId
        authType      = 'ApiKey'
        isSharedToAll = $true
        credentials   = @{ key = $aiConnString }
        metadata      = @{ ApiType = 'Azure'; ResourceId = $aiId }
    } } | ConvertTo-Json -Depth 6
    $aiConnResp = Invoke-AzRestMethod -Method PUT -Path $aiConnUri -Payload $aiConnBody
    if ($aiConnResp.StatusCode -ge 400) { throw "App Insights project connection failed (HTTP $($aiConnResp.StatusCode)): $($aiConnResp.Content)" }

    Write-Host "[OK]    Application Insights '$aiName' connected to the project for agent tracing."
} catch {
    Write-Warning "Application Insights tracing setup skipped: $_ - attendees can still connect one manually (Agents -> Traces -> Connect)."
}

# ---------------------------------------------------------------------------
# gpt-5.4-mini model deployment (ACCOUNT-scoped, GlobalStandard, desired capacity 200).
# Matches the pro-code inventory hack: a low-cost GPT-5 model whose Foundry model
# card confirms Functions/Tools + Structured Outputs, on GlobalStandard in EU
# regions, with the longest support horizon among the low-cost models
# (retires 2027-03-18; gpt-4o-mini / gpt-4.1-mini retire Oct 2026).
#
# gpt-5.4-mini is a GPT-5 *reasoning* model. In the Foundry tool picker the Fabric
# Data Agent tool may show "Not supported by the selected model" - that flag is
# cosmetic; the tool still runs via the Responses API. If an agent skips the
# Fabric tool, set tool choice = required in the run settings (the challenge
# instructions carry an "IMPORTANT - tool use" block for exactly this).
#
# Capacity is sized from live quota: the desired 200 (200K TPM) per attendee, or
# min(200, free / labs still to deploy) when the region's GlobalStandard quota is
# short, never below ModelMinCapacity (the region is skipped above in that case).
# A re-run keeps the capacity of an existing deployment, so it never resizes a
# lab that attendees are already using.
# Model deployments are ACCOUNT-scoped (not project-scoped): the ARM path is
# .../accounts/{account}/deployments/{deployment} - there is no /projects/ segment.
# ---------------------------------------------------------------------------
$deploymentUri = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG" +
    "/providers/Microsoft.CognitiveServices/accounts/$foundryAccountName" +
    "/deployments/$modelDeployment" +
    "?api-version=2025-04-01-preview"

function Ensure-LabModelDeployment {
    param(
        [string]$Uri,
        [string]$Name,
        [string]$Version,
        [int]$Capacity,
        [int]$TimeoutSeconds = 300
    )

    $response = Invoke-AzRestMethod -Method GET -Path $Uri
    if ($response.StatusCode -notin 200, 404) {
        throw "Model deployment lookup failed (HTTP $($response.StatusCode)): $($response.Content)"
    }
    $existing = if ($response.StatusCode -eq 200) { $response.Content | ConvertFrom-Json }
    if ($existing -and (
        $existing.properties.model.name -ne $Name -or
        $existing.properties.model.version -ne $Version -or
        $existing.sku.name -ne 'GlobalStandard')) {
        throw "Existing deployment has a different model, version, or SKU. Choose a new ModelDeploymentName; it will not be replaced automatically."
    }

    if (-not $existing -or $existing.sku.capacity -ne $Capacity) {
        $body = @{
            sku = @{ name = 'GlobalStandard'; capacity = $Capacity }
            properties = @{ model = @{ format = 'OpenAI'; name = $Name; version = $Version } }
        } | ConvertTo-Json -Depth 5
        $response = Invoke-AzRestMethod -Method PUT -Path $Uri -Payload $body
        if ($response.StatusCode -lt 200 -or $response.StatusCode -ge 300) {
            throw "Model deployment create/update failed (HTTP $($response.StatusCode)): $($response.Content)"
        }
    }

    for ($elapsed = 0; $elapsed -le $TimeoutSeconds; $elapsed += 5) {
        Update-LabToken
        $response = Invoke-AzRestMethod -Method GET -Path $Uri
        if ($response.StatusCode -ne 200) {
            throw "Model deployment verification failed (HTTP $($response.StatusCode)): $($response.Content)"
        }
        $deployment = $response.Content | ConvertFrom-Json
        $state = $deployment.properties.provisioningState
        if ($state -in 'Failed', 'Canceled', 'Cancelled') {
            throw "Model deployment reached ${state}: $($response.Content)"
        }
        if ($state -eq 'Succeeded' -and
            $deployment.properties.model.name -eq $Name -and
            $deployment.properties.model.version -eq $Version -and
            $deployment.sku.name -eq 'GlobalStandard' -and
            $deployment.sku.capacity -eq $Capacity) {
            Write-Host "[OK]    Model '$Name' version '$Version' is ready (GlobalStandard capacity $Capacity)."
            return
        }
        if ($elapsed -lt $TimeoutSeconds) { Start-Sleep -Seconds 5 }
    }
    throw "Model deployment did not reach the requested Succeeded configuration within ${TimeoutSeconds}s. Last response: $($response.Content)"
}

Update-LabToken
$existingModel = Invoke-AzRestMethod -Method GET -Path $deploymentUri
$existingModel = if ($existingModel.StatusCode -eq 200) { $existingModel.Content | ConvertFrom-Json }
if ($existingModel -and $existingModel.properties.provisioningState -eq 'Succeeded' -and
    $existingModel.properties.model.name -eq $ModelName -and [int]$existingModel.sku.capacity -gt 0) {
    $modelCapacityToDeploy = [int]$existingModel.sku.capacity
    Write-Host "[OK]    Re-using the existing deployment capacity $modelCapacityToDeploy."
} else {
    # A fresh run reuses the share computed before the account was created. Only a re-run
    # with an existing account but no working deployment sizes again.
    $sizing = if ($plannedModelSizing) { $plannedModelSizing } else { Get-LabModelCapacity -Region $effectiveLocation }
    if ($sizing.Reason) {
        throw "Cannot deploy $ModelName in '$effectiveLocation' (where this lab's Foundry account lives): $($sizing.Reason). Free quota in that region or request more, then re-run."
    }
    $modelCapacityToDeploy = $sizing.Capacity
}

Ensure-LabModelDeployment -Uri $deploymentUri -Name $ModelName -Version $ModelVersion -Capacity $modelCapacityToDeploy
Update-LabToken

# ---------------------------------------------------------------------------
# Per-attendee Fabric capacity (ARM REST — no az CLI / Fabric extension needed).
# The attendee is set as capacity ADMIN so they can create a workspace, assign it
# to this capacity, and Run All the setup notebook themselves (Challenge 1).
# Default F4 = 4 CU; a 512-CU subscription supports ~128 attendees. Drop to F2 (2 CU)
# to double attendees/subscription and halve cost — override with -FabricSkuName and
# adjust estimatedDailyCostsUsd in lab-defaults.json to match.
#
# Capacity admin members must be UPNs (or service principals) — bare object IDs are
# rejected — so resolve each attendee object ID to a UPN with the platform helper
# Get-MhhLabUser. It is served from a platform-seeded cache (no Microsoft Graph
# permission needed on the deploying service principal) and falls back to
# Get-AzADUser transparently when run locally.
# ---------------------------------------------------------------------------
$fabricCapacityRegion = $null
$adminUpns = @()
foreach ($uid in $AllowedEntraUserIds) {
    try {
        $u = Get-MhhLabUser -UserId $uid -ErrorAction Stop
        if ($u.UserPrincipalName) { $adminUpns += $u.UserPrincipalName }
    } catch {
        Write-Warning "Could not resolve attendee object ID '$uid' to a UPN via Get-MhhLabUser: $_"
    }
}

if ($adminUpns.Count -eq 0) {
    throw "No attendee UPNs resolved. Re-run once the lab-user cache is available; Fabric capacity is required for this lab."
} else {
    # Ensure the Microsoft.Fabric resource provider is registered (idempotent).
    $prov = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/providers/Microsoft.Fabric?api-version=2021-04-01"
    if ($prov.StatusCode -eq 200 -and ($prov.Content | ConvertFrom-Json).registrationState -ne "Registered") {
        Invoke-AzRestMethod -Method POST -Path "/subscriptions/$SubscriptionId/providers/Microsoft.Fabric/register?api-version=2021-04-01" | Out-Null
    }

    $fabricApi = "api-version=2023-11-01"
    $capPath = "/subscriptions/$SubscriptionId/resourceGroups/$effectiveRG" +
        "/providers/Microsoft.Fabric/capacities/$fabricCapacityName"
    $capCu = [int]$FabricSkuName.Substring(1)

    function Get-LabFabricCapacity {
        $r = Invoke-AzRestMethod -Method GET -Path "${capPath}?$fabricApi"
        if ($r.StatusCode -eq 200) { return ($r.Content | ConvertFrom-Json) }
        return $null
    }

    # Polls until the capacity reaches Succeeded (and is not paused), fails, or times out.
    function Wait-LabFabricCapacity {
        param([int]$TimeoutSeconds = 300)
        for ($elapsed = 0; $elapsed -le $TimeoutSeconds; $elapsed += 10) {
            Update-LabToken
            $c = Get-LabFabricCapacity
            if ($c -and $c.properties.provisioningState -eq "Succeeded" -and
                $c.properties.state -notin 'Paused', 'Pausing', 'Resuming', 'Suspended') { return $c }
            if ($c -and $c.properties.provisioningState -in 'Failed', 'Canceled') { return $c }
            if ($elapsed -lt $TimeoutSeconds) { Start-Sleep -Seconds 10 }
        }
        return Get-LabFabricCapacity
    }

    # Deletes a capacity left in a failed state so it can be created again (possibly in another region).
    function Remove-LabFabricCapacity {
        Invoke-AzRestMethod -Method DELETE -Path "${capPath}?$fabricApi" | Out-Null
        for ($elapsed = 0; $elapsed -lt 300; $elapsed += 10) {
            Update-LabToken
            if (-not (Get-LabFabricCapacity)) { return }
            Start-Sleep -Seconds 10
        }
        throw "Failed Fabric capacity '$fabricCapacityName' could not be deleted within 300 seconds."
    }

    # Free Fabric CU quota in a region, or $null when the usages API cannot be read.
    # locations/usages is served on 2023-11-01 (GA); 2025-01-15-preview is rejected
    # with NoRegisteredProviderFound (checked against the provider manifest).
    function Get-LabFabricFreeCu {
        param([string]$Region)
        $r = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/providers/Microsoft.Fabric/locations/$Region/usages?$fabricApi"
        if ($r.StatusCode -ne 200) { return $null }
        $q = ($r.Content | ConvertFrom-Json).value | Where-Object { $_.name.value -eq "CapacityQuota" } | Select-Object -First 1
        if (-not $q) { return $null }
        return [int]$q.limit - [int]$q.currentValue
    }

    Update-LabToken
    # Only a 404 means there is no capacity yet. On any other failure stop: the create loop below
    # deletes a capacity it cannot use, so an existing one must never look new.
    $capRead = Invoke-AzRestMethod -Method GET -Path "${capPath}?$fabricApi"
    if ($capRead.StatusCode -notin 200, 404) {
        throw "Could not read Fabric capacity '$fabricCapacityName' (HTTP $($capRead.StatusCode)); nothing was changed, re-run. $($capRead.Content)"
    }
    $capExisting = if ($capRead.StatusCode -eq 200) { $capRead.Content | ConvertFrom-Json } else { $null }
    if ($capExisting -and $capExisting.properties.provisioningState -in 'Failed', 'Canceled') {
        Write-Warning "Existing Fabric capacity '$fabricCapacityName' is '$($capExisting.properties.provisioningState)'; deleting it and creating it again."
        Remove-LabFabricCapacity
        $capExisting = $null
    }
    if ($capExisting) {
        # Attendees are told to pause the capacity when idle; a re-run resumes it.
        if ($capExisting.properties.state -in 'Paused', 'Suspended') {
            Write-Host "[INFO]  Fabric capacity '$fabricCapacityName' is paused; resuming it."
            $resume = Invoke-AzRestMethod -Method POST -Path "$capPath/resume?$fabricApi"
            if ($resume.StatusCode -ge 400) {
                throw "Could not resume Fabric capacity '$fabricCapacityName' (HTTP $($resume.StatusCode)): $($resume.Content)"
            }
        }
        $capExisting = Wait-LabFabricCapacity
        if (-not $capExisting -or $capExisting.properties.provisioningState -ne 'Succeeded' -or
            $capExisting.properties.state -in 'Paused', 'Suspended') {
            throw "Existing Fabric capacity '$fabricCapacityName' did not become ready (provisioning '$($capExisting.properties.provisioningState)', state '$($capExisting.properties.state)'). Re-run once it is Active."
        }
        $actualSku = $capExisting.sku.name
        if (-not $actualSku) { throw "Could not determine the existing Fabric capacity SKU." }
        if ($actualSku -ne $FabricSkuName) {
            Write-Warning "Existing capacity uses $actualSku, not requested $FabricSkuName. It will not be resized automatically."
            $FabricSkuName = $actualSku
        }
        $fabricCapacityRegion = ($capExisting.location -replace ' ', '').ToLower()
        Write-Host "[OK]    Fabric capacity '$fabricCapacityName' already exists in '$fabricCapacityRegion' — skipping."
    } else {
        foreach ($region in $candidateRegions) {
            Update-LabToken
            $freeCu = Get-LabFabricFreeCu -Region $region
            if ($null -ne $freeCu -and $freeCu -lt $capCu) {
                Write-Warning "Skipping Fabric in '$region': only $freeCu CU of Fabric capacity quota free ($FabricSkuName needs $capCu)."
                continue
            }
            Write-Host "[INFO]  Creating Fabric $FabricSkuName capacity '$fabricCapacityName' in '$region'..."
            $capBody = @{
                location   = $region
                sku        = @{ name = $FabricSkuName; tier = "Fabric" }
                properties = @{ administration = @{ members = @($adminUpns) } }
            } | ConvertTo-Json -Depth 6
            $capResp = Invoke-AzRestMethod -Method PUT -Path "${capPath}?$fabricApi" -Payload $capBody
            if ($capResp.StatusCode -ge 400) {
                Write-Warning "Fabric capacity create in '$region' failed (HTTP $($capResp.StatusCode)): $($capResp.Content) — trying next region."
                if (Get-LabFabricCapacity) { Remove-LabFabricCapacity }
                continue
            }
            $cap = Wait-LabFabricCapacity
            if ($cap -and $cap.properties.provisioningState -eq "Succeeded") {
                $fabricCapacityRegion = $region
                Write-Host "[OK]    Fabric $FabricSkuName capacity '$fabricCapacityName' created in '$region'."
                break
            }
            Write-Warning "Fabric capacity provisioning did not succeed in '$region' (state '$($cap.properties.provisioningState)'); removing it and trying next region."
            if ($cap) { Remove-LabFabricCapacity }
        }
        if (-not $fabricCapacityRegion) {
            throw "Could not create the required Fabric $FabricSkuName capacity in any preferred region ($($candidateRegions -join ', ')). Check Fabric CU quota and the errors above."
        }
    }
}

# ---------------------------------------------------------------------------
# Return credentials to the attendee dashboard
# ---------------------------------------------------------------------------
$tenantId        = (Get-AzContext).Tenant.Id
$projectEndpoint = "https://$foundryAccountName.services.ai.azure.com/api/projects/$foundryProjectName"

# Clickable Foundry portal deep-link to THIS project. The ai.azure.com portal encodes the
# subscription GUID as a base64url token (in string/hex byte order — NOT Guid.ToByteArray()),
# followed by <rg>,,<account>,<project>. Giving attendees this link means they don't have to
# hunt for their project in the portal.
$subHex   = $SubscriptionId -replace '-', ''
$subBytes = for ($i = 0; $i -lt $subHex.Length; $i += 2) { [Convert]::ToByte($subHex.Substring($i, 2), 16) }
$subToken = [Convert]::ToBase64String([byte[]]$subBytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
$projectPortalUrl = "https://ai.azure.com/nextgen/r/$subToken,$effectiveRG,,$foundryAccountName,$foundryProjectName/home?tid=$tenantId"
$fabricPortalUrl  = "https://app.fabric.microsoft.com/home?tid=$tenantId"

Write-Host "[OK]    Lab provisioning complete."

@{ HackboxCredential = @{
    name  = "FoundryProjectUrl"
    value = $projectPortalUrl
    note  = "Open your Foundry project directly (sign in with your lab user). This is where you build the agents in Challenges 2-5."
} }

@{ HackboxCredential = @{
    name  = "FoundryProjectEndpoint"
    value = $projectEndpoint
    note  = "SDK / API endpoint for your project (optional - the hack is done in the portal via FoundryProjectUrl)"
} }

@{ HackboxCredential = @{
    name  = "ModelDeploymentName"
    value = $modelDeployment
    note  = "Select this model when creating agents in the Foundry portal"
} }

@{ HackboxCredential = @{
    name  = "FabricCapacityName"
    value = $fabricCapacityName
    note  = "Your own Fabric $FabricSkuName capacity. In Challenge 1 you create a workspace and assign it to this capacity, then Run All the setup notebook to publish your Data Agent."
} }

@{ HackboxCredential = @{
    name  = "FabricPortalUrl"
    value = $fabricPortalUrl
    note  = "Open the Fabric portal (sign in with your lab user) to create your workspace on your FabricCapacityName in Challenge 1. Your workspace URL doesn't exist until you create it there."
} }

@{ HackboxCredential = @{
    name  = "ResourceGroupName"
    value = $effectiveRG
    note  = "The resource group containing your Foundry account and Fabric capacity — find your resources here in the Azure portal"
} }
