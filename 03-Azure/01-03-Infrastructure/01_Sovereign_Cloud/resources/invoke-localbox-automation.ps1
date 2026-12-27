#Requires -Version 7.0
[CmdletBinding()]
param([string]$ParametersPath, [switch]$HealthOnly,
    [string]$ManifestPath = 'C:\LocalBox\sovereign-localbox.json')

function Initialize-LocalBoxAutomationEnvironment {
    foreach ($name in @('subscriptionId', 'resourceGroup', 'tenantId', 'autoDeployClusterResource', 'LocalBoxConfigFile', 'LocalBoxDir')) {
        $value = [Environment]::GetEnvironmentVariable($name, 'Machine')
        if (-not $value) { throw "LocalBox machine environment is missing $name." }
        [Environment]::SetEnvironmentVariable($name, $value, 'Process')
    }
    $env:PATH = $env:PATH + ';' + [Environment]::GetEnvironmentVariable('PATH', 'Machine')
    foreach ($command in @('az', 'Get-VM')) { Get-Command $command -ErrorAction Stop | Out-Null }
}

function Get-LocalBoxKubectlClientVersion {
    param([string]$Path)
    $output = & $Path version --client --output json 2>&1
    if ($LASTEXITCODE -ne 0) { throw "kubectl client version check failed: $($output -join "`n")" }
    $client = ($output -join "`n") | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    if ($client.clientVersion.gitVersion -notmatch '^v?(?<Version>\d+\.\d+\.\d+)(?:[-+][0-9A-Za-z.-]+)?$') {
        throw 'kubectl did not report a valid client version.'
    }
    [version]$Matches.Version
}

function Initialize-LocalBoxAutomationKubectl {
    param([string]$InstanceId, [string]$Directory)
    $instance = Get-LocalBoxResource $InstanceId
    if ($instance.properties.kubernetesVersion -notmatch '^v?(?<Version>\d+\.\d+\.\d+)(?:[-+][0-9A-Za-z.-]+)?$') {
        throw 'AKS did not report a valid Kubernetes version for kubectl installation.'
    }
    $version = [version]$Matches.Version
    $existing = Get-Command kubectl -CommandType Application -ErrorAction SilentlyContinue
    if ($existing) {
        $client = Get-LocalBoxKubectlClientVersion -Path $existing.Path
        if ($client.Major -eq $version.Major -and $client.Minor -eq $version.Minor) { return $existing.Path }
    }
    $tools = Join-Path (Split-Path -Parent $Directory) "tools/kubectl-$version"
    New-Item -ItemType Directory -Path $tools -Force -ErrorAction Stop | Out-Null
    $kubectl = Join-Path $tools 'kubectl.exe'
    if (-not (Test-Path -LiteralPath $kubectl -PathType Leaf)) {
        Write-Host "Installing kubectl $version for unattended SYSTEM health checks in $tools."
        Invoke-LocalBoxAz @('aks', 'install-cli', '--client-version', $version.ToString(),
            '--install-location', $kubectl, '--kubelogin-install-location', (Join-Path $tools 'kubelogin.exe')) -TimeoutSeconds 900 -NoOutput
    }
    if ((Get-LocalBoxKubectlClientVersion -Path $kubectl) -ne $version) {
        throw "The private kubectl installation does not match requested version $version."
    }
    $env:PATH = $tools + [IO.Path]::PathSeparator + $env:PATH
    return $kubectl
}

function Assert-LocalBoxAutomationTests {
    param($Result)
    if ($Result.TotalCount -le 0 -or $Result.FailedCount -ne 0 -or $Result.SkippedCount -ne 0 -or
        $Result.NotRunCount -ne 0 -or $Result.PassedCount -ne $Result.TotalCount) {
        throw 'Required Pester tests failed, were skipped, or did not run.'
    }
    @{ Passed = $Result.PassedCount; Failed = $Result.FailedCount; Skipped = $Result.SkippedCount; NotRun = $Result.NotRunCount }
}

function Send-LocalBoxAutomationFiles {
    param([hashtable]$Configuration, [string]$Directory)
    foreach ($name in @('status.json', 'health.json', 'health.xml', 'upstream.xml', 'automation.log', 'metallb-recovery.json')) {
        $path = Join-Path $Directory $name
        if (Test-Path -LiteralPath $path) {
            Invoke-LocalBoxAz @('storage', 'blob', 'upload', '--account-name', $Configuration.StorageAccountName,
                '--container-name', $Configuration.Container, '--name', "$($Configuration.RunId)/$name",
                '--file', $path, '--auth-mode', 'login', '--overwrite', 'true') -NoOutput
        }
    }
}

function Write-LocalBoxAutomationStatus {
    param([hashtable]$Configuration, [string]$Directory, [hashtable]$Status)
    Write-Host "LocalBox automation phase: $($Status.Phase)"
    $Status | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath "$Directory/status.json"
    Invoke-LocalBoxAz @('storage', 'blob', 'upload', '--account-name', $Configuration.StorageAccountName,
        '--container-name', $Configuration.Container, '--name', "$($Configuration.RunId)/status.json",
        '--file', "$Directory/status.json", '--auth-mode', 'login', '--overwrite', 'true') -NoOutput
}

function Invoke-LocalBoxAutomationHealth {
    param([hashtable]$Configuration, [string]$Directory, [string]$ResourceRoot, [string]$ManifestPath)
    $nodeConfig = Import-PowerShellDataFile -LiteralPath $env:LocalBoxConfigFile
    Get-Command kubectl -CommandType Application -ErrorAction Stop | Out-Null
    $credential = Resolve-LocalBoxNodeCredential -Configuration $nodeConfig
    $global:LASTEXITCODE = 0
    & "$ResourceRoot/test-sovereign-cloud.ps1" -Scope LocalBox -Mode Full -DownloadTests:$false `
        -LocalBoxManifestPath $ManifestPath -LocalBoxKubeconfig "$Directory/aks.kubeconfig" `
        -NodeCredential $credential -TimeoutMinutes 5 -OutputDirectory $Directory
    if ($LASTEXITCODE -ne 0) { throw 'Sovereign Cloud health runner exited unsuccessfully.' }
}

function Invoke-LocalBoxAutomationHealthProcess {
    param([string]$ResourceRoot, [string]$InputPath, [string]$ManifestPath)
    & "$PSHOME/pwsh.exe" -NoProfile -NonInteractive -File "$ResourceRoot/invoke-localbox-automation.ps1" -ParametersPath $InputPath -ManifestPath $ManifestPath -HealthOnly
    if ($LASTEXITCODE -ne 0) { throw 'Sovereign Cloud Full health tests failed. Inspect health.xml and health.json.' }
}

function Test-LocalBoxAutomationMetalLbRuntime {
    param([string]$Kubeconfig, [hashtable]$Plan)
    $pools = Invoke-SovereignKubectl $Kubeconfig @('get', 'ipaddresspools.metallb.io', '--all-namespaces')
    $advertisements = Invoke-SovereignKubectl $Kubeconfig @('get', 'l2advertisements.metallb.io', '--all-namespaces')
    foreach ($list in @($pools, $advertisements)) {
        if ($list -isnot [System.Collections.IDictionary] -or $list.items -isnot [System.Collections.IList]) {
            throw 'Invalid MetalLB Kubernetes list response; missing objects cannot be determined safely.'
        }
    }
    $expected = @($pools.items | Where-Object { $_.metadata.name -eq 'aks-pool' -and $_.metadata.namespace -eq 'kube-system' })
    if ($pools.items.Count -ne $expected.Count -or $expected.Count -gt 1) {
        throw 'Conflicting MetalLB IPAddressPool objects exist. Organizer review is required; no automatic repair is allowed.'
    }
    if ($expected.Count) {
        $pool = $expected[0]
        Assert-LocalBoxProperties $pool.spec @{ addresses = $Plan.PoolExpected.properties.addresses }
        if ($pool.spec.autoAssign -eq $false -or $pool.metadata.deletionTimestamp) {
            throw 'The MetalLB pool disables auto-assignment or is being deleted; no automatic repair is allowed.'
        }
    }
    $matching = @($advertisements.items | Where-Object {
        $_.metadata.namespace -eq 'kube-system' -and $_.spec.ipAddressPools -contains 'aks-pool'
    })
    foreach ($advertisement in @($advertisements.items | Where-Object {
        $_.metadata.namespace -eq 'kube-system' -and
        ($_.metadata.name -eq 'aks-pool' -or $_.spec.ipAddressPools -contains 'aks-pool')
    })) {
        Assert-LocalBoxProperties $advertisement.spec @{ ipAddressPools = @('aks-pool') }
        foreach ($key in @('interfaces', 'nodeSelectors', 'ipAddressPoolSelectors')) {
            if ($advertisement.spec[$key].Count -gt 0) {
                throw "The MetalLB L2Advertisement has custom $key configured; organizer review is required."
            }
        }
    }
    if (@($matching | Where-Object { $_.metadata.deletionTimestamp }).Count) {
        throw 'A MetalLB L2Advertisement is being deleted; no automatic repair is allowed.'
    }
    return ($expected.Count -eq 1 -and $matching.Count -gt 0)
}

function Sync-LocalBoxAutomationMetalLbRuntime {
    param(
        [hashtable]$Manifest, [hashtable]$Configuration, [string]$Kubeconfig,
        [Parameter(Mandatory)][string]$StatePath,
        [ValidateRange(0, 600)][int]$GraceSeconds = 120,
        [ValidateRange(0, 600)][int]$RecoverySeconds = 300
    )
    $ErrorActionPreference = 'Stop'
    $aksId = "/subscriptions/$env:subscriptionId/resourceGroups/$env:resourceGroup/providers/Microsoft.Kubernetes/connectedClusters/localbox-aks"
    if (-not $env:subscriptionId -or -not $env:resourceGroup -or $Manifest.AksId -ine $aksId -or
        $Manifest.SubscriptionId -ine $env:subscriptionId -or $Manifest.ResourceGroupName -ine $env:resourceGroup) {
        throw 'MetalLB recovery manifest does not match this hosted LocalBox scope.'
    }
    $plan = Get-LocalBoxMetalLbPlan -Configuration $Configuration -ClusterId $aksId
    Assert-LocalBoxProperties $Manifest.MetalLb $plan
    $deadline = [datetime]::UtcNow.AddSeconds($GraceSeconds)
    do {
        if (Test-LocalBoxAutomationMetalLbRuntime -Kubeconfig $Kubeconfig -Plan $plan) {
            Write-Host 'MetalLB runtime objects are verified; no recovery PUT is needed.'
            return
        }
        if ([datetime]::UtcNow -ge $deadline) { break }
        Write-Host 'MetalLB runtime pool or L2 advertisement is missing; waiting for initial reconciliation.'
        Start-Sleep -Seconds ([math]::Min(15, [math]::Max(0, ($deadline - [datetime]::UtcNow).TotalSeconds)))
    } while ($true)
    if (Test-Path -LiteralPath $StatePath) {
        throw 'MetalLB runtime objects remain missing and automatic recovery was already recorded for this run. No second PUT will be submitted; inspect the private metallb-recovery.json report.'
    }
    $extension = Get-LocalBoxResource $plan.ExtensionId -TimeoutSeconds 30
    Assert-LocalBoxProperties $extension @{ properties = @{ provisioningState = 'Succeeded'; extensionType = 'microsoft.arcnetworking' } }
    $url = "https://management.azure.com$aksId/providers/Microsoft.KubernetesRuntime/loadBalancers?api-version=2024-08-01"
    $pools = @(Get-LocalBoxArmCollection $url -TimeoutSeconds 30)
    if ($pools.Count -ne 1 -or $pools[0].id -ine $plan.PoolId) {
        throw 'The existing Azure-managed MetalLB pool is missing or additional pools exist; no automatic repair is allowed.'
    }
    $pool = $pools[0]
    Assert-LocalBoxProperties $pool $plan.PoolExpected
    if ($pool.properties.provisioningState -ne 'Succeeded') {
        throw "The Azure-managed MetalLB pool is $($pool.properties.provisioningState), not Succeeded; no automatic repair is allowed."
    }
    foreach ($key in @('bgpPeers', 'communities', 'serviceSelector')) {
        if ($pool.properties[$key].Count -gt 0) {
            throw "The Azure-managed MetalLB pool has $key configured; organizer review is required."
        }
    }
    if (Test-LocalBoxAutomationMetalLbRuntime -Kubeconfig $Kubeconfig -Plan $plan) {
        Write-Host 'MetalLB runtime objects converged before recovery; no PUT was submitted.'
        return
    }
    $body = @{ properties = @{
        addresses = $pool.properties.addresses; advertiseMode = $pool.properties.advertiseMode
        bgpPeers = $pool.properties.bgpPeers; communities = $pool.properties.communities
        serviceSelector = $pool.properties.serviceSelector
    } } | ConvertTo-Json -Depth 10 -Compress
    $record = @{ PoolId = $plan.PoolId; Attempt = 1; State = 'Attempted'; StartedAt = [datetime]::UtcNow.ToString('o') }
    # Record before submitting: a timeout or guest restart must not cause a second PUT.
    New-Item -Path $StatePath -ItemType File -Value ($record | ConvertTo-Json) -ErrorAction Stop | Out-Null
    Write-Host 'MetalLB automatic recovery 1/1: reapplying the unchanged Azure-managed ARP pool; no resources will be deleted.'
    Invoke-LocalBoxAz @('rest', '--method', 'put', '--url',
        "https://management.azure.com$($plan.PoolId)?api-version=2024-08-01", '--body', $body) -TimeoutSeconds 120 -NoOutput
    $deadline = [datetime]::UtcNow.AddSeconds($RecoverySeconds)
    do {
        $actual = Get-LocalBoxResource $plan.PoolId -TimeoutSeconds 30
        Assert-LocalBoxProperties $actual $plan.PoolExpected
        $state = $actual.properties.provisioningState
        if ([string]::IsNullOrWhiteSpace($state) -or $state -in @('Failed', 'Canceled', 'Deleting')) {
            throw "MetalLB automatic recovery failed: Azure provisioning state is '$state'. No further automatic attempt is allowed."
        }
        $ready = Test-LocalBoxAutomationMetalLbRuntime -Kubeconfig $Kubeconfig -Plan $plan
        if ($state -eq 'Succeeded' -and $ready) {
            $record.State = 'Succeeded'
            $record.CompletedAt = [datetime]::UtcNow.ToString('o')
            $record | ConvertTo-Json | Set-Content -LiteralPath $StatePath -ErrorAction Stop
            Write-Host 'MetalLB automatic recovery succeeded: Kubernetes pool and L2 advertisement verified. Full health tests must still pass.'
            return
        }
        if ([datetime]::UtcNow -ge $deadline) {
            throw "MetalLB automatic recovery exhausted after one PUT: Azure state=$state; Kubernetes pool/L2 advertisement ready=$ready. Inspect the Arc networking controller and private reports; readiness remains unverified."
        }
        Write-Host "Waiting for MetalLB recovery: Azure state=$state; Kubernetes pool/L2 advertisement ready=$ready."
        Start-Sleep -Seconds ([math]::Min(15, [math]::Max(0, ($deadline - [datetime]::UtcNow).TotalSeconds)))
    } while ($true)
}

function Invoke-LocalBoxAutomationRoutedHealth {
    param([string]$ResourceRoot, [string]$InputPath, [string]$ManifestPath, [string]$Kubeconfig, [switch]$RecoverMetalLb)
    $ErrorActionPreference = 'Stop'
    $config = Import-PowerShellDataFile -LiteralPath $env:LocalBoxConfigFile
    foreach ($key in @('AKSControlPlaneIP', 'PhysicalHostInternalIP', 'SDNLABRoute')) {
        $address = $null
        if (-not [Net.IPAddress]::TryParse([string]$config[$key], [ref]$address) -or
            $address.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork -or $address.ToString() -ne $config[$key]) {
            throw "LocalBox configuration requires a canonical IPv4 address for $key."
        }
    }
    $server = & kubectl --kubeconfig $Kubeconfig config view --minify -o 'jsonpath={.clusters[0].cluster.server}'
    if ($LASTEXITCODE -ne 0) { throw 'Cannot read the AKS API endpoint from the private kubeconfig.' }
    $endpoint = $null
    if (-not [uri]::TryCreate([string]$server, [UriKind]::Absolute, [ref]$endpoint) -or
        $endpoint.Scheme -ne 'https' -or $endpoint.Host -ne $config.AKSControlPlaneIP) {
        throw 'The kubeconfig API endpoint does not match the configured LocalBox AKS control-plane IP.'
    }
    if ([string]::IsNullOrWhiteSpace($config.InternalSwitch)) { throw 'LocalBox configuration is missing InternalSwitch.' }
    $interfaces = @(Get-NetIPAddress -AddressFamily IPv4 -InterfaceAlias "vEthernet ($($config.InternalSwitch))" -ErrorAction Stop |
        Where-Object IPAddress -eq $config.PhysicalHostInternalIP)
    if ($interfaces.Count -ne 1 -or $interfaces[0].PrefixLength -lt 1 -or $interfaces[0].PrefixLength -gt 30) {
        throw 'Cannot uniquely resolve the configured LocalBox internal interface and subnet.'
    }
    $interface = $interfaces[0]
    $size = [math]::Pow(2, 32 - $interface.PrefixLength)
    $hostNumber = ConvertTo-LocalBoxIPv4Number $config.PhysicalHostInternalIP
    $gatewayNumber = ConvertTo-LocalBoxIPv4Number $config.SDNLABRoute
    if ([math]::Floor($hostNumber / $size) -ne [math]::Floor($gatewayNumber / $size) -or
        $gatewayNumber -eq $hostNumber -or $gatewayNumber % $size -in @(0, ($size - 1))) {
        throw 'The configured internal gateway is not a usable peer in the Client internal subnet.'
    }
    $prefix = "$($endpoint.Host)/32"
    $existing = @(Get-NetRoute -AddressFamily IPv4 -PolicyStore ActiveStore -ErrorAction Stop |
        Where-Object DestinationPrefix -eq $prefix)
    if ($existing.Count -gt 1 -or ($existing.Count -eq 1 -and
        ($existing[0].InterfaceIndex -ne $interface.InterfaceIndex -or $existing[0].NextHop -ne $config.SDNLABRoute))) {
        throw "An ambiguous or conflicting route already exists for $prefix; it will not be replaced."
    }
    $ownedRoute = $null
    $healthError = $null
    try {
        if (-not $existing.Count) {
            Write-Host "Temporarily routing AKS API $prefix through $($config.SDNLABRoute) on $($interface.InterfaceAlias)."
            $ownedRoute = New-NetRoute -DestinationPrefix $prefix -InterfaceIndex $interface.InterfaceIndex `
                -NextHop $config.SDNLABRoute -PolicyStore ActiveStore -ErrorAction Stop
        }
        else { Write-Host "Reusing the existing AKS API route for $prefix without modifying it." }
        if ($RecoverMetalLb) {
            $manifest = Get-Content -LiteralPath $ManifestPath -Raw -ErrorAction Stop | ConvertFrom-Json -AsHashtable
            Sync-LocalBoxAutomationMetalLbRuntime -Manifest $manifest -Configuration $config -Kubeconfig $Kubeconfig `
                -StatePath (Join-Path (Split-Path -Parent $InputPath) 'metallb-recovery.json')
        }
        Invoke-LocalBoxAutomationHealthProcess -ResourceRoot $ResourceRoot -InputPath $InputPath -ManifestPath $ManifestPath
    }
    catch { $healthError = $_.Exception.Message; throw }
    finally {
        if ($ownedRoute) {
            try {
                $ownedRoute | Remove-NetRoute -Confirm:$false -ErrorAction Stop
                $remaining = @(Get-NetRoute -AddressFamily IPv4 -PolicyStore ActiveStore -ErrorAction Stop | Where-Object {
                    $_.DestinationPrefix -eq $prefix -and $_.InterfaceIndex -eq $interface.InterfaceIndex -and $_.NextHop -eq $config.SDNLABRoute
                })
                if ($remaining.Count) { throw "Temporary AKS API route $prefix remains after cleanup." }
                Write-Host "Removed temporary AKS API route $prefix."
            }
            catch {
                if ($healthError) { throw "$healthError Route cleanup also failed: $($_.Exception.Message)" }
                throw
            }
        }
    }
}

function New-LocalBoxAutomationTerminalError {
    param([string]$Message)
    $exception = [InvalidOperationException]::new($Message)
    $exception.Data['LocalBoxTerminal'] = $true
    $exception
}

function Test-LocalBoxAutomationStartupActive {
    param([string]$Name = 'Global\MicroHackLocalBoxStartup')
    $mutex = $null
    if (-not [Threading.Mutex]::TryOpenExisting($Name, [ref]$mutex)) { return $false }
    $acquired = $false
    try {
        try { $acquired = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $acquired = $true }
        return -not $acquired
    }
    finally {
        if ($acquired) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Read-LocalBoxAutomationStartupState {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    # The startup guard replaces this file atomically, but a read can still race a first write; retry next poll.
    try { Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -AsHashtable -ErrorAction Stop }
    catch { return }
}

function Test-LocalBoxAutomationDownloadTimeout {
    param($ErrorDetail)
    if (-not $ErrorDetail) { return $false }
    if ($ErrorDetail.details) {
        foreach ($child in $ErrorDetail.details) {
            if (-not (Test-LocalBoxAutomationDownloadTimeout $child)) { return $false }
        }
        return $true
    }
    return $ErrorDetail.code -eq 'UpdateDeploymentSettingsDataFailed' -and
        $ErrorDetail.message -match 'Name=Download content for deployment' -and
        $ErrorDetail.message -match 'Exception=Timeout of 7200 seconds reached for interface'
}

function Invoke-LocalBoxAutomationValidationRetryProcess {
    param([string]$ScriptPath, [string]$SubscriptionId, [string]$ResourceGroupName, [string]$CorrelationId)
    & "$PSHOME/pwsh.exe" -NoProfile -NonInteractive -File $ScriptPath -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName `
        -OriginalValidationCorrelationId $CorrelationId -StartedAfter ([datetime]::UtcNow.ToString('o')) -RecoveryVersion 1
    if ($LASTEXITCODE -ne 0) {
        throw (New-LocalBoxAutomationTerminalError 'The automatic Azure Local validation retry failed. No further retry is made; inspect localcluster-validate and its deployment operations.')
    }
}

function Invoke-LocalBoxAutomationValidationRecovery {
    param([string]$SubscriptionId, [string]$ResourceGroupName, $Validation, [string]$RetryMarkerPath, [string]$RetryScriptPath)
    if (Test-Path -LiteralPath $RetryMarkerPath) {
        throw (New-LocalBoxAutomationTerminalError 'Azure Local validation localcluster-validate failed again after its one automatic retry. Inspect its deployment operations.')
    }
    $operations = @(Invoke-LocalBoxAz @('deployment', 'operation', 'group', 'list', '--subscription', $SubscriptionId,
        '--resource-group', $ResourceGroupName, '--name', 'localcluster-validate'))
    $failed = @($operations | Where-Object { $_.properties.provisioningState -eq 'Failed' })
    if ($failed.Count -ne 1 -or $failed[0].properties.targetResource.resourceType -ine 'Microsoft.AzureStackHCI/clusters/deploymentSettings') {
        throw (New-LocalBoxAutomationTerminalError 'Azure Local validation localcluster-validate failed outside the recognized content-download operation. Manual investigation is required.')
    }
    $status = $failed[0].properties.statusMessage
    if ($status -is [string]) {
        try { $status = $status | ConvertFrom-Json -AsHashtable -ErrorAction Stop }
        catch { throw (New-LocalBoxAutomationTerminalError 'Unable to parse the Azure Local validation failure; automatic retry is not safe.') }
    }
    if (-not (Test-LocalBoxAutomationDownloadTimeout $status.error)) {
        throw (New-LocalBoxAutomationTerminalError 'Azure Local validation localcluster-validate failed with a non-retryable error. Inspect its deployment operations.')
    }
    $correlation = [guid]::Empty
    if (-not [guid]::TryParse([string]$Validation.properties.correlationId, [ref]$correlation) -or $correlation -eq [guid]::Empty) {
        throw (New-LocalBoxAutomationTerminalError 'Cannot correlate the failed Azure Local validation; automatic retry was not started.')
    }
    if (-not (Test-Path -LiteralPath $RetryScriptPath -PathType Leaf)) {
        throw (New-LocalBoxAutomationTerminalError 'The validation retry helper is missing from the automation package; automatic retry was not started.')
    }
    New-Item -ItemType Directory -Path (Split-Path -Parent $RetryMarkerPath) -Force | Out-Null
    # Record before retrying so a restarted run can never start a second retry.
    New-Item -ItemType File -Path $RetryMarkerPath -ErrorAction Stop -Value (@{
        CorrelationId = $correlation.ToString(); StartedAt = [datetime]::UtcNow.ToString('o')
    } | ConvertTo-Json) | Out-Null
    Write-Warning 'Azure Local validation hit the 7200-second content-download timeout. Running automatic validation retry 1/1.'
    Invoke-LocalBoxAutomationValidationRetryProcess -ScriptPath $RetryScriptPath -SubscriptionId $SubscriptionId `
        -ResourceGroupName $ResourceGroupName -CorrelationId $correlation.ToString()
    @{ Ready = $false; Detail = 'Automatic validation retry 1/1 passed and submitted the Azure Local deployment.' }
}

function Get-LocalBoxAzureLocalResourceReadiness {
    param([string]$SubscriptionId, [string]$ResourceGroupName)
    $resources = @(Invoke-LocalBoxAz @('resource', 'list', '--subscription', $SubscriptionId, '--resource-group', $ResourceGroupName))
    foreach ($type in @('Microsoft.AzureStackHCI/clusters', 'Microsoft.ResourceConnector/appliances', 'Microsoft.ExtendedLocation/customLocations')) {
        $matching = @($resources | Where-Object type -ieq $type)
        if ($matching.Count -gt 1) { throw (New-LocalBoxAutomationTerminalError "Expected one $type in the shared LocalBox scope.") }
        if ($matching.Count -eq 0) { return @{ Ready = $false; Detail = "Waiting for $type." } }
        $resource = Get-LocalBoxResource $matching[0].id
        if ($resource.properties.provisioningState -in @('Failed', 'Canceled')) {
            throw (New-LocalBoxAutomationTerminalError "$($matching[0].id) is $($resource.properties.provisioningState).")
        }
        if ($resource.properties.provisioningState -ne 'Succeeded') { return @{ Ready = $false; Detail = "Waiting for $type provisioning." } }
        if ($type -eq 'Microsoft.AzureStackHCI/clusters' -and $resource.properties.connectivityStatus -ne 'Connected') {
            return @{ Ready = $false; Detail = 'Waiting for Azure Local connectivity.' }
        }
        if ($type -eq 'Microsoft.ResourceConnector/appliances' -and $resource.properties.status -ne 'Running') {
            return @{ Ready = $false; Detail = 'Waiting for Arc Resource Bridge.' }
        }
        if ($type -eq 'Microsoft.ExtendedLocation/customLocations') {
            $extensions = @($resource.properties.clusterExtensionIds | Where-Object { $_ -match '/hybridaksextension$' })
            if ($extensions.Count -ne 1) { return @{ Ready = $false; Detail = 'Waiting for hybridaksextension association.' } }
            $extension = Get-LocalBoxResource $extensions[0]
            if ($extension.properties.provisioningState -in @('Failed', 'Canceled')) { throw (New-LocalBoxAutomationTerminalError 'hybridaksextension provisioning failed.') }
            if ($extension.properties.provisioningState -ne 'Succeeded') { return @{ Ready = $false; Detail = 'Waiting for hybridaksextension.' } }
        }
    }
    @{ Ready = $true; Detail = 'Azure Local is deployed and connected; Arc Resource Bridge, custom location and hybridaksextension are ready.' }
}

function Get-LocalBoxAzureLocalProgress {
    param(
        [string]$SubscriptionId, [string]$ResourceGroupName, [hashtable]$Tracking,
        [string]$StartupStatePath = 'C:\LocalBox\SovereignStartup\state.json',
        [string]$RetryMarkerPath = 'C:\LocalBox\MicroHackAutomation\validation-retry.json',
        [string]$RetryScriptPath,
        [int]$StartupGraceSeconds = 7200, [int]$ExitGraceSeconds = 900
    )
    $scope = @('--subscription', $SubscriptionId, '--resource-group', $ResourceGroupName)
    $deployments = @(Invoke-LocalBoxAz (@('deployment', 'group', 'list') + $scope))
    $cluster = @($deployments | Where-Object name -eq 'localcluster-deploy')
    $validation = @($deployments | Where-Object name -eq 'localcluster-validate')
    if ($cluster.Count -gt 1 -or $validation.Count -gt 1) {
        throw (New-LocalBoxAutomationTerminalError 'Ambiguous Azure Local deployment records; inspect localcluster-validate and localcluster-deploy.')
    }
    if ($cluster.Count) {
        $state = $cluster[0].properties.provisioningState
        if ($state -in @('Failed', 'Canceled')) {
            throw (New-LocalBoxAutomationTerminalError "Azure Local deployment localcluster-deploy ended as $state. Inspect its deployment operations and the LocalBox logs on LocalBox-Client.")
        }
        if ($state -ne 'Succeeded') { return @{ Ready = $false; Detail = "Azure Local deployment localcluster-deploy is $state." } }
        return Get-LocalBoxAzureLocalResourceReadiness -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName
    }
    if ($validation.Count) {
        $state = $validation[0].properties.provisioningState
        if ($state -eq 'Canceled') { throw (New-LocalBoxAutomationTerminalError 'Azure Local validation localcluster-validate was canceled.') }
        if ($state -eq 'Failed') {
            return Invoke-LocalBoxAutomationValidationRecovery -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName `
                -Validation $validation[0] -RetryMarkerPath $RetryMarkerPath -RetryScriptPath $RetryScriptPath
        }
        return @{ Ready = $false; Detail = "Azure Local validation localcluster-validate is $state." }
    }
    # No Azure Local records yet: the upstream startup on this VM is still building the nested cluster.
    $startup = Read-LocalBoxAutomationStartupState -Path $StartupStatePath
    $now = [datetime]::UtcNow
    if (-not $startup) {
        if (($now - $Tracking.StartedAt).TotalSeconds -ge $StartupGraceSeconds) {
            throw (New-LocalBoxAutomationTerminalError "No LocalBox startup report appeared within $StartupGraceSeconds seconds and no Azure Local deployment exists. Inspect the WinGetLogonScript and LocalBoxLogonScript scheduled tasks on LocalBox-Client.")
        }
        return @{ Ready = $false; Detail = 'Waiting for the upstream LocalBox startup to begin.' }
    }
    $message = [string]$startup.Message
    if ($message.Length -gt 600) { $message = $message.Substring(0, 600) }
    if ($startup.State -eq 'Failed') {
        throw (New-LocalBoxAutomationTerminalError "Upstream LocalBox startup failed during $($startup.Phase) [$($startup.Code)]: $message")
    }
    if (Test-LocalBoxAutomationStartupActive) { $Tracking.StartupExitedAt = $null }
    elseif (-not $Tracking.StartupExitedAt) { $Tracking.StartupExitedAt = $now }
    elseif (($now - $Tracking.StartupExitedAt).TotalSeconds -ge $ExitGraceSeconds) {
        throw (New-LocalBoxAutomationTerminalError "The upstream LocalBox startup stopped (last phase $($startup.Phase)) without starting the Azure Local deployment. Inspect LocalBoxLogonScript.log and New-LocalBoxCluster.log on LocalBox-Client.")
    }
    @{ Ready = $false; Detail = "Upstream LocalBox startup phase $($startup.Phase): $message" }
}

function Wait-LocalBoxAzureLocalReady {
    param(
        [Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][string]$ResourceGroupName,
        [ValidateRange(0, 172800)][int]$TimeoutSeconds = 28800, [ValidateRange(1, 3600)][int]$PollSeconds = 60,
        [ValidateRange(1, 100)][int]$MaxTransientErrors = 10,
        [hashtable]$ProbeParameters = @{}, [scriptblock]$OnProgress
    )
    $tracking = @{ StartedAt = [datetime]::UtcNow; StartupExitedAt = $null }
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    $lastDetail = $null
    $errors = 0
    do {
        try {
            $progress = Get-LocalBoxAzureLocalProgress -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName -Tracking $tracking @ProbeParameters
            $errors = 0
        }
        catch {
            if ($_.Exception.Data['LocalBoxTerminal']) { throw }
            $errors++
            $reason = ($_.Exception.Message -replace '\s+', ' ').Trim()
            if ($reason.Length -gt 300) { $reason = $reason.Substring(0, 300) + '...' }
            if ($errors -ge $MaxTransientErrors) { throw "Azure Local readiness checks failed $errors times in a row. Last error: $reason" }
            $progress = @{ Ready = $false; Detail = "Readiness check failed ($errors/$MaxTransientErrors), retrying: $reason" }
        }
        if ($progress.Ready -or $progress.Detail -ne $lastDetail) {
            Write-Host "Azure Local: $($progress.Detail)"
            $lastDetail = $progress.Detail
            if ($OnProgress) {
                try { & $OnProgress $progress.Detail }
                catch { Write-Warning "Could not publish Azure Local progress: $($_.Exception.Message)" }
            }
        }
        if ($progress.Ready) { return }
        if ([datetime]::UtcNow -ge $deadline) {
            throw "Azure Local did not become ready within $TimeoutSeconds seconds. Last state: $($progress.Detail)"
        }
        Start-Sleep -Seconds $PollSeconds
    } while ($true)
}

function Get-LocalBoxAutomationMachineVariable {
    param([string]$Name)
    [Environment]::GetEnvironmentVariable($Name, 'Machine')
}

function Wait-LocalBoxAutomationPrerequisites {
    param(
        [ValidateRange(0, 86400)][int]$TimeoutSeconds = 10800, [ValidateRange(1, 3600)][int]$PollSeconds = 60,
        [string]$StartupStatePath = 'C:\LocalBox\SovereignStartup\state.json'
    )
    # Hosted runs start right after the host VM deploys, before the upstream logon scripts install Azure CLI.
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    $logged = $false
    do {
        $missing = @(foreach ($name in @('subscriptionId', 'resourceGroup', 'tenantId', 'autoDeployClusterResource', 'LocalBoxConfigFile', 'LocalBoxDir')) {
            if (-not (Get-LocalBoxAutomationMachineVariable $name)) { $name }
        })
        $env:PATH = (@($env:PATH -split [IO.Path]::PathSeparator) + @([string](Get-LocalBoxAutomationMachineVariable 'PATH') -split [IO.Path]::PathSeparator) |
            Where-Object { $_ } | Select-Object -Unique) -join [IO.Path]::PathSeparator
        foreach ($command in @('az', 'Get-VM')) {
            if (-not (Get-Command $command -ErrorAction SilentlyContinue)) { $missing += $command }
        }
        if (-not $missing.Count) {
            if ($logged) { Write-Host 'LocalBox-Client prerequisites are available.' }
            return
        }
        $startup = Read-LocalBoxAutomationStartupState -Path $StartupStatePath
        if ($startup -and $startup.State -eq 'Failed') {
            throw "Upstream LocalBox startup failed during $($startup.Phase) [$($startup.Code)]: $([string]$startup.Message)"
        }
        if ([datetime]::UtcNow -ge $deadline) {
            throw "LocalBox-Client prerequisites are still missing after $TimeoutSeconds seconds: $($missing -join ', '). Inspect the Bootstrap and WinGetLogonScript logs on LocalBox-Client."
        }
        if (-not $logged) {
            Write-Host "Waiting for the upstream LocalBox startup to install prerequisites: $($missing -join ', ')."
            $logged = $true
        }
        Start-Sleep -Seconds $PollSeconds
    } while ($true)
}

function Invoke-LocalBoxGuestAutomation {
    param([hashtable]$Configuration, [string]$Directory, [string]$ResourceRoot, [string]$InputPath,
        [string]$ManifestPath = 'C:\LocalBox\sovereign-localbox.json')
    $ErrorActionPreference = 'Stop'
    $status = @{
        RunId = $Configuration.RunId; PackageHash = $Configuration.PackageHash
        SubscriptionId = $Configuration.SubscriptionId; ResourceGroupName = $Configuration.ResourceGroupName
        AksAdminGroupObjectId = $Configuration.AksAdminGroupObjectId
        State = 'Running'; StartedAt = [datetime]::UtcNow.ToString('o'); Phase = 'Prerequisites'
        DefenderCloudReporting = 'NotVerified'; ParticipantSignIn = 'NotVerified'
    }
    $lock = [Threading.Mutex]::new($false, 'Global\MicroHackLocalBoxAutomation')
    $locked = $false
    $transcribing = $false
    $azureReady = $false
    $previousConfig = $env:AZURE_CONFIG_DIR
    $previousExtensions = $env:AZURE_EXTENSION_DIR
    $previousPath = $env:PATH
    try {
        $locked = $lock.WaitOne(0)
        if (-not $locked) { throw 'Another hosted LocalBox automation is running.' }
        Start-Transcript -LiteralPath "$Directory/automation.log" -Force | Out-Null
        $transcribing = $true
        if ($Configuration.AzureLocalTimeoutSeconds) { Wait-LocalBoxAutomationPrerequisites }
        Initialize-LocalBoxAutomationEnvironment
        if ($Configuration.SubscriptionId -ine $env:subscriptionId -or $Configuration.ResourceGroupName -ine $env:resourceGroup) {
            throw 'Automation scope does not match the LocalBox machine environment.'
        }
        $group = [guid]::Empty
        if (-not [guid]::TryParse($Configuration.AksAdminGroupObjectId, [ref]$group) -or $group -eq [guid]::Empty) {
            throw 'A valid Console event group ID is required; interactive prompting is disabled.'
        }
        $env:AZURE_CONFIG_DIR = Join-Path $Directory '.azure'
        $env:AZURE_EXTENSION_DIR = Join-Path (Split-Path $Directory) 'cliextensions'
        Invoke-LocalBoxAz @('login', '--identity') | Out-Null
        Invoke-LocalBoxAz @('account', 'set', '--subscription', $Configuration.SubscriptionId) | Out-Null
        $azureReady = $true
        # Listing can succeed before uploads while Blob role assignments propagate.
        $status.Phase = 'Preparation'
        Wait-SovereignCheck -TimeoutSeconds 600 -Check {
            Invoke-LocalBoxAz @('storage', 'blob', 'list', '--account-name', $Configuration.StorageAccountName,
                '--container-name', $Configuration.Container, '--auth-mode', 'login', '--num-results', '1') | Out-Null
            Write-LocalBoxAutomationStatus $Configuration $Directory $status
        }
        if ($Configuration.AzureLocalTimeoutSeconds) {
            # Hosted runs start right after the host VM deploys; wait here for the in-VM Azure Local build.
            $status.Phase = 'AzureLocalDeployment'
            $status.Detail = 'Waiting for the Azure Local cluster deployment.'
            Write-LocalBoxAutomationStatus $Configuration $Directory $status
            Wait-LocalBoxAzureLocalReady -SubscriptionId $Configuration.SubscriptionId -ResourceGroupName $Configuration.ResourceGroupName `
                -TimeoutSeconds ([int]$Configuration.AzureLocalTimeoutSeconds) `
                -ProbeParameters @{ RetryScriptPath = (Join-Path $ResourceRoot 'localbox-validation-retry.ps1') } -OnProgress {
                    param($Detail)
                    $status.Detail = $Detail
                    $status.UpdatedAt = [datetime]::UtcNow.ToString('o')
                    Write-LocalBoxAutomationStatus $Configuration $Directory $status
                }
            $status.Remove('Detail')
            $status.Phase = 'Preparation'
            Write-LocalBoxAutomationStatus $Configuration $Directory $status
        }
        & "$ResourceRoot/prepare-localbox.ps1" -SubscriptionId $Configuration.SubscriptionId -ResourceGroupName $Configuration.ResourceGroupName `
            -AksAdminGroupObjectId $group.ToString() -ManifestPath $ManifestPath -Confirm:$false
        if (-not $?) { throw 'LocalBox preparation failed.' }
        $manifest = Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json -AsHashtable
        if ($manifest.AksPreparationSkipped -or -not $manifest.ReferenceVm -or $manifest.AksAdminGroupObjectId -ne $group.ToString()) {
            throw 'Preparation manifest does not contain the required AKS, reference VM and event group.'
        }
        $status.Phase = 'ReferenceVmOnboarding'
        Write-LocalBoxAutomationStatus $Configuration $Directory $status
        # A failed MDE.Windows is often transient (for example on a reused LocalBox). Defender for Cloud redeploys the
        # extension after it is deleted, so remove a failed one once per run; a second failure stops the run.
        $mdeRecovery = @{ Attempted = $false }
        Wait-SovereignCheck -TimeoutSeconds 7200 -Check {
            $readiness = Get-LocalBoxReferenceVmReadiness $manifest.ReferenceVm.MachineId
            if ($readiness.MdeProvisioningState -eq 'Failed') {
                $detail = if ($readiness.MdeStatusMessage) { " Detailed status: $($readiness.MdeStatusMessage)" } else { '' }
                if ($mdeRecovery.Attempted -or -not $readiness.MdeExtensionId) {
                    $attempt = if ($mdeRecovery.Attempted) { ' again after one reinstallation attempt' } else { '' }
                    throw "MDE provisioning failed$attempt.$detail"
                }
                $mdeRecovery.Attempted = $true
                $status.MdeRecovery = @{
                    RemovedAt = [datetime]::UtcNow.ToString('o'); ExtensionId = $readiness.MdeExtensionId
                    FailureMessage = $readiness.MdeStatusMessage
                }
                Write-Host "Removing the failed MDE.Windows extension so Defender for Cloud redeploys it.$detail"
                try {
                    Invoke-LocalBoxAz @('resource', 'delete', '--ids', $readiness.MdeExtensionId, '--api-version', '2024-07-10') `
                        -TimeoutSeconds 1800 -NoOutput | Out-Null
                }
                catch { throw "MDE provisioning failed and the failed extension could not be removed: $($_.Exception.Message)$detail" }
                Write-LocalBoxAutomationStatus $Configuration $Directory $status
                # Not terminal: Wait-SovereignCheck retries until Defender reports the new extension.
                throw 'Reference VM not ready: waiting for Defender for Cloud to redeploy MDE.Windows.'
            }
            if ($readiness.PowerState -ne 'Running' -or $readiness.ArcStatus -ne 'Connected' -or $readiness.MdeProvisioningState -ne 'Succeeded') {
                throw "Reference VM not ready: power=$($readiness.PowerState), Arc=$($readiness.ArcStatus), MDE=$($readiness.MdeProvisioningState)."
            }
        }
        $status.Phase = 'UpdateAssessment'
        Write-LocalBoxAutomationStatus $Configuration $Directory $status
        $installed = @(Invoke-LocalBoxAz @('extension', 'list'))
        if ('connectedmachine' -notin $installed.name) { Invoke-LocalBoxAz @('extension', 'add', '--name', 'connectedmachine') -TimeoutSeconds 900 | Out-Null }
        $assessment = Invoke-LocalBoxAz @('connectedmachine', 'assess-patches', '--ids', $manifest.ReferenceVm.MachineId) -TimeoutSeconds 3600
        if ($assessment.status -ne 'Succeeded' -or -not $assessment.lastModifiedDateTime) {
            throw 'Reference VM Update Manager assessment did not return Succeeded with a timestamp.'
        }
        $status.UpdateAssessment = @{ Status = $assessment.status; Timestamp = $assessment.lastModifiedDateTime; ActivityId = $assessment.assessmentActivityId }
        $status.Phase = 'KubernetesClient'
        Write-LocalBoxAutomationStatus $Configuration $Directory $status
        $status.KubectlPath = Initialize-LocalBoxAutomationKubectl -InstanceId $manifest.AksInstanceId -Directory $Directory
        $status.Phase = 'Pester'
        Write-LocalBoxAutomationStatus $Configuration $Directory $status
        $pester = Get-Module -ListAvailable Pester | Where-Object { $_.Version -ge [version]'5.7.1' -and $_.Version -lt [version]'6.0' }
        if (-not $pester) { Install-Module Pester -RequiredVersion 5.7.1 -Scope CurrentUser -Force -ErrorAction Stop }
        Import-Module Pester -MinimumVersion 5.7.1 -MaximumVersion 5.999.999 -ErrorAction Stop
        $upstream = New-PesterConfiguration
        $upstream.Run.Path = @('C:\LocalBox\Tests\common.tests.ps1', 'C:\LocalBox\Tests\azlocal.tests.ps1')
        foreach ($path in $upstream.Run.Path.Value) { if (-not (Test-Path -LiteralPath $path)) { throw "Missing upstream test file: $path" } }
        $upstream.Run.PassThru = $true
        $upstream.TestResult.Enabled = $true
        $upstream.TestResult.OutputFormat = 'NUnitXml'
        $upstream.TestResult.OutputPath = "$Directory/upstream.xml"
        $status.Upstream = Assert-LocalBoxAutomationTests (Invoke-Pester -Configuration $upstream)
        Invoke-LocalBoxAz @('aksarc', 'get-credentials', '--subscription', $Configuration.SubscriptionId,
            '--resource-group', $Configuration.ResourceGroupName, '--name', 'localbox-aks', '--admin',
            '--file', "$Directory/aks.kubeconfig", '--overwrite-existing') -NoOutput
        Invoke-LocalBoxAutomationRoutedHealth -ResourceRoot $ResourceRoot -InputPath $InputPath -ManifestPath $ManifestPath `
            -Kubeconfig "$Directory/aks.kubeconfig" -RecoverMetalLb
        $health = Get-Content -LiteralPath "$Directory/health.json" -Raw | ConvertFrom-Json -AsHashtable
        if (-not $health.FullReadiness) { throw 'Sovereign Cloud tests did not establish full infrastructure health.' }
        $status.Sovereign = @{ Passed = $health.Passed; Failed = $health.Failed; Skipped = $health.Skipped; NotRun = $health.NotRun }
        $status.State = 'Succeeded'
        $status.Phase = 'Complete'
    }
    catch {
        $status.State = 'Failed'
        $status.Error = $_.Exception.Message
        throw
    }
    finally {
        try {
            if ($transcribing) { Stop-Transcript | Out-Null }
            if ($locked) {
                $status.CompletedAt = [datetime]::UtcNow.ToString('o')
                $status | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath "$Directory/status.json"
                if ($azureReady) {
                    try { Send-LocalBoxAutomationFiles $Configuration $Directory }
                    catch {
                        if ($status.Error) { throw "$($status.Error) Diagnostic upload also failed: $($_.Exception.Message)" }
                        throw
                    }
                }
                else { Write-Warning "Guest Azure authentication was not established. Diagnostics remain in $Directory and Run Command instanceView." }
            }
        }
        finally {
            $env:AZURE_CONFIG_DIR = $previousConfig
            $env:AZURE_EXTENSION_DIR = $previousExtensions
            $env:PATH = $previousPath
            if ($locked) {
                foreach ($path in @("$Directory/aks.kubeconfig", "$Directory/.azure")) {
                    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction Stop }
                }
                $lock.ReleaseMutex()
            }
            $lock.Dispose()
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $ErrorActionPreference = 'Stop'
    if (-not $IsWindows) { throw 'Hosted guest automation requires Windows LocalBox-Client.' }
    $requestedManifestPath = $ManifestPath
    . "$PSScriptRoot/prepare-localbox.ps1"
    . "$PSScriptRoot/test-sovereign-cloud.ps1"
    $automation = Get-Content -LiteralPath $ParametersPath -Raw | ConvertFrom-Json -AsHashtable
    $directory = Split-Path -Parent $ParametersPath
    if ($HealthOnly) {
        Initialize-LocalBoxAutomationEnvironment
        Invoke-LocalBoxAutomationHealth -Configuration $automation -Directory $directory -ResourceRoot $PSScriptRoot -ManifestPath $requestedManifestPath
    }
    else {
        Invoke-LocalBoxGuestAutomation -Configuration $automation -Directory $directory -ResourceRoot $PSScriptRoot -InputPath $ParametersPath -ManifestPath $requestedManifestPath
    }
}
