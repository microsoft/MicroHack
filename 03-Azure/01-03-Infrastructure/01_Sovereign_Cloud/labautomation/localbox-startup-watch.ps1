[CmdletBinding()]
param(
    [string]$BootstrapId, [string]$SubscriptionId, [string]$ResourceGroupName,
    [string]$StartedAfter, [int]$TimeoutSeconds = 28800
)

function Get-LocalBoxStartupReport {
    param([string]$Path, [string]$Id, [string]$Subscription, [string]$Group)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    try { $status = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
    catch { throw 'The upstream startup report could not be read or parsed.' }
    if ($status.BootstrapId -ne $Id -or $status.SubscriptionId -ne $Subscription -or $status.ResourceGroupName -ne $Group -or
        $status.State -notin @('Running', 'Succeeded', 'Failed') -or
        $status.Phase -notin @('Prerequisites', 'Startup', 'BaseImages', 'NestedDeployment', 'Complete')) {
        throw 'The upstream startup report does not match this VM or has invalid state metadata.'
    }
    @{
        BootstrapId = $Id; SubscriptionId = $Subscription; ResourceGroupName = $Group
        State = $status.State; Phase = $status.Phase; Code = [string]$status.Code
        Message = ([string]$status.Message).Substring(0, [math]::Min(1000, ([string]$status.Message).Length))
    }
}

function Test-LocalBoxStartupActive {
    param([string]$Name = 'Global\MicroHackLocalBoxStartup')
    $mutex = $null
    if (-not [Threading.Mutex]::TryOpenExisting($Name, [ref]$mutex)) { return $false }
    $acquired = $false
    try {
        try { $acquired = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] {
            # WaitOne grants ownership when the previous process died.
            $acquired = $true
        }
        return -not $acquired
    }
    finally {
        if ($acquired) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Get-LocalBoxAzureLocalDeploymentState {
    param([string]$Subscription, [string]$Group)
    # Read-only ARM check with the Client's managed identity; any failure means "unknown", never success.
    try {
        $token = (Invoke-RestMethod -Headers @{ Metadata = 'true' } -TimeoutSec 30 -ErrorAction Stop `
            -Uri 'http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https://management.azure.com/').access_token
        if (-not $token) { return 'Unknown' }
        $headers = @{ Authorization = "Bearer $token" }
        $base = "https://management.azure.com/subscriptions/$Subscription/resourceGroups/$Group/providers"
        $clusters = Invoke-RestMethod -Headers $headers -TimeoutSec 60 -ErrorAction Stop `
            -Uri "$base/Microsoft.AzureStackHCI/clusters?api-version=2024-04-01"
        if (@($clusters.value | Where-Object { $_.properties.provisioningState -eq 'Succeeded' }).Count) { return 'Succeeded' }
        $deployment = $null
        try {
            $deployment = Invoke-RestMethod -Headers $headers -TimeoutSec 60 -ErrorAction Stop `
                -Uri "$base/Microsoft.Resources/deployments/localcluster-deploy?api-version=2021-04-01"
        }
        catch { return 'Absent' }
        switch ($deployment.properties.provisioningState) {
            'Succeeded' { return 'Succeeded' }
            { $_ -in @('Accepted', 'Running', 'Creating', 'Updating') } { return 'Running' }
            default { return 'Absent' }
        }
    }
    catch { return 'Unknown' }
}

function Wait-LocalBoxStartupReport {
    param([string]$Id, [string]$Subscription, [string]$Group, [int]$TimeoutSeconds, [int]$PollSeconds = 15)
    $ErrorActionPreference = 'Stop'
    $started = (Get-Date).ToUniversalTime()
    $deadline = $started.AddSeconds($TimeoutSeconds)
    $report = @{
        BootstrapId = $Id; SubscriptionId = $Subscription; ResourceGroupName = $Group
        State = 'Failed'; Phase = 'Startup'; Code = 'StartupMonitorFailed'
        Message = 'Upstream startup could not be verified.'
    }
    try {
        do {
            $status = Get-LocalBoxStartupReport -Path 'C:\LocalBox\SovereignStartup\state.json' -Id $Id -Subscription $Subscription -Group $Group
            if ($status -and $status.State -in @('Succeeded', 'Failed')) { return $status }
            if (-not $status -and (Get-Date).ToUniversalTime() -ge $started.AddHours(1)) {
                $report.Code = 'StartupNotStarted'
                $report.Message = 'No correlated startup report appeared within one hour. Inspect WinGetLogonScript and LocalBoxLogonScript scheduled tasks; Azure Local validation has not started.'
                return $report
            }
            if ($status -and (Get-Date).ToUniversalTime() -ge $started.AddMinutes(2)) {
                if (-not (Test-LocalBoxStartupActive)) {
                    $status = Get-LocalBoxStartupReport -Path 'C:\LocalBox\SovereignStartup\state.json' -Id $Id -Subscription $Subscription -Group $Group
                    if ($status -and $status.State -in @('Succeeded', 'Failed')) { return $status }
                    # Upstream startup can exit without updating its report once Azure Local is handed to ARM.
                    $azureLocal = Get-LocalBoxAzureLocalDeploymentState -Subscription $Subscription -Group $Group
                    if ($azureLocal -eq 'Succeeded') {
                        $report.State = 'Succeeded'
                        $report.Phase = 'Complete'
                        $report.Code = 'AzureLocalDeployed'
                        $report.Message = 'Upstream startup exited without a terminal report, but the Azure Local deployment succeeded.'
                        return $report
                    }
                    if ($azureLocal -ne 'Running') {
                        $report.Code = 'StartupExited'
                        $report.Message = 'The guarded startup process is no longer active without a terminal report. Inspect LocalBox logs; do not repeat storage initialization blindly.'
                        return $report
                    }
                }
            }
            if ((Get-Date).ToUniversalTime() -ge $deadline) {
                $report.Code = 'StartupTimedOut'
                $report.Message = 'Upstream startup did not finish within the nested-deployment budget.'
                return $report
            }
            Start-Sleep -Seconds $PollSeconds
        } while ($true)
    }
    catch {
        $report.Message = "Startup monitoring failed: $(ConvertTo-LocalBoxDiagnosticText $_.Exception.Message 600) Inspect sovereign-localbox-startup-watch and LocalBox logs."
        return $report
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $report = Wait-LocalBoxStartupReport -Id $BootstrapId -Subscription $SubscriptionId -Group $ResourceGroupName -TimeoutSeconds $TimeoutSeconds
    Write-Output ('LOCALBOX_STARTUP_REPORT:' + ($report | ConvertTo-Json -Depth 5 -Compress))
    if ($report.State -ne 'Succeeded') { exit 1 }
}
