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

Describe 'Nested ARM preflight failures (live 949 shape)' {
    BeforeAll {
        if (-not (Get-Command Invoke-AzRestMethod -ErrorAction SilentlyContinue)) { function Invoke-AzRestMethod { [CmdletBinding()] param($Path, $Method) } }
    }
    BeforeEach {
        Mock Update-MhhToken {}
        Mock Write-Warning {}
        Mock Get-AzContext { @{ Subscription = @{ Id = 'test' } } }
        Mock Get-AzResourceGroupDeployment { @{ ProvisioningState = 'Failed' } }
        Mock Invoke-AzRestMethod { @{ StatusCode = 404; Content = '' } }
        $preflight = @{
            status = 'Failed'
            error = @{
                code = 'InvalidTemplateDeployment'
                message = "The template deployment 'hostVmDeployment' is not valid according to the validation procedure. See inner errors for details."
                details = @(@{ code = 'SkuNotAvailable'
                    message = "The requested VM size for resource 'Following SKUs have failed for Capacity Restrictions: Standard_E32s_v5' is currently not available in location 'SpainCentral'." })
            }
        }
        $hostTarget = '/subscriptions/test/resourceGroups/shared/providers/Microsoft.Resources/deployments/hostVmDeployment'
    }
    It 'surfaces the innermost capacity error for a <Shape> operation with a <Encoding> statusMessage' -TestCases @(
        @{ Shape = 'flat'; Encoding = 'string' }; @{ Shape = 'flat'; Encoding = 'object' }
        @{ Shape = 'nested'; Encoding = 'string' }; @{ Shape = 'nested'; Encoding = 'object' }
    ) {
        param($Shape, $Encoding)
        $status = if ($Encoding -eq 'string') { $preflight | ConvertTo-Json -Depth 10 } else { $preflight }
        $operation = if ($Shape -eq 'flat') {
            [pscustomobject]@{ ProvisioningState = 'Failed'; StatusMessage = $status; TargetResource = $hostTarget }
        } else {
            @{ Properties = @{ ProvisioningState = 'Failed'; StatusMessage = $status
                TargetResource = @{ Id = $hostTarget; ResourceType = 'Microsoft.Resources/deployments'; ResourceName = 'hostVmDeployment' } } }
        }
        Mock Get-AzResourceGroupDeploymentOperation { $operation } -ParameterFilter { $DeploymentName -eq 'localbox-20261227-212758' }
        Mock Get-AzResourceGroupDeploymentOperation {} -ParameterFilter { $DeploymentName -eq 'hostVmDeployment' }
        $caught = $null
        try { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-20261227-212758' }
        catch { $caught = $_ }
        $caught.Exception.Message | Should -BeLike '*[[]SkuNotAvailable] The requested VM size*Standard_E32s_v5*SpainCentral*'
        $caught.Exception.Message | Should -Not -Match 'UnknownDeploymentFailure'
        Test-LocalBoxCapacityFailure $caught | Should -BeTrue
        Test-LocalBoxHostBootstrapFailure $caught | Should -BeFalse
    }
    It 'reads the raw ARM operations when the cmdlet returns no failed operation' {
        Mock Get-AzResourceGroupDeploymentOperation { [pscustomobject]@{ ProvisioningState = 'Succeeded' } }
        Mock Invoke-AzRestMethod {
            @{ StatusCode = 200; Content = (@{ value = @(@{ properties = @{ provisioningState = 'Failed'; statusMessage = $preflight
                targetResource = @{ id = $hostTarget; resourceType = 'Microsoft.Resources/deployments'; resourceName = 'hostVmDeployment' } } }) } | ConvertTo-Json -Depth 12) }
        } -ParameterFilter { $Path -like '*/deployments/localbox-test/operations*' }
        $caught = $null
        try { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' }
        catch { $caught = $_ }
        $caught.Exception.Message | Should -BeLike '*[[]SkuNotAvailable]*'
        Test-LocalBoxCapacityFailure $caught | Should -BeTrue
    }
    It 'classifies <Code> found only in deeply nested details as capacity' -TestCases @(
        @{ Code = 'OverconstrainedAllocationRequest'; Message = 'Allocation failed.' }
        @{ Code = 'AllocationFailed'; Message = 'Allocation failed.' }
        @{ Code = 'ZonalAllocationFailed'; Message = 'Zonal allocation failed.' }
        @{ Code = 'QuotaExceeded'; Message = 'Quota exceeded.' }
        @{ Code = 'OperationNotAllowed'; Message = 'Operation could not be completed as it results in exceeding approved standardESv5Family Cores quota.' }
    ) {
        param($Code, $Message)
        $status = @{ error = @{ code = 'DeploymentFailed'; details = @(@{ code = 'InvalidTemplateDeployment'; details = @(@{ code = $Code; message = $Message }) }) } } | ConvertTo-Json -Depth 10
        Mock Get-AzResourceGroupDeploymentOperation { [pscustomobject]@{ ProvisioningState = 'Failed'; StatusMessage = $status } }
        $caught = $null
        try { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' }
        catch { $caught = $_ }
        $caught.Exception.Message | Should -BeLike "*[[]$Code]*"
        Test-LocalBoxCapacityFailure $caught | Should -BeTrue
    }
}

Describe 'Cleanup of a LocalBox group left by a capacity failure' {
    BeforeAll {
        function Get-AzResource { [CmdletBinding()] param($ResourceGroupName) }
        function Get-AzResourceGroup { [CmdletBinding()] param() }
        function Remove-AzResourceGroup { [CmdletBinding()] param($Name, [switch]$Force) }
    }
    BeforeEach {
        $group = @{ Exists = $true }
        Mock Update-MhhToken {}
        Mock Write-Warning {}
        Mock Start-Sleep {}
        Mock Get-AzResourceGroup { if ($group.Exists) { @{ ResourceGroupName = 'shared' } } }
        Mock Get-AzResource {
            @{ Name = 'LocalBox-VNet'; ResourceType = 'Microsoft.Network/virtualNetworks' }
            @{ Name = 'LocalBox-Bastion'; ResourceType = 'Microsoft.Network/bastionHosts' }
            @{ Name = 'localboxstaging'; ResourceType = 'Microsoft.Storage/storageAccounts' }
        }
        Mock Get-AzResourceGroupDeployment { @{ DeploymentName = 'localbox-test'; ProvisioningState = 'Failed' } }
        Mock Remove-AzResourceGroup { $group.Exists = $false }
    }
    It 'deletes a group that holds only networking and staging resources' {
        Remove-LocalBoxEmptyHostGroup -ResourceGroupName 'shared' | Should -BeTrue
        Should -Invoke Remove-AzResourceGroup -Times 1 -Exactly -ParameterFilter { $Name -eq 'shared' -and $Force }
    }
    It 'keeps the group when it contains <Type>' -TestCases @(
        @{ Type = 'Microsoft.Compute/virtualMachines' }; @{ Type = 'Microsoft.HybridCompute/machines' }
        @{ Type = 'Microsoft.AzureStackHCI/clusters' }; @{ Type = 'Microsoft.ResourceConnector/appliances' }
    ) {
        param($Type)
        Mock Get-AzResource { @{ Name = 'LocalBox-VNet'; ResourceType = 'Microsoft.Network/virtualNetworks' }; @{ Name = 'x'; ResourceType = $Type } }
        Remove-LocalBoxEmptyHostGroup -ResourceGroupName 'shared' | Should -BeFalse
        Should -Invoke Remove-AzResourceGroup -Times 0
    }
    It 'keeps the group while a deployment is still running' {
        Mock Get-AzResourceGroupDeployment { @{ DeploymentName = 'localbox-test'; ProvisioningState = 'Running' } }
        Remove-LocalBoxEmptyHostGroup -ResourceGroupName 'shared' | Should -BeFalse
        Should -Invoke Remove-AzResourceGroup -Times 0
    }
    It 'does nothing when the group does not exist' {
        $group.Exists = $false
        Remove-LocalBoxEmptyHostGroup -ResourceGroupName 'shared' | Should -BeFalse
        Should -Invoke Get-AzResource -Times 0
    }
}
