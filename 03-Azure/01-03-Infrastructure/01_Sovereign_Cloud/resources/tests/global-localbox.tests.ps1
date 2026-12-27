BeforeAll {
    $root = (Resolve-Path "$PSScriptRoot/../..").Path
    $fixture = Join-Path $TestDrive 'lab'
    New-Item -ItemType Directory -Path $fixture | Out-Null
    foreach ($name in @('global-event-deploy.ps1', 'shared-deploy-lab.ps1', 'lab-defaults.json')) {
        Copy-Item "$root/labautomation/$name" $fixture
    }
    foreach ($name in @('quota-helpers.ps1', 'shared-platform.ps1', 'localbox-credentials.ps1', 'localbox-automation.ps1', 'hosted-tag-policy.ps1', 'hosted-defender.ps1')) {
        Set-Content "$fixture/$name" ''
    }
    Set-Content "$fixture/resource-providers.ps1" 'Register-TestProviders'
    @'
param($SubscriptionId, $ResourceGroupName, $Location, $VmSize, $AzureLocalResourceProviderObjectId, $AzureLocalInstanceLocation, [switch]$UseConsoleCredentials, [switch]$NoWait)
Submit-TestLocalBox @PSBoundParameters
'@ | Set-Content "$fixture/deploy-localbox.ps1"
    function Update-MhhToken {}
    function Get-AzContext {}
    function Get-LocalBoxConsoleGroupCredential {}
    function Register-TestProviders {}
    function Initialize-MhhHostedTagPolicy { param($SubscriptionId, $Location) }
    function Initialize-MhhHostedDefender { param($SubscriptionId) }
    function Get-AzResourceGroup { param($Name) }
    function Get-AzResourceGroupDeployment { param($ResourceGroupName) }
    function Get-AzResource { param($ResourceGroupName, $ResourceType) }
    function Update-AzTag { param($ResourceId, $Operation, $Tag) }
    function Get-AzResourceProvider { param($ProviderNamespace) }
    function Get-AzRoleAssignment { param($ObjectId, $RoleDefinitionName, $RoleDefinitionId, $Scope) }
    function New-AzRoleAssignment { param($ObjectId, $RoleDefinitionName, $Scope) }
    function Wait-LocalBoxDeployment { param($ResourceGroupName, $DeploymentName) }
    function Start-LocalBoxHostedAutomation { param($SubscriptionId, $ResourceGroupName, $AksAdminGroupObjectId, $Package) }
    function New-LocalBoxAutomationPackage {}
    function Invoke-MhhSharedPlatform { param($SubscriptionId, $PreferredLocation, $ParticipantObjectIds) }
    function Submit-TestLocalBox {
        param($SubscriptionId, $ResourceGroupName, $Location, $VmSize, $AzureLocalResourceProviderObjectId, $AzureLocalInstanceLocation, [switch]$UseConsoleCredentials, [switch]$NoWait)
    }
    function az {}
    . "$root/labautomation/quota-helpers.ps1"
    function Get-AzComputeResourceSku { param($Location) }
    function Get-AzVMUsage { param($Location) }
    function Get-MhhStableHash { param($Value, $Length) '123456781234567812345678' }
    . "$root/labautomation/localbox-credentials.ps1"
    . "$root/labautomation/localbox-automation.ps1"
}

Describe 'Global LocalBox Console contract' {
    It 'uses the exact supported global parameter contract and opt-in threshold' {
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile("$fixture/global-event-deploy.ps1", [ref]$null, [ref]$errors)
        $errors.Count | Should -Be 0
        $parameters = $ast.ParamBlock.Parameters
        @($parameters.Name.VariablePath.UserPath) -join ',' | Should -Be 'SubscriptionId,PreferredLocation,AllowedEntraUserIds'
        $command = Get-Command "$fixture/global-event-deploy.ps1"
        $command.Parameters.SubscriptionId.ParameterType | Should -Be ([string])
        $command.Parameters.PreferredLocation.ParameterType | Should -Be ([string[]])
        $command.Parameters.AllowedEntraUserIds.ParameterType | Should -Be ([string[]])
        foreach ($name in @('SubscriptionId', 'PreferredLocation')) {
            ($command.Parameters[$name].Attributes | Where-Object { $_ -is [Management.Automation.ParameterAttribute] }).Mandatory | Should -BeTrue
        }
        ($command.Parameters.AllowedEntraUserIds.Attributes | Where-Object { $_ -is [Management.Automation.ParameterAttribute] }).Mandatory | Should -BeFalse
        $parameters[1].DefaultValue.Extent.Text | Should -Be '@()'
        $parameters[2].DefaultValue.Extent.Text | Should -Be '@()'
        $defaults = Get-Content "$fixture/lab-defaults.json" -Raw
        $defaults | Test-Json -SchemaFile "$root/../../../lab-defaults-schema.json" | Should -BeTrue
        $config = $defaults | ConvertFrom-Json
        $config.estimatedGlobalDeploymentDailyCostsUsd | Should -BeGreaterThan 5
        $config.estimatedGlobalDeploymentDailyCostsUsd | Should -Be 200
        $config.estimatedSharedDeploymentDailyCostsUsd | Should -Be 0
    }
}

Describe 'Event-wide LocalBox orchestration' {
    BeforeEach {
        $state = @{
            Subscription = '10000000-0000-0000-0000-000000000001'
            Events = [Collections.Generic.List[string]]::new()
            Assignments = [Collections.Generic.List[object]]::new()
        }
        $users = @('20000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000002')
        $scope = "/subscriptions/$($state.Subscription)/resourceGroups/rg-localbox-shared"
        Mock Update-MhhToken {}
        Mock Get-AzContext { @{ Subscription = @{ Id = $state.Subscription } } }
        Mock Get-LocalBoxConsoleGroupCredential { @{ HackboxCredential = @{ name = 'Lab Group ObjectId'; value = '30000000-0000-0000-0000-000000000001' } } }
        Mock New-LocalBoxAutomationPackage { $state.Events.Add('package'); @{ Hash = 'validated'; Archive = 'package' } }
        Mock Register-TestProviders { $state.Events.Add('providers') }
        Mock Initialize-MhhHostedTagPolicy { $state.Events.Add("tags:$SubscriptionId") }
        Mock Initialize-MhhHostedDefender { $state.Events.Add("defender:$SubscriptionId") }
        Mock Get-AzResourceGroup {}
        Mock Get-AzResourceGroupDeployment { @{ DeploymentName = 'localbox-existing'; ProvisioningState = 'Succeeded'; Timestamp = Get-Date } }
        Mock Get-AzResource {}
        Mock Update-AzTag {}
        Mock Get-AzResourceProvider { @{ RegistrationState = 'Registered' } }
        Mock Get-AzRoleAssignment {}
        Mock New-AzRoleAssignment { $state.Assignments.Add(@{ User = $ObjectId; Role = $RoleDefinitionName; Scope = $Scope }) }
        Mock Wait-LocalBoxDeployment { $state.Events.Add('wait') }
        Mock Start-LocalBoxHostedAutomation { $state.Events.Add('automation'); @{ State = 'Running'; RunId = 'run-1'; Attempt = 1; ResultsUri = 'https://private/results/run-1'; StatusUri = 'https://private/results/run-1/status.json'; CommandName = 'sovereign-localbox-prepare' } }
        Mock Submit-TestLocalBox {
            $state.Events.Add("deploy:$SubscriptionId")
            @{ DeploymentName = 'localbox-new'; ProvisioningState = 'Submitted' }
        }
        Mock az { $global:LASTEXITCODE = 0; '40000000-0000-0000-0000-000000000001' }
        Mock Start-Sleep {}
        Mock Get-AzComputeResourceSku { @(@{ ResourceType = 'virtualMachines'; Name = 'Standard_DC2as_v5'; Restrictions = @() }, @{ ResourceType = 'virtualMachines'; Name = 'Standard_D4s_v5'; Restrictions = @() }) }
        Mock Get-AzVMUsage {
            foreach ($name in @('standardDCasv5Family', 'StandardDSv5Family', 'cores')) {
                @{ Name = @{ Value = $name }; CurrentValue = 36; Limit = 200 }
            }
        }
        Mock Invoke-MhhSharedPlatform {
            $state.Events.Add('shared-platform')
            [pscustomobject]@{ ClusterName = 'aks-sovereign-shared-12345678'; ResourceGroupId = "/subscriptions/$($state.Subscription)/resourceGroups/rg-sovereign-shared"; Location = 'spaincentral'; ReadyLabs = 2; TotalLabs = 2; ConfidentialSize = 'Standard_DC8as_v6' }
        }
        Mock Request-MhhComputeQuota { throw 'Unexpected quota request' }
        Mock Remove-LocalBoxEmptyHostGroup { $false }
        Mock Get-LocalBoxHostFailureReport { [pscustomobject]@{ Message = 'not a capacity failure'; Bootstrap = $false; Capacity = $false } }
    }
    It 'deploys once for an event and gives users from every subscription the same discovery scope' {
        $result = @(& "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation spaincentral -AllowedEntraUserIds ($users + $users[0]))
        Should -Invoke Submit-TestLocalBox -Times 1 -Exactly -ParameterFilter {
            $SubscriptionId -eq $state.Subscription -and $ResourceGroupName -eq 'rg-localbox-shared' -and
            $AzureLocalInstanceLocation -eq 'australiaeast' -and $UseConsoleCredentials -and $NoWait
        }
        $state.Events -join ',' | Should -Be "package,providers,tags:$($state.Subscription),defender:$($state.Subscription),shared-platform,deploy:$($state.Subscription),wait,automation"
        Should -Invoke Invoke-MhhSharedPlatform -Times 1 -Exactly -ParameterFilter { @($ParticipantObjectIds).Count -eq 2 -and $SubscriptionId -eq $state.Subscription }
        ($result.HackboxCredential | Where-Object name -eq 'Shared AKS Cluster').value | Should -Be 'aks-sovereign-shared-12345678'
        ($result.HackboxCredential | Where-Object name -eq 'Shared AKS Resource Group ID').value | Should -Be "/subscriptions/$($state.Subscription)/resourceGroups/rg-sovereign-shared"
        ($result.HackboxCredential | Where-Object name -eq 'Shared AKS Status').value | Should -Be 'Ready for 2 of 2 participants'
        Should -Invoke Start-LocalBoxHostedAutomation -Times 1 -Exactly -ParameterFilter {
            $SubscriptionId -eq $state.Subscription -and $ResourceGroupName -eq 'rg-localbox-shared' -and
            $AksAdminGroupObjectId -eq '30000000-0000-0000-0000-000000000001' -and $Package.Hash -eq 'validated'
        }
        $state.Assignments.Count | Should -Be 6
        foreach ($user in $users) {
            @($state.Assignments | Where-Object { $_.User -eq $user -and $_.Scope -eq $scope -and $_.Role -in @('Reader', 'Azure Stack HCI VM Contributor') }).Count | Should -Be 2
            @($state.Assignments | Where-Object { $_.User -eq $user -and $_.Scope -eq "/subscriptions/$($state.Subscription)" -and $_.Role -eq 'Security Reader' }).Count | Should -Be 1
        }
        ($result.HackboxCredential | Where-Object name -eq 'Shared LocalBox Subscription ID').value | Should -Be $state.Subscription
        ($result.HackboxCredential | Where-Object name -eq 'Shared LocalBox Resource Group ID').value | Should -Be $scope
        $result | ConvertTo-Json -Depth 10 | Should -Not -Match 'password|arcdemo'
        Should -Invoke Request-MhhComputeQuota -Times 0
        foreach ($subscription in @($state.Subscription, '10000000-0000-0000-0000-000000000002')) {
            $state.Subscription = $subscription
            & "$fixture/shared-deploy-lab.ps1" -SubscriptionId $subscription -PreferredLocation spaincentral -AllowedEntraUserIds @($users[0])
        }
        Should -Invoke Submit-TestLocalBox -Times 1 -Exactly
        Should -Invoke Invoke-MhhSharedPlatform -Times 1 -Exactly
        Should -Invoke Initialize-MhhHostedDefender -Times 3 -Exactly
        Should -Invoke Initialize-MhhHostedTagPolicy -Times 3 -Exactly
    }
    It 'still deploys LocalBox and reports the shared platform as not ready when it fails' {
        Mock Invoke-MhhSharedPlatform { throw 'No candidate region and VM sizes can host the shared platform.' }
        $result = @(& "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation spaincentral -AllowedEntraUserIds $users 3>$null)
        Should -Invoke Submit-TestLocalBox -Times 1 -Exactly
        ($result.HackboxCredential | Where-Object name -eq 'Shared AKS Status').value | Should -Be 'Not ready'
        ($result.HackboxCredential | Where-Object name -eq 'Shared AKS Cluster') | Should -BeNullOrEmpty
        ($result.HackboxCredential | Where-Object name -eq 'Shared LocalBox Resource Group ID').value | Should -Not -BeNullOrEmpty
    }
    It 'reuses running or succeeded deployments and existing grants on rerun' -TestCases @(
        @{ ProvisioningState = 'Running' }; @{ ProvisioningState = 'Succeeded' }
    ) {
        param($ProvisioningState)
        Mock Get-AzResourceGroup { @{ ResourceId = $scope; ResourceGroupName = 'rg-localbox-shared' } }
        Mock Get-AzResourceGroupDeployment { @{ DeploymentName = 'localbox-existing'; ProvisioningState = $ProvisioningState } }
        Mock Get-AzRoleAssignment { @{ RoleAssignmentId = 'existing' } }
        & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation spaincentral -AllowedEntraUserIds $users | Out-Null
        Should -Invoke Submit-TestLocalBox -Times 0
        Should -Invoke New-AzRoleAssignment -Times 0
        Should -Invoke Wait-LocalBoxDeployment -Times 1 -ParameterFilter { $DeploymentName -eq 'localbox-existing' }
    }
    It 'tries the next host region without changing the global subscription' {
        Mock Submit-TestLocalBox { throw 'SkuNotAvailable' } -ParameterFilter { $Location -eq 'spaincentral' }
        & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation @('spaincentral, swedencentral') -AllowedEntraUserIds $users | Out-Null
        Should -Invoke Submit-TestLocalBox -Times 3 -Exactly
        Should -Invoke Submit-TestLocalBox -Times 1 -ParameterFilter { $Location -eq 'swedencentral' -and $SubscriptionId -eq $state.Subscription }
    }
    It 'falls back to v5 after asynchronous capacity failure and only then runs guest automation' {
        Mock Submit-TestLocalBox {
            $state.Events.Add("submit:$VmSize")
            @{ DeploymentName = "localbox-$VmSize"; ProvisioningState = 'Submitted' }
        }
        Mock Wait-LocalBoxDeployment {
            $state.Events.Add("wait:$DeploymentName")
            if ($DeploymentName -eq 'localbox-Standard_E32s_v6') { throw 'SkuNotAvailable' }
        }
        & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation spaincentral -AllowedEntraUserIds $users | Out-Null
        Should -Invoke Submit-TestLocalBox -Times 2 -Exactly
        Should -Invoke Submit-TestLocalBox -Times 1 -Exactly -ParameterFilter { $VmSize -eq 'Standard_E32s_v5' -and $Location -eq 'spaincentral' }
        $state.Events[-1] | Should -Be 'automation'
        Should -Invoke Start-LocalBoxHostedAutomation -Times 1 -Exactly
    }
    It 'does not move partial regional infrastructure even when preferences are reordered' {
        Mock Get-AzResourceGroup { @{ ResourceId = $scope; ResourceGroupName = 'rg-localbox-shared' } }
        Mock Get-AzResourceGroupDeployment { @{ DeploymentName = 'localbox-failed'; ProvisioningState = 'Failed' } }
        Mock Get-AzResource { @{ Name = 'LocalBox-VNet'; ResourceType = 'Microsoft.Network/virtualNetworks'; Location = 'spaincentral' } }
        & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation @('swedencentral', 'spaincentral') -AllowedEntraUserIds $users | Out-Null
        Should -Invoke Submit-TestLocalBox -Times 0 -Exactly -ParameterFilter { $Location -eq 'swedencentral' }
        Should -Invoke Submit-TestLocalBox -Times 1 -Exactly -ParameterFilter { $Location -eq 'spaincentral' }
    }
    It 'fails explicitly when both sizes fail and another region contains incompatible resources' {
        Mock Get-AzResourceGroup { @{ ResourceId = $scope; ResourceGroupName = 'rg-localbox-shared' } }
        Mock Get-AzResourceGroupDeployment { @{ DeploymentName = 'localbox-failed'; ProvisioningState = 'Failed' } }
        Mock Get-AzResource { @{ ResourceType = 'Microsoft.Network/virtualNetworks'; Location = 'spaincentral' } }
        Mock Submit-TestLocalBox { throw 'SkuNotAvailable' }
        { & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation @('spaincentral', 'swedencentral') -AllowedEntraUserIds $users } |
            Should -Throw '*capacity candidates exhausted*No resources were deleted*'
        Should -Invoke Submit-TestLocalBox -Times 2 -Exactly
        Should -Invoke Start-LocalBoxHostedAutomation -Times 0
    }
    It 'rechecks inventory after failure and never changes size when a VM appeared' {
        Mock Get-AzResourceGroup { @{ ResourceId = $scope; ResourceGroupName = 'rg-localbox-shared' } }
        Mock Get-AzResourceGroupDeployment { @{ DeploymentName = 'localbox-failed'; ProvisioningState = 'Failed' } }
        Mock Get-AzResource {
            if ($state.Created) { @{ ResourceType = 'Microsoft.Compute/virtualMachines'; Location = 'spaincentral' } }
        }
        Mock Submit-TestLocalBox { $state.Created = $true; @{ DeploymentName = 'localbox-new'; ProvisioningState = 'Submitted' } }
        Mock Wait-LocalBoxDeployment { throw 'SkuNotAvailable' }
        { & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation spaincentral -AllowedEntraUserIds $users } |
            Should -Throw '*VM already exists*'
        Should -Invoke Submit-TestLocalBox -Times 1 -Exactly
        Should -Invoke Start-LocalBoxHostedAutomation -Times 0
    }
    It 'handles capacity failure while resuming an active deployment without skipping the wait' {
        Mock Get-AzResourceGroup { @{ ResourceId = $scope; ResourceGroupName = 'rg-localbox-shared' } }
        Mock Get-AzResourceGroupDeployment { @{ DeploymentName = 'localbox-existing'; ProvisioningState = 'Running' } }
        Mock Wait-LocalBoxDeployment { if ($DeploymentName -eq 'localbox-existing') { throw 'SkuNotAvailable' } }
        & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation spaincentral -AllowedEntraUserIds $users | Out-Null
        Should -Invoke Wait-LocalBoxDeployment -Times 2 -Exactly
        Should -Invoke Submit-TestLocalBox -Times 1 -Exactly
    }
    It 'does not convert scope discovery errors into an empty resource group' {
        Mock Get-AzResourceGroup { throw 'AuthorizationFailed' }
        { & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation spaincentral -AllowedEntraUserIds $users } |
            Should -Throw '*AuthorizationFailed*'
        Should -Invoke Submit-TestLocalBox -Times 0
    }
    It 'stops without publishing discovery credentials when <Stage> fails' -TestCases @(
        @{ Stage = 'tags' }; @{ Stage = 'defender' }; @{ Stage = 'roles' }; @{ Stage = 'wait' }; @{ Stage = 'deploy' }; @{ Stage = 'graph' }; @{ Stage = 'automation' }; @{ Stage = 'package' }
    ) {
        param($Stage)
        switch ($Stage) {
            'package' { Mock New-LocalBoxAutomationPackage { throw 'Test failure' } }
            'tags' { Mock Initialize-MhhHostedTagPolicy { throw 'Test failure' } }
            'defender' { Mock Initialize-MhhHostedDefender { throw 'Test failure' } }
            'roles' { Mock Get-AzRoleAssignment { throw 'Test failure' } }
            'wait' { Mock Wait-LocalBoxDeployment { throw 'Test failure' } }
            'automation' { Mock Start-LocalBoxHostedAutomation { throw 'Test failure' } }
            'deploy' { Mock Submit-TestLocalBox { throw 'Test failure' } }
            'graph' { Mock az { $global:LASTEXITCODE = 1 } }
        }
        $captured = [Collections.Generic.List[object]]::new()
        { & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation spaincentral -AllowedEntraUserIds $users |
            ForEach-Object { $captured.Add($_) } } | Should -Throw
        $captured.Count | Should -Be 0
        if ($Stage -in @('tags', 'defender', 'graph', 'package')) { Should -Invoke Submit-TestLocalBox -Times 0 }
        if ($Stage -eq 'package') {
            Should -Invoke Register-TestProviders -Times 0
            Should -Invoke Initialize-MhhHostedTagPolicy -Times 0
            Should -Invoke Initialize-MhhHostedDefender -Times 0
        }
    }
    It 'rejects the wrong subscription context before mutating resources' -TestCases @(
        @{ Hook = 'global-event-deploy.ps1' }; @{ Hook = 'shared-deploy-lab.ps1' }
    ) {
        param($Hook)
        { & "$fixture/$Hook" -SubscriptionId 'wrong-subscription' -PreferredLocation spaincentral -AllowedEntraUserIds $users } | Should -Throw '*context must target*'
        Should -Invoke Register-TestProviders -Times 0
        Should -Invoke Submit-TestLocalBox -Times 0
    }
    It 'returns after the host deploys and hands LocalBox preparation to the Client without waiting for it' {
        $result = @(& "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation spaincentral -AllowedEntraUserIds $users)
        $state.Events -join ',' | Should -BeLike '*deploy:*,wait,automation'
        Should -Invoke Start-LocalBoxHostedAutomation -Times 1 -Exactly
        Should -Invoke Wait-LocalBoxDeployment -Times 1 -Exactly
        ($result.HackboxCredential | Where-Object name -eq 'Shared LocalBox Status').value | Should -Be 'Preparing'
        ($result.HackboxCredential | Where-Object name -eq 'Shared LocalBox Status').note | Should -BeLike '*Challenges 1 to 5 and 7*'
        $check = $result.HackboxCredential | Where-Object name -eq 'Shared LocalBox Readiness Check'
        $check.value | Should -BeLike "az vm run-command show --subscription $($state.Subscription) --resource-group rg-localbox-shared --vm-name LocalBox-Client --run-command-name sovereign-localbox-prepare*executionState*"
        ($result.HackboxCredential | Where-Object name -eq 'Shared LocalBox Results').value | Should -Be 'https://private/results/run-1/status.json'
        $result | ConvertTo-Json -Depth 10 | Should -Not -Match '[\u2013\u2014]'
    }
    It 'publishes Ready when an earlier pipeline run already succeeded' {
        Mock Start-LocalBoxHostedAutomation { @{ State = 'Ready'; RunId = 'run-1'; Attempt = 1; ResultsUri = 'https://private/results/run-1'; StatusUri = 'https://private/results/run-1/status.json'; CommandName = 'sovereign-localbox-prepare' } }
        $result = @(& "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation spaincentral -AllowedEntraUserIds $users)
        ($result.HackboxCredential | Where-Object name -eq 'Shared LocalBox Status').value | Should -Be 'Ready'
    }
    Context 'Capacity failures found after submission' {
        BeforeEach {
            $capacityFailure = {
                $exception = [InvalidOperationException]::new("LocalBox deployment '$DeploymentName' ended as Failed. [SkuNotAvailable] The requested VM size for resource 'Following SKUs have failed for Capacity Restrictions: Standard_E32s_v5' is currently not available in location 'SpainCentral'.")
                $exception.Data['LocalBoxCapacityFailure'] = $true
                $exception.Data['LocalBoxHostBootstrapFailure'] = $false
                throw $exception
            }
            $state.Partial = $false
            Mock Get-AzResourceGroup { if ($state.Partial) { @{ ResourceId = $scope; ResourceGroupName = 'rg-localbox-shared' } } }
            Mock Get-AzResource {
                if ($state.Partial) {
                    @{ Name = 'LocalBox-NSG'; ResourceType = 'Microsoft.Network/networkSecurityGroups'; Location = 'spaincentral' }
                    @{ Name = 'LocalBox-Bastion'; ResourceType = 'Microsoft.Network/bastionHosts'; Location = 'spaincentral' }
                }
            }
            Mock Get-AzResourceGroupDeployment { if ($state.Partial) { @{ DeploymentName = 'localbox-20261227-212758'; ProvisioningState = 'Failed' } } }
            Mock Remove-LocalBoxEmptyHostGroup {
                if (-not $state.Partial) { return $false }
                $state.Events.Add('cleanup')
                $state.Partial = $false
                $true
            }
            Mock Submit-TestLocalBox {
                if ($Location -eq 'spaincentral' -and $VmSize -eq 'Standard_E32s_v6') {
                    throw 'VM size Standard_E32s_v6 is unavailable in spaincentral for this subscription (missing SKU or regional restriction). No deployment was submitted.'
                }
                $state.Events.Add("deploy:$Location/$VmSize")
                if ($Location -eq 'spaincentral') { $state.Partial = $true }
                @{ DeploymentName = "localbox-$Location-$VmSize"; ProvisioningState = 'Submitted' }
            }
            Mock Wait-LocalBoxDeployment {
                $state.Events.Add("wait:$DeploymentName")
                if ($DeploymentName -like 'localbox-spaincentral-*') { & $capacityFailure }
            }
        }
        It 'cleans up the empty group and continues to the next region after a post-submit capacity failure' {
            & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation @('spaincentral', 'swedencentral') -AllowedEntraUserIds $users 3>$null | Out-Null
            ($state.Events | Where-Object { $_ -notmatch '^(package|providers|tags|defender|shared-platform)' }) -join ',' |
                Should -Be 'deploy:spaincentral/Standard_E32s_v5,wait:localbox-spaincentral-Standard_E32s_v5,cleanup,deploy:swedencentral/Standard_E32s_v6,wait:localbox-swedencentral-Standard_E32s_v6,automation'
            Should -Invoke Remove-LocalBoxEmptyHostGroup -ParameterFilter { $ResourceGroupName -eq 'rg-localbox-shared' }
            Should -Invoke Start-LocalBoxHostedAutomation -Times 1 -Exactly
        }
        It 'removes the leftover group of a capacity-failed deployment on rerun and reaches the next region' {
            $state.Partial = $true
            Mock Get-LocalBoxHostFailureReport {
                [pscustomobject]@{ Message = '[SkuNotAvailable] Capacity Restrictions: Standard_E32s_v5'; Bootstrap = $false; Capacity = $true }
            }
            & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation @('spaincentral', 'swedencentral') -AllowedEntraUserIds $users 3>$null | Out-Null
            $state.Events.IndexOf('cleanup') | Should -BeLessThan $state.Events.IndexOf('deploy:spaincentral/Standard_E32s_v5')
            Should -Invoke Get-LocalBoxHostFailureReport -Times 1 -Exactly -ParameterFilter { $DeploymentName -eq 'localbox-20261227-212758' }
            Should -Invoke Submit-TestLocalBox -Times 1 -Exactly -ParameterFilter { $Location -eq 'swedencentral' -and $VmSize -eq 'Standard_E32s_v6' }
            Should -Invoke Start-LocalBoxHostedAutomation -Times 1 -Exactly
        }
        It 'keeps the region pin when the cleanup guard refuses to delete the group' {
            Mock Remove-LocalBoxEmptyHostGroup { $false }
            { & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation @('spaincentral', 'swedencentral') -AllowedEntraUserIds $users 3>$null } |
                Should -Throw '*capacity candidates exhausted*No resources were deleted*Skipping swedencentral*'
            Should -Invoke Submit-TestLocalBox -Times 0 -ParameterFilter { $Location -eq 'swedencentral' }
        }
    }
    Context 'Host bootstrap failure recovery' {
        BeforeEach {
            $bootstrapFailure = {
                $exception = [InvalidOperationException]::new("LocalBox deployment '$DeploymentName' ended as Failed. [VMExtensionFailed] Install-PSResource : Response returned status code package: Not Found")
                $exception.Data['LocalBoxCapacityFailure'] = $false
                $exception.Data['LocalBoxHostBootstrapFailure'] = $true
                $exception.Data['LocalBoxFailureDetail'] = '[VMExtensionFailed] Install-PSResource : Response returned status code package: Not Found'
                throw $exception
            }
            Mock Invoke-LocalBoxHostRecovery { $state.Events.Add('recover'); [pscustomobject]@{ Recoverable = $true; Location = 'spaincentral'; VmSize = 'Standard_E32s_v6' } }
        }
        It 'deletes and redeploys once in the same region and size after a transient bootstrap failure' {
            $waits = @{ Count = 0 }
            Mock Wait-LocalBoxDeployment {
                $waits.Count++
                $state.Events.Add("wait:$($waits.Count)")
                if ($waits.Count -eq 1) { & $bootstrapFailure }
            }
            & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation @('spaincentral', 'swedencentral') -AllowedEntraUserIds $users 3>$null | Out-Null
            Should -Invoke Invoke-LocalBoxHostRecovery -Times 1 -Exactly -ParameterFilter {
                $ResourceGroupName -eq 'rg-localbox-shared' -and $FailureMessage -like '*Install-PSResource*Not Found*'
            }
            Should -Invoke Submit-TestLocalBox -Times 2 -Exactly -ParameterFilter { $Location -eq 'spaincentral' -and $VmSize -eq 'Standard_E32s_v6' }
            Should -Invoke Submit-TestLocalBox -Times 0 -ParameterFilter { $Location -eq 'swedencentral' -or $VmSize -eq 'Standard_E32s_v5' }
            $state.Events -join ',' | Should -BeLike '*wait:1,recover,deploy:*,wait:2,automation'
        }
        It 'fails with the real message after a second bootstrap failure and recovers only once' {
            Mock Wait-LocalBoxDeployment { & $bootstrapFailure }
            { & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation spaincentral -AllowedEntraUserIds $users 3>$null } |
                Should -Throw '*failed again after one automatic recovery*Install-PSResource*'
            Should -Invoke Invoke-LocalBoxHostRecovery -Times 1 -Exactly
            Should -Invoke Submit-TestLocalBox -Times 2 -Exactly
            Should -Invoke Start-LocalBoxHostedAutomation -Times 0
        }
        It 'recovers a failed host found on rerun using the existing region and size' {
            Mock Get-AzResourceGroup { @{ ResourceId = $scope; ResourceGroupName = 'rg-localbox-shared' } } -ParameterFilter { -not $state.Recovered }
            Mock Invoke-LocalBoxHostRecovery { $state.Recovered = $true; [pscustomobject]@{ Recoverable = $true; Location = 'swedencentral'; VmSize = 'Standard_E32s_v5' } }
            Mock Get-AzResourceGroupDeployment { @{ DeploymentName = 'localbox-failed'; ProvisioningState = 'Failed' } }
            Mock Get-AzResource {
                if (-not $state.Recovered) { @{ Name = 'LocalBox-Client'; ResourceType = 'Microsoft.Compute/virtualMachines'; Location = 'swedencentral' } }
            }
            Mock Get-LocalBoxHostFailureReport { [pscustomobject]@{ Message = '[VMExtensionFailed] Install-PSResource failed'; Bootstrap = $true; Capacity = $false } }
            & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation spaincentral -AllowedEntraUserIds $users 3>$null | Out-Null
            Should -Invoke Invoke-LocalBoxHostRecovery -Times 1 -Exactly
            Should -Invoke Submit-TestLocalBox -Times 1 -Exactly -ParameterFilter { $Location -eq 'swedencentral' -and $VmSize -eq 'Standard_E32s_v5' }
            Should -Invoke Start-LocalBoxHostedAutomation -Times 1 -Exactly
        }
        It 'keeps blocking automatic changes for a failed host that is not a bootstrap failure' {
            Mock Get-AzResourceGroup { @{ ResourceId = $scope; ResourceGroupName = 'rg-localbox-shared' } }
            Mock Get-AzResourceGroupDeployment { @{ DeploymentName = 'localbox-failed'; ProvisioningState = 'Failed' } }
            Mock Get-AzResource { @{ Name = 'LocalBox-Client'; ResourceType = 'Microsoft.Compute/virtualMachines'; Location = 'spaincentral' } }
            Mock Get-LocalBoxHostFailureReport { [pscustomobject]@{ Message = '[OSProvisioningTimedOut] guest agent'; Bootstrap = $false; Capacity = $false } }
            { & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation spaincentral -AllowedEntraUserIds $users } |
                Should -Throw '*VM already exists*OSProvisioningTimedOut*No VM was resized or deleted*'
            Should -Invoke Invoke-LocalBoxHostRecovery -Times 0
            Should -Invoke Submit-TestLocalBox -Times 0
        }
    }
    It 'rejects invalid event participant IDs before provisioning' {
        { & "$fixture/global-event-deploy.ps1" -SubscriptionId $state.Subscription -PreferredLocation spaincentral -AllowedEntraUserIds @('invalid') } | Should -Throw '*valid event participant*'
        Should -Invoke Register-TestProviders -Times 0
    }
}

Describe 'Cross-subscription participant commands' {
    It 'targets the global proxy while keeping team namespaces unique by participant subscription' -Skip:(-not (Get-Command bash -ErrorAction SilentlyContinue)) {
        $guide = Get-Content "$root/walkthrough/challenge-06/solution-06.md" -Raw
        $section = ($guide -split '### Task 5.3:')[1] -split '### Task 5.4:' | Select-Object -First 1
        $blocks = [regex]::Matches($section, '```bash\r?\n(.*?)```', 'Singleline')
        $blocks.Count | Should -Be 2
        $harness = @'
set -e
PARTICIPANT_SUB="$1"
SHARED_SUB="$2"
export HOME="$3"
az() {
  if [[ "$1 $2" == "account show" ]]; then
    if [[ "$*" == *"tenantId"* ]]; then printf '%s\n' "test-tenant"
    else printf '%s\n' "$PARTICIPANT_SUB"; fi
  elif [[ "$1 $2" == "group show" ]]; then
    [[ "$4" == "$PARTICIPANT_SUB" ]] || return 41
  elif [[ "$1 $2" == "connectedk8s show" || "$1 $2" == "connectedk8s proxy" ]]; then
    [[ "$4" == "$SHARED_SUB" ]] || return 42
    if [[ "$2" == "proxy" ]]; then printf 'PROXY_OK\n'; fi
  else
    echo "Unexpected Azure command" >&2
    return 43
  fi
}
'@
        $scriptPath = Join-Path $TestDrive 'participant-proxy.sh'
        $harness + "`n" + ($blocks | ForEach-Object { $_.Groups[1].Value } | Join-String -Separator "`n") |
            Set-Content -LiteralPath $scriptPath
        $shared = '10000000-0000-0000-0000-000000000001'
        $namespaces = @(
            foreach ($participant in @($shared, '10000000-0000-0000-0000-000000000002')) {
                $homePath = Join-Path $TestDrive $participant
                $output = "rg-labuser-same`n$shared`n" | & bash $scriptPath $participant $shared $homePath
                $LASTEXITCODE | Should -Be 0
                $output | Should -Contain 'PROXY_OK'
                $settings = Get-Content "$homePath/.config/microhack/challenge06.env" -Raw
                $settings | Should -Match "export SUBSCRIPTION_ID=$participant"
                $settings | Should -Match "export LOCALBOX_SUBSCRIPTION_ID=$shared"
                [regex]::Match($settings, 'export TEAM_NAMESPACE=(\S+)').Groups[1].Value
            }
        )
        $namespaces[0] | Should -Not -BeNullOrEmpty
        $namespaces[0] | Should -Not -Be $namespaces[1]
    }
}

Describe 'Participant Security Reader reuse after global setup' {
    BeforeAll {
        $source = Get-Content "$root/labautomation/deploy-lab.ps1" -Raw
        $start = $source.IndexOf('Write-Host "Assigning lab RBAC')
        $end = $source.IndexOf('$labNamespaces = Get-MhhLabNamespaces')
        if ($start -lt 0 -or $end -le $start) { throw 'Participant RBAC block was not found.' }
        $rbacBlock = Join-Path $fixture 'participant-rbac.ps1'
        $source.Substring($start, $end - $start) | Set-Content -LiteralPath $rbacBlock
        function New-AzSubscriptionDeployment { param($Name, $Location, $TemplateFile, $TemplateParameterObject) }
    }
    BeforeEach {
        $SubscriptionId = '10000000-0000-0000-0000-000000000001'
        $AllowedEntraUserIds = @('20000000-0000-0000-0000-000000000001')
        $ResourceGroupName = 'rg-labuser-test'
        $deploymentName = 'lab-test'
        $effectiveLocation = 'spaincentral'
        $existing = @{
            ObjectId = $AllowedEntraUserIds[0]
            Scope = "/subscriptions/$SubscriptionId"
            RoleDefinitionId = '39bc4728-0917-49c7-9d2c-d95423bc2eb4'
            RoleAssignmentId = "/subscriptions/$SubscriptionId/providers/Microsoft.Authorization/roleAssignments/c868cdb5-b1ed-4d61-8aea-d192f49de4e5"
        }
        Mock Update-MhhToken {}
        Mock Get-AzRoleAssignment { $existing }
        Mock New-AzSubscriptionDeployment {}
    }
    It 'preserves the global grant instead of redeploying the same role under the Bicep GUID' {
        & $rbacBlock
        Should -Invoke Get-AzRoleAssignment -Times 1 -Exactly -ParameterFilter {
            $Scope -eq "/subscriptions/$SubscriptionId" -and
            $ObjectId -eq $AllowedEntraUserIds[0] -and
            $RoleDefinitionId -eq '39bc4728-0917-49c7-9d2c-d95423bc2eb4'
        }
        Should -Invoke New-AzSubscriptionDeployment -Times 1 -Exactly -ParameterFilter {
            $TemplateParameterObject.assignSecurityReader -eq $false -and
            $TemplateParameterObject.userObjectId -eq $AllowedEntraUserIds[0] -and
            $TemplateParameterObject.resourceGroupName -eq $ResourceGroupName
        }
    }
    It 'still grants Security Reader in another subscription where no grant exists' {
        Mock Get-AzRoleAssignment { @() }
        & $rbacBlock
        Should -Invoke New-AzSubscriptionDeployment -Times 1 -Exactly -ParameterFilter {
            $TemplateParameterObject.assignSecurityReader -eq $true
        }
    }
    It 'does not skip the grant based on a different <Field>' -TestCases @(
        @{ Field = 'Scope'; Value = '/subscriptions/other' }
        @{ Field = 'Scope'; Value = '/subscriptions/10000000-0000-0000-0000-000000000001/resourceGroups/child' }
        @{ Field = 'ObjectId'; Value = 'another-user' }
        @{ Field = 'RoleDefinitionId'; Value = 'another-role' }
    ) {
        param($Field, $Value)
        $existing[$Field] = $Value
        & $rbacBlock
        Should -Invoke New-AzSubscriptionDeployment -Times 1 -Exactly -ParameterFilter {
            $TemplateParameterObject.assignSecurityReader -eq $true
        }
    }
    It 'fails closed when existing role assignments cannot be read' {
        Mock Get-AzRoleAssignment { throw 'AuthorizationFailed' }
        { & $rbacBlock } | Should -Throw '*AuthorizationFailed*'
        Should -Invoke New-AzSubscriptionDeployment -Times 0
    }
    It 'keeps the default grant and other RBAC resources unchanged in the template' {
        $template = Get-Content "$root/labautomation/main.bicep" -Raw
        $template | Should -Match 'param assignSecurityReader bool = true'
        $template | Should -Match "resource securityReaderAssignment [^\r\n]+ = if \(assignSecurityReader\)"
        $template | Should -Match "resource resourcePolicyContributorAssignment [^\r\n]+ = \{"
        $template | Should -Match "module resourceGroupRbac 'rg-rbac.bicep' = \{"
    }
}
