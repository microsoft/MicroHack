BeforeAll {
    . "$PSScriptRoot/../../labautomation/localbox-credentials.ps1"
    . "$PSScriptRoot/../../labautomation/localbox-automation.ps1"
    function Update-MhhToken {}
    function Get-AzContext { [CmdletBinding()] param() }
    function Get-AzResourceGroupDeployment { [CmdletBinding()] param($ResourceGroupName, $Name) }
    function Get-AzResourceGroupDeploymentOperation { [CmdletBinding()] param($ResourceGroupName, $DeploymentName) }
}

Describe 'LocalBox asynchronous ARM failures' {
    BeforeEach {
        Mock Update-MhhToken {}
        Mock Get-AzContext { @{ Subscription = @{ Id = 'test' } } }
        Mock Get-AzResourceGroupDeployment { @{ ProvisioningState = 'Failed' } }
        $state = @{
            Message = 'VM size Standard_E32s_v6 has Capacity Restrictions in SpainCentral'
            Codes = @('SkuNotAvailable')
            Serialize = $false
        }
        Mock Get-AzResourceGroupDeploymentOperation {
            $status = @{ error = @{ code = 'InvalidTemplateDeployment'; details = @(
                foreach ($code in $state.Codes) { @{ code = $code; message = $state.Message } }
            ) } }
            if ($state.Serialize) { $status = $status | ConvertTo-Json -Depth 10 }
            @{ Properties = @{ ProvisioningState = 'Failed'; StatusMessage = $status } }
        }
    }
    It 'reports nested capacity details and classifies both object and JSON-string status messages' -TestCases @(
        @{ Serialize = $false }; @{ Serialize = $true }
    ) {
        param($Serialize)
        $state.Serialize = $Serialize
        $caught = $null
        try { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' }
        catch { $caught = $_ }
        $caught | Should -Not -BeNullOrEmpty
        $caught.Exception.Message | Should -BeLike '*ended as Failed*[SkuNotAvailable]*Standard_E32s_v6*SpainCentral*'
        Test-LocalBoxCapacityFailure $caught | Should -BeTrue
    }
    It 'does not retry mixed policy, unknown or authorization failures' -TestCases @(
        @{ Code = 'RequestDisallowedByPolicy' }
        @{ Code = 'AuthorizationFailed' }
        @{ Code = 'OperationNotAllowed' }
        @{ Code = '' }
    ) {
        param($Code)
        $state.Codes = @('SkuNotAvailable', $Code)
        $caught = $null
        try { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' }
        catch { $caught = $_ }
        Test-LocalBoxCapacityFailure $caught | Should -BeFalse
    }
    It 'fails closed on unavailable diagnostics and reports the read error' {
        Mock Get-AzResourceGroupDeploymentOperation { throw 'AuthorizationFailed reading operations' }
        $caught = $null
        try { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' }
        catch { $caught = $_ }
        $caught.Exception.Message | Should -BeLike '*Could not retrieve*AuthorizationFailed*'
        Test-LocalBoxCapacityFailure $caught | Should -BeFalse
    }
    It 'never retries canceled deployments' {
        Mock Get-AzResourceGroupDeployment { @{ ProvisioningState = 'Canceled' } }
        $caught = $null
        try { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' }
        catch { $caught = $_ }
        Test-LocalBoxCapacityFailure $caught | Should -BeFalse
        Should -Invoke Get-AzResourceGroupDeploymentOperation -Times 0
    }
    It 'follows a same-group nested deployment when the parent only reports a wrapper error' {
        Mock Get-AzResourceGroupDeploymentOperation {
            @{ Properties = @{
                ProvisioningState = 'Failed'
                StatusMessage = @{ error = @{ code = 'DeploymentFailed'; message = 'See operations' } }
                TargetResource = @{
                    ResourceType = 'Microsoft.Resources/deployments'; ResourceName = 'hostVmDeployment'
                    Id = '/subscriptions/test/resourceGroups/shared/providers/Microsoft.Resources/deployments/hostVmDeployment'
                }
            } }
        } -ParameterFilter { $DeploymentName -eq 'localbox-test' }
        $caught = $null
        try { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' }
        catch { $caught = $_ }
        Test-LocalBoxCapacityFailure $caught | Should -BeTrue
        Should -Invoke Get-AzResourceGroupDeploymentOperation -Times 1 -Exactly -ParameterFilter { $DeploymentName -eq 'hostVmDeployment' }
    }
    It 'redacts sensitive values from deployment error messages' {
        $state.Message = 'Capacity unavailable. password=private-fixture-value https://example.invalid/?sig=private-signature'
        $caught = $null
        try { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' }
        catch { $caught = $_ }
        $caught.Exception.Message | Should -Not -Match 'private-fixture-value|private-signature'
    }
    It 'fails closed on empty or malformed operation diagnostics' -TestCases @(
        @{ Malformed = $false }; @{ Malformed = $true }
    ) {
        param($Malformed)
        Mock Get-AzResourceGroupDeploymentOperation {
            if ($Malformed) { @{ Properties = @{ ProvisioningState = 'Failed'; StatusMessage = 'not-json' } } }
        }
        $caught = $null
        try { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' }
        catch { $caught = $_ }
        $caught | Should -Not -BeNullOrEmpty
        Test-LocalBoxCapacityFailure $caught | Should -BeFalse
    }
    It 'bounds nested deployment traversal and does not infer a capacity failure' {
        Mock Get-AzResourceGroupDeploymentOperation {
            @{ Properties = @{
                ProvisioningState = 'Failed'
                StatusMessage = @{ error = @{ code = 'DeploymentFailed' } }
                TargetResource = @{
                    ResourceType = 'Microsoft.Resources/deployments'; ResourceName = 'loop'
                    Id = '/subscriptions/test/resourceGroups/shared/providers/Microsoft.Resources/deployments/loop'
                }
            } }
        }
        $caught = $null
        try { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' }
        catch { $caught = $_ }
        Test-LocalBoxCapacityFailure $caught | Should -BeFalse
        Should -Invoke Get-AzResourceGroupDeploymentOperation -Times 6 -Exactly
    }
    It 'does not follow a nested target outside the original subscription or group' -TestCases @(
        @{ Target = '/subscriptions/other/resourceGroups/shared/providers/Microsoft.Resources/deployments/host' }
        @{ Target = '/subscriptions/test/resourceGroups/other/providers/Microsoft.Resources/deployments/host' }
    ) {
        param($Target)
        Mock Get-AzResourceGroupDeploymentOperation {
            @{ Properties = @{
                ProvisioningState = 'Failed'; StatusMessage = @{ error = @{ code = 'DeploymentFailed' } }
                TargetResource = @{ ResourceType = 'Microsoft.Resources/deployments'; ResourceName = 'host'; Id = $Target }
            } }
        }
        $caught = $null
        try { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' }
        catch { $caught = $_ }
        Test-LocalBoxCapacityFailure $caught | Should -BeFalse
        Should -Invoke Get-AzResourceGroupDeploymentOperation -Times 1 -Exactly
    }
    It 'does not treat an authorization failure mentioning a capacity error as retryable' {
        $caught = $null
        try { throw 'AuthorizationFailed while looking up SkuNotAvailable' }
        catch { $caught = $_ }
        Test-LocalBoxCapacityFailure $caught | Should -BeFalse
    }
}

Describe 'LocalBox host bootstrap failure detail and recovery' {
    BeforeAll {
        function Invoke-AzRestMethod { [CmdletBinding()] param($Path, $Method) }
        function Get-AzResource { [CmdletBinding()] param($ResourceGroupName) }
        function Get-AzResourceGroup { [CmdletBinding()] param() }
        function Remove-AzResourceGroup { [CmdletBinding()] param($Name, [switch]$Force) }
    }
    BeforeEach {
        Mock Update-MhhToken {}
        Mock Write-Warning {}
        Mock Start-Sleep {}
        Mock Get-AzContext { @{ Subscription = @{ Id = 'test' } } }
        Mock Get-AzResourceGroupDeployment { @{ ProvisioningState = 'Failed' } }
        Mock Get-AzResourceGroupDeploymentOperation {}
        $extensions = @{ value = @(
            @{ name = 'Bootstrap'; properties = @{ provisioningState = 'Failed'; instanceView = @{
                statuses = @(@{ code = 'ProvisioningState/failed/1'; level = 'Error'
                    message = "Install-PSResource : Response returned status code package: Not Found. password=fixture-secret" })
            } } }
            @{ name = 'AzureMonitorWindowsAgent'; properties = @{ provisioningState = 'Succeeded'; instanceView = @{
                statuses = @(@{ code = 'ProvisioningState/succeeded'; level = 'Info'; message = 'Enable succeeded' })
            } } }
        ) }
        Mock Invoke-AzRestMethod {
            if ($Path -like '*/extensions?*') { return @{ StatusCode = 200; Content = ($extensions | ConvertTo-Json -Depth 10) } }
            @{ StatusCode = 200; Content = (@{ location = 'spaincentral'; properties = @{ hardwareProfile = @{ vmSize = 'Standard_E32s_v6' } } } | ConvertTo-Json -Depth 5) }
        }
        Mock Get-AzResource { @(@{ Name = 'LocalBox-Client'; ResourceType = 'Microsoft.Compute/virtualMachines' }, @{ Name = 'LocalBox-VNet'; ResourceType = 'Microsoft.Network/virtualNetworks' }) }
        Mock Get-AzResourceGroup {}
        Mock Remove-AzResourceGroup {}
    }
    It 'replaces UnknownDeploymentFailure with the host extension instance view message' {
        $caught = $null
        try { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' }
        catch { $caught = $_ }
        $caught.Exception.Message | Should -BeLike "*ended as Failed*[[]VMExtensionFailed] Host VM extension 'Bootstrap' failed: Install-PSResource : Response returned status code package: Not Found*"
        $caught.Exception.Message | Should -Not -Match 'UnknownDeploymentFailure|fixture-secret|AzureMonitorWindowsAgent'
        Test-LocalBoxHostBootstrapFailure $caught | Should -BeTrue
        Test-LocalBoxCapacityFailure $caught | Should -BeFalse
    }
    It 'does not classify a capacity failure as a bootstrap failure' {
        Mock Get-AzResourceGroupDeploymentOperation {
            @{ Properties = @{ ProvisioningState = 'Failed'; StatusMessage = @{ error = @{ code = 'SkuNotAvailable'; message = 'capacity' } } } }
        }
        $caught = $null
        try { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' }
        catch { $caught = $_ }
        Test-LocalBoxHostBootstrapFailure $caught | Should -BeFalse
        Test-LocalBoxCapacityFailure $caught | Should -BeTrue
        Should -Invoke Invoke-AzRestMethod -Times 0
    }
    It 'deletes the resource group and returns the existing region and size when registration never started' {
        $plan = Invoke-LocalBoxHostRecovery -ResourceGroupName 'shared' -FailureMessage 'Install-PSResource failed'
        $plan.Location | Should -Be 'spaincentral'
        $plan.VmSize | Should -Be 'Standard_E32s_v6'
        Should -Invoke Remove-AzResourceGroup -Times 1 -Exactly -ParameterFilter { $Name -eq 'shared' -and $Force }
    }
    It 'refuses automatic recovery once Azure Local registration has started (<Blocker>)' -TestCases @(
        @{ Blocker = 'Microsoft.HybridCompute/machines' }; @{ Blocker = 'Microsoft.AzureStackHCI/clusters' }; @{ Blocker = 'localcluster-validate' }
    ) {
        param($Blocker)
        if ($Blocker -like 'localcluster-*') {
            Mock Get-AzResourceGroupDeployment { @(@{ DeploymentName = 'localbox-test'; ProvisioningState = 'Failed' }, @{ DeploymentName = $Blocker; ProvisioningState = 'Running' }) }
        }
        else {
            Mock Get-AzResource { @(@{ Name = 'LocalBox-Client'; ResourceType = 'Microsoft.Compute/virtualMachines' }, @{ Name = 'AzLHOST1'; ResourceType = $Blocker }) }
        }
        { Invoke-LocalBoxHostRecovery -ResourceGroupName 'shared' -FailureMessage 'Install-PSResource failed' } |
            Should -Throw '*Install-PSResource failed*Automatic recovery was not attempted*'
        Should -Invoke Remove-AzResourceGroup -Times 0
    }
}
