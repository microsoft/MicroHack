function Get-LocalBoxConsoleGroupCredential {
    [CmdletBinding()]
    param()

    $group = Get-MhhDefaultLabGroup -ErrorAction Stop
    $objectId = [guid]::Empty
    if (-not [guid]::TryParse([string]$group.ObjectId, [ref]$objectId) -or $objectId -eq [guid]::Empty -or
        [string]::IsNullOrWhiteSpace($group.GroupName) -or [string]::IsNullOrWhiteSpace($group.DisplayName)) {
        throw 'Console did not return a valid default lab group. Complete Entra user/group creation before shared deployment.'
    }

    @{ HackboxCredential = @{ name = 'Lab Group ObjectId'; value = [string]$group.ObjectId; note = 'Use as AksAdminGroupObjectId for LocalBox preparation' } }
    @{ HackboxCredential = @{ name = 'Lab Group GroupName'; value = $group.GroupName; note = '' } }
    @{ HackboxCredential = @{ name = 'Lab Group DisplayName'; value = $group.DisplayName; note = '' } }
}

function Get-LocalBoxErrorLeaf {
    param($Status)
    # statusMessage arrives as an object, a JSON string or (from the Az cmdlets) a serialized object.
    if ($null -eq $Status) { return }
    if ($Status -is [string]) {
        if ([string]::IsNullOrWhiteSpace($Status)) { return }
        try { $Status = $Status | ConvertFrom-Json -ErrorAction Stop }
        catch { return [pscustomobject]@{ Code = 'UnparsedStatusMessage'; Message = $Status } }
    }
    $root = if ($Status.error) { $Status.error } elseif ($Status.code -or $Status.message) { $Status } else { $null }
    if (-not $root) { return }
    $pending = [Collections.Generic.Queue[object]]::new()
    $pending.Enqueue($root)
    while ($pending.Count) {
        $errorDetail = $pending.Dequeue()
        $children = @($errorDetail.details | Where-Object { $_ })
        if ($children.Count) {
            foreach ($child in $children) { $pending.Enqueue($child) }
        }
        else {
            [pscustomobject]@{ Code = [string]$errorDetail.code; Message = [string]$errorDetail.message }
        }
    }
}

function ConvertTo-LocalBoxOperationRecord {
    param($Operation)
    # Older Az.Resources nests fields under Properties; current versions return them flat, with a string TargetResource.
    $properties = if ($null -ne $Operation.Properties) { $Operation.Properties } else { $Operation }
    $target = $properties.TargetResource
    $targetId = if ($target -is [string]) { $target } else { [string]$target.Id }
    $targetType = if ($target -isnot [string]) { [string]$target.ResourceType } else { '' }
    $targetName = if ($target -isnot [string]) { [string]$target.ResourceName } else { '' }
    if ($targetId -match '/providers/([^/]+/[^/]+)/([^/]+)$') {
        if (-not $targetType) { $targetType = $Matches[1] }
        if (-not $targetName) { $targetName = $Matches[2] }
    }
    [pscustomobject]@{
        State = [string]$properties.ProvisioningState; Status = $properties.StatusMessage
        TargetType = $targetType; TargetName = $targetName; TargetId = $targetId
    }
}

function Get-LocalBoxDeploymentOperationRecords {
    param([string]$ResourceGroupName, [string]$DeploymentName)
    $records = @(Get-AzResourceGroupDeploymentOperation -ResourceGroupName $ResourceGroupName -DeploymentName $DeploymentName -ErrorAction Stop |
        ForEach-Object { ConvertTo-LocalBoxOperationRecord $_ })
    if (@($records | Where-Object State -eq 'Failed').Count) { return $records }
    # Fall back to the raw ARM payload when the cmdlet shape hides the failed operations.
    try {
        $subscriptionId = (Get-AzContext -ErrorAction Stop).Subscription.Id
        $response = Invoke-AzRestMethod -Method GET -ErrorAction Stop `
            -Path "/subscriptions/$subscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.Resources/deployments/$DeploymentName/operations?api-version=2021-04-01"
        if ($response.StatusCode -eq 200) {
            $raw = @(($response.Content | ConvertFrom-Json -ErrorAction Stop).value | ForEach-Object { ConvertTo-LocalBoxOperationRecord $_ })
            if (@($raw | Where-Object State -eq 'Failed').Count) { return $raw }
        }
    }
    catch { Write-Verbose "Raw deployment operations unavailable: $($_.Exception.Message)" }
    $records
}

function Get-LocalBoxDeploymentFailure {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [Parameter(Mandatory)][string]$DeploymentName,
        [ValidateRange(0, 5)][int]$Depth = 0
    )

    Update-MhhToken | Out-Null
    $operations = @(Get-LocalBoxDeploymentOperationRecords -ResourceGroupName $ResourceGroupName -DeploymentName $DeploymentName |
        Where-Object State -eq 'Failed')
    if (-not $operations.Count) {
        return [pscustomobject]@{ Code = 'UnknownDeploymentFailure'; Message = 'No failed operation details were returned; inspect the deployment in Azure.' }
    }
    $wrappers = @('DeploymentFailed', 'InvalidTemplateDeployment', 'ResourceDeploymentFailure')
    foreach ($operation in $operations) {
        $details = @(Get-LocalBoxErrorLeaf $operation.Status)
        $nested = @()
        if ($Depth -lt 5 -and $operation.TargetType -eq 'Microsoft.Resources/deployments' -and
            $operation.TargetId -match "^/subscriptions/$([regex]::Escape((Get-AzContext -ErrorAction Stop).Subscription.Id))/resourceGroups/$([regex]::Escape($ResourceGroupName))/providers/Microsoft.Resources/deployments/[^/]+$" -and
            ($details.Count -eq 0 -or @($details | Where-Object { $_.Code -notin $wrappers }).Count -eq 0)) {
            $nested = @(Get-LocalBoxDeploymentFailure -ResourceGroupName $ResourceGroupName -DeploymentName $operation.TargetName -Depth ($Depth + 1) |
                Where-Object { $_.Code -ne 'UnknownDeploymentFailure' })
        }
        if ($nested.Count) { $nested }
        elseif ($details.Count) { $details }
        else {
            [pscustomobject]@{ Code = 'UnknownDeploymentFailure'; Message = 'Failed operation has no usable error details; inspect the deployment in Azure.' }
        }
    }
}

function Test-LocalBoxCapacityErrorDetail {
    param($Detail)
    $Detail.Code -in @('SkuNotAvailable', 'AllocationFailed', 'ZonalAllocationFailed', 'OverconstrainedAllocationRequest',
        'OverconstrainedZonalAllocationRequest', 'QuotaExceeded') -or
        ($Detail.Code -eq 'OperationNotAllowed' -and $Detail.Message -match '(?i)quota')
}
function Get-LocalBoxHostExtensionFailure {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [string]$VmName = 'LocalBox-Client'
    )

    Update-MhhToken | Out-Null
    $subscriptionId = (Get-AzContext -ErrorAction Stop).Subscription.Id
    $path = "/subscriptions/$subscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.Compute/virtualMachines/$VmName/extensions?api-version=2024-07-01&`$expand=instanceView"
    $response = Invoke-AzRestMethod -Path $path -Method GET -ErrorAction Stop
    if ($response.StatusCode -eq 404) { return }
    if ($response.StatusCode -ne 200) { throw "Reading the LocalBox host VM extensions failed (HTTP $($response.StatusCode))." }
    $extensions = @(($response.Content | ConvertFrom-Json -ErrorAction Stop).value)
    foreach ($extension in $extensions) {
        $view = $extension.properties.instanceView
        $statuses = @($view.statuses) + @($view.substatuses)
        $failed = $extension.properties.provisioningState -eq 'Failed' -or
            @($statuses | Where-Object { $_.level -eq 'Error' -or $_.code -match '/failed|/error' }).Count -gt 0
        if (-not $failed) { continue }
        $messages = @($statuses | Where-Object { -not [string]::IsNullOrWhiteSpace($_.message) } | ForEach-Object { $_.message } | Select-Object -Unique)
        $text = if ($messages.Count) { $messages -join ' ' } else { 'The extension reported Failed without a status message.' }
        [pscustomobject]@{ Code = 'VMExtensionFailed'; Message = "Host VM extension '$($extension.name)' failed: $text" }
    }
}

function Get-LocalBoxHostFailureReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [Parameter(Mandatory)][string]$DeploymentName
    )

    $details = @()
    $readError = $null
    try { $details = @(Get-LocalBoxDeploymentFailure -ResourceGroupName $ResourceGroupName -DeploymentName $DeploymentName) }
    catch { $readError = $_.Exception.Message }
    $extensionDetails = @()
    # ARM often reports only a wrapper or nothing for a failed custom script; the instance view keeps the real message.
    if ($readError -or -not $details.Count -or
        @($details | Where-Object { $_.Code -eq 'UnknownDeploymentFailure' -or $_.Code -like 'VMExtension*' }).Count) {
        try { $extensionDetails = @(Get-LocalBoxHostExtensionFailure -ResourceGroupName $ResourceGroupName) }
        catch { Write-Warning "Could not read the LocalBox host VM extension status: $(ConvertTo-LocalBoxDiagnosticText $_.Exception.Message 400)" }
    }
    if ($extensionDetails.Count) {
        $details = @($details | Where-Object { $_.Code -ne 'UnknownDeploymentFailure' }) + $extensionDetails
    }
    $message = if ($details.Count) {
        ConvertTo-LocalBoxDiagnosticText (($details | ForEach-Object { "[$($_.Code)] $($_.Message)" }) -join '; ') 2000
    }
    else { 'No failed operation details were returned; inspect the deployment in Azure.' }
    if ($readError -and -not $extensionDetails.Count) {
        $message = "Could not retrieve deployment failure details: $(ConvertTo-LocalBoxDiagnosticText $readError 400). Inspect Azure deployment operations before retrying."
    }
    [pscustomobject]@{
        Message = $message
        Capacity = -not $readError -and $details.Count -gt 0 -and @($details | Where-Object { -not (Test-LocalBoxCapacityErrorDetail $_) }).Count -eq 0
        Bootstrap = $extensionDetails.Count -gt 0 -or @($details | Where-Object { $_.Code -like 'VMExtension*' }).Count -gt 0
    }
}

function Test-LocalBoxHostBootstrapFailure {
    param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$Failure)
    $Failure.Exception.Data.Contains('LocalBoxHostBootstrapFailure') -and $Failure.Exception.Data['LocalBoxHostBootstrapFailure'] -eq $true
}

function Get-LocalBoxHostRecoveryPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [string]$VmName = 'LocalBox-Client'
    )

    Update-MhhToken | Out-Null
    $resources = @(Get-AzResource -ResourceGroupName $ResourceGroupName -ErrorAction Stop)
    $registered = @($resources | Where-Object {
        $_.ResourceType -match '^Microsoft\.(HybridCompute|AzureStackHCI|ResourceConnector|ExtendedLocation|Kubernetes|KubernetesConfiguration|HybridContainerService)/'
    })
    if ($registered.Count) {
        return [pscustomobject]@{ Recoverable = $false; Reason = "Azure Local registration has already started ($(@($registered.ResourceType | Select-Object -Unique) -join ', ')). The environment is preserved for inspection." }
    }
    $deployments = @(Get-AzResourceGroupDeployment -ResourceGroupName $ResourceGroupName -ErrorAction Stop)
    if (@($deployments | Where-Object { $_.DeploymentName -like 'localcluster-*' }).Count) {
        return [pscustomobject]@{ Recoverable = $false; Reason = 'Azure Local validation or deployment records already exist. The environment is preserved for inspection.' }
    }
    if (@($deployments | Where-Object { $_.ProvisioningState -in @('Accepted', 'Running', 'Creating', 'Updating') }).Count) {
        return [pscustomobject]@{ Recoverable = $false; Reason = 'Another deployment is still running in the LocalBox resource group.' }
    }
    $vms = @($resources | Where-Object ResourceType -eq 'Microsoft.Compute/virtualMachines')
    if ($vms.Count -ne 1 -or $vms[0].Name -ne $VmName) {
        return [pscustomobject]@{ Recoverable = $false; Reason = "Expected exactly one $VmName VM in the LocalBox resource group." }
    }
    $subscriptionId = (Get-AzContext -ErrorAction Stop).Subscription.Id
    $response = Invoke-AzRestMethod -Method GET -ErrorAction Stop `
        -Path "/subscriptions/$subscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.Compute/virtualMachines/$VmName`?api-version=2024-07-01"
    if ($response.StatusCode -ne 200) { throw "Reading the failed LocalBox host VM failed (HTTP $($response.StatusCode))." }
    $vm = $response.Content | ConvertFrom-Json -ErrorAction Stop
    $size = [string]$vm.properties.hardwareProfile.vmSize
    if ($size -notin @('Standard_E32s_v6', 'Standard_E32s_v5') -or [string]::IsNullOrWhiteSpace($vm.location)) {
        return [pscustomobject]@{ Recoverable = $false; Reason = "The existing host VM size '$size' or region is not a supported LocalBox candidate." }
    }
    [pscustomobject]@{ Recoverable = $true; Reason = ''; Location = [string]$vm.location; VmSize = $size }
}

function Invoke-LocalBoxHostRecovery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [Parameter(Mandatory)][string]$FailureMessage,
        [ValidateRange(1, 7200)][int]$TimeoutSeconds = 3600
    )

    $plan = Get-LocalBoxHostRecoveryPlan -ResourceGroupName $ResourceGroupName
    if (-not $plan.Recoverable) {
        throw "LocalBox host deployment failed: $FailureMessage Automatic recovery was not attempted: $($plan.Reason)"
    }
    Write-Warning "[LocalBox] Host bootstrap failed before Azure Local registration: $FailureMessage"
    Write-Warning "[LocalBox] Automatic host recovery 1/1: deleting $ResourceGroupName and redeploying in $($plan.Location) with $($plan.VmSize). No Azure Local resources existed yet."
    Update-MhhToken | Out-Null
    Remove-AzResourceGroup -Name $ResourceGroupName -Force -ErrorAction Stop | Out-Null
    $deadline = (Get-Date -AsUTC).AddSeconds($TimeoutSeconds)
    while (Get-AzResourceGroup -ErrorAction Stop | Where-Object ResourceGroupName -eq $ResourceGroupName) {
        if ((Get-Date -AsUTC) -ge $deadline) { throw "Timed out waiting for $ResourceGroupName to be deleted during automatic host recovery." }
        Start-Sleep -Seconds 30
        Update-MhhToken | Out-Null
    }
    $plan
}

function Remove-LocalBoxEmptyHostGroup {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [ValidateRange(1, 7200)][int]$TimeoutSeconds = 3600
    )

    # After a capacity failure, leftover networking would pin the next candidate and later reruns to the failed
    # region. Delete the group only when no VM, Azure Local or Arc resource and no running deployment exists.
    Update-MhhToken | Out-Null
    if (-not (Get-AzResourceGroup -ErrorAction Stop | Where-Object ResourceGroupName -eq $ResourceGroupName)) { return $false }
    $resources = @(Get-AzResource -ResourceGroupName $ResourceGroupName -ErrorAction Stop)
    $protected = @($resources | Where-Object {
        $_.ResourceType -match '^Microsoft\.(Compute/virtualMachines|HybridCompute|AzureStackHCI|ResourceConnector|ExtendedLocation|Kubernetes|KubernetesConfiguration|HybridContainerService)(/|$)'
    })
    if ($protected.Count) {
        Write-Warning "$ResourceGroupName contains $(@($protected.ResourceType | Select-Object -Unique) -join ', '); it is kept and constrains later candidates to its region."
        return $false
    }
    $active = @(Get-AzResourceGroupDeployment -ResourceGroupName $ResourceGroupName -ErrorAction Stop |
        Where-Object { $_.ProvisioningState -in @('Accepted', 'Running', 'Creating', 'Updating', 'Waiting') })
    if ($active.Count) {
        Write-Warning "$ResourceGroupName has a running deployment; it is kept."
        return $false
    }
    Write-Warning "[LocalBox] Deleting $ResourceGroupName ($($resources.Count) resources, no VM or Azure Local resources) left by a capacity failure, so the next candidate region is not blocked."
    Remove-AzResourceGroup -Name $ResourceGroupName -Force -ErrorAction Stop | Out-Null
    $deadline = (Get-Date -AsUTC).AddSeconds($TimeoutSeconds)
    while (Get-AzResourceGroup -ErrorAction Stop | Where-Object ResourceGroupName -eq $ResourceGroupName) {
        if ((Get-Date -AsUTC) -ge $deadline) { throw "Timed out waiting for $ResourceGroupName to be deleted after a capacity failure." }
        Start-Sleep -Seconds 30
        Update-MhhToken | Out-Null
    }
    $true
}

function Test-LocalBoxCapacityFailure {
    param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$Failure)

    if ($Failure.Exception.Data.Contains('LocalBoxCapacityFailure')) {
        return $Failure.Exception.Data['LocalBoxCapacityFailure'] -eq $true
    }
    $message = "$($Failure.Exception.Message) $($Failure.ErrorDetails.Message)"
    if ($message -match 'AuthorizationFailed|Forbidden|RequestDisallowedByPolicy|InvalidAuthenticationToken') { return $false }
    return $message -match '\b(SkuNotAvailable|AllocationFailed|ZonalAllocationFailed|OverconstrainedAllocationRequest|OverconstrainedZonalAllocationRequest|QuotaExceeded)\b|VM size .+ unavailable|At least 32 unused'
}

function Wait-LocalBoxDeployment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [Parameter(Mandatory)][string]$DeploymentName,
        [ValidateRange(1, 21600)][int]$TimeoutSeconds = 21600
    )

    $deadline = (Get-Date -AsUTC).AddSeconds($TimeoutSeconds)
    do {
        Update-MhhToken | Out-Null
        $deployment = Get-AzResourceGroupDeployment -ResourceGroupName $ResourceGroupName -Name $DeploymentName -ErrorAction Stop
        if ($deployment.ProvisioningState -eq 'Succeeded') {
            break
        }
        if ($deployment.ProvisioningState -in @('Failed', 'Canceled')) {
            $failure = [InvalidOperationException]::new("LocalBox deployment '$DeploymentName' ended as $($deployment.ProvisioningState).")
            $failure.Data['LocalBoxCapacityFailure'] = $false
            if ($deployment.ProvisioningState -eq 'Failed') {
                $report = Get-LocalBoxHostFailureReport -ResourceGroupName $ResourceGroupName -DeploymentName $DeploymentName
                $failure = [InvalidOperationException]::new("$($failure.Message) $($report.Message)")
                $failure.Data['LocalBoxCapacityFailure'] = $report.Capacity
                $failure.Data['LocalBoxHostBootstrapFailure'] = $report.Bootstrap -and -not $report.Capacity
                $failure.Data['LocalBoxFailureDetail'] = $report.Message
            }
            throw $failure
        }
        if ((Get-Date -AsUTC) -ge $deadline) {
            throw "Timed out waiting for LocalBox deployment '$DeploymentName'. Rerun the global event hook after investigating the deployment."
        }
        Write-Host "Waiting for LocalBox ARM deployment '$DeploymentName' ($($deployment.ProvisioningState))..."
        Start-Sleep -Seconds 30
    } while ($true)
}