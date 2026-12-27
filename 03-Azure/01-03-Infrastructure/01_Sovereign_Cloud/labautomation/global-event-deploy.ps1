<#
.SYNOPSIS
Deploys the event-wide shared platforms for Sovereign Cloud MicroHack labs.
.DESCRIPTION
Runs once per event in the Console-selected lowest-GUID subscription, before
shared subscription preparation. Deploys the shared Challenge 5/7 AKS platform
first (shared-platform.ps1; a failure is reported but does not stop the event),
then the LocalBox host for Challenge 6. The hook returns once the LocalBox host VM
is deployed and the rest of the LocalBox pipeline (Azure Local build, preparation
and health tests) runs as one asynchronous Run Command on LocalBox-Client, so the
event can start while Challenge 6 is still being prepared. All event participants
receive access and nonsecret discovery and readiness credentials. Participant VMs
remain in their assigned scopes.
For Microsoft-hosted environments only: assigns and verifies the MCAPS control-tag
initiative and enables paid Defender for Servers P2 with Endpoint protection before
deploying resources. Do not use this hook for BYOS setup.
#>
param(
    [Parameter(Mandatory=$true)]
    [string]$SubscriptionId,

    [Parameter(Mandatory=$true)]
    [string[]]$PreferredLocation = @(),

    [Parameter(Mandatory=$false)]
    [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'localbox-credentials.ps1')
. (Join-Path $PSScriptRoot 'localbox-automation.ps1')
. (Join-Path $PSScriptRoot 'hosted-tag-policy.ps1')
. (Join-Path $PSScriptRoot 'hosted-defender.ps1')
. (Join-Path $PSScriptRoot 'quota-helpers.ps1')
. (Join-Path $PSScriptRoot 'shared-platform.ps1')

Update-MhhToken | Out-Null
if ((Get-AzContext -ErrorAction Stop).Subscription.Id -ne $SubscriptionId) {
    throw "The Azure context must target global LocalBox subscription $SubscriptionId."
}
$participants = @($AllowedEntraUserIds | Sort-Object -Unique)
foreach ($participant in $participants) {
    $objectId = [guid]::Empty
    if (-not [guid]::TryParse($participant, [ref]$objectId) -or $objectId -eq [guid]::Empty) {
        throw 'AllowedEntraUserIds must contain valid event participant object IDs.'
    }
}
$groupCredentials = @(Get-LocalBoxConsoleGroupCredential)
$localBoxAutomationPackage = New-LocalBoxAutomationPackage

# Register providers first: registering Microsoft.AzureStackHCI is what creates its service principal
# in a tenant that has never used Azure Local, so the lookup below must not run before it.
Write-Host "Preparing subscription $SubscriptionId for the event-wide LocalBox..."
& (Join-Path $PSScriptRoot 'resource-providers.ps1')

if (-not $?) {
    throw "Resource provider registration failed for subscription $SubscriptionId."
}

$azureLocalResourceProviderAppId = '1412d89f-b8a8-4111-b4fd-e82905cbd85d'
for ($attempt = 1; $attempt -le 30; $attempt++) {
    Update-MhhToken | Out-Null
    $azureLocalResourceProviderObjectIds = @(
        & az ad sp list `
            --filter "appId eq '$azureLocalResourceProviderAppId'" `
            --query '[].id' `
            --output tsv `
            --only-show-errors
    )
    if($LASTEXITCODE -ne 0) {
        throw 'Unable to query Microsoft Graph for the Microsoft.AzureStackHCI service principal.'
    }
    $azureLocalResourceProviderObjectIds = @($azureLocalResourceProviderObjectIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if($azureLocalResourceProviderObjectIds.Count -gt 0) { break }
    Start-Sleep -Seconds 10
}
if($azureLocalResourceProviderObjectIds.Count -ne 1) {
    throw "Expected exactly one Microsoft.AzureStackHCI service principal, found $($azureLocalResourceProviderObjectIds.Count)."
}
Write-Host "Resolved Microsoft.AzureStackHCI service-principal object ID: $($azureLocalResourceProviderObjectIds[0])" -ForegroundColor Green

$defaults = Get-Content (Join-Path $PSScriptRoot 'lab-defaults.json') -Raw | ConvertFrom-Json
if($PreferredLocation.Count -eq 0) {
    $PreferredLocation = @($defaults.preferredLocation)
}
$PreferredLocation = @($PreferredLocation | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

if ($PreferredLocation.Count -eq 0) { throw 'At least one preferred LocalBox host region is required.' }
Initialize-MhhHostedTagPolicy -SubscriptionId $SubscriptionId -Location $PreferredLocation[0]
Initialize-MhhHostedDefender -SubscriptionId $SubscriptionId

# Challenges 5 and 7: one shared AKS platform for the whole event, deployed first because it takes
# minutes rather than hours. A failure here does not stop the event: Challenges 1 to 4 and 6 need no
# shared cluster, and a rerun of this hook converges the platform without touching LocalBox.
$sharedPlatform = $null
$sharedPlatformError = $null
if ($participants.Count -gt 0) {
    try {
        $sharedPlatform = Invoke-MhhSharedPlatform -SubscriptionId $SubscriptionId -PreferredLocation $PreferredLocation -ParticipantObjectIds $participants
    }
    catch {
        $sharedPlatformError = $_.Exception.Message
        Write-Warning "Shared Challenge 5/7 platform is not ready; continuing with LocalBox. Rerun this hook after fixing: $sharedPlatformError"
    }
}

$localBoxResourceGroupName = 'rg-localbox-shared'
$localBoxLocations = @(
    $PreferredLocation |
        Where-Object { $_ } |
        Select-Object -Unique
)
$activeDeploymentStates = @('Accepted', 'Running', 'Ready', 'Creating', 'Created', 'Succeeded')
$resourceGroup = Get-AzResourceGroup -ErrorAction Stop | Where-Object ResourceGroupName -eq $localBoxResourceGroupName
if ($resourceGroup) {
    Update-AzTag `
        -ResourceId $resourceGroup.ResourceId `
        -Operation Merge `
        -Tag @{
            workload = 'sovereign-localbox'
            challenge = '6'
            SecurityControl = 'Ignore'
            CostControl = 'Ignore'
        } `
        -ErrorAction Stop | Out-Null
    Write-Host "Applied the temporary MCAPS security-control exemption to $localBoxResourceGroupName." -ForegroundColor Green
}
$localBoxDeployment = if ($resourceGroup) {
    Get-AzResourceGroupDeployment `
        -ResourceGroupName $localBoxResourceGroupName `
        -ErrorAction Stop |
        Where-Object {
            $_.DeploymentName -like 'localbox-*' -and
            $_.ProvisioningState -in $activeDeploymentStates
        } |
        Sort-Object Timestamp -Descending |
        Select-Object -First 1
}

if ($localBoxDeployment) {
    Write-Host "Reusing LocalBox deployment '$($localBoxDeployment.DeploymentName)' ($($localBoxDeployment.ProvisioningState))." -ForegroundColor Green
    $localBoxClient = Get-AzResource `
        -ResourceGroupName $localBoxResourceGroupName `
        -ResourceType 'Microsoft.Compute/virtualMachines' `
        -ErrorAction Stop |
        Where-Object Name -eq 'LocalBox-Client'
    if ($localBoxClient) {
        Update-AzTag `
            -ResourceId $localBoxClient.ResourceId `
            -Operation Merge `
            -Tag @{ CostControl = 'Ignore' } `
            -ErrorAction Stop | Out-Null
    }
    try {
        Wait-LocalBoxDeployment -ResourceGroupName $localBoxResourceGroupName -DeploymentName $localBoxDeployment.DeploymentName
    }
    catch {
        if (Test-LocalBoxHostBootstrapFailure $_) {
            Write-Warning "The resumed LocalBox host deployment failed during host bootstrap: $($_.Exception.Message)"
        }
        elseif (-not (Test-LocalBoxCapacityFailure $_)) { throw }
        else { Write-Warning $_.Exception.Message }
        $localBoxDeployment = $null
    }
}

if (-not $localBoxDeployment) {
    $candidateFailures = [Collections.Generic.List[string]]::new()
    $localBoxVmSizes = @('Standard_E32s_v6', 'Standard_E32s_v5')
    $hostRecoveryUsed = $false
    $emptyGroupsRemoved = 0
    # A rerun after a transient host bootstrap failure finds the failed VM. Recover it once, in place, when
    # Azure Local registration never started; every other existing VM still blocks automatic changes.
    if ($resourceGroup) {
        $failedClient = @(Get-AzResource -ResourceGroupName $localBoxResourceGroupName -ResourceType 'Microsoft.Compute/virtualMachines' -ErrorAction Stop |
            Where-Object { $_.Name -eq 'LocalBox-Client' -and $_.ResourceType -eq 'Microsoft.Compute/virtualMachines' })
        $lastHostDeployment = Get-AzResourceGroupDeployment -ResourceGroupName $localBoxResourceGroupName -ErrorAction Stop |
            Where-Object { $_.DeploymentName -like 'localbox-*' } | Sort-Object Timestamp -Descending | Select-Object -First 1
        if ($failedClient.Count -and $lastHostDeployment -and $lastHostDeployment.ProvisioningState -eq 'Failed') {
            $report = Get-LocalBoxHostFailureReport -ResourceGroupName $localBoxResourceGroupName -DeploymentName $lastHostDeployment.DeploymentName
            if (-not $report.Bootstrap -or $report.Capacity) {
                throw "A VM already exists in $localBoxResourceGroupName and LocalBox deployment '$($lastHostDeployment.DeploymentName)' failed: $($report.Message) Automatic LocalBox SKU/region changes are blocked; inspect the failed deployment. No VM was resized or deleted."
            }
            $plan = Invoke-LocalBoxHostRecovery -ResourceGroupName $localBoxResourceGroupName -FailureMessage $report.Message
            $hostRecoveryUsed = $true
            $localBoxLocations = @($plan.Location)
            $localBoxVmSizes = @($plan.VmSize)
        }
        elseif (-not $failedClient.Count -and $lastHostDeployment -and $lastHostDeployment.ProvisioningState -eq 'Failed') {
            # A capacity failure found only at ARM preflight leaves networking but no VM. Remove it so this rerun
            # can try every preferred region again instead of being pinned to the region that had no capacity.
            $report = Get-LocalBoxHostFailureReport -ResourceGroupName $localBoxResourceGroupName -DeploymentName $lastHostDeployment.DeploymentName
            if ($report.Capacity) {
                Write-Warning "The previous LocalBox deployment '$($lastHostDeployment.DeploymentName)' failed for capacity: $($report.Message)"
                if (Remove-LocalBoxEmptyHostGroup -ResourceGroupName $localBoxResourceGroupName) { $emptyGroupsRemoved++ }
            }
        }
    }
    :locations foreach ($localBoxLocation in $localBoxLocations) {
        foreach ($localBoxVmSize in $localBoxVmSizes) {
            Update-MhhToken | Out-Null
            $existingGroup = Get-AzResourceGroup -ErrorAction Stop | Where-Object ResourceGroupName -eq $localBoxResourceGroupName
            $resources = if ($existingGroup) {
                @(Get-AzResource -ResourceGroupName $localBoxResourceGroupName -ErrorAction Stop)
            } else { @() }
            if (@($resources | Where-Object ResourceType -eq 'Microsoft.Compute/virtualMachines').Count) {
                throw "A VM already exists in $localBoxResourceGroupName. Automatic LocalBox SKU/region changes are blocked; inspect the failed deployment. No VM was resized or deleted."
            }
            $conflicts = @($resources | Where-Object {
                $_.ResourceType -notin @('Microsoft.Storage/storageAccounts', 'Microsoft.Resources/deployments') -and
                ($_.Location -replace '\s', '') -ine ($localBoxLocation -replace '\s', '') -and $_.Location -ine 'global'
            })
            if ($conflicts.Count) {
                $message = "Skipping ${localBoxLocation}: existing LocalBox resources are in another or unknown region. Preserve the partial environment; a region change requires a separately approved migration or fresh scope."
                Write-Warning $message
                $candidateFailures.Add($message)
                continue locations
            }
            $hostSubmission = {
                Write-Host "Submitting shared LocalBox deployment in $localBoxLocation using $localBoxVmSize..." -ForegroundColor Cyan
                $submitted = & (Join-Path $PSScriptRoot 'deploy-localbox.ps1') `
                    -SubscriptionId $SubscriptionId `
                    -ResourceGroupName $localBoxResourceGroupName `
                    -Location $localBoxLocation `
                    -VmSize $localBoxVmSize `
                    -AzureLocalResourceProviderObjectId $azureLocalResourceProviderObjectIds[0] `
                    -AzureLocalInstanceLocation 'australiaeast' `
                    -UseConsoleCredentials `
                    -NoWait

                if (-not $submitted -or $submitted.ProvisioningState -ne 'Submitted') {
                    throw "LocalBox deployment submission did not return the expected Submitted state."
                }
                Wait-LocalBoxDeployment -ResourceGroupName $localBoxResourceGroupName -DeploymentName $submitted.DeploymentName
                $submitted
            }
            try {
                $localBoxDeployment = & $hostSubmission
                break locations
            }
            catch {
                $hostFailure = $_
                if (-not $hostRecoveryUsed -and (Test-LocalBoxHostBootstrapFailure $hostFailure)) {
                    $hostRecoveryUsed = $true
                    $detail = $hostFailure.Exception.Data['LocalBoxFailureDetail']
                    if (-not $detail) { $detail = $hostFailure.Exception.Message }
                    Invoke-LocalBoxHostRecovery -ResourceGroupName $localBoxResourceGroupName -FailureMessage $detail | Out-Null
                    try { $localBoxDeployment = & $hostSubmission }
                    catch {
                        throw "LocalBox host deployment in $localBoxLocation/$localBoxVmSize failed again after one automatic recovery. No further automatic recovery is attempted; inspect $localBoxResourceGroupName. $($_.Exception.Message)"
                    }
                    break locations
                }
                if (-not (Test-LocalBoxCapacityFailure $hostFailure)) { throw }
                $message = "$localBoxLocation/$localBoxVmSize : $(ConvertTo-LocalBoxDiagnosticText $hostFailure.Exception.Message 2000)"
                Write-Warning "LocalBox capacity candidate failed: $message"
                $candidateFailures.Add($message)
                $localBoxDeployment = $null
                if (Remove-LocalBoxEmptyHostGroup -ResourceGroupName $localBoxResourceGroupName) { $emptyGroupsRemoved++ }
            }
        }
    }

    if (-not $localBoxDeployment) {
        $cleanup = if ($emptyGroupsRemoved) {
            "Resource groups left by capacity failures without any VM or Azure Local resources were deleted ($emptyGroupsRemoved); no VM or Azure Local resource was deleted or relocated."
        } else { 'No resources were deleted or relocated.' }
        throw "LocalBox capacity candidates exhausted for subscription $SubscriptionId. $cleanup Retry after availability changes or arrange an approved fresh scope/migration. $($candidateFailures -join '; ')"
    }
}


$localBoxScope = "/subscriptions/$SubscriptionId/resourceGroups/$localBoxResourceGroupName"
for ($attempt = 1; $attempt -le 60; $attempt++) {
    Update-MhhToken | Out-Null
    $runtimeProvider = Get-AzResourceProvider -ProviderNamespace Microsoft.KubernetesRuntime -ErrorAction Stop
    if ($runtimeProvider.RegistrationState -eq 'Registered') { break }
    Start-Sleep -Seconds 10
}
if ($runtimeProvider.RegistrationState -ne 'Registered') {
    throw 'Microsoft.KubernetesRuntime registration did not complete. LocalBox MetalLB preparation is blocked.'
}
$runtimeObjectIds = @(& az ad sp list --filter "appId eq '087fca6e-4606-4d41-b3f6-5ebdf75b8b4c'" --query '[].id' --output tsv --only-show-errors)
if ($LASTEXITCODE -ne 0) { throw 'Unable to resolve the Microsoft.KubernetesRuntime service principal for MetalLB.' }
$runtimeObjectIds = @($runtimeObjectIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
$runtimeObjectId = [guid]::Empty
if ($runtimeObjectIds.Count -ne 1 -or -not [guid]::TryParse($runtimeObjectIds[0], [ref]$runtimeObjectId) -or $runtimeObjectId -eq [guid]::Empty) {
    throw 'Expected exactly one valid Microsoft.KubernetesRuntime service-principal object ID. Have the tenant administrator verify provider registration.'
}
Update-AzTag -ResourceId $localBoxScope -Operation Merge `
    -Tag @{ 'microhack-k8s-runtime-object-id' = $runtimeObjectId.ToString() } -ErrorAction Stop | Out-Null

foreach ($participantObjectId in $participants) {
    Update-MhhToken | Out-Null
    foreach ($roleName in @('Reader', 'Azure Stack HCI VM Contributor', 'Security Reader')) {
        $roleScope = if ($roleName -eq 'Security Reader') { "/subscriptions/$SubscriptionId" } else { $localBoxScope }
        $roleAssignment = Get-AzRoleAssignment `
            -ObjectId $participantObjectId `
            -RoleDefinitionName $roleName `
            -Scope $roleScope `
            -ErrorAction Stop

        if (-not $roleAssignment) {
            Write-Host "Assigning '$roleName' on shared LocalBox to $participantObjectId..."
            New-AzRoleAssignment `
                -ObjectId $participantObjectId `
                -RoleDefinitionName $roleName `
                -Scope $roleScope `
                -ErrorAction Stop | Out-Null
        }
    }
}

$groupId = ($groupCredentials.HackboxCredential | Where-Object name -eq 'Lab Group ObjectId').value
# Hand the multi-hour remainder (Azure Local build, preparation, health tests) to one asynchronous Run Command
# on LocalBox-Client so the event can start now. Challenge 6 opens when that command reports success.
$automation = Start-LocalBoxHostedAutomation -SubscriptionId $SubscriptionId -ResourceGroupName $localBoxResourceGroupName `
    -AksAdminGroupObjectId $groupId -Package $localBoxAutomationPackage
$readinessCommand = "az vm run-command show --subscription $SubscriptionId --resource-group $localBoxResourceGroupName --vm-name LocalBox-Client --run-command-name $($automation.CommandName) --instance-view --query instanceView.executionState --output tsv"
if ($automation.State -eq 'Ready') {
    Write-Host "LocalBox is ready. Private results: $($automation.ResultsUri)" -ForegroundColor Green
    $localBoxStatus = 'Ready'
    $localBoxStatusNote = 'Challenge 6 can start now. Preparation and health tests passed.'
}
else {
    Write-Host "LocalBox host is deployed. Azure Local build, preparation and health tests continue on LocalBox-Client (run $($automation.RunId), attempt $($automation.Attempt)). Private results: $($automation.ResultsUri)" -ForegroundColor Green
    $localBoxStatus = 'Preparing'
    $localBoxStatusNote = 'Challenge 6 opens when the LocalBox readiness check shows Succeeded, typically 10 to 12 hours after the global deployment started (longer when the VM image download is slow). Start with Challenges 1 to 5 and 7.'
}

$groupCredentials
@{ HackboxCredential = @{
    name = 'Shared LocalBox Subscription ID'
    value = $SubscriptionId
    note = 'Event-wide LocalBox and AKS host; your own VM stays in your assigned subscription/resource group'
} }
@{ HackboxCredential = @{
    name = 'Shared LocalBox Resource Group ID'
    value = $localBoxScope
    note = 'Use this exact scope to find the event-wide LocalBox, even from another lab subscription'
} }
@{
    'HackboxCredential' = @{
        name = 'Shared LocalBox Resource Group'
        value = $localBoxResourceGroupName
        note = 'One Challenge 6 environment for the entire event; readiness is verified by the facilitator'
    }
}
@{ HackboxCredential = @{
    name = 'Shared LocalBox Status'
    value = $localBoxStatus
    note = $localBoxStatusNote
} }
@{ HackboxCredential = @{
    name = 'Shared LocalBox Readiness Check'
    value = $readinessCommand
    note = "Succeeded means LocalBox is ready for Challenge 6; Running means preparation continues; Failed means ask the facilitator. Portal: LocalBox-Client > Run command > $($automation.CommandName)."
} }
@{ HackboxCredential = @{
    name = 'Shared LocalBox Results'
    value = $automation.StatusUri
    note = 'Facilitators: private status.json with the current phase and test results (Entra sign-in and Storage Blob Data access required)'
} }
if ($sharedPlatform) {
    @{ HackboxCredential = @{
        name = 'Shared AKS Cluster'
        value = $sharedPlatform.ClusterName
        note = "Challenges 5 and 7; one cluster for the event in $($sharedPlatform.Location). Your namespaces are on your lab dashboard."
    } }
    @{ HackboxCredential = @{
        name = 'Shared AKS Resource Group ID'
        value = $sharedPlatform.ResourceGroupId
        note = 'Use the subscription and resource group in this ID with az aks get-credentials'
    } }
    @{ HackboxCredential = @{
        name = 'Shared AKS Status'
        value = "Ready for $($sharedPlatform.ReadyLabs) of $($sharedPlatform.TotalLabs) participants"
        note = "Confidential node size $($sharedPlatform.ConfidentialSize)"
    } }
}
else {
    @{ HackboxCredential = @{
        name = 'Shared AKS Status'
        value = 'Not ready'
        note = 'The facilitator is preparing Challenges 5 and 7. Start with Challenges 1 to 4.'
    } }
}