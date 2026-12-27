BeforeAll {
    . "$PSScriptRoot/../prepare-localbox.ps1"
    . "$PSScriptRoot/../test-sovereign-cloud.ps1"
    . "$PSScriptRoot/../../labautomation/localbox-credentials.ps1"
}

Describe 'LocalBox capacity safety' {
    BeforeAll { . "$PSScriptRoot/../test-localbox-capacity.ps1" }
    BeforeEach {
        $snapshot = @{ HostHealthy = $true; HostFreeGB = 1200; Nodes = @(
            @{ Name = 'node1'; Healthy = $true; CsvFreeGB = 926; Copies = 2; FreeMemoryGB = 48 }
            @{ Name = 'node2'; Healthy = $true; CsvFreeGB = 926; Copies = 2; FreeMemoryGB = 48 }
        ) }
        $limits = @{ MinimumHostFreeGB = 300; MinimumCsvFreeGB = 150; MinimumNodeFreeGB = 12; DiskBudgetGB = 40; MemoryMB = 4096 }
    }
    It 'allows one VM within all reserves' {
        { Assert-LocalBoxCapacityHeadroom $snapshot $limits } | Should -Not -Throw
    }
    It 'reserves mirrored growth on the backing host, not just CSV free space' {
        $snapshot.HostFreeGB = 379
        { Assert-LocalBoxCapacityHeadroom $snapshot $limits } | Should -Throw '*backing-volume*'
    }
    It 'reserves disk growth for the entire in-flight batch' {
        $snapshot.HostFreeGB = 699
        { Assert-LocalBoxCapacityHeadroom $snapshot $limits -AdditionalVMs 5 } | Should -Throw '*backing-volume*'
        $snapshot.HostFreeGB = 700
        { Assert-LocalBoxCapacityHeadroom $snapshot $limits -AdditionalVMs 5 } | Should -Not -Throw
    }
    It 'reserves batch memory on each node without assuming balanced placement' {
        $snapshot.Nodes[0].FreeMemoryGB = 31
        { Assert-LocalBoxCapacityHeadroom $snapshot $limits -AdditionalVMs 5 } | Should -Throw '*node1*'
    }
    It 'reserves primary CSV space for every in-flight VM' {
        $snapshot.Nodes[0].CsvFreeGB = 349
        { Assert-LocalBoxCapacityHeadroom $snapshot $limits -AdditionalVMs 5 } | Should -Throw '*UserStorage_1*'
    }
    It 'protects the primary CSV' {
        $snapshot.Nodes[0].CsvFreeGB = 189
        { Assert-LocalBoxCapacityHeadroom $snapshot $limits } | Should -Throw '*UserStorage_1*'
    }
    It 'requires placement headroom on each node' {
        $snapshot.Nodes[1].FreeMemoryGB = 15
        { Assert-LocalBoxCapacityHeadroom $snapshot $limits } | Should -Throw '*node2*'
    }
    It 'stops on an unhealthy node or storage' {
        $snapshot.Nodes[1].Healthy = $false
        { Assert-LocalBoxCapacityHeadroom $snapshot $limits } | Should -Throw '*not healthy*'
    }
    It 'does not estimate capacity without a known resiliency factor' {
        $snapshot.Nodes | ForEach-Object { $_.Copies = 0 }
        { Assert-LocalBoxCapacityHeadroom $snapshot $limits } | Should -Throw '*copy count*'
    }
}

Describe 'LocalBox capacity lifecycle' {
    BeforeAll { . "$PSScriptRoot/../test-localbox-capacity.ps1" }
    BeforeEach {
        $runId = '123456781234123412341234567890ab'
        $groupId = "/subscriptions/test/resourceGroups/rg-lbcap-$runId"
        $clusterId = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.AzureStackHCI/clusters/localboxcluster'
        $entry = @{ Index = 1; Name = 'lc12345678-001'; Status = 'Submitting'; SubmittedAt = [datetime]::UtcNow.AddSeconds(-60).ToString('o') }
        $state = @{ SchemaVersion = 1; RunId = $runId; SubscriptionId = 'test'; ResourceGroupName = "rg-lbcap-$runId"; ClusterId = $clusterId; VMs = @($entry) }
        $localBox = @{ SubscriptionId = 'test'; ResourceGroupName = 'localbox'; ClusterId = $clusterId }
        $group = @{ id = $groupId; tags = @{ MicroHackPurpose = 'LocalBoxCapacityTest'; MicroHackRunId = $runId } }
        $machineId = "$groupId/providers/Microsoft.HybridCompute/machines/$($entry.Name)"
        $resources = @(@{ id = $machineId }, @{ id = "$groupId/providers/Microsoft.AzureStackHCI/networkInterfaces/$($entry.Name)-nic" })
        Mock Invoke-LocalBoxAz { throw 'Unexpected CLI call' }
        Mock Save-LocalBoxCapacityState {}
    }
    It 'accepts only matching run ownership' {
        { Assert-LocalBoxCapacityOwnership $state $localBox $group $resources } | Should -Not -Throw
    }
    It 'rejects mismatched tags' {
        $group.tags.MicroHackRunId = 'another-run'
        { Assert-LocalBoxCapacityOwnership $state $localBox $group $resources } | Should -Throw '*ownership*'
    }
    It 'cannot target the shared resource group' {
        $state.ResourceGroupName = 'localbox'
        { Assert-LocalBoxCapacityOwnership $state $localBox $group $resources } | Should -Throw '*mismatched*'
    }
    It 'cannot target another LocalBox or subscription' -TestCases @(
        @{ Key = 'SubscriptionId'; Value = 'other' }
        @{ Key = 'ClusterId'; Value = '/subscriptions/test/resourceGroups/another-cluster' }
    ) {
        param($Key, $Value)
        $state[$Key] = $Value
        { Assert-LocalBoxCapacityOwnership $state $localBox $group $resources } | Should -Throw '*mismatched*'
    }
    It 'rejects unrelated resources even inside a tagged group' {
        $resources += @{ id = "$groupId/providers/Microsoft.HybridCompute/machines/student-vm" }
        { Assert-LocalBoxCapacityOwnership $state $localBox $group $resources } | Should -Throw '*Unrelated resource*'
    }
    It 'accepts only children of its own machines' {
        $resources += @{ id = "$machineId/providers/Microsoft.AzureStackHCI/virtualMachineInstances/default" }
        $resources += @{ id = "$machineId/extensions/MDE.Windows" }
        { Assert-LocalBoxCapacityOwnership $state $localBox $group $resources } | Should -Not -Throw
        $resources += @{ id = "$groupId/providers/Microsoft.HybridCompute/machines/student-vm/extensions/MDE.Windows" }
        { Assert-LocalBoxCapacityOwnership $state $localBox $group $resources } | Should -Throw '*Unrelated resource*'
    }
    It 'rejects journal VM names that do not belong to this run' {
        $entry.Name = 'student-vm'
        { Assert-LocalBoxCapacityOwnership $state $localBox $group $resources } | Should -Throw '*Invalid VM name*'
    }
    It 'does not delete under WhatIf' {
        Mock Invoke-LocalBoxAz { $true } -ParameterFilter { $Arguments[0] -eq 'group' -and $Arguments[1] -eq 'exists' }
        Mock Invoke-LocalBoxAz { $group } -ParameterFilter { $Arguments[0] -eq 'group' -and $Arguments[1] -eq 'show' }
        Mock Invoke-LocalBoxAz { $resources } -ParameterFilter { $Arguments[0] -eq 'resource' -and $Arguments[1] -eq 'list' }
        Remove-LocalBoxCapacityRun $state $localBox 'state.json' -WhatIf
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'delete' }
        Should -Invoke Save-LocalBoxCapacityState -Times 0
    }
    It 'refuses cleanup when an unrelated resource exists' {
        $resources += @{ id = "$groupId/providers/Microsoft.Storage/storageAccounts/unrelated" }
        Mock Invoke-LocalBoxAz { $true } -ParameterFilter { $Arguments[1] -eq 'exists' }
        Mock Invoke-LocalBoxAz { $group } -ParameterFilter { $Arguments[1] -eq 'show' }
        Mock Invoke-LocalBoxAz { $resources } -ParameterFilter { $Arguments[1] -eq 'list' }
        { Remove-LocalBoxCapacityRun $state $localBox 'state.json' -Confirm:$false } | Should -Throw '*Unrelated*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'delete' }
    }
    It 'deletes only the exact owned group and verifies it is gone' {
        $checks = @{ Count = 0 }
        Mock Invoke-LocalBoxAz { $checks.Count++; return $checks.Count -eq 1 } -ParameterFilter { $Arguments[1] -eq 'exists' }
        Mock Invoke-LocalBoxAz { $group } -ParameterFilter { $Arguments[1] -eq 'show' }
        Mock Invoke-LocalBoxAz { $resources } -ParameterFilter { $Arguments[1] -eq 'list' }
        Mock Invoke-LocalBoxAz {} -ParameterFilter { $Arguments[1] -eq 'delete' }
        Remove-LocalBoxCapacityRun $state $localBox 'state.json' -Confirm:$false
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter {
            $Arguments[0] -eq 'group' -and $Arguments[1] -eq 'delete' -and $Arguments -contains $state.ResourceGroupName -and $Arguments -contains 'test'
        }
        $state.Status | Should -Be 'Deleted'
        Should -Invoke Save-LocalBoxCapacityState -Times 1
    }
    It 'requires running and connected status after deployment succeeds' -TestCases @(
        @{ Power = 'Running'; Guest = 'Connected'; Expected = 'Ready' }
        @{ Power = 'Stopped'; Guest = 'Connected'; Expected = 'WaitingForGuest' }
        @{ Power = 'Running'; Guest = 'Disconnected'; Expected = 'WaitingForGuest' }
    ) {
        param($Power, $Guest, $Expected)
        Mock Invoke-LocalBoxAz { @{ properties = @{ provisioningState = 'Succeeded' } } } -ParameterFilter { $Arguments[0] -eq 'deployment' }
        Mock Invoke-LocalBoxAz { @{ properties = @{ provisioningState = 'Succeeded'; status = @{ powerState = $Power } } } } -ParameterFilter { $Arguments -contains '2024-01-01' }
        Mock Invoke-LocalBoxAz { @{ properties = @{ status = $Guest } } } -ParameterFilter { $Arguments -contains '2023-10-03-preview' }
        Update-LocalBoxCapacityVM $state $entry
        $entry.Status | Should -Be $Expected
        if ($Expected -eq 'Ready') { $entry.ElapsedSeconds | Should -BeGreaterOrEqual 60 }
    }
    It 'does not count a pending or failed deployment as ready' -TestCases @(
        @{ DeploymentState = 'Running'; Expected = 'Provisioning' }
        @{ DeploymentState = 'Failed'; Expected = 'Failed' }
    ) {
        param($DeploymentState, $Expected)
        Mock Invoke-LocalBoxAz { @{ properties = @{ provisioningState = $DeploymentState } } } -ParameterFilter { $Arguments[0] -eq 'deployment' }
        Update-LocalBoxCapacityVM $state $entry
        $entry.Status | Should -Be $Expected
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[0] -eq 'resource' }
    }
    It 'uses a secure password parameter and explicitly targets the prepared storage and network' {
        $template = New-LocalBoxVmTemplate
        $template.parameters.adminPassword.type | Should -Be 'securestring'
        $template.resources.Count | Should -Be 3
        $vm = $template.resources | Where-Object type -eq 'Microsoft.AzureStackHCI/virtualMachineInstances'
        $vm.properties.storageProfile.vmConfigStoragePathId | Should -Be "[parameters('storageId')]"
        $vm.properties.storageProfile.imageReference.id | Should -Be "[parameters('imageId')]"
        $vm.properties.hardwareProfile.memoryMB | Should -Be "[parameters('memoryMB')]"
        $vm.properties.hardwareProfile.ContainsKey('dynamicMemoryConfig') | Should -BeFalse
        $vm.properties.osProfile.windowsConfiguration.provisionVMAgent | Should -BeTrue
        $vm.properties.osProfile.windowsConfiguration.provisionVMConfigAgent | Should -BeTrue
        $nic = $template.resources | Where-Object type -eq 'Microsoft.AzureStackHCI/networkInterfaces'
        $nic.properties.ipConfigurations[0].properties.subnet.id | Should -Be "[parameters('networkId')]"
        $nic.properties.ipConfigurations[0].properties.ContainsKey('privateIPAddress') | Should -BeFalse
    }
}

Describe 'LocalBox capacity orchestration' {
    BeforeAll { . "$PSScriptRoot/../test-localbox-capacity.ps1" }
    BeforeEach {
        $oldSubscription = $env:subscriptionId
        $oldGroup = $env:resourceGroup
        $oldConfigPath = $env:LocalBoxConfigFile
        $env:subscriptionId = 'test'
        $env:resourceGroup = 'localbox'
        $env:LocalBoxConfigFile = 'mock-config.psd1'
        $localBox = @{
            SubscriptionId = 'test'; ResourceGroupName = 'localbox'; ClusterId = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.AzureStackHCI/clusters/localboxcluster'
            CustomLocationId = 'custom-location'; StorageId = 'storage1'; ImageId = 'image'; NodeNames = @('node1', 'node2')
            Networks = @(@{ Name = 'localbox-vm-lnet-vlan200'; Id = 'vm-network' })
        }
        $credential = [pscredential]::new('localadmin', [Security.SecureString]::new())
        $settings = @{
            Mode = 'Deploy'; LocalBoxManifestPath = 'manifest.json'; StatePath = 'state.json'; VmCount = 2
            ProcessorCount = 2; MemoryMB = 4096; MinimumHostFreeGB = 300; MinimumCsvFreeGB = 150
            MinimumNodeFreeGB = 12; DiskBudgetGB = 40; TimeoutMinutes = 1; NodeCredential = $credential; VmCredential = $credential
        }
        $snapshot = @{ HostHealthy = $true; HostFreeGB = 1200; Nodes = @(
            @{ Name = 'node1'; Healthy = $true; CsvFreeGB = 926; Copies = 2; FreeMemoryGB = 48 }
            @{ Name = 'node2'; Healthy = $true; CsvFreeGB = 926; Copies = 2; FreeMemoryGB = 48 }
        ) }
        $journal = @{ State = $null }
        Mock Assert-LocalBoxCapacityHost {}
        Mock Import-PowerShellDataFile { @{} }
        Mock Resolve-LocalBoxNodeCredential { $credential }
        Mock Get-LocalBoxCapacitySnapshot { $snapshot }
        Mock Test-Path { $false }
        Mock Get-Content { $localBox | ConvertTo-Json -Depth 10 }
        Mock Get-LocalBoxResource { @{ location = 'westeurope'; properties = @{ provisioningState = 'Succeeded'; containerId = 'storage1'; status = @{ progressPercentage = 100 } } } }
        Mock Invoke-LocalBoxAz { $false }
        Mock Submit-LocalBoxCapacityVM {}
        Mock Update-LocalBoxCapacityVM { $Entry.Status = 'Ready'; $Entry.GuestStatus = 'Connected'; $Entry.PowerState = 'Running' }
        Mock Save-LocalBoxCapacityState { $journal.State = $State }
        Mock Start-Sleep { throw 'Unexpected sleep' }
        Mock Get-Credential { throw 'Unexpected prompt' }
    }
    AfterEach { $env:subscriptionId = $oldSubscription; $env:resourceGroup = $oldGroup; $env:LocalBoxConfigFile = $oldConfigPath }
    It 'creates a bounded run and records only nonsecret state' {
        Invoke-LocalBoxCapacityRun $settings
        Should -Invoke Submit-LocalBoxCapacityVM -Times 2 -Exactly
        $journal.State.VMs.Count | Should -Be 2
        $journal.State.Status | Should -Be 'TargetReached'
        $journal.State.ResourceGroupName | Should -Match '^rg-lbcap-[a-f0-9]{32}$'
        ($journal.State | ConvertTo-Json -Depth 20) | Should -Not -Match 'Password|Credential'
    }
    It 'does no writes or credential prompts during WhatIf' {
        $settings.VmCredential = $null
        Invoke-LocalBoxCapacityRun $settings -WhatIf
        Should -Invoke Submit-LocalBoxCapacityVM -Times 0
        Should -Invoke Save-LocalBoxCapacityState -Times 0
        Should -Invoke Get-Credential -Times 0
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
    It 'submits only one additional VM without a long-running local monitor' {
        $settings.SubmitNext = $true
        Invoke-LocalBoxCapacityRun $settings
        Should -Invoke Submit-LocalBoxCapacityVM -Times 1 -Exactly
        Should -Invoke Start-Sleep -Times 0
        $journal.State.Status | Should -Be 'AwaitingReadiness'
        $journal.State.VMs.Count | Should -Be 1
        $journal.State.VMs[0].Status | Should -Be 'Submitted'
    }
    It 'submits five VMs before checking their readiness' {
        $settings.VmCount = 5
        $settings.BatchSize = 5
        $submissions = @{ Count = 0 }
        Mock Submit-LocalBoxCapacityVM { $submissions.Count++ }
        Mock Update-LocalBoxCapacityVM {
            $submissions.Count | Should -Be 5
            $Entry.Status = 'Ready'
        }
        Invoke-LocalBoxCapacityRun $settings
        Should -Invoke Submit-LocalBoxCapacityVM -Times 5 -Exactly
        $journal.State.Status | Should -Be 'TargetReached'
        @($journal.State.VMs.BatchId | Select-Object -Unique).Count | Should -Be 1
    }
    It 'submits one bounded batch and exits without starting a second' {
        $settings.VmCount = 10
        $settings.BatchSize = 5
        $settings.SubmitBatch = $true
        Invoke-LocalBoxCapacityRun $settings
        Should -Invoke Submit-LocalBoxCapacityVM -Times 5 -Exactly
        Should -Invoke Start-Sleep -Times 0
        $journal.State.Status | Should -Be 'AwaitingReadiness'
        $journal.State.VMs.Count | Should -Be 5
    }
    It 'limits the last batch to the remaining target count' {
        $settings.VmCount = 3
        $settings.BatchSize = 5
        Invoke-LocalBoxCapacityRun $settings
        Should -Invoke Submit-LocalBoxCapacityVM -Times 3 -Exactly
        $journal.State.VMs.Count | Should -Be 3
    }
    It 'does not submit any of a batch that cannot fit the reserves' {
        $settings.VmCount = 5
        $settings.BatchSize = 5
        $snapshot.HostFreeGB = 600
        { Invoke-LocalBoxCapacityRun $settings } | Should -Throw '*backing-volume*'
        Should -Invoke Submit-LocalBoxCapacityVM -Times 0
    }
    It 'does not start a second batch after a failure in the first' {
        $settings.VmCount = 10
        $settings.BatchSize = 5
        Mock Update-LocalBoxCapacityVM { $Entry.Status = 'Failed' }
        { Invoke-LocalBoxCapacityRun $settings } | Should -Throw '*batch deployment failed*'
        Should -Invoke Submit-LocalBoxCapacityVM -Times 5 -Exactly
    }
    It 'stops after one submission fails and preserves the journal' {
        Mock Submit-LocalBoxCapacityVM { throw 'Submission failed; inspect deployment' }
        { Invoke-LocalBoxCapacityRun $settings } | Should -Throw '*Submission failed*'
        Should -Invoke Submit-LocalBoxCapacityVM -Times 1
        $journal.State.Status | Should -Be 'Stopped'
        $journal.State.VMs.Count | Should -Be 1
    }
    It 'stops on readiness timeout without retrying VM creation' {
        $settings.TimeoutMinutes = 0
        Mock Update-LocalBoxCapacityVM { $Entry.Status = 'WaitingForGuest' }
        { Invoke-LocalBoxCapacityRun $settings } | Should -Throw '*Timed out*'
        Should -Invoke Submit-LocalBoxCapacityVM -Times 1
        Should -Invoke Start-Sleep -Times 0
        $journal.State.VMs[0].Status | Should -Be 'WaitingForGuest'
    }
    It 'does not create the resource group when headroom is insufficient' {
        $snapshot.HostFreeGB = 250
        { Invoke-LocalBoxCapacityRun $settings } | Should -Throw '*backing-volume*'
        Should -Invoke Invoke-LocalBoxAz -Times 0
        Should -Invoke Submit-LocalBoxCapacityVM -Times 0
    }
    It 'rechecks headroom before each subsequent VM' {
        $samples = @{ Count = 0 }
        Mock Get-LocalBoxCapacitySnapshot {
            $samples.Count++
            if ($samples.Count -gt 2) { $snapshot.HostFreeGB = 350 }
            $snapshot
        }
        { Invoke-LocalBoxCapacityRun $settings } | Should -Throw '*backing-volume*'
        Should -Invoke Submit-LocalBoxCapacityVM -Times 1
        $journal.State.Status | Should -Be 'Stopped'
    }
    It 'extends an existing ready run without recreating its VMs' {
        $settings.VmCount = 1
        Invoke-LocalBoxCapacityRun $settings
        $saved = $journal.State | ConvertTo-Json -Depth 20
        Mock Test-Path { $true }
        Mock Get-Content { $saved } -ParameterFilter { $LiteralPath -eq 'state.json' }
        Mock Assert-LocalBoxCapacityOwnership {}
        $settings.VmCount = 2
        Invoke-LocalBoxCapacityRun $settings
        Should -Invoke Submit-LocalBoxCapacityVM -Times 2 -Exactly
        $journal.State.VMs.Count | Should -Be 2
        $journal.State.VMs[0].Name | Should -Not -Be $journal.State.VMs[1].Name
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter { $Arguments[0] -eq 'group' -and $Arguments[1] -eq 'create' }
    }
    It 'refuses to extend a run whose existing VM is unhealthy' {
        $settings.VmCount = 1
        Invoke-LocalBoxCapacityRun $settings
        $saved = $journal.State | ConvertTo-Json -Depth 20
        Mock Test-Path { $true }
        Mock Get-Content { $saved } -ParameterFilter { $LiteralPath -eq 'state.json' }
        Mock Assert-LocalBoxCapacityOwnership {}
        Mock Update-LocalBoxCapacityVM { $Entry.Status = 'Failed' }
        $settings.VmCount = 2
        { Invoke-LocalBoxCapacityRun $settings } | Should -Throw '*Existing test VM*'
        Should -Invoke Submit-LocalBoxCapacityVM -Times 1
    }
}

Describe 'LocalBox capacity pending submission recovery' {
    BeforeAll { . "$PSScriptRoot/../test-localbox-capacity.ps1" }
    BeforeEach {
        $scope = '/subscriptions/test/resourceGroups/rg-test'
        $pending = @{ Name = 'lc-test-002'; Status = 'Submitting'; SubmittedAt = '2026-09-21T00:00:00Z' }
        $state = @{ SubscriptionId = 'test'; ResourceGroupName = 'rg-test'; VMs = @(@{ Name = 'lc-test-001'; Status = 'Ready' }, $pending) }
        Mock Invoke-LocalBoxAz { @() }
    }
    It 'retries only a verified absent trailing submission and retains its history' {
        Repair-LocalBoxCapacityPendingSubmission $state
        $state.VMs.Count | Should -Be 1
        $state.VMs[0].Name | Should -Be 'lc-test-001'
        $state.UnsubmittedAttempts[0].Name | Should -Be 'lc-test-002'
        Should -Invoke Invoke-LocalBoxAz -Times 2 -Exactly
    }
    It 'does not resubmit when a deployment record exists' {
        Mock Invoke-LocalBoxAz { @(@{ name = 'lc-test-002' }) } -ParameterFilter { $Arguments[0] -eq 'deployment' }
        Repair-LocalBoxCapacityPendingSubmission $state
        $state.VMs.Count | Should -Be 2
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[0] -eq 'resource' }
    }
    It 'refuses to retry when any resource already exists' -TestCases @(
        @{ Suffix = '/providers/Microsoft.HybridCompute/machines/lc-test-002' }
        @{ Suffix = '/providers/Microsoft.AzureStackHCI/networkInterfaces/lc-test-002-nic' }
        @{ Suffix = '/providers/Microsoft.HybridCompute/machines/lc-test-002/extensions/MDE.Windows' }
    ) {
        param($Suffix)
        Mock Invoke-LocalBoxAz { @(@{ id = "$scope$Suffix" }) } -ParameterFilter { $Arguments[0] -eq 'resource' }
        { Repair-LocalBoxCapacityPendingSubmission $state } | Should -Throw '*resources but no deployment*'
        $state.VMs.Count | Should -Be 2
    }
    It 'does not treat a failed read as an absent deployment' {
        Mock Invoke-LocalBoxAz { throw 'AuthorizationFailed' }
        { Repair-LocalBoxCapacityPendingSubmission $state } | Should -Throw '*AuthorizationFailed*'
        $state.VMs.Count | Should -Be 2
    }
    It 'rejects ambiguous journal entries' {
        $state.VMs[0].Status = 'Submitting'
        { Repair-LocalBoxCapacityPendingSubmission $state } | Should -Throw '*Ambiguous*'
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
}

Describe 'LocalBox capacity remote execution' {
    BeforeAll { . "$PSScriptRoot/../test-localbox-capacity.ps1" }
    BeforeEach {
        $cluster = '/subscriptions/a0000000-0000-0000-0000-000000000001/resourceGroups/localbox/providers/Microsoft.AzureStackHCI/clusters/cluster'
        $context = @{ LocalBox = @{ ClusterId = $cluster; SubscriptionId = 'a0000000-0000-0000-0000-000000000001'; ResourceGroupName = 'localbox' }; Snapshot = @{ HostFreeGB = 1200 } }
        Mock Invoke-LocalBoxAz { @{ value = @(@{ message = "[stdout]`nLB_CAPACITY_BEGIN`n$($context | ConvertTo-Json -Depth 8 -Compress)`nLB_CAPACITY_END`n[stderr]" }) } }
    }
    It 'targets the exact subscription and Client and returns only parsed telemetry' {
        $result = Get-LocalBoxRemoteCapacityContext $cluster 'C:\LocalBox\sovereign-localbox.json'
        $result.Snapshot.HostFreeGB | Should -Be 1200
        $result.LocalBox.RemoteClusterId | Should -Be $cluster
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter {
            $Arguments -contains 'run-command' -and $Arguments -contains 'a0000000-0000-0000-0000-000000000001' -and
            $Arguments -contains 'localbox' -and $Arguments -contains 'LocalBox-Client'
        }
    }
    It 'fails closed on truncated telemetry' {
        Mock Invoke-LocalBoxAz { @{ value = @(@{ message = 'LB_CAPACITY_BEGIN {}' }) } }
        { Get-LocalBoxRemoteCapacityContext $cluster 'manifest.json' } | Should -Throw '*no complete result*'
    }
    It 'rejects a result from another cluster' {
        $context.LocalBox.ClusterId = '/some/other/cluster'
        { Get-LocalBoxRemoteCapacityContext $cluster 'manifest.json' } | Should -Throw '*does not match*'
    }
    It 'rejects an invalid target before invoking Run Command' {
        { Get-LocalBoxRemoteCapacityContext '/subscriptions/other/resourceGroups/shared' 'manifest.json' } | Should -Throw '*exact Azure Local cluster*'
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
}

Describe 'LocalBox capacity secure submission' {
    BeforeAll { . "$PSScriptRoot/../test-localbox-capacity.ps1" }
    BeforeEach {
        $state = @{
            SubscriptionId = 'test'; ResourceGroupName = 'rg-test'; Location = 'westeurope'; RunId = 'test'
            CustomLocationId = 'custom'; ImageId = 'image'; NetworkId = 'network'; StorageId = 'storage'
            ProcessorCount = 2; MemoryMB = 4096
        }
        $entry = @{ Name = 'lc-test-001' }
        $mockPassword = [Security.SecureString]::new()
        foreach ($character in 'Mock!Password9-not-real'.GetEnumerator()) { $mockPassword.AppendChar($character) }
        $mockPassword.MakeReadOnly()
        $credential = [pscredential]::new('localadmin', $mockPassword)
        $paths = [Collections.Generic.List[string]]::new()
        $machineId = '/subscriptions/test/resourceGroups/rg-test/providers/Microsoft.HybridCompute/machines/lc-test-001'
        $preview = @{ status = 'Succeeded'; changes = @(
            @{ resourceId = $machineId; changeType = 'Create' }
            @{ resourceId = "$machineId/providers/Microsoft.AzureStackHCI/virtualMachineInstances/default"; changeType = 'Create' }
            @{ resourceId = '/subscriptions/test/resourceGroups/rg-test/providers/Microsoft.AzureStackHCI/networkInterfaces/lc-test-001-nic'; changeType = 'Create' }
        ) }
        Mock Invoke-LocalBoxAz {
            $Arguments | Should -Not -Contain 'Mock!Password9-not-real'
            $parameterFile = $Arguments[$Arguments.IndexOf('--parameters') + 1].Substring(1)
            $paths.Add($parameterFile)
            (Get-Content -LiteralPath $parameterFile -Raw | ConvertFrom-Json).parameters.adminPassword.value | Should -Be 'Mock!Password9-not-real'
            if (-not $IsWindows) {
                $directory = [IO.Path]::GetDirectoryName($parameterFile)
                [int][IO.File]::GetUnixFileMode($directory) | Should -Be 448
            }
            if ($Arguments[2] -eq 'what-if') { $preview }
        }
    }
    It 'previews then submits and removes credential files' {
        Submit-LocalBoxCapacityVM $state $entry $credential
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter { $Arguments[2] -eq 'what-if' }
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter { $Arguments[2] -eq 'create' -and $NoOutput -and $Arguments -contains '--no-wait' }
        foreach ($path in $paths) { Test-Path -LiteralPath $path | Should -BeFalse }
    }
    It 'accepts the exact 15-character Windows computer-name limit' {
        $entry.Name = 'abcdefghijklmno'
        foreach ($change in $preview.changes) { $change.resourceId = $change.resourceId.Replace('lc-test-001', $entry.Name) }
        Submit-LocalBoxCapacityVM $state $entry $credential
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter { $Arguments[2] -eq 'create' }
    }
    It 'rejects changes outside the three new VM resources' -TestCases @(
        @{ Field = 'changeType'; Value = 'Modify' }
        @{ Field = 'resourceId'; Value = '/subscriptions/test/resourceGroups/shared/providers/Microsoft.HybridCompute/machines/student' }
    ) {
        param($Field, $Value)
        $preview.changes[0][$Field] = $Value
        { Submit-LocalBoxCapacityVM $state $entry $credential } | Should -Throw '*submission failed*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[2] -eq 'create' }
        foreach ($path in $paths) { Test-Path -LiteralPath $path | Should -BeFalse }
    }
    It 'permits harmless existing-resource entries during incremental deployment' -TestCases @(
        @{ ChangeType = 'Ignore' }
        @{ ChangeType = 'NoChange' }
    ) {
        param($ChangeType)
        $preview.changes += @{ resourceId = '/subscriptions/test/resourceGroups/rg-test/providers/Microsoft.HybridCompute/machines/earlier-vm'; changeType = $ChangeType }
        Submit-LocalBoxCapacityVM $state $entry $credential
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter { $Arguments[2] -eq 'create' }
    }
    It 'still rejects modifications or deletions of an existing VM' -TestCases @(
        @{ ChangeType = 'Modify' }
        @{ ChangeType = 'Delete' }
        @{ ChangeType = 'Unsupported' }
    ) {
        param($ChangeType)
        $preview.changes += @{ resourceId = '/subscriptions/test/resourceGroups/rg-test/providers/Microsoft.HybridCompute/machines/earlier-vm'; changeType = $ChangeType }
        { Submit-LocalBoxCapacityVM $state $entry $credential } | Should -Throw '*submission failed*'
        $entry.SubmissionError | Should -Match 'ARM what-if'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[2] -eq 'create' }
    }
    It 'rejects duplicate create entries instead of accepting a missing resource' {
        $preview.changes[2] = $preview.changes[0]
        { Submit-LocalBoxCapacityVM $state $entry $credential } | Should -Throw '*submission failed*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[2] -eq 'create' }
    }
    It 'redacts CLI errors and cleans credential files on failure' {
        Mock Invoke-LocalBoxAz {
            $paths.Add($Arguments[$Arguments.IndexOf('--parameters') + 1].Substring(1))
            throw 'Mock!Password9-not-real'
        }
        try { Submit-LocalBoxCapacityVM $state $entry $credential; throw 'Expected failure' }
        catch {
            $_.Exception.Message | Should -Match 'CLI details are withheld'
            $_.Exception.Message | Should -Not -Match 'Mock!Password9-not-real'
        }
        foreach ($path in $paths) { Test-Path -LiteralPath $path | Should -BeFalse }
    }
}

Describe 'LocalBox generated credentials' {
    It 'generates distinct complex read-only credentials without persistence' {
        $first = New-LocalBoxVmCredential
        $second = New-LocalBoxVmCredential
        $first.UserName | Should -Be 'localadmin'
        $first.Password.IsReadOnly() | Should -BeTrue
        $password = $first.GetNetworkCredential().Password
        $password.Length | Should -Be 45
        $password | Should -Match '[A-Z]'
        $password | Should -Match '[a-z]'
        $password | Should -Match '[0-9]'
        $password | Should -Match '[^a-zA-Z0-9]'
        $password | Should -Not -Be $second.GetNetworkCredential().Password
    }
}

Describe 'LocalBox encrypted credential persistence' {
    BeforeEach {
        $originalWindows = $IsWindows
        Set-Variable IsWindows $true -Force
        $path = Join-Path $TestDrive "$([guid]::NewGuid())/credential.clixml"
        $machineId = '/subscriptions/test/resourceGroups/shared/providers/Microsoft.HybridCompute/machines/sov-ref-vm'
        $credential = New-LocalBoxVmCredential
        $saved = @{ MachineId = $machineId; Credential = $credential }
        Mock Initialize-LocalBoxPrivateDirectory { New-Item -ItemType Directory -Path $Path -Force | Out-Null }
        Mock New-LocalBoxVmCredential { $credential }
        Mock Export-Clixml {
            $InputObject.MachineId | Should -Be $machineId
            $InputObject.Credential | Should -Be $credential
            Set-Content -LiteralPath $LiteralPath -Value 'mock encrypted record'
        }
        Mock Import-Clixml { $saved }
    }
    AfterEach { Set-Variable IsWindows $originalWindows -Force }
    It 'persists before returning and reuses the same credential on retry' {
        Get-LocalBoxReferenceVmCredential $machineId $path | Should -Be $credential
        Test-Path -LiteralPath $path | Should -BeTrue
        Get-LocalBoxReferenceVmCredential $machineId $path | Should -Be $credential
        Should -Invoke New-LocalBoxVmCredential -Times 1 -Exactly
        Should -Invoke Export-Clixml -Times 1 -Exactly
        Should -Invoke Import-Clixml -Times 1 -Exactly
        @(Get-ChildItem (Split-Path $path) -Filter '*.tmp').Count | Should -Be 0
    }
    It 'rejects non-Windows persistence before accessing files' {
        Set-Variable IsWindows $false -Force
        { Get-LocalBoxReferenceVmCredential $machineId $path } | Should -Throw '*requires Windows DPAPI*'
        Should -Invoke Initialize-LocalBoxPrivateDirectory -Times 0
    }
    It 'rejects an invalid saved record without replacing it' -TestCases @(
        @{ Invalid = 'machine' }; @{ Invalid = 'type' }; @{ Invalid = 'username' }; @{ Invalid = 'empty' }
    ) {
        param($Invalid)
        Get-LocalBoxReferenceVmCredential $machineId $path | Out-Null
        switch ($Invalid) {
            'machine' { $saved.MachineId = 'another-resource' }
            'type' { $saved.Credential = 'not-a-credential' }
            'username' { $saved.Credential = [pscredential]::new('wrong-user', $credential.Password) }
            'empty' { $saved.Credential = [pscredential]::new('localadmin', [Security.SecureString]::new()) }
        }
        { Get-LocalBoxReferenceVmCredential $machineId $path } | Should -Throw '*invalid or belongs to a different resource*'
        Should -Invoke Export-Clixml -Times 1 -Exactly
        Get-Content $path | Should -Be 'mock encrypted record'
    }
    It 'fails closed on decryption errors without disclosing underlying details' {
        Get-LocalBoxReferenceVmCredential $machineId $path | Out-Null
        Mock Import-Clixml { throw 'sensitive underlying detail' }
        { Get-LocalBoxReferenceVmCredential $machineId $path } | Should -Throw '*same Windows account*No credential was replaced*'
        Should -Invoke Export-Clixml -Times 1 -Exactly
    }
    It 'cleans partial output and surfaces persistence failure' {
        Mock Export-Clixml {
            Set-Content -LiteralPath $LiteralPath -Value 'partial'
            throw 'write failed'
        }
        { Get-LocalBoxReferenceVmCredential $machineId $path } | Should -Throw '*write failed*'
        Test-Path $path | Should -BeFalse
        @(Get-ChildItem (Split-Path $path)).Count | Should -Be 0
    }
    It 'never overwrites a credential created concurrently' {
        Mock Export-Clixml {
            Set-Content -LiteralPath $LiteralPath -Value 'temporary'
            Set-Content -LiteralPath (Join-Path (Split-Path $LiteralPath) 'credential.clixml') -Value 'existing record'
        }
        { Get-LocalBoxReferenceVmCredential $machineId $path } | Should -Throw
        Get-Content $path | Should -Be 'existing record'
        @(Get-ChildItem (Split-Path $path) -Filter '*.tmp').Count | Should -Be 0
    }
}

Describe 'LocalBox preparation defaults' {
    It 'does not expose the removed manual address-reservation acknowledgement' {
        (Get-Command "$PSScriptRoot/../prepare-localbox.ps1").Parameters.ContainsKey('AddressReservationsConfirmed') | Should -BeFalse
        ${function:Invoke-LocalBoxPreparation}.ToString() | Should -Not -Match 'AddressReservationsConfirmed'
    }
    It 'includes the reference VM when the switch is omitted' {
        & {
            . "$PSScriptRoot/../prepare-localbox.ps1"
            [bool]$IncludeReferenceVm
        } | Should -BeTrue
    }
    It 'accepts an explicit reference-VM opt-out' {
        & {
            . "$PSScriptRoot/../prepare-localbox.ps1" -IncludeReferenceVm:$false
            [bool]$IncludeReferenceVm
        } | Should -BeFalse
    }
    It 'keeps script-level Confirm and WhatIf available without prompting at the default threshold' {
        $command = Get-Command "$PSScriptRoot/../prepare-localbox.ps1"
        $binding = $command.ScriptBlock.Attributes | Where-Object { $_ -is [Management.Automation.CmdletBindingAttribute] }
        $binding.SupportsShouldProcess | Should -BeTrue
        [int]$binding.ConfirmImpact | Should -BeLessThan ([int][Management.Automation.ConfirmImpact]::High)
        $command.Parameters.ContainsKey('Confirm') | Should -BeTrue
        $command.Parameters.ContainsKey('WhatIf') | Should -BeTrue
    }
    It 'does not require default confirmation for <FunctionName>, while preserving explicit confirmation and previews' -TestCases @(
        @{ FunctionName = 'Initialize-LocalBoxStorage' }
        @{ FunctionName = 'Sync-LocalBoxImage' }
        @{ FunctionName = 'Sync-LocalBoxResource' }
        @{ FunctionName = 'Sync-LocalBoxReferenceVm' }
        @{ FunctionName = 'Invoke-LocalBoxPreparation' }
    ) {
        param($FunctionName)
        $command = Get-Command $FunctionName
        $binding = $command.ScriptBlock.Attributes | Where-Object { $_ -is [Management.Automation.CmdletBindingAttribute] }
        $binding.SupportsShouldProcess | Should -BeTrue
        [int]$binding.ConfirmImpact | Should -BeLessThan ([int][Management.Automation.ConfirmImpact]::High)
        $command.Parameters.ContainsKey('Confirm') | Should -BeTrue
        $command.Parameters.ContainsKey('WhatIf') | Should -BeTrue
    }
}

Describe 'LocalBox greenfield address validation' {
    BeforeAll {
        $source = ${function:Invoke-LocalBoxPreparation}.ToString()
        $start = $source.IndexOf('Test-LocalBoxAddressPool $config.vmIpPrefix')
        $end = $source.IndexOf('$Settings.NodeCredential =', $start)
        $addressChecks = [scriptblock]::Create($source.Substring($start, $end - $start))
    }
    BeforeEach {
        $Settings = @{ VmPoolStart = '192.168.200.10'; VmPoolEnd = '192.168.200.199' }
        $config = @{
            vmIpPrefix = '192.168.200.0/24'; vmGateway = '192.168.200.1'; dcVLAN200IP = '192.168.200.205'; vmVLAN = 200
            AKSIPPrefix = '10.10.0.0/24'; AKSGWIP = '10.10.0.1'; AKSControlPlaneIP = '10.10.0.5'; AKSVLAN = 110
            AKSVIPStartIP = '10.10.0.10'; AKSVIPEndIP = '10.10.0.100'; AKSNodeStartIP = '10.10.0.101'; AKSNodeEndIP = '10.10.0.199'
        }
    }
    It 'accepts the standard topology without a manual acknowledgement' {
        { & $addressChecks } | Should -Not -Throw
    }
    It 'still rejects configured address conflicts' -TestCases @(
        @{ Conflict = 'gateway'; Message = '*reserved address*' }
        @{ Conflict = 'infrastructure'; Message = '*reserved address*' }
        @{ Conflict = 'VIP overlap'; Message = '*overlaps reserved range*' }
        @{ Conflict = 'shared VLAN'; Message = '*separate VLANs and subnets*' }
    ) {
        param($Conflict, $Message)
        switch ($Conflict) {
            'gateway' { $Settings.VmPoolStart = '192.168.200.1' }
            'infrastructure' { $Settings.VmPoolEnd = '192.168.200.210' }
            'VIP overlap' { $config.AKSNodeStartIP = '10.10.0.100' }
            'shared VLAN' { $config.AKSVLAN = $config.vmVLAN }
        }
        { & $addressChecks } | Should -Throw $Message
    }
}

Describe 'Optional LocalBox reference VM' {
    BeforeEach {
        $settings = @{ SubscriptionId = 'test'; ResourceGroupName = 'shared'; IncludeReferenceVm = $true; TimeoutMinutes = 30 }
        $scope = '/subscriptions/test/resourceGroups/shared'
        $machineId = "$scope/providers/Microsoft.HybridCompute/machines/sov-ref-vm"
        $nicId = "$scope/providers/Microsoft.AzureStackHCI/networkInterfaces/sov-ref-vm-nic"
        $instanceId = "$machineId/providers/Microsoft.AzureStackHCI/virtualMachineInstances/default"
        $tags = @{ MicroHackPurpose = 'LocalBoxReferenceVM'; SecurityControl = 'Ignore'; CostControl = 'Ignore' }
        $machine = @{ kind = 'HCI'; location = 'westeurope'; tags = $tags; identity = @{ type = 'SystemAssigned' }
            properties = @{ status = 'Connected'; osProfile = @{ windowsConfiguration = @{ patchSettings = @{ assessmentMode = 'AutomaticByPlatform' } } } } }
        $instance = @{
            extendedLocation = @{ name = 'custom' }
            properties = @{
                provisioningState = 'Succeeded'; status = @{ powerState = 'Running' }
                hardwareProfile = @{ vmSize = 'Custom'; processors = 2; memoryMB = 4096 }
                osProfile = @{ computerName = 'sov-ref-vm'; windowsConfiguration = @{ provisionVMAgent = $true; provisionVMConfigAgent = $true } }
                storageProfile = @{ vmConfigStoragePathId = 'storage'; imageReference = @{ id = 'image' } }
                networkProfile = @{ networkInterfaces = @(@{ id = $nicId }) }
            }
        }
        $nic = @{ location = 'westeurope'; extendedLocation = @{ name = 'custom' }; tags = $tags
            properties = @{ ipConfigurations = @(@{ properties = @{ subnet = @{ id = 'network' } } }) } }
        $referenceArguments = @{ Settings = $settings; Location = 'westeurope'; CustomLocationId = 'custom'; ImageId = 'image'; NetworkId = 'network'; StorageId = 'storage' }
        Mock Invoke-LocalBoxAz { @() }
        Mock Get-LocalBoxResource {
            if ($Id -eq $machineId) { return $machine }
            if ($Id -eq $nicId) { return $nic }
            if ($Id -eq $instanceId) { return $instance }
            throw "Unexpected resource $Id"
        }
        Mock Wait-LocalBoxResource {
            if ($Id -like '*/Microsoft.Resources/deployments/sov-ref-vm') { return @{ properties = @{ provisioningState = 'Succeeded' } } }
            if ($Id -eq $instanceId) { return $instance }
            throw "Unexpected wait $Id"
        }
        Mock Get-LocalBoxArmCollection { @() }
        Mock Submit-LocalBoxVM {}
        Mock Get-Credential { throw 'Unexpected interactive credential prompt' }
        Mock Get-LocalBoxReferenceVmCredential { [pscredential]::new('localadmin', (ConvertTo-SecureString 'Mock!Password9-not-real' -AsPlainText -Force)) }
    }
    It 'does nothing when explicitly disabled' {
        $settings.IncludeReferenceVm = $false
        Sync-LocalBoxReferenceVm @referenceArguments | Should -BeNullOrEmpty
        Should -Invoke Invoke-LocalBoxAz -Times 0
        Should -Invoke Get-Credential -Times 0
        Should -Invoke Get-LocalBoxReferenceVmCredential -Times 0
        Should -Invoke Submit-LocalBoxVM -Times 0
    }
    It 'previews without credentials, provisioning, polling or a success-shaped manifest' {
        Sync-LocalBoxReferenceVm @referenceArguments -WhatIf | Should -BeNullOrEmpty
        Should -Invoke Get-Credential -Times 0
        Should -Invoke Get-LocalBoxReferenceVmCredential -Times 0
        Should -Invoke Submit-LocalBoxVM -Times 0
        Should -Invoke Wait-LocalBoxResource -Times 0
    }
    It 'creates one short-named tagged VM using a separate credential and periodic assessment' {
        $reference = Sync-LocalBoxReferenceVm @referenceArguments
        $reference.Name | Should -Be 'sov-ref-vm'
        $reference.Name.Length | Should -BeLessOrEqual 15
        $reference.MachineId | Should -Be $machineId
        $reference.Readiness.ArcStatus | Should -Be 'Connected'
        $reference.Readiness.MdeProvisioningState | Should -Be 'Pending'
        $reference.Readiness.DefenderAssessments | Should -Be 'NotVerified'
        $reference.Readiness.UpdateAssessmentResults | Should -Be 'NotVerified'
        $reference | ConvertTo-Json -Depth 30 | Should -Not -Match 'Mock!Password|adminPassword|localadmin'
        Should -Invoke Get-LocalBoxReferenceVmCredential -Times 1 -Exactly -ParameterFilter {
            $MachineId -eq '/subscriptions/test/resourceGroups/shared/providers/Microsoft.HybridCompute/machines/sov-ref-vm'
        }
        Should -Invoke Get-Credential -Times 0
        Should -Invoke Submit-LocalBoxVM -Times 1 -Exactly -ParameterFilter {
            $Entry.Name -eq 'sov-ref-vm' -and $Credential.UserName -eq 'localadmin' -and
            $State.ResourceGroupName -eq 'shared' -and $State.ProcessorCount -eq 2 -and $State.MemoryMB -eq 4096 -and
            $EnablePeriodicAssessment -and $Tags.SecurityControl -eq 'Ignore' -and $Tags.CostControl -eq 'Ignore'
        }
    }
    It 'uses a supplied credential without prompting' {
        $settings.ReferenceVmCredential = [pscredential]::new('refadmin', (ConvertTo-SecureString 'Mock!Password9-not-real' -AsPlainText -Force))
        Sync-LocalBoxReferenceVm @referenceArguments | Out-Null
        Should -Invoke Get-Credential -Times 0
        Should -Invoke Get-LocalBoxReferenceVmCredential -Times 0
        Should -Invoke Submit-LocalBoxVM -Times 1 -ParameterFilter { $Credential.UserName -eq 'refadmin' }
    }
    It 'reuses matching resources without resetting credentials or redeploying' {
        Mock Invoke-LocalBoxAz { @(@{ id = $machineId }) }
        Sync-LocalBoxReferenceVm @referenceArguments | Out-Null
        Should -Invoke Submit-LocalBoxVM -Times 0
        Should -Invoke Get-Credential -Times 0
        Should -Invoke Get-LocalBoxReferenceVmCredential -Times 0
    }
    It 'does not submit when credential persistence fails' {
        Mock Get-LocalBoxReferenceVmCredential { throw 'Credential persistence failed' }
        { Sync-LocalBoxReferenceVm @referenceArguments } | Should -Throw '*Credential persistence failed*'
        Should -Invoke Submit-LocalBoxVM -Times 0
    }
    It 'still rejects incorrect NIC subnet or extra IP configurations without requiring a name' -TestCases @(
        @{ Conflict = 'subnet' }; @{ Conflict = 'count' }
    ) {
        param($Conflict)
        Mock Invoke-LocalBoxAz { @(@{ id = $machineId }) }
        if ($Conflict -eq 'subnet') { $nic.properties.ipConfigurations[0].properties.subnet.id = 'wrong-network' }
        else { $nic.properties.ipConfigurations += $nic.properties.ipConfigurations[0] }
        { Sync-LocalBoxReferenceVm @referenceArguments } | Should -Throw
        Should -Invoke Submit-LocalBoxVM -Times 0
    }
    It 'rejects an unrelated machine at the stable name' {
        Mock Invoke-LocalBoxAz { @(@{ id = $machineId }) }
        $machine.tags = @{ MicroHackPurpose = 'ParticipantVM' }
        { Sync-LocalBoxReferenceVm @referenceArguments } | Should -Throw
        Should -Invoke Submit-LocalBoxVM -Times 0
    }
    It 'rejects changed hardware rather than resizing it' {
        Mock Invoke-LocalBoxAz { @(@{ id = $machineId }) }
        $instance.properties.hardwareProfile.memoryMB = 8192
        { Sync-LocalBoxReferenceVm @referenceArguments } | Should -Throw '*Conflicting*memoryMB*'
        Should -Invoke Submit-LocalBoxVM -Times 0
    }
    It 'rejects a partial deployment rather than overwriting its NIC' {
        Mock Invoke-LocalBoxAz { @(@{ id = $nicId }) }
        { Sync-LocalBoxReferenceVm @referenceArguments } | Should -Throw '*Partial or conflicting*'
        Should -Invoke Submit-LocalBoxVM -Times 0
    }
    It 'does not hide failed deployment polling' {
        Mock Wait-LocalBoxResource { throw 'Deployment Failed' }
        { Sync-LocalBoxReferenceVm @referenceArguments } | Should -Throw '*Deployment Failed*'
    }
    It 'reports actual disconnected guest status without declaring protection ready' {
        $machine.properties.status = 'Disconnected'
        (Get-LocalBoxReferenceVmReadiness $machineId).ArcStatus | Should -Be 'Disconnected'
    }
    It 'reports MDE extension state separately from assessment completion' -TestCases @(
        @{ State = 'Creating' }; @{ State = 'Succeeded' }; @{ State = 'Failed' }
    ) {
        param($State)
        Mock Get-LocalBoxArmCollection { @(@{ properties = @{ publisher = 'Microsoft.Azure.AzureDefenderForServers'; type = 'MDE.Windows'; provisioningState = $State } }) }
        $readiness = Get-LocalBoxReferenceVmReadiness $machineId
        $readiness.MdeProvisioningState | Should -Be $State
        $readiness.DefenderAssessments | Should -Be 'NotVerified'
    }
    It 'returns the MDE extension ID and its detailed status message' {
        Mock Get-LocalBoxArmCollection { @(@{ id = "$machineId/extensions/MDE.Windows"; properties = @{
            publisher = 'Microsoft.Azure.AzureDefenderForServers'; type = 'MDE.Windows'; provisioningState = 'Failed'
            instanceView = @{ status = @{ message = "Onboarding failed:`n cannot reach   endpoint" } } } }) }
        $readiness = Get-LocalBoxReferenceVmReadiness $machineId
        $readiness.MdeExtensionId | Should -Be "$machineId/extensions/MDE.Windows"
        $readiness.MdeStatusMessage | Should -Be 'Onboarding failed: cannot reach endpoint'
    }
    It 'reports an unreported guest status explicitly while initial onboarding is pending' {
        $machine.properties.Remove('status')
        (Get-LocalBoxReferenceVmReadiness $machineId).ArcStatus | Should -Be 'NotReported'
    }
    It 'surfaces malformed responses or failed extension reads instead of reporting readiness' {
        $instance.properties.status.Remove('powerState')
        { Get-LocalBoxReferenceVmReadiness $machineId } | Should -Throw '*incomplete machine/power data*'
        $instance.properties.status.powerState = 'Running'
        Mock Get-LocalBoxArmCollection { throw 'Forbidden' }
        { Get-LocalBoxReferenceVmReadiness $machineId } | Should -Throw '*Forbidden*'
    }
    It 'only adds periodic assessment to reference templates and leaves capacity behavior unchanged' {
        $template = New-LocalBoxVmTemplate -EnablePeriodicAssessment
        $template.resources[0].apiVersion | Should -Be '2024-07-10'
        $template.resources[0].properties.osProfile.windowsConfiguration.patchSettings.assessmentMode | Should -Be 'AutomaticByPlatform'
        (New-LocalBoxVmTemplate).resources[0].ContainsKey('properties') | Should -BeFalse
        $template.parameters.adminPassword.type | Should -Be 'securestring'
        $template.parameters.name.maxLength | Should -Be 15
        $template.resources[2].properties.osProfile.computerName | Should -Be "[parameters('name')]"
    }
}

Describe 'LocalBox VM name validation' {
    It 'rejects Windows-invalid names before making any Azure request' -TestCases @(
        @{ Name = 'sixteenlettersxxx' }; @{ Name = '12345' }; @{ Name = '-bad' }; @{ Name = 'bad_' }; @{ Name = '' }
    ) {
        param($Name)
        Mock Invoke-LocalBoxAz { throw 'Unexpected Azure request' }
        { Submit-LocalBoxVM -State @{} -Entry @{ Name = $Name } } | Should -Throw '*1-15*'
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
}

Describe 'Reference VM preparation wiring and manifest' {
    BeforeAll {
        $preparation = [scriptblock]::Create(${function:Invoke-LocalBoxPreparation}.ToString()).Ast
        $invokeStep = [scriptblock]::Create($preparation.Find({
            param($node)
            $node -is [Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq '$referenceVm'
        }, $true).Extent.Text)
        $manifestStep = [scriptblock]::Create($preparation.Find({
            param($node)
            $node -is [Management.Automation.Language.IfStatementAst] -and $node.Clauses[0].Item1.Extent.Text -eq '$referenceVm'
        }, $true).Extent.Text)
    }
    BeforeEach {
        $Settings = @{ SubscriptionId = 'test'; ResourceGroupName = 'shared'; ManifestPath = "$TestDrive/manifest.json"; IncludeReferenceVm = $true }
        $manifest = @{}
        $referenceVm = $null
        $location = 'australiaeast'
        $custom = @{ id = 'custom' }
        $imageId = 'image'
        $networks = @(@{ Id = 'vm-network' }, @{ Id = 'aks-network' })
        $storageId = 'storage'
    }
    It 'wires the enabled reference VM to the prepared image and VM network, not the AKS network' {
        Mock Sync-LocalBoxReferenceVm { @{ Name = 'sov-ref-vm' } }
        . $invokeStep
        . $manifestStep
        $manifest.ReferenceVm.Name | Should -Be 'sov-ref-vm'
        Should -Invoke Sync-LocalBoxReferenceVm -Times 1 -ParameterFilter {
            $Settings.IncludeReferenceVm -and $Location -eq 'australiaeast' -and $CustomLocationId -eq 'custom' -and
            $ImageId -eq 'image' -and $NetworkId -eq 'vm-network' -and $StorageId -eq 'storage'
        }
    }
    It 'preserves reference inventory and its original observation time when explicitly opted out' {
        $Settings.IncludeReferenceVm = $false
        @{ SubscriptionId = 'test'; ResourceGroupName = 'shared'; ReferenceVm = @{ Name = 'sov-ref-vm'; Readiness = @{ ObservedAt = 'original' } } } |
            ConvertTo-Json -Depth 5 | Set-Content $Settings.ManifestPath
        . $manifestStep
        $manifest.ReferenceVm.Name | Should -Be 'sov-ref-vm'
        $manifest.ReferenceVm.Readiness.ObservedAt | Should -Be 'original'
    }
    It 'does not import reference inventory from a different scope' {
        @{ SubscriptionId = 'other'; ResourceGroupName = 'shared'; ReferenceVm = @{ Name = 'sov-ref-vm' } } |
            ConvertTo-Json -Depth 5 | Set-Content $Settings.ManifestPath
        . $manifestStep
        $manifest.ContainsKey('ReferenceVm') | Should -BeFalse
    }
    It 'leaves a normal manifest unchanged when there is no reference VM' {
        . $manifestStep
        $manifest.ContainsKey('ReferenceVm') | Should -BeFalse
    }
}

Describe 'Reference VM live health assertions' {
    BeforeAll {
        $health = [Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot/localbox.health.tests.ps1", [ref]$null, [ref]$null)
        $referenceCheck = $health.Find({
            param($node)
            $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'It' -and
            $node.CommandElements[1].Value -like 'is running and Arc-connected*'
        }, $true).CommandElements[-1].ScriptBlock.GetScriptBlock()
    }
    BeforeEach {
        $LocalBox = @{ ReferenceVm = @{ MachineId = 'reference' } }
        $TimeoutSeconds = 1
        $status = @{ PowerState = 'Running'; ArcStatus = 'Connected'; MdeProvisioningState = 'Succeeded'; PeriodicAssessmentMode = 'AutomaticByPlatform' }
        Mock Get-LocalBoxReferenceVmReadiness { $status }
        Mock Wait-SovereignCheck { & $Check }
    }
    It 'passes with connected guest management and successful MDE installation' {
        { & $referenceCheck } | Should -Not -Throw
    }
    It 'rejects incomplete live reference readiness' -TestCases @(
        @{ Field = 'PowerState'; Value = 'Off' }
        @{ Field = 'ArcStatus'; Value = 'NotReported' }
        @{ Field = 'ArcStatus'; Value = 'Disconnected' }
        @{ Field = 'MdeProvisioningState'; Value = 'Pending' }
        @{ Field = 'MdeProvisioningState'; Value = 'Failed' }
        @{ Field = 'PeriodicAssessmentMode'; Value = 'ImageDefault' }
    ) {
        param($Field, $Value)
        $status[$Field] = $Value
        { & $referenceCheck } | Should -Throw
    }
}

Describe 'Health runner defaults and feedback' {
    BeforeAll {
        function kubectl {}
    }
    It 'defaults to the home kubeconfig and downloads without side effects when dot-sourced' {
        Mock Invoke-WebRequest { throw 'Unexpected download' }
        . "$PSScriptRoot/../test-sovereign-cloud.ps1"
        $LocalBoxKubeconfig | Should -Be (Join-Path $HOME '.kube/config')
        [bool]$DownloadTests | Should -BeTrue
        Should -Invoke Invoke-WebRequest -Times 0
    }
    It 'accepts an explicit kubeconfig and disables downloads for a local checkout' {
        . "$PSScriptRoot/../test-sovereign-cloud.ps1" -LocalBoxKubeconfig 'custom.kubeconfig' -DownloadTests:$false
        $LocalBoxKubeconfig | Should -Be 'custom.kubeconfig'
        [bool]$DownloadTests | Should -BeFalse
    }
    It 'preserves inventory precedence and only applies the default to LocalBox scopes' -TestCases @(
        @{ TestScope = 'LocalBox'; Existing = 'inventory.kubeconfig'; Explicit = $false; Expected = 'inventory.kubeconfig' }
        @{ TestScope = 'All'; Existing = 'inventory.kubeconfig'; Explicit = $true; Expected = 'chosen.kubeconfig' }
        @{ TestScope = 'LocalBox'; Existing = $null; Explicit = $false; Expected = 'chosen.kubeconfig' }
        @{ TestScope = 'ParticipantLabs'; Existing = 'inventory.kubeconfig'; Explicit = $true; Expected = 'inventory.kubeconfig' }
        @{ TestScope = 'ParticipantLabs'; Existing = $null; Explicit = $false; Expected = $null }
    ) {
        param($TestScope, $Existing, $Explicit, $Expected)
        $ast = [Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot/../test-sovereign-cloud.ps1", [ref]$null, [ref]$null)
        $assignment = $ast.Find({ param($node)
            $node -is [Management.Automation.Language.IfStatementAst] -and
            $node.Clauses[0].Item1.Extent.Text -eq '$Scope -in @(''LocalBox'', ''All'') -and $inventory.LocalBox'
        }, $true)
        $assignment | Should -Not -BeNullOrEmpty
        $Scope = $TestScope
        $inventory = if ($TestScope -eq 'ParticipantLabs' -and -not $Existing) { @{ Labs = @() } } else { @{ LocalBox = @{ Kubeconfig = $Existing } } }
        $parameters = if ($Explicit) { @{ LocalBoxKubeconfig = 'chosen.kubeconfig' } } else { @{} }
        $resolve = [scriptblock]::Create('param([string]$LocalBoxKubeconfig = ''chosen.kubeconfig'')' + "`n" + $assignment.Extent.Text)
        & $resolve @parameters
        $inventory.LocalBox.Kubeconfig | Should -Be $Expected
        if ($TestScope -eq 'ParticipantLabs' -and -not $Existing) { $inventory.ContainsKey('LocalBox') | Should -BeFalse }
    }
    It 'reports the waiting condition and remaining time before retrying' {
        Mock Write-Host {}
        Mock Start-Sleep {}
        $attempts = @{ Count = 0 }
        $output = @(Wait-SovereignCheck -TimeoutSeconds 60 -Check {
            $attempts.Count++
            if ($attempts.Count -eq 1) { throw 'System pod kube-system/test-pod is not healthy.' }
        })
        $attempts.Count | Should -Be 2
        $output.Count | Should -Be 0
        Should -Invoke Write-Host -Times 1 -ParameterFilter {
            $Object -match 'attempt 1 not ready.*remaining; retry in 15s.*test-pod'
        }
        Should -Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 15 }
    }
    It 'does not retry terminal authorization errors' {
        Mock Write-Host {}
        Mock Start-Sleep {}
        { Wait-SovereignCheck -Check { throw 'Forbidden: cannot list pods' } } | Should -Throw '*Forbidden*'
        Should -Invoke Start-Sleep -Times 0
        Should -Invoke Write-Host -Times 0
    }
    It 'throws the final failed condition at the timeout instead of claiming readiness' {
        Mock Write-Host {}
        Mock Start-Sleep {}
        { Wait-SovereignCheck -TimeoutSeconds 0 -Check { throw 'Deployment coredns is unavailable.' } } | Should -Throw '*coredns*'
        Should -Invoke Start-Sleep -Times 0
    }
    It 'shows the Kubernetes query without mixing progress into JSON results' {
        Mock Test-Path { $true }
        Mock Write-Host {}
        Mock kubectl {
            $global:LASTEXITCODE = 0
            '{"items":[{"metadata":{"name":"node-1"}}]}'
        }
        $result = @(Invoke-SovereignKubectl 'test.kubeconfig' @('get', 'nodes'))
        $result.Count | Should -Be 1
        $result[0].items[0].metadata.name | Should -Be 'node-1'
        Should -Invoke Write-Host -Times 1 -ParameterFilter { $Object -match 'Querying Kubernetes: kubectl get nodes.*20s' }
        Should -Invoke kubectl -Times 1 -ParameterFilter { $args -contains '--request-timeout=20s' -and $args -contains 'test.kubeconfig' }
    }
    It 'does not claim authentication when the default kubeconfig is absent' {
        Mock Test-Path { $false }
        Mock kubectl {}
        { Invoke-SovereignKubectl (Join-Path $HOME '.kube/config') @('get', 'nodes') } | Should -Throw '*independently authenticated*'
        Should -Invoke kubectl -Times 0
    }
}

Describe 'Console lab group credentials' {
    BeforeAll {
        function Get-MhhDefaultLabGroup { [CmdletBinding()] param() }
    }
    BeforeEach {
        Mock Get-MhhDefaultLabGroup {
            @{ ObjectId = 'a0000000-0000-0000-0000-000000000001'; GroupName = 'lab-group'; DisplayName = 'Test event' }
        }
    }
    It 'emits the three separate Console credential hashtables' {
        $credentials = @(Get-LocalBoxConsoleGroupCredential)
        $credentials.Count | Should -Be 3
        foreach ($credential in $credentials) {
            $credential | Should -BeOfType [hashtable]
            $credential.HackboxCredential | Should -BeOfType [hashtable]
        }
        $credentials[0].HackboxCredential.name | Should -Be 'Lab Group ObjectId'
        $credentials[0].HackboxCredential.value | Should -Be 'a0000000-0000-0000-0000-000000000001'
        $credentials[1].HackboxCredential.name | Should -Be 'Lab Group GroupName'
        $credentials[1].HackboxCredential.value | Should -Be 'lab-group'
        $credentials[2].HackboxCredential.name | Should -Be 'Lab Group DisplayName'
        $credentials[2].HackboxCredential.value | Should -Be 'Test event'
        Should -Invoke Get-MhhDefaultLabGroup -Times 1 -Exactly
    }
    It 'rejects incomplete or invalid group metadata before emitting anything' -TestCases @(
        @{ Group = $null }
        @{ Group = @{ ObjectId = 'not-a-guid'; GroupName = 'lab'; DisplayName = 'Event' } }
        @{ Group = @{ ObjectId = [guid]::Empty; GroupName = 'lab'; DisplayName = 'Event' } }
        @{ Group = @{ ObjectId = 'a0000000-0000-0000-0000-000000000001'; GroupName = ''; DisplayName = 'Event' } }
        @{ Group = @{ ObjectId = 'a0000000-0000-0000-0000-000000000001'; GroupName = 'lab'; DisplayName = '' } }
    ) {
        param($Group)
        Mock Get-MhhDefaultLabGroup { $Group }
        $captured = [System.Collections.Generic.List[object]]::new()
        { Get-LocalBoxConsoleGroupCredential | ForEach-Object { $captured.Add($_) } } | Should -Throw '*valid default lab group*'
        $captured.Count | Should -Be 0
    }
    It 'stops if the Console helper fails' {
        Mock Get-MhhDefaultLabGroup { throw 'Console unavailable' }
        { Get-LocalBoxConsoleGroupCredential } | Should -Throw '*Console unavailable*'
    }
}

Describe 'Console LocalBox credential isolation' {
    BeforeAll {
        . "$PSScriptRoot/../../labautomation/localbox-automation.ps1"
        function New-MhhStablePassword { [CmdletBinding()] param($Purpose, $Length) }
        function Update-MhhToken { [CmdletBinding()] param() }
        function Get-AzResourceGroupDeployment { [CmdletBinding()] param($ResourceGroupName, $Name) }
        function Get-AzResourceGroupDeploymentOperation { [CmdletBinding()] param($ResourceGroupName, $DeploymentName) }
    }
    BeforeEach {
        $deployment = @{
            ProvisioningState = 'Succeeded'
        }
        Mock Update-MhhToken {}
        Mock Get-AzResourceGroupDeployment { $deployment }
        Mock Get-AzResourceGroupDeploymentOperation { @() }
        Mock New-MhhStablePassword { 'mock-password-not-a-secret' }
        Mock Start-Sleep {}
    }
    It 'emits no administrator credentials on success or reruns' {
        $first = @(Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test')
        $second = @(Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test')
        $first.Count | Should -Be 0
        $second.Count | Should -Be 0
        Should -Invoke New-MhhStablePassword -Times 0
        Should -Invoke Get-AzResourceGroupDeployment -Times 2 -Exactly -ParameterFilter { $ResourceGroupName -eq 'shared' -and $Name -eq 'localbox-test' }
    }
    It 'waits for ARM success and refreshes authentication before each check' {
        $deployment.ProvisioningState = 'Running'
        Mock Start-Sleep { $deployment.ProvisioningState = 'Succeeded' }
        @(Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test').Count | Should -Be 0
        Should -Invoke Update-MhhToken -Times 2 -Exactly
        Should -Invoke Start-Sleep -Times 1 -Exactly
        Should -Invoke New-MhhStablePassword -Times 0
    }
    It 'does not publish passwords from failed or canceled deployments' -TestCases @(
        @{ State = 'Failed' }
        @{ State = 'Canceled' }
    ) {
        param($State)
        $deployment.ProvisioningState = $State
        { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' } | Should -Throw '*ended as*'
        Should -Invoke New-MhhStablePassword -Times 0
    }
    It 'times out without publishing a password' {
        $deployment.ProvisioningState = 'Running'
        $script:clock = [DateTime]'2026-01-01T00:00:00Z'
        Mock Get-Date {
            $script:clock = $script:clock.AddSeconds(2)
            $script:clock
        }
        { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' -TimeoutSeconds 1 } | Should -Throw '*Timed out*'
        Should -Invoke New-MhhStablePassword -Times 0
    }
    It 'propagates deployment lookup errors without publishing a password' {
        Mock Get-AzResourceGroupDeployment { throw 'Deployment lookup failed' }
        { Wait-LocalBoxDeployment -ResourceGroupName 'shared' -DeploymentName 'localbox-test' } | Should -Throw '*Deployment lookup failed*'
        Should -Invoke New-MhhStablePassword -Times 0
    }
    It 'keeps group metadata and deployment checks without password publication in the shared hook' {
        $source = Get-Content "$PSScriptRoot/../../labautomation/global-event-deploy.ps1" -Raw
        $source | Should -Match '-UseConsoleCredentials'
        $source | Should -Match 'Get-LocalBoxConsoleGroupCredential'
        $source | Should -Match 'Wait-LocalBoxDeployment -ResourceGroupName \$localBoxResourceGroupName -DeploymentName \$localBoxDeployment.DeploymentName'
        $source | Should -Not -Match 'Get-LocalBoxConsoleCredential|LocalBox Admin Password|LocalBox Client Username'
        $helper = Get-Content "$PSScriptRoot/../../labautomation/localbox-credentials.ps1" -Raw
        $helper | Should -Not -Match 'New-MhhStablePassword|LocalBox Admin Password|LocalBox Client Username'
        $deployer = Get-Content "$PSScriptRoot/../../labautomation/deploy-localbox.ps1" -Raw
        $deployer | Should -Match "New-MhhStablePassword -Purpose 'localbox-admin-v1' -Length 24"
    }
}

Describe 'LocalBox registration region contract' {
    It 'defaults <Path> to Australia East independently of the host region' -TestCases @(
        @{ Path = 'labautomation/deploy-localbox.ps1' }
        @{ Path = 'resources/manual-setup/localbox/deploy-localbox.ps1' }
    ) {
        param($Path)
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile(
            "$PSScriptRoot/../../$Path", [ref]$null, [ref]$errors)
        $errors.Count | Should -Be 0
        $registration = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'AzureLocalInstanceLocation' }
        $registration.DefaultValue.SafeGetValue() | Should -Be 'australiaeast'
        $hostRegion = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'Location' }
        $hostRegion.DefaultValue.SafeGetValue() | Should -Be 'swedencentral'
        if ($Path -like 'resources/manual-setup/*') {
            $ast.Extent.Text | Should -Match '-AzureLocalInstanceLocation \$AzureLocalInstanceLocation'
            $ast.Extent.Text | Should -Match '-Location \$Location'
        }
        else {
            $ast.Extent.Text | Should -Match 'azureLocalInstanceLocation\s*=\s*@\{\s*value\s*=\s*\$AzureLocalInstanceLocation\s*\}'
            $ast.Extent.Text | Should -Match 'location\s*=\s*@\{\s*value\s*=\s*\$Location\s*\}'
        }
    }
    It 'uses Australia East registration while preserving shared host-region selection' {
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile(
            "$PSScriptRoot/../../labautomation/global-event-deploy.ps1", [ref]$null, [ref]$errors)
        $errors.Count | Should -Be 0
        $ast.Extent.Text | Should -Match "-AzureLocalInstanceLocation 'australiaeast'"
        $ast.Extent.Text | Should -Match '-Location \$localBoxLocation'
        $ast.Extent.Text | Should -Not -Match "-AzureLocalInstanceLocation 'westeurope'"
    }
    It 'includes the registration region in all four Challenge 1 policy parameter lists' {
        $guide = Get-Content "$PSScriptRoot/../../walkthrough/challenge-01/solution-01.md" -Raw
        $lists = [regex]::Matches($guide, '"listOfAllowedLocations"\s*:\s*\{\s*"value"\s*:\s*(\[[^\]]*\])')
        $lists.Count | Should -Be 4
        foreach ($list in $lists) {
            $regions = @($list.Groups[1].Value | ConvertFrom-Json)
            $regions.Count | Should -Be 5
            foreach ($region in @('norwayeast', 'germanynorth', 'northeurope', 'westeurope', 'australiaeast')) {
                $regions | Should -Contain $region
            }
        }
    }
}

Describe 'Console LocalBox CLI failure propagation' {
    BeforeAll {
        . "$PSScriptRoot/../../labautomation/localbox-credentials.ps1"
        . "$PSScriptRoot/../../labautomation/localbox-automation.ps1"
        function Update-MhhToken {}
        function Get-AzResourceGroup { [CmdletBinding()] param() }
        function Get-AzResource { [CmdletBinding()] param($ResourceGroupName) }
        function Wait-LocalBoxDeployment { param($ResourceGroupName, $DeploymentName) }
        $deployer = [Management.Automation.Language.Parser]::ParseFile(
            "$PSScriptRoot/../../labautomation/deploy-localbox.ps1", [ref]$null, [ref]$null)
        $helper = $deployer.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-AzJson'
        }, $true)
        . ([scriptblock]::Create($helper.Extent.Text))
        $shared = [Management.Automation.Language.Parser]::ParseFile(
            "$PSScriptRoot/../../labautomation/global-event-deploy.ps1", [ref]$null, [ref]$null)
        $loop = $shared.Find({
            param($node)
            $node -is [Management.Automation.Language.ForEachStatementAst] -and
            $node.Variable.Extent.Text -eq '$localBoxLocation'
        }, $true)
        $fallback = Join-Path $TestDrive 'fallback.ps1'
        $loop.Extent.Text | Set-Content $fallback
        $nativeExecutable = (Get-Process -Id $PID).Path
        function az { & $nativeExecutable -NoProfile -NonInteractive -Command $cliState.Command }
    }
    BeforeEach {
        $ErrorActionPreference = 'Stop'
        $PSNativeCommandUseErrorActionPreference = $true
        $cliState = @{ Command = '[Console]::Error.WriteLine("RequestDisallowedByAzure: locationineligible"); exit 1'; Attempts = 0 }
    }
    It 'retains regional error details with native error preference <Preference>' -ForEach @(
        @{ Preference = $true }
        @{ Preference = $false }
    ) {
        $PSNativeCommandUseErrorActionPreference = $Preference
        { Invoke-AzJson @('deployment', 'group', 'validate', '--parameters', 'mock-secret') } |
            Should -Throw '*exit code 1*RequestDisallowedByAzure*locationineligible*'
        $PSNativeCommandUseErrorActionPreference | Should -Be $Preference
    }
    It 'parses successful JSON without mixing in native stderr' {
        $cliState.Command = '[Console]::Error.WriteLine("notice"); [Console]::Out.WriteLine(''{"state":"ready"}''); exit 0'
        Mock Write-Warning {}
        (Invoke-AzJson @('account', 'show')).state | Should -Be 'ready'
        Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -eq 'notice' }
    }
    It 'preserves empty successful output' {
        $cliState.Command = 'exit 0'
        Invoke-AzJson @('account', 'set') | Should -BeNullOrEmpty
    }
    It 'does not print command arguments or invalid JSON stdout on failure' {
        $cliState.Command = '[Console]::Out.WriteLine("mock-sensitive-output"); exit 0'
        $failure = try { Invoke-AzJson @('deployment', 'group', 'create', '--parameters', 'mock-secret') } catch { $_ }
        $failure.Exception.Message | Should -Match 'invalid JSON'
        $failure.Exception.Message | Should -Not -Match 'mock-sensitive-output|mock-secret'
    }
    It 'does not accept valid JSON from a command that failed' {
        $cliState.Command = '[Console]::Out.WriteLine(''{"state":"ready"}''); exit 17'
        { Invoke-AzJson @('deployment', 'group', 'validate') } | Should -Throw '*exit code 17*'
    }
    Context 'Shared region loop' {
        BeforeEach {
            @'
param($Location)
Invoke-AzJson @('deployment', 'group', 'validate', '--location', $Location) | Out-Null
[pscustomobject]@{ ProvisioningState = 'Submitted'; Location = $Location }
'@ | Set-Content (Join-Path $TestDrive 'deploy-localbox.ps1')
            $localBoxLocations = @('first-region', 'second-region')
            $localBoxVmSizes = @('Standard_E32s_v6', 'Standard_E32s_v5')
            $localBoxResourceGroupName = 'shared'
            $candidateFailures = [Collections.Generic.List[string]]::new()
            $azureLocalResourceProviderObjectIds = @('test-object-id')
            $localBoxDeployment = $null
            $cliState.Command = '[Console]::Error.WriteLine("SkuNotAvailable: capacity restriction"); exit 1'
            Mock Update-MhhToken {}
            Mock Get-AzResourceGroup {}
            Mock Get-AzResource {}
            Mock Wait-LocalBoxDeployment {}
            Mock az {
                $cliState.Attempts++
                if ($cliState.Attempts -eq 3) {
                    & $nativeExecutable -NoProfile -NonInteractive -Command 'exit 0'
                }
                else {
                    & $nativeExecutable -NoProfile -NonInteractive -Command $cliState.Command
                }
            }
        }
        It 'tries both sizes then the next region after the actual native capacity failure' {
            . $fallback
            $localBoxDeployment.ProvisioningState | Should -Be 'Submitted'
            $localBoxDeployment.Location | Should -Be 'second-region'
            Should -Invoke az -Times 3 -Exactly
        }
        It 'stops without retrying <Code>' -ForEach @(
            @{ Code = 'RequestDisallowedByPolicy' }
            @{ Code = 'AuthorizationFailed' }
            @{ Code = 'UnexpectedFailure' }
            @{ Code = 'RequestDisallowedByAzure' }
        ) {
            $cliState.Command = "[Console]::Error.WriteLine('$Code'); exit 1"
            { . $fallback } | Should -Throw "*$Code*"
            Should -Invoke az -Times 1 -Exactly
        }
        It 'retains native failure details when no capacity candidates remain' {
            $localBoxLocations = @('first-region')
            . $fallback
            $localBoxDeployment | Should -BeNullOrEmpty
            $candidateFailures.Count | Should -Be 2
            $candidateFailures -join '; ' | Should -Match 'SkuNotAvailable'
            Should -Invoke az -Times 2 -Exactly
        }
    }
}

Describe 'Console LocalBox password selection' {
    BeforeAll {
        function New-MhhStablePassword { [CmdletBinding()] param($Purpose, $Length) }
        $deployer = [System.Management.Automation.Language.Parser]::ParseFile(
            "$PSScriptRoot/../../labautomation/deploy-localbox.ps1", [ref]$null, [ref]$null)
        $selection = $deployer.Find({
            param($node)
            $node -is [System.Management.Automation.Language.IfStatementAst] -and
            $node.Clauses[0].Item1.Extent.Text -eq '$UseConsoleCredentials' -and
            $node.Extent.Text -match 'New-MhhStablePassword'
        }, $true)
        $passwordSelection = [scriptblock]::Create($selection.Extent.Text)
    }
    BeforeEach {
        $originalEnvironmentPassword = $env:LOCALBOX_ADMIN_PASSWORD
        $env:LOCALBOX_ADMIN_PASSWORD = $null
        $UseConsoleCredentials = $true
        $WindowsAdminPassword = $null
        Mock New-MhhStablePassword { 'mock-password-not-a-secret' }
    }
    AfterEach { $env:LOCALBOX_ADMIN_PASSWORD = $originalEnvironmentPassword }
    It 'assigns the stable password to the secure template input without emitting it' {
        $output = @(. $passwordSelection)
        $output.Count | Should -Be 0
        $WindowsAdminPassword | Should -Be 'mock-password-not-a-secret'
        Should -Invoke New-MhhStablePassword -Times 1 -Exactly -ParameterFilter { $Purpose -eq 'localbox-admin-v1' -and $Length -eq 24 }
    }
    It 'rejects competing explicit or environment passwords' -TestCases @(
        @{ Source = 'Parameter' }
        @{ Source = 'Environment' }
    ) {
        param($Source)
        if ($Source -eq 'Parameter') { $WindowsAdminPassword = 'mock-existing-password' }
        else { $env:LOCALBOX_ADMIN_PASSWORD = 'mock-existing-password' }
        { . $passwordSelection } | Should -Throw '*cannot be combined*'
        Should -Invoke New-MhhStablePassword -Times 0
    }
    It 'preserves manually supplied passwords outside Console' {
        $UseConsoleCredentials = $false
        $WindowsAdminPassword = 'mock-manual-password'
        . $passwordSelection
        $WindowsAdminPassword | Should -Be 'mock-manual-password'
        Should -Invoke New-MhhStablePassword -Times 0
    }
}

Describe 'Lab cost-control tags' {
    It 'tags the LocalBox template and both resource-group paths' {
        $source = Get-Content "$PSScriptRoot/../../labautomation/deploy-localbox.ps1" -Raw
        $source | Should -Match 'tags\.CostControl=Ignore'
        $source | Should -Match "'CostControl=Ignore'"
        $source | Should -Match "CostControl\s*=\s*'Ignore'"
    }
    It 'tags the shared Challenge 5/7 cluster and all three AKS pools' {
        $source = Get-Content "$PSScriptRoot/../../labautomation/shared-platform.bicep" -Raw
        $source | Should -Match "(?s)var tags = \{[^}]*CostControl: 'Ignore'"
        $source | Should -Match "(?s)name: 'system'.*?tags: tags"
        $source | Should -Match "(?s)name: 'general'.*?tags: tags"
        $source | Should -Match "(?s)name: 'cvmnodepool'.*?tags: tags"
    }
}

Describe 'Nested LocalBox credential resolution' {
    It 'constructs only a credential from the installed configuration without printing secrets' {
        $configuration = @{ SDNDomainFQDN = 'jumpstart.local'; SDNAdminPassword = 'mock-config-password' }
        $output = @(Resolve-LocalBoxNodeCredential -Configuration $configuration *>&1)
        $output.Count | Should -Be 1
        $output[0] | Should -BeOfType [pscredential]
        $output[0].UserName | Should -Be 'jumpstart\Administrator'
        $output[0].GetNetworkCredential().Password | Should -Be 'mock-config-password'
    }
    It 'uses the configured domain rather than a hardcoded account' {
        $credential = Resolve-LocalBoxNodeCredential -Configuration @{ SDNDomainFQDN = 'event.example.test'; SDNAdminPassword = 'mock-config-password' }
        $credential.UserName | Should -Be 'event\Administrator'
    }
    It 'preserves an explicit credential even when configuration credentials are missing' {
        $explicit = [pscredential]::new('custom\operator', [Security.SecureString]::new())
        $actual = Resolve-LocalBoxNodeCredential -Configuration @{} -Credential $explicit
        [object]::ReferenceEquals($actual, $explicit) | Should -BeTrue
    }
    It 'fails without exposing configuration values when credentials are missing or invalid' -TestCases @(
        @{ Configuration = @{} }
        @{ Configuration = @{ SDNDomainFQDN = 'jumpstart.local'; SDNAdminPassword = '' } }
        @{ Configuration = @{ SDNDomainFQDN = '.local'; SDNAdminPassword = 'mock-config-password' } }
        @{ Configuration = @{ SDNDomainFQDN = 'invalid\domain'; SDNAdminPassword = 'mock-config-password' } }
    ) {
        param($Configuration)
        { Resolve-LocalBoxNodeCredential -Configuration $Configuration } | Should -Throw '*Supply -NodeCredential*'
        try { Resolve-LocalBoxNodeCredential -Configuration $Configuration }
        catch { $_.ToString() | Should -Not -Match 'mock-config-password' }
    }
    It 'uses the resolver during preparation without an unconditional credential prompt' {
        ${function:Invoke-LocalBoxPreparation}.ToString() | Should -Match 'Resolve-LocalBoxNodeCredential -Configuration \$config -Credential \$Settings.NodeCredential'
        ${function:Invoke-LocalBoxPreparation}.ToString() | Should -Not -Match 'Get-Credential'
    }
}

Describe 'LocalBox input validation' {
    It 'defaults to three AKS worker nodes' {
        . "$PSScriptRoot/../prepare-localbox.ps1"
        $NodeCount | Should -Be 3
    }
    It 'allows an explicit AKS worker-count override' {
        . "$PSScriptRoot/../prepare-localbox.ps1" -NodeCount 1
        $NodeCount | Should -Be 1
    }
    It 'uses the image resource name shown in the walkthrough' {
        . "$PSScriptRoot/../prepare-localbox.ps1"
        $ImageName | Should -Be '2025-datacenter-azure-edition-smalldisk-01'
    }
    It 'allows an explicit image resource-name override' {
        . "$PSScriptRoot/../prepare-localbox.ps1" -ImageName 'existing-lab-image'
        $ImageName | Should -Be 'existing-lab-image'
    }
    It 'does not prompt or fabricate a group ID when AKS is explicitly skipped' {
        Mock Read-Host { throw 'Unexpected prompt' }
        Read-LocalBoxGroupId -SkipAks | Should -BeNullOrEmpty
        Should -Invoke Read-Host -Times 0
    }
    It 'fails on an empty group response instead of repeatedly prompting unattended runs' {
        Mock Read-Host { '' }
        { Read-LocalBoxGroupId } | Should -Throw
        Should -Invoke Read-Host -Times 1
    }
    It 'accepts the AKS node range while reserving control plane and VIP addresses' {
        { Test-LocalBoxAddressPool '10.10.0.0/24' '10.10.0.101' '10.10.0.199' '10.10.0.1' @('10.10.0.5', '10.10.0.10', '10.10.0.100') } | Should -Not -Throw
    }
    It 'rejects the old network-to-broadcast VM pool' {
        { Test-LocalBoxAddressPool '192.168.200.0/24' '192.168.200.0' '192.168.200.255' '192.168.200.1' } | Should -Throw
    }
    It 'rejects an infrastructure address inside the VM pool' {
        { Test-LocalBoxAddressPool '192.168.200.0/24' '192.168.200.10' '192.168.200.220' '192.168.200.1' @('192.168.200.205') } | Should -Throw
    }
    It 'rejects reversed ranges and foreign gateways' {
        { Test-LocalBoxAddressPool '10.10.0.0/24' '10.10.0.199' '10.10.0.101' '10.10.0.1' } | Should -Throw
        { Test-LocalBoxAddressPool '10.10.0.0/24' '10.10.0.101' '10.10.0.199' '10.11.0.1' } | Should -Throw
    }
    It 'rejects a pool wholly contained inside a reserved VIP range' {
        { Test-LocalBoxAddressPool '10.10.0.0/24' '10.10.0.20' '10.10.0.30' '10.10.0.1' -ReservedRanges @(@{ Start = '10.10.0.10'; End = '10.10.0.100' }) } | Should -Throw '*overlaps*'
    }
    It 'rejects missing or malformed group IDs' {
        { Assert-LocalBoxGroupId 'LabUsers' } | Should -Throw
        { Assert-LocalBoxGroupId ([guid]::Empty.ToString()) } | Should -Throw
    }
    It 'normalizes a group ID' {
        Assert-LocalBoxGroupId 'A0000000-0000-0000-0000-000000000001' | Should -Be 'a0000000-0000-0000-0000-000000000001'
    }
}

Describe 'AKS Local resource API selection' {
    It 'pins the MetalLB extension and Runtime pool API versions' -ForEach @(
        @{ Suffix = 'Microsoft.KubernetesConfiguration/extensions/arcnetworking'; Version = '2023-05-01' }
        @{ Suffix = 'Microsoft.KubernetesRuntime/loadBalancers/aks-pool'; Version = '2024-08-01' }
    ) {
        Mock Invoke-LocalBoxAz { @{} }
        Get-LocalBoxResource "/subscriptions/test/resourceGroups/localbox/providers/Microsoft.Kubernetes/connectedClusters/localbox-aks/providers/$Suffix"
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter { $Arguments -contains '--api-version' -and $Arguments -contains $Version }
    }
    It 'specifies the API version for nested AKS Local node pools' {
        Mock Invoke-LocalBoxAz { @{} }
        $identifier = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.Kubernetes/connectedClusters/localbox-aks/providers/Microsoft.HybridContainerService/provisionedClusterInstances/default/agentPools/nodepool1'
        Get-LocalBoxResource $identifier
        Should -Invoke Invoke-LocalBoxAz -Times 1 -ParameterFilter { $Arguments -contains '--api-version' -and $Arguments -contains '2024-01-01' }
    }
}

Describe 'AKS Local Arc proxy RBAC' {
    BeforeEach {
        $clusterId = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.Kubernetes/connectedClusters/localbox-aks'
        $groupId = 'a0000000-0000-0000-0000-000000000001'
        $roleId = '/subscriptions/test/providers/Microsoft.Authorization/roleDefinitions/00493d72-78f6-4148-b6c5-d3ce8e4799dd'
        $assignment = @{ scope = $clusterId; principalId = $groupId; principalType = 'Group'; roleDefinitionId = $roleId }
        Mock Invoke-LocalBoxAz { @() }
        Mock Invoke-LocalBoxAz { $assignment } -ParameterFilter { $Arguments[2] -eq 'create' }
    }
    It 'creates only the group proxy role at connected-cluster scope without Graph lookups' {
        Sync-LocalBoxAksProxyRole $clusterId $groupId
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter {
            $Arguments[2] -eq 'list' -and $Arguments -contains '--include-inherited' -and
            $Arguments[$Arguments.IndexOf('--fill-principal-name') + 1] -eq 'false' -and
            $Arguments[$Arguments.IndexOf('--fill-role-definition-name') + 1] -eq 'false'
        }
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter {
            $Arguments[2] -eq 'create' -and $Arguments -contains '--assignee-object-id' -and $Arguments -notcontains '--assignee' -and
            $Arguments[$Arguments.IndexOf('--assignee-object-id') + 1] -eq $groupId -and
            $Arguments[$Arguments.IndexOf('--assignee-principal-type') + 1] -eq 'Group' -and
            $Arguments[$Arguments.IndexOf('--scope') + 1] -eq $clusterId -and
            $Arguments[$Arguments.IndexOf('--role') + 1] -eq $roleId -and
            $Arguments[$Arguments.IndexOf('--subscription') + 1] -eq 'test' -and
            $Arguments[$Arguments.IndexOf('--name') + 1] -match '^[0-9a-f-]{36}$'
        }
    }
    It 'reuses direct and inherited grants without writes' -TestCases @(
        @{ AssignmentScope = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.Kubernetes/connectedClusters/localbox-aks' }
        @{ AssignmentScope = '/subscriptions/test/resourceGroups/localbox' }
        @{ AssignmentScope = '/subscriptions/test' }
    ) {
        param($AssignmentScope)
        $assignment.scope = $AssignmentScope.ToUpperInvariant()
        Mock Invoke-LocalBoxAz { @($assignment) } -ParameterFilter { $Arguments[2] -eq 'list' }
        Sync-LocalBoxAksProxyRole $clusterId $groupId
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[2] -eq 'create' }
    }
    It 'does not accept a grant for another group, role or resource' -TestCases @(
        @{ Property = 'principalId'; Value = 'b0000000-0000-0000-0000-000000000002' }
        @{ Property = 'roleDefinitionId'; Value = '/subscriptions/test/providers/Microsoft.Authorization/roleDefinitions/00000000-0000-0000-0000-000000000001' }
        @{ Property = 'scope'; Value = '/subscriptions/test/resourceGroups/other' }
    ) {
        param($Property, $Value)
        $other = $assignment.Clone()
        $other[$Property] = $Value
        Mock Invoke-LocalBoxAz { @($other) } -ParameterFilter { $Arguments[2] -eq 'list' }
        Sync-LocalBoxAksProxyRole $clusterId $groupId
        Should -Invoke Invoke-LocalBoxAz -Times 1 -ParameterFilter { $Arguments[2] -eq 'create' }
    }
    It 'uses a stable assignment name on retries regardless of ID casing' {
        $names = [Collections.Generic.List[string]]::new()
        Mock Invoke-LocalBoxAz {
            $names.Add($Arguments[$Arguments.IndexOf('--name') + 1])
            $assignment
        } -ParameterFilter { $Arguments[2] -eq 'create' }
        Sync-LocalBoxAksProxyRole $clusterId $groupId
        Sync-LocalBoxAksProxyRole $clusterId.ToUpperInvariant() $groupId.ToUpperInvariant()
        $names.Count | Should -Be 2
        $names[0] | Should -Be $names[1]
    }
    It 'does not query or create RBAC in WhatIf even before the cluster exists' {
        Sync-LocalBoxAksProxyRole $clusterId $groupId -WhatIf
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
    It 'rejects resource-group scope and malformed groups before CLI calls' {
        { Sync-LocalBoxAksProxyRole '/subscriptions/test/resourceGroups/localbox' $groupId } | Should -Throw '*connected-cluster*'
        { Sync-LocalBoxAksProxyRole $clusterId 'not-a-group-id' } | Should -Throw '*object ID*'
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
    It 'does not replace or bypass an existing conditional grant' -TestCases @(
        @{ AssignmentScope = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.Kubernetes/connectedClusters/localbox-aks' }
        @{ AssignmentScope = '/subscriptions/test/resourceGroups/localbox' }
    ) {
        param($AssignmentScope)
        $assignment.scope = $AssignmentScope
        $assignment.condition = 'restricted'
        Mock Invoke-LocalBoxAz { @($assignment) } -ParameterFilter { $Arguments[2] -eq 'list' }
        { Sync-LocalBoxAksProxyRole $clusterId $groupId } | Should -Throw '*will not replace*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[2] -eq 'create' }
    }
    It 'stops on read authorization failures without attempting creation' {
        Mock Invoke-LocalBoxAz { throw 'AuthorizationFailed' } -ParameterFilter { $Arguments[2] -eq 'list' }
        { Sync-LocalBoxAksProxyRole $clusterId $groupId } | Should -Throw '*roleAssignments/read*AuthorizationFailed*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[2] -eq 'create' }
    }
    It 'reports missing write permission without elevating the managed identity' {
        Mock Invoke-LocalBoxAz { throw 'AuthorizationFailed' } -ParameterFilter { $Arguments[2] -eq 'create' }
        { Sync-LocalBoxAksProxyRole $clusterId $groupId } | Should -Throw '*roleAssignments/write*does not elevate*AuthorizationFailed*'
        Should -Invoke Invoke-LocalBoxAz -Times 2 -Exactly
    }
    It 'rejects an empty or mismatched creation response' -TestCases @(
        @{ Response = $null }
        @{ Response = @{ scope = '/subscriptions/test/resourceGroups/localbox' } }
    ) {
        param($Response)
        Mock Invoke-LocalBoxAz { $Response } -ParameterFilter { $Arguments[2] -eq 'create' }
        { Sync-LocalBoxAksProxyRole $clusterId $groupId } | Should -Throw
    }
    It 'wires reconciliation for existing and new AKS clusters but skips it with SkipAks' {
        $ast = [Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot/../prepare-localbox.ps1", [ref]$null, [ref]$null)
        $guard = $ast.Find({ param($node)
            $node -is [Management.Automation.Language.IfStatementAst] -and
            $node.Clauses[0].Item1.Extent.Text -eq '-not $Settings.SkipAks -and -not $aksVerificationPending' -and
            $node.Extent.Text -match 'Complete-LocalBoxAksPreparation'
        }, $true)
        $guard | Should -Not -BeNullOrEmpty
        $reconcile = [scriptblock]::Create($guard.Extent.Text)
        $aksId = $clusterId
        $Settings = @{ SkipAks = $true; KubernetesRuntimeObjectId = $groupId }
        $metalLb = @{}
        $aksVerificationPending = $false
        $aksCompletion = @{ ClusterId = $clusterId; Expected = @{}; GroupId = $groupId; MetalLbPlan = @{}; RuntimeObjectId = $groupId }
        Mock Wait-LocalBoxResource { @{ properties = @{ connectivityStatus = 'Connected' } } }
        Mock Assert-LocalBoxProperties {}
        Mock Sync-LocalBoxAksProxyRole {}
        Mock Sync-LocalBoxMetalLb {}
        & $reconcile
        Should -Invoke Sync-LocalBoxAksProxyRole -Times 0
        Should -Invoke Sync-LocalBoxMetalLb -Times 0
        $Settings.SkipAks = $false
        & $reconcile
        Should -Invoke Sync-LocalBoxAksProxyRole -Times 1 -Exactly -ParameterFilter { $ClusterId -eq $aksId -and $GroupObjectId -eq $groupId }
        Should -Invoke Sync-LocalBoxMetalLb -Times 1 -Exactly -ParameterFilter { $ClusterId -eq $aksId -and $RuntimeObjectId -eq $groupId }
    }
}

Describe 'LocalBox MetalLB preparation' {
    BeforeEach {
        $clusterId = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.Kubernetes/connectedClusters/localbox-aks'
        $runtimeId = '11111111-2222-3333-4444-555555555555'
        $configuration = @{
            AKSIPPrefix = '10.10.0.0/24'; AKSVIPStartIP = '10.10.0.10'; AKSVIPEndIP = '10.10.0.100'
            AKSGWIP = '10.10.0.1'; AKSControlPlaneIP = '10.10.0.5'
            AKSNodeStartIP = '10.10.0.101'; AKSNodeEndIP = '10.10.0.199'
        }
        $plan = Get-LocalBoxMetalLbPlan $configuration $clusterId
        $script:metalLbResources = @{}
        $script:metalLbCalls = [Collections.Generic.List[object]]::new()
        Mock Invoke-LocalBoxAz {
            $script:metalLbCalls.Add($Arguments)
            if ($Arguments[0] -eq 'provider') { return @{ registrationState = 'Registered' } }
            $url = $Arguments[4]
            if ($Arguments[2] -eq 'get') {
                $collection = ($url -split '\?')[0].Replace('https://management.azure.com', '')
                return @{ value = @($script:metalLbResources.Values | Where-Object { $_.id.StartsWith("$collection/") }) }
            }
            if ($Arguments[2] -eq 'put') {
                $id = ($url -split '\?')[0].Replace('https://management.azure.com', '')
                $resource = $Arguments[6] | ConvertFrom-Json -AsHashtable
                $resource.id = $id
                $resource.properties.provisioningState = 'Succeeded'
                $script:metalLbResources[$id] = $resource
                return $resource
            }
            throw "Unexpected command: $Arguments"
        }
        Mock Get-LocalBoxResource { $script:metalLbResources[$Id] }
        Mock Start-Sleep {}
    }
    It 'uses the complete reserved VIP range without overlapping nodes or control plane' {
        $plan.PoolExpected.properties.addresses | Should -Be @('10.10.0.10-10.10.0.100')
        $plan.PoolExpected.properties.advertiseMode | Should -Be 'ARP'
        $plan.ExtensionId | Should -Be "$clusterId/providers/Microsoft.KubernetesConfiguration/extensions/arcnetworking"
    }
    It 'rejects invalid VIP reservation <Fault> before Azure writes' -ForEach @(
        @{ Fault = 'nodes'; Start = '10.10.0.150'; End = '10.10.0.160' }
        @{ Fault = 'control-plane'; Start = '10.10.0.5'; End = '10.10.0.50' }
        @{ Fault = 'gateway'; Start = '10.10.0.1'; End = '10.10.0.50' }
        @{ Fault = 'outside'; Start = '10.11.0.10'; End = '10.11.0.100' }
    ) {
        $configuration.AKSVIPStartIP = $Start
        $configuration.AKSVIPEndIP = $End
        { Get-LocalBoxMetalLbPlan $configuration $clusterId } | Should -Throw
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
    It 'creates extension before pool and reuses both unchanged on a second run without Graph' {
        Sync-LocalBoxMetalLb $clusterId $plan $runtimeId
        $puts = @($script:metalLbCalls | Where-Object { $_[2] -eq 'put' })
        $puts.Count | Should -Be 2
        $puts[0][4] | Should -Match '/extensions/arcnetworking\?api-version=2023-05-01$'
        $puts[1][4] | Should -Match '/loadBalancers/aks-pool\?api-version=2024-08-01$'
        $script:metalLbResources[$plan.ExtensionId].properties.configurationSettings.k8sRuntimeFpaObjectId | Should -Be $runtimeId
        Sync-LocalBoxMetalLb $clusterId $plan $runtimeId
        @($script:metalLbCalls | Where-Object { $_[2] -eq 'put' }).Count | Should -Be 2
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[0] -in @('ad', 'role', 'login') }
    }
    It 'does not query a nonexistent cluster or create resources during WhatIf' {
        Sync-LocalBoxMetalLb $clusterId $plan $runtimeId -WhatIf
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
    It 'rejects missing or invalid Runtime object IDs including the application ID' -ForEach @(
        @{ Value = 'not-a-guid' }
        @{ Value = '00000000-0000-0000-0000-000000000000' }
        @{ Value = '087fca6e-4606-4d41-b3f6-5ebdf75b8b4c' }
        @{ Value = '{087fca6e-4606-4d41-b3f6-5ebdf75b8b4c}' }
    ) {
        { Sync-LocalBoxMetalLb $clusterId $plan $Value } | Should -Throw '*object ID*'
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
    It 'rejects an unregistered Runtime provider without registering it as the Client' {
        Mock Invoke-LocalBoxAz { @{ registrationState = 'Registering' } } -ParameterFilter { $Arguments[0] -eq 'provider' }
        { Sync-LocalBoxMetalLb $clusterId $plan $runtimeId } | Should -Throw '*subscription owner*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[0] -eq 'rest' }
    }
    It 'rejects the application ID before storage or AKS orchestration' {
        $ast = [Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot/../prepare-localbox.ps1", [ref]$null, [ref]$null)
        $guard = $ast.Find({ param($node)
            $node -is [Management.Automation.Language.IfStatementAst] -and
            $node.Clauses[0].Item1.Extent.Text -eq '-not $Settings.SkipAks' -and
            $node.Extent.Text -match 'Get-LocalBoxMetalLbPlan'
        }, $true)
        $config = $configuration
        $scope = '/subscriptions/test/resourceGroups/localbox'
        $Settings = @{ SkipAks = $false; AksClusterName = 'localbox-aks'; KubernetesRuntimeObjectId = '087fca6e-4606-4d41-b3f6-5ebdf75b8b4c' }
        { & ([scriptblock]::Create($guard.Extent.Text)) } | Should -Throw '*KubernetesRuntimeObjectId*'
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
    It 'rejects an unexpected selector returned immediately after pool creation' {
        Mock Get-LocalBoxResource {
            $resource = $script:metalLbResources[$Id]
            if ($Id -eq $plan.PoolId) { $resource.properties.serviceSelector = @{ team = 'unexpected' } }
            return $resource
        }
        { Sync-LocalBoxMetalLb $clusterId $plan $runtimeId } | Should -Throw '*service selector*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'delete' }
    }
    It 'propagates discovery failure rather than assuming the extension is missing' {
        Mock Invoke-LocalBoxAz { throw 'AuthorizationFailed' } -ParameterFilter { $Arguments[0] -eq 'rest' }
        { Sync-LocalBoxMetalLb $clusterId $plan $runtimeId } | Should -Throw '*AuthorizationFailed*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[2] -eq 'put' }
    }
    It 'rejects malformed discovery output rather than recreating resources' {
        Mock Invoke-LocalBoxAz { @{} } -ParameterFilter { $Arguments[0] -eq 'rest' }
        { Sync-LocalBoxMetalLb $clusterId $plan $runtimeId } | Should -Throw '*Invalid ARM collection*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[2] -eq 'put' }
    }
    It 'follows ARM pagination to discover an existing extension' {
        $script:pages = 0
        Mock Invoke-LocalBoxAz {
            $script:pages++
            if ($script:pages -eq 1) { return @{ value = @(); nextLink = 'https://management.azure.com/next' } }
            @{ value = @(@{ id = 'found-on-page-two' }) }
        }
        @(Get-LocalBoxArmCollection 'https://management.azure.com/first')[0].id | Should -Be 'found-on-page-two'
        Should -Invoke Invoke-LocalBoxAz -Times 2 -Exactly
    }
    It 'does not install a second differently named MetalLB extension' {
        $id = "$clusterId/providers/Microsoft.KubernetesConfiguration/extensions/other"
        $script:metalLbResources[$id] = @{ id = $id; properties = @{ extensionType = 'microsoft.arcnetworking' } }
        { Sync-LocalBoxMetalLb $clusterId $plan $runtimeId } | Should -Throw '*differently named*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[2] -eq 'put' }
    }
    It 'does not silently replace a conflicting pool or identity' -ForEach @(
        @{ Fault = 'pool' }
        @{ Fault = 'identity' }
        @{ Fault = 'selector' }
        @{ Fault = 'extra-pool' }
    ) {
        Sync-LocalBoxMetalLb $clusterId $plan $runtimeId
        switch ($Fault) {
            'pool' { $script:metalLbResources[$plan.PoolId].properties.addresses = @('10.10.0.150-10.10.0.160') }
            'identity' { $script:metalLbResources[$plan.ExtensionId].properties.configurationSettings.k8sRuntimeFpaObjectId = 'wrong' }
            'selector' { $script:metalLbResources[$plan.PoolId].properties.serviceSelector = @{ app = 'other' } }
            'extra-pool' {
                $id = "$clusterId/providers/Microsoft.KubernetesRuntime/loadBalancers/other"
                $script:metalLbResources[$id] = @{ id = $id; properties = @{ addresses = @('10.10.0.150-10.10.0.160') } }
            }
        }
        { Sync-LocalBoxMetalLb $clusterId $plan $runtimeId } | Should -Throw
        @($script:metalLbCalls | Where-Object { $_[2] -eq 'put' }).Count | Should -Be 2
    }
    It 'stops before pool creation when extension provisioning fails' {
        Mock Get-LocalBoxResource { @{ properties = @{ provisioningState = 'Failed' } } }
        { Sync-LocalBoxMetalLb $clusterId $plan $runtimeId } | Should -Throw '*Failed*'
        @($script:metalLbCalls | Where-Object { $_[2] -eq 'put' }).Count | Should -Be 1
    }
    It 'retains the extension after pool failure rather than deleting shared resources' {
        Mock Invoke-LocalBoxAz { throw 'Pool creation failed' } -ParameterFilter { $Arguments[2] -eq 'put' -and $Arguments[4] -match '/loadBalancers/' }
        { Sync-LocalBoxMetalLb $clusterId $plan $runtimeId } | Should -Throw '*Pool creation failed*'
        $script:metalLbResources.ContainsKey($plan.ExtensionId) | Should -BeTrue
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'delete' }
    }
    It 'keeps Runtime registration and Graph resolution in organizer setup, not the Client' {
        foreach ($path in @('../../labautomation/resource-providers.ps1', '../manual-setup/subscription-preparations/1-resource-providers.ps1')) {
            Get-Content "$PSScriptRoot/$path" -Raw | Should -Match '"Microsoft.KubernetesRuntime"'
        }
        $shared = Get-Content "$PSScriptRoot/../../labautomation/global-event-deploy.ps1" -Raw
        $shared | Should -Match "appId eq '087fca6e-4606-4d41-b3f6-5ebdf75b8b4c'"
        $shared | Should -Match 'microhack-k8s-runtime-object-id.*\$runtimeObjectId\.ToString'
        $preparation = ${function:Invoke-LocalBoxPreparation}.ToString()
        $preparation | Should -Match "group.tags.'microhack-k8s-runtime-object-id'"
        $preparation | Should -Not -Match "'ad', 'sp'|az ad"
        $preparation | Should -Match 'MetalLb = \$metalLb'
    }
}

Describe 'MetalLB health evidence' {
    BeforeAll {
        $ast = [Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot/localbox.health.tests.ps1", [ref]$null, [ref]$null)
        $checks = @{}
        foreach ($name in @('has the organizer-provisioned MetalLB extension and matching ARP address pool', 'has an in-cluster MetalLB address pool and L2 advertisement')) {
            $command = $ast.Find({ param($node)
                $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'It' -and
                $node.CommandElements[1].Value -eq $name
            }, $true)
            $checks[$name] = $command.CommandElements[-1].ScriptBlock.GetScriptBlock()
        }
        $controlPlaneCheck = $checks['has the organizer-provisioned MetalLB extension and matching ARP address pool']
        $runtimeCheck = $checks['has an in-cluster MetalLB address pool and L2 advertisement']
    }
    BeforeEach {
        $clusterId = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.Kubernetes/connectedClusters/localbox-aks'
        $expected = @{ properties = @{ addresses = @('10.10.0.10-10.10.0.100'); advertiseMode = 'ARP' } }
        $LocalBox = @{ AksId = $clusterId; Kubeconfig = 'mock'; MetalLb = @{
            ExtensionId = "$clusterId/providers/Microsoft.KubernetesConfiguration/extensions/arcnetworking"
            PoolId = "$clusterId/providers/Microsoft.KubernetesRuntime/loadBalancers/aks-pool"
            PoolExpected = $expected
        } }
        $script:healthPool = @{ spec = @{ addresses = @('10.10.0.10-10.10.0.100'); autoAssign = $true } }
        $script:healthAds = @{ items = @(@{ spec = @{ ipAddressPools = @('aks-pool') } }) }
        Mock Wait-SovereignCheck { & $Check }
        Mock Wait-LocalBoxResource {
            if ($Id -like '*/extensions/*') { return @{ properties = @{ extensionType = 'microsoft.arcnetworking' } } }
            return $expected
        }
        Mock Invoke-SovereignKubectl {
            if ($Arguments[1] -eq 'ipaddresspools.metallb.io') { return $script:healthPool }
            return $script:healthAds
        }
    }
    It 'accepts matching provisioned configuration and in-cluster pool advertisement' {
        { & $controlPlaneCheck; & $runtimeCheck } | Should -Not -Throw
    }
    It 'rejects missing or wrong in-cluster evidence <Fault>' -ForEach @(
        @{ Fault = 'pool' }
        @{ Fault = 'address' }
        @{ Fault = 'advertisement' }
        @{ Fault = 'auto-assign' }
    ) {
        switch ($Fault) {
            'pool' { $script:healthPool = @{} }
            'address' { $script:healthPool.spec.addresses = @('10.10.0.150-10.10.0.160') }
            'advertisement' { $script:healthAds.items = @() }
            'auto-assign' { $script:healthPool.spec.autoAssign = $false }
        }
        { & $runtimeCheck } | Should -Throw
    }
    It 'rejects control-plane configuration drift' {
        $expected.properties.advertiseMode = 'BGP'
        $LocalBox.MetalLb.PoolExpected = @{ properties = @{ addresses = @('10.10.0.10-10.10.0.100'); advertiseMode = 'ARP' } }
        { & $controlPlaneCheck } | Should -Throw '*Conflicting*'
    }
}

Describe 'Resource reconciliation' {
    BeforeEach {
        $resourceId = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.AzureStackHCI/logicalNetworks/vm-net'
        $expected = @{ properties = @{ vmSwitchName = 'external' } }
        Mock Invoke-LocalBoxAz { @() }
        Mock Get-LocalBoxResource { @{ properties = @{ provisioningState = 'Succeeded'; vmSwitchName = 'external' } } }
        Mock Start-Sleep {}
    }
    It 'does not create a resource in WhatIf mode' {
        Sync-LocalBoxResource $resourceId $expected @('resource', 'create') -WhatIf
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'create' }
    }
    It 'reuses a matching resource without writes' {
        Mock Invoke-LocalBoxAz { @(@{ id = $resourceId }) }
        Sync-LocalBoxResource $resourceId $expected @('resource', 'create')
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'create' }
    }
    It 'rejects conflicting properties without deleting or recreating' {
        Mock Invoke-LocalBoxAz { @(@{ id = $resourceId }) }
        { Sync-LocalBoxResource $resourceId @{ properties = @{ vmSwitchName = 'different' } } @('resource', 'create') } | Should -Throw '*Conflicting*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'create' -or $Arguments -contains 'delete' }
    }
    It 'rejects missing expected properties and empty arrays' {
        { Assert-LocalBoxProperties @{} @{ properties = @{ name = 'required' } } } | Should -Throw '*Missing*'
        { Assert-LocalBoxProperties @{ nodes = @() } @{ nodes = @('required') } } | Should -Throw '*array*'
    }
    It 'fails immediately on a failed deployment' {
        Mock Get-LocalBoxResource { @{ properties = @{ provisioningState = 'Failed' } } }
        { Wait-LocalBoxResource $resourceId } | Should -Throw '*Failed*'
        Should -Invoke Start-Sleep -Times 0
    }
    It 'bounds waits and reports the unfinished resource' {
        Mock Get-LocalBoxResource { @{ properties = @{ provisioningState = 'Creating' } } }
        { Wait-LocalBoxResource $resourceId -TimeoutSeconds 0 } | Should -Throw '*Timed out*'
    }
    It 'preserves the custom-location region instead of the resource-group region' {
        { Assert-LocalBoxProperties @{ location = 'swedencentral' } @{ location = 'australiaeast' } } | Should -Throw '*location*'
    }
    It 'resumes an in-progress resource' {
        $script:polls = 0
        Mock Get-LocalBoxResource {
            $script:polls++
            @{ properties = @{ provisioningState = $(if ($script:polls -eq 1) { 'Creating' } else { 'Succeeded' }) } }
        }
        (Wait-LocalBoxResource $resourceId).properties.provisioningState | Should -Be 'Succeeded'
        Should -Invoke Start-Sleep -Times 1
    }
}

Describe 'LocalBox Edge Marketplace image versions' {
    BeforeEach {
        $clusterId = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.AzureStackHCI/clusters/localboxcluster'
        $identifier = @{ publisher = 'microsoftwindowsserver'; offer = 'windowsserver'; sku = '2025-datacenter-azure-edition-smalldisk' }
        $sku = @{ marketplaceSkuId = $identifier.sku; marketplaceSkuVersions = @(
            @{ name = '26100.33222.260810' }, @{ name = '26100.33438.260905' }
        ) }
        $catalog = @{ properties = @{ marketplaceSkus = @($sku) } }
        Mock Invoke-LocalBoxAz { $catalog }
    }
    It 'resolves latest from the cluster catalog rather than the newer Azure Compute image' {
        Resolve-LocalBoxImageVersion $clusterId $identifier | Should -Be '26100.33438.260905'
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter {
            $Arguments[0] -eq 'rest' -and $Arguments -contains 'get' -and
            $Arguments -contains "https://management.azure.com$clusterId/providers/Microsoft.EdgeMarketplace/offers/microsoftwindowsserver%3Awindowsserver?api-version=2023-08-01"
        }
    }
    It 'sorts versions numerically rather than lexically or by catalog order' {
        $sku.marketplaceSkuVersions = @(@{ name = '26100.999.260905' }, @{ name = '26100.1000.260905' })
        Resolve-LocalBoxImageVersion $clusterId $identifier | Should -Be '26100.1000.260905'
    }
    It 'honors an explicit catalog-listed version' {
        Resolve-LocalBoxImageVersion $clusterId $identifier '26100.33222.260810' | Should -Be '26100.33222.260810'
    }
    It 'rejects a version available in Azure Compute but absent from Edge Marketplace' {
        { Resolve-LocalBoxImageVersion $clusterId $identifier '26100.33650.261013' } | Should -Throw '*not advertised*'
    }
    It 'supports deserialized ArrayList catalog collections' {
        $catalog.properties.marketplaceSkus = [Collections.ArrayList]::new(@($sku))
        $sku.marketplaceSkuVersions = [Collections.ArrayList]::new(@(@{ name = '26100.33438.260905' }))
        Resolve-LocalBoxImageVersion $clusterId $identifier | Should -Be '26100.33438.260905'
    }
    It 'fails explicitly for unusable catalogs' -TestCases @(
        @{ Invalid = 'missing catalog' }; @{ Invalid = 'missing SKU' }; @{ Invalid = 'duplicate SKU' }
        @{ Invalid = 'empty versions' }; @{ Invalid = 'invalid version' }
    ) {
        param($Invalid)
        switch ($Invalid) {
            'missing catalog' { $catalog.properties.Remove('marketplaceSkus') }
            'missing SKU' { $sku.marketplaceSkuId = 'different' }
            'duplicate SKU' { $catalog.properties.marketplaceSkus = @($sku, $sku) }
            'empty versions' { $sku.marketplaceSkuVersions = @() }
            'invalid version' { $sku.marketplaceSkuVersions = @(@{ name = 'latest' }) }
        }
        { Resolve-LocalBoxImageVersion $clusterId $identifier } | Should -Throw '*Edge Marketplace*'
    }
    It 'propagates catalog authorization failures without a fallback version' {
        Mock Invoke-LocalBoxAz { throw 'AuthorizationFailed' }
        { Resolve-LocalBoxImageVersion $clusterId $identifier } | Should -Throw '*AuthorizationFailed*'
    }
    It 'rejects a wrong resource scope before querying the catalog' {
        { Resolve-LocalBoxImageVersion '/subscriptions/test/resourceGroups/localbox' $identifier } | Should -Throw '*cluster resource ID*'
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
}

Describe 'LocalBox failed image recovery' {
    BeforeEach {
        $imageId = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.AzureStackHCI/marketplaceGalleryImages/windows'
        $expected = @{ location = 'australiaeast'; extendedLocation = @{ name = 'custom' }
            properties = @{ containerId = 'storage'; osType = 'Windows'
                identifier = @{ publisher = 'microsoftwindowsserver'; offer = 'windowsserver'; sku = '2025-datacenter-azure-edition-smalldisk' } } }
        $actual = $expected | ConvertTo-Json -Depth 10 | ConvertFrom-Json -AsHashtable
        $actual.properties.provisioningState = 'Failed'
        $actual.properties.version = @{ name = '26100.33650.261013' }
        $script:imagePresent = $true
        $createArguments = @('stack-hci-vm', 'image', 'create', '--name', 'windows')
        $syncArguments = @{
            Id = $imageId; Expected = $expected; CreateArguments = $createArguments
            ClusterId = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.AzureStackHCI/clusters/localboxcluster'
        }
        Mock Invoke-LocalBoxAz {
            if ($Arguments[1] -eq 'list' -and $script:imagePresent) { @(@{ id = $imageId }) }
            elseif ($Arguments[1] -eq 'delete') { $script:imagePresent = $false }
        }
        Mock Get-LocalBoxResource { $actual }
        Mock Wait-LocalBoxResource {
            $imported = $expected | ConvertTo-Json -Depth 10 | ConvertFrom-Json -AsHashtable
            $imported.properties.version = @{ name = '26100.33438.260905' }
            $imported
        }
        Mock Resolve-LocalBoxImageVersion { '26100.33438.260905' }
        Mock Start-Sleep {}
    }
    It 'removes only the matching Failed image, verifies absence and imports once' {
        Sync-LocalBoxImage @syncArguments -Confirm:$false | Out-Null
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter {
            $Arguments[1] -eq 'delete' -and $Arguments -contains $imageId -and $Arguments -contains '2024-01-01'
        }
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter {
            $Arguments[2] -eq 'create' -and $Arguments[$Arguments.IndexOf('--version') + 1] -eq '26100.33438.260905'
        }
        $expected.properties.Contains('version') | Should -BeFalse
        Should -Invoke Invoke-LocalBoxAz -Times 3 -Exactly -ParameterFilter {
            $Arguments[1] -eq 'list' -and $Arguments -contains 'test' -and $Arguments -contains 'localbox'
        }
    }
    It 'never deletes healthy or in-progress images' -TestCases @(
        @{ State = 'Succeeded' }; @{ State = 'Creating' }
    ) {
        param($State)
        $actual.properties.provisioningState = $State
        Sync-LocalBoxImage @syncArguments -Confirm:$false | Out-Null
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'delete' -or $Arguments -contains 'create' }
        Should -Invoke Wait-LocalBoxResource -Times 1 -Exactly
        Should -Invoke Resolve-LocalBoxImageVersion -Times 0
    }
    It 'does not remove conflicting Failed images' -TestCases @(
        @{ Field = 'location' }; @{ Field = 'storage' }; @{ Field = 'custom' }; @{ Field = 'sku' }; @{ Field = 'missing' }
    ) {
        param($Field)
        switch ($Field) {
            'location' { $actual.location = 'westeurope' }
            'storage' { $actual.properties.containerId = 'different' }
            'custom' { $actual.extendedLocation.name = 'different' }
            'sku' { $actual.properties.identifier.sku = 'different' }
            'missing' { $actual.properties.Remove('identifier') }
        }
        { Sync-LocalBoxImage @syncArguments -Confirm:$false } | Should -Throw
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'delete' -or $Arguments -contains 'create' }
    }
    It 'does not delete or import a Failed image during WhatIf' {
        Sync-LocalBoxImage @syncArguments -WhatIf | Should -BeNullOrEmpty
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'delete' -or $Arguments -contains 'create' }
        Should -Invoke Wait-LocalBoxResource -Times 0
    }
    It 'waits for a previously started deletion without submitting another delete' {
        $actual.properties.provisioningState = 'Deleting'
        $script:imageLists = 0
        Mock Invoke-LocalBoxAz {
            if ($Arguments[1] -eq 'list') {
                $script:imageLists++
                if ($script:imageLists -le 2) { @(@{ id = $imageId }) }
            }
        }
        Sync-LocalBoxImage @syncArguments -Confirm:$false | Out-Null
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'delete' }
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter { $Arguments[2] -eq 'create' }
        Should -Invoke Start-Sleep -Times 1 -Exactly
    }
    It 'does not wait for deletion during WhatIf' {
        $actual.properties.provisioningState = 'Deleting'
        Sync-LocalBoxImage @syncArguments -WhatIf | Should -BeNullOrEmpty
        Should -Invoke Start-Sleep -Times 0
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'delete' -or $Arguments -contains 'create' }
    }
    It 'does not recreate when deletion fails' {
        Mock Invoke-LocalBoxAz { throw 'AuthorizationFailed' } -ParameterFilter { $Arguments[1] -eq 'delete' }
        { Sync-LocalBoxImage @syncArguments -Confirm:$false } | Should -Throw '*AuthorizationFailed*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[2] -eq 'create' }
    }
    It 'bounds deletion waits and does not import over a remaining object' {
        Mock Invoke-LocalBoxAz {} -ParameterFilter { $Arguments[1] -eq 'delete' }
        { Sync-LocalBoxImage @syncArguments -TimeoutSeconds 0 -Confirm:$false } | Should -Throw '*Timed out waiting for image deletion*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[2] -eq 'create' }
    }
    It 'surfaces a fresh import failure without deleting it or looping on retries' {
        $script:imagePresent = $false
        Mock Invoke-LocalBoxAz { throw 'GenerateTokenFromEdgeMarketplaceServiceFailed: NotFound' } -ParameterFilter { $Arguments[2] -eq 'create' }
        { Sync-LocalBoxImage @syncArguments -Confirm:$false } | Should -Throw '*GenerateTokenFromEdgeMarketplaceServiceFailed*'
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter { $Arguments[2] -eq 'create' }
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'delete' }
    }
    It 'refuses recovery for a non-image resource ID' {
        $syncArguments.Id = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.AzureStackHCI/logicalNetworks/net'
        { Sync-LocalBoxImage @syncArguments } | Should -Throw '*exact Azure Local Marketplace image*'
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
    It 'preserves the failed image when catalog discovery fails' {
        Mock Resolve-LocalBoxImageVersion { throw 'Catalog unavailable' }
        { Sync-LocalBoxImage @syncArguments } | Should -Throw '*Catalog unavailable*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'delete' -or $Arguments -contains 'create' }
    }
    It 'passes an explicit requested version through catalog validation for a new image' {
        $script:imagePresent = $false
        $expected.properties.version = @{ name = '26100.33438.260905' }
        Sync-LocalBoxImage @syncArguments | Out-Null
        Should -Invoke Resolve-LocalBoxImageVersion -Times 1 -Exactly -ParameterFilter {
            $RequestedVersion -eq '26100.33438.260905' -and $ClusterId -eq $syncArguments.ClusterId
        }
    }
    It 'resolves a new image during WhatIf without importing it' {
        $script:imagePresent = $false
        Sync-LocalBoxImage @syncArguments -WhatIf | Should -BeNullOrEmpty
        Should -Invoke Resolve-LocalBoxImageVersion -Times 1 -Exactly
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'delete' -or $Arguments -contains 'create' }
        Should -Invoke Wait-LocalBoxResource -Times 0
    }
    It 'verifies the imported version rather than accepting a different resolved image' {
        Mock Wait-LocalBoxResource { $actual }
        { Sync-LocalBoxImage @syncArguments -Confirm:$false } | Should -Throw '*Conflicting*version.name*'
    }
}

Describe 'AKS ARM submission evidence' {
    BeforeEach {
        $arguments = @{ SubscriptionId = 'test'; ResourceGroupName = 'localbox'; ClusterName = 'localbox-aks'
            CustomLocationId = 'custom'; Location = 'australiaeast' }
        $deployment = @{ name = 'pciDeployment-localbox-aks'; properties = @{
            provisioningState = 'Running'; correlationId = '10000000-0000-0000-0000-000000000001'
            parameters = @{
                clusterId = @{ value = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.Kubernetes/connectedClusters/localbox-aks' }
                customLocation = @{ value = 'custom' }; provisionedClustersName = @{ value = 'localbox-aks' }
                location = @{ value = 'australiaeast' }
            }
        } }
        Mock Invoke-LocalBoxAz { $deployment }
    }
    It 'accepts only scoped correlated ARM submission states' -TestCases @(
        @{ State = 'Accepted' }, @{ State = 'Running' }, @{ State = 'Succeeded' }
    ) {
        param($State)
        $deployment.properties.provisioningState = $State
        (Get-LocalBoxAksDeployment @arguments).properties.correlationId | Should -Be $deployment.properties.correlationId
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter {
            $Arguments[2] -eq 'show' -and $Arguments -contains '--subscription' -and $Arguments -contains 'test'
        }
    }
    It 'does not invent submission evidence when no deployment exists' {
        Mock Invoke-LocalBoxAz {}
        Get-LocalBoxAksDeployment @arguments | Should -BeNullOrEmpty
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[2] -eq 'show' }
    }
    It 'rejects failed canceled and unknown states' -TestCases @(
        @{ State = 'Failed' }, @{ State = 'Canceled' }, @{ State = '' }
    ) {
        param($State)
        $deployment.properties.provisioningState = $State
        { Get-LocalBoxAksDeployment @arguments } | Should -Throw '*not accepted or successful*'
    }
    It 'rejects mismatched deployment parameters' -TestCases @(
        @{ Field = 'clusterId' }, @{ Field = 'customLocation' }, @{ Field = 'provisionedClustersName' }, @{ Field = 'location' }
    ) {
        param($Field)
        $deployment.properties.parameters[$Field].value = 'another-target'
        { Get-LocalBoxAksDeployment @arguments } | Should -Throw '*does not match*'
    }
    It 'rejects missing correlation and ambiguous records' {
        $deployment.properties.correlationId = ''
        { Get-LocalBoxAksDeployment @arguments } | Should -Throw '*correlation contract*'
        Mock Invoke-LocalBoxAz { $deployment; $deployment } -ParameterFilter { $Arguments[2] -eq 'list' }
        { Get-LocalBoxAksDeployment @arguments } | Should -Throw '*Ambiguous*'
    }
    It 'propagates unreadable deployment evidence' {
        Mock Invoke-LocalBoxAz { throw 'AuthorizationFailed' }
        { Get-LocalBoxAksDeployment @arguments } | Should -Throw '*AuthorizationFailed*'
    }
}

Describe 'LocalBox preparation dependency order' {
    BeforeAll {
        $source = ${function:Invoke-LocalBoxPreparation}.ToString()
        $start = $source.IndexOf('$location = $custom.location')
        $end = $source.IndexOf('$manifest = @{', $start)
        $prepareWorkloads = [scriptblock]::Create("[CmdletBinding(SupportsShouldProcess)]param()`n" + $source.Substring($start, $end - $start))
    }
    BeforeEach {
        $events = [Collections.Generic.List[string]]::new()
        $scope = '/subscriptions/test/resourceGroups/localbox'
        $Settings = @{ SubscriptionId = 'test'; ResourceGroupName = 'localbox'; TimeoutMinutes = 1; ImageName = 'windows'; ImageVersion = 'latest'
            AksClusterName = 'localbox-aks'; NodeCount = 3; NodeVmSize = 'node'; ControlPlaneVmSize = 'control'; SkipAks = $false; IncludeReferenceVm = $true
            KubernetesRuntimeObjectId = '11111111-1111-1111-1111-111111111111' }
        $custom = @{ id = 'custom'; location = 'australiaeast' }
        $cluster = @(@{ id = "$scope/providers/Microsoft.AzureStackHCI/clusters/localboxcluster" })
        $config = @{ AKSControlPlaneIP = '10.10.0.5' }
        $storageId = 'storage'
        $imageId = 'image'
        $groupId = 'group'
        $metalLb = @{}
        $aksVerificationPending = $false
        Mock Sync-LocalBoxResource { $events.Add("network:$($Id.Split('/')[-1])") }
        Mock Invoke-LocalBoxAz {
            if ($Arguments[0] -eq 'aksarc') {
                $events.Add($(if ($Arguments -contains '--validate') { 'aks-validate' } else { 'aks-create' }))
            }
            elseif ($Arguments[0] -eq 'provider') { @{ registrationState = 'Registered' } }
        }
        Mock Wait-LocalBoxResource { @{ properties = @{ connectivityStatus = 'Connected' } } }
        Mock Assert-LocalBoxProperties {}
        Mock Sync-LocalBoxAksProxyRole { $events.Add('proxy') }
        Mock Sync-LocalBoxMetalLb { $events.Add('metallb') }
        Mock Sync-LocalBoxImage { $events.Add('image') }
        Mock Sync-LocalBoxReferenceVm { $events.Add('reference') }
    }
    It 'submits AKS asynchronously after networks and imports the image before joining AKS and MetalLB' {
        & $prepareWorkloads -Confirm:$false
        $events -join ',' | Should -Be 'network:localbox-vm-lnet-vlan200,network:localbox-aks-lnet-vlan110,aks-validate,aks-create,image,proxy,metallb,reference'
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter {
            $Arguments[0] -eq 'aksarc' -and $Arguments -contains '--no-wait' -and $Arguments -notcontains '--validate'
        }
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter {
            $Arguments[0] -eq 'aksarc' -and $Arguments -contains '--validate' -and $Arguments -notcontains '--no-wait'
        }
        Should -Invoke Sync-LocalBoxImage -Times 1 -Exactly -ParameterFilter {
            $ClusterId -eq "$scope/providers/Microsoft.AzureStackHCI/clusters/localboxcluster" -and $CreateArguments -notcontains '--version'
        }
    }
    It 'retains serial provisioning as an explicit fallback' {
        $Settings.SequentialProvisioning = $true
        & $prepareWorkloads -Confirm:$false
        $events -join ',' | Should -Be 'network:localbox-vm-lnet-vlan200,network:localbox-aks-lnet-vlan110,aks-validate,aks-create,proxy,metallb,image,reference'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains '--no-wait' }
    }
    It 'does not start a reference VM or claim AKS completion when image import fails' {
        Mock Sync-LocalBoxImage { $events.Add('image-failed'); throw 'Import failed' }
        { & $prepareWorkloads -Confirm:$false } | Should -Throw '*Import failed*'
        $events -join ',' | Should -Be 'network:localbox-vm-lnet-vlan200,network:localbox-aks-lnet-vlan110,aks-validate,aks-create,image-failed'
        Should -Invoke Sync-LocalBoxReferenceVm -Times 0
        Should -Invoke Wait-LocalBoxResource -Times 0
    }
    It 'does not start a reference VM when AKS fails after the image completes' {
        Mock Wait-LocalBoxResource { throw 'AKS provisioning Failed' }
        { & $prepareWorkloads -Confirm:$false } | Should -Throw '*AKS provisioning Failed*'
        Should -Invoke Sync-LocalBoxImage -Times 1 -Exactly
        Should -Invoke Sync-LocalBoxReferenceVm -Times 0
        Should -Invoke Sync-LocalBoxMetalLb -Times 0
    }
    It 'does not import the image when asynchronous submission fails' {
        Mock Invoke-LocalBoxAz { throw 'AKS submission failed' } -ParameterFilter { $Arguments -contains '--no-wait' }
        { & $prepareWorkloads -Confirm:$false } | Should -Throw '*AKS submission failed*'
        Should -Invoke Sync-LocalBoxImage -Times 0
        Should -Invoke Sync-LocalBoxReferenceVm -Times 0
    }
    It 'reconciles the observed no-wait 404 only against a new accepted deployment' {
        $receipt = @{ Reads = 0 }
        Mock Get-LocalBoxAksDeployment {
            $receipt.Reads++
            if ($receipt.Reads -gt 1) {
                @{ name = 'pciDeployment-localbox-aks'; properties = @{ provisioningState = 'Running'; correlationId = 'new' } }
            }
        }
        Mock Invoke-LocalBoxAz {
            $events.Add('aks-create')
            throw "(ResourceNotFound) The Resource 'Microsoft.Kubernetes/connectedClusters/localbox-aks' was not found."
        } -ParameterFilter { $Arguments -contains '--no-wait' }
        & $prepareWorkloads -Confirm:$false
        $events -join ',' | Should -Be 'network:localbox-vm-lnet-vlan200,network:localbox-aks-lnet-vlan110,aks-validate,aks-create,image,proxy,metallb,reference'
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter { $Arguments -contains '--no-wait' }
        Should -Invoke Get-LocalBoxAksDeployment -Times 2 -Exactly
    }
    It 'does not treat missing or stale deployment evidence as an accepted submission' -TestCases @(
        @{ Existing = $false }, @{ Existing = $true }
    ) {
        param($Existing)
        Mock Get-LocalBoxAksDeployment {
            if ($Existing) { @{ properties = @{ correlationId = 'unchanged' } } }
        }
        Mock Invoke-LocalBoxAz {
            throw "(ResourceNotFound) The Resource 'Microsoft.Kubernetes/connectedClusters/localbox-aks' was not found."
        } -ParameterFilter { $Arguments -contains '--no-wait' }
        { & $prepareWorkloads -Confirm:$false } | Should -Throw '*ResourceNotFound*'
        Should -Invoke Sync-LocalBoxImage -Times 0
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter { $Arguments -contains '--no-wait' }
    }
    It 'does not reconcile a 404 for an unrelated resource' {
        Mock Get-LocalBoxAksDeployment {}
        Mock Invoke-LocalBoxAz { throw '(ResourceNotFound) Microsoft.AzureStackHCI/logicalNetworks/missing' } -ParameterFilter { $Arguments -contains '--no-wait' }
        { & $prepareWorkloads -Confirm:$false } | Should -Throw '*logicalNetworks/missing*'
        Should -Invoke Get-LocalBoxAksDeployment -Times 1 -Exactly
        Should -Invoke Sync-LocalBoxImage -Times 0
    }
    It 'overlaps image import with an existing accepted AKS deployment without recreating it' {
        Mock Invoke-LocalBoxAz {
            @{ id = "$scope/providers/Microsoft.Kubernetes/connectedClusters/localbox-aks" }
        } -ParameterFilter { $Arguments[0] -eq 'resource' }
        Mock Get-LocalBoxAksDeployment { @{ name = 'pciDeployment-localbox-aks'; properties = @{ provisioningState = 'Running' } } }
        & $prepareWorkloads -Confirm:$false
        $events -join ',' | Should -Be 'network:localbox-vm-lnet-vlan200,network:localbox-aks-lnet-vlan110,image,proxy,metallb,reference'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[0] -eq 'aksarc' }
    }
    It 'does not import the image or submit AKS after failed AKS validation' {
        Mock Invoke-LocalBoxAz { throw 'AKS validation failed' } -ParameterFilter { $Arguments -contains '--validate' }
        { & $prepareWorkloads -Confirm:$false } | Should -Throw '*AKS validation failed*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains '--no-wait' }
        Should -Invoke Sync-LocalBoxImage -Times 0
    }
    It 'preserves verification-before-image ordering when AKS already exists' {
        Mock Invoke-LocalBoxAz {
            if ($Arguments[0] -eq 'resource') { @{ id = "$scope/providers/Microsoft.Kubernetes/connectedClusters/localbox-aks" } }
            elseif ($Arguments[0] -eq 'provider') { @{ registrationState = 'Registered' } }
        }
        & $prepareWorkloads -Confirm:$false
        $events -join ',' | Should -Be 'network:localbox-vm-lnet-vlan200,network:localbox-aks-lnet-vlan110,proxy,metallb,image,reference'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[0] -eq 'aksarc' }
    }
    It 'does not submit asynchronous operations during WhatIf' {
        & $prepareWorkloads -WhatIf
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[0] -eq 'aksarc' }
        Should -Invoke Wait-LocalBoxResource -Times 0
        Should -Invoke Sync-LocalBoxImage -Times 1 -Exactly
    }
    It 'preserves the explicit SkipAks behavior while keeping the VM stages last' {
        $Settings.SkipAks = $true
        & $prepareWorkloads -Confirm:$false
        $events -join ',' | Should -Be 'network:localbox-vm-lnet-vlan200,network:localbox-aks-lnet-vlan110,image,reference'
    }
}

Describe 'LocalBox image storage conflicts' {
    BeforeEach {
        $scope = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.AzureStackHCI'
        $imageName = '2025-datacenter-azure-edition-smalldisk-01'
        $imageId = "$scope/marketplaceGalleryImages/$imageName"
        $storageId = "$scope/storageContainers/UserStorage1-generated"
        $resources = @(@{ id = $imageId })
        Mock Get-LocalBoxResource { @{ properties = @{ containerId = "$scope/storageContainers/UserStorage2-generated" } } }
        Mock Invoke-LocalBoxAz { $resources }
    }
    It 'rejects an existing image on secondary storage even in WhatIf with actionable guidance' {
        $WhatIfPreference = $true
        { Assert-LocalBoxImagePlacement -Resources $resources -ImageId $imageId -StorageId $storageId } | Should -Throw '*review image dependencies*documented image name*never deleted or moved automatically*'
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
    It 'accepts matching storage IDs case-insensitively without writes' {
        Mock Get-LocalBoxResource { @{ properties = @{ containerId = $storageId.ToUpperInvariant() } } }
        { Assert-LocalBoxImagePlacement -Resources $resources -ImageId $imageId -StorageId $storageId } | Should -Not -Throw
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
    It 'rejects missing placement instead of assuming primary storage' {
        Mock Get-LocalBoxResource { @{ properties = @{} } }
        { Assert-LocalBoxImagePlacement -Resources $resources -ImageId $imageId -StorageId $storageId } | Should -Throw '*preparation requires*'
    }
    It 'permits the documented image when it does not yet exist without writes' {
        Assert-LocalBoxImagePlacement -Resources @() -ImageId $imageId -StorageId $storageId
        Should -Invoke Get-LocalBoxResource -Times 0
        Should -Invoke Invoke-LocalBoxAz -Times 0
    }
    It 'checks placement before storage mutations' {
        $source = ${function:Invoke-LocalBoxPreparation}.ToString()
        $source.IndexOf('Assert-LocalBoxImagePlacement -Resources') | Should -BeGreaterOrEqual 0
        $source.IndexOf('Assert-LocalBoxImagePlacement -Resources') | Should -BeLessThan $source.IndexOf('Initialize-LocalBoxStorage -Configuration')
    }
    It 'creates the documented image on primary storage when it does not yet exist' {
        Mock Invoke-LocalBoxAz { @() }
        $expected = @{ properties = @{ containerId = $storageId } }
        Mock Wait-LocalBoxResource { $expected }
        Sync-LocalBoxResource -Id $imageId -Expected $expected -CreateArguments @('stack-hci-vm', 'image', 'create', '--name', $imageName, '--storage-path-id', $storageId) | Out-Null
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter {
            $Arguments[2] -eq 'create' -and $Arguments -contains $imageName -and $Arguments -contains $storageId
        }
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'delete' -or $Arguments -contains 'update' }
        Should -Invoke Wait-LocalBoxResource -Times 1 -Exactly -ParameterFilter { $Id -eq $imageId }
    }
    It 'does not import the documented image during WhatIf' {
        Mock Invoke-LocalBoxAz { @() }
        Sync-LocalBoxResource -Id $imageId -Expected @{ properties = @{ containerId = $storageId } } `
            -CreateArguments @('stack-hci-vm', 'image', 'create') -WhatIf
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains 'create' }
    }
}
Describe 'CLI output streams' {
    BeforeEach {
        $script:cliTestExecutable = (Get-Process -Id $PID).Path
        Mock Get-LocalBoxAzInvocation {
            @{ Executable = $script:cliTestExecutable; Prefix = @('-NoProfile', '-NonInteractive', '-Command', ($script:cliTestCommand + "`n#")) }
        }
    }
    It 'reads an ARM collection through the real job transport with <Count> entries' -ForEach @(
        @{ Json = '{"value":[],"nextLink":null}'; Count = 0 }
        @{ Json = '{"value":[{"id":"first"}]}'; Count = 1 }
        @{ Json = '{"value":[{"id":"first"},{"id":"second"}]}'; Count = 2 }
    ) {
        $script:cliTestCommand = "[Console]::Out.WriteLine('$Json'); exit 0"
        $result = @(Get-LocalBoxArmCollection 'https://management.azure.com/test')
        $result.Count | Should -Be $Count
        if ($Count -ge 1) { $result[0].id | Should -Be 'first' }
        if ($Count -eq 2) { $result[1].id | Should -Be 'second' }
    }
    It 'rejects malformed ARM collections through the real job transport: <Json>' -ForEach @(
        @{ Json = '{}' }
        @{ Json = '{"value":null}' }
        @{ Json = '{"value":"not-a-list"}' }
        @{ Json = '{"value":{"id":"not-a-list"}}' }
        @{ Json = '"not-an-object"' }
    ) {
        $script:cliTestCommand = "[Console]::Out.WriteLine('$Json'); exit 0"
        { Get-LocalBoxArmCollection 'https://management.azure.com/test' } | Should -Throw '*Invalid ARM collection response*'
    }
    It 'follows ARM pagination through the real job transport without losing entries' {
        $script:cliTestCommand = @'
if ($args -contains 'https://management.azure.com/next') {
    [Console]::Out.WriteLine('{"value":[{"id":"second"}],"nextLink":null}')
}
else {
    [Console]::Out.WriteLine('{"value":[{"id":"first"}],"nextLink":"https://management.azure.com/next"}')
}
exit 0
'@
        Mock Get-LocalBoxAzInvocation {
            @{ Executable = $script:cliTestExecutable; Prefix = @('-NoProfile', '-NonInteractive', '-File', $script:collectionCliPath) }
        }
        $script:collectionCliPath = Join-Path $TestDrive 'collection-cli.ps1'
        $script:cliTestCommand | Set-Content $script:collectionCliPath
        $result = @(Get-LocalBoxArmCollection 'https://management.azure.com/first')
        $result.Count | Should -Be 2
        $result[0].id | Should -Be 'first'
        $result[1].id | Should -Be 'second'
    }
    It 'parses JSON stdout when a successful native command also writes progress to stderr' {
        $script:cliTestCommand = {
            [Console]::Error.WriteLine('Progress: completing operation')
            [Console]::Out.WriteLine('{"name":"ready"}')
            exit 0
        }.ToString()
        (Invoke-LocalBoxAz @('resource', 'show')).name | Should -Be 'ready'
    }
    It 'parses array output without stderr records leaking into resource discovery' {
        $script:cliTestCommand = {
            [Console]::Error.WriteLine('Progress: completing discovery')
            [Console]::Out.WriteLine('[{"name":"first"},{"name":"second"}]')
            exit 0
        }.ToString()
        $result = @(Invoke-LocalBoxAz @('resource', 'list'))
        $result.Count | Should -Be 2
        $result[0].name | Should -Be 'first'
        $result[1].name | Should -Be 'second'
    }
    It 'accepts empty successful stdout without leaking stderr into results' {
        $script:cliTestCommand = {
            [Console]::Error.WriteLine('Progress: completing operation')
            exit 0
        }.ToString()
        @(Invoke-LocalBoxAz @('account', 'set')).Count | Should -Be 0
    }
    It 'accepts a first-use notice with no JSON for an exit-code-only validation command' {
        $script:cliTestCommand = {
            [Console]::Out.WriteLine('Privacy notice: first invocation')
            exit 0
        }.ToString()
        @(Invoke-LocalBoxAz @('aksarc', 'create', '--validate') -NoOutput).Count | Should -Be 0
    }
    It 'discards notice and JSON output when creation results are checked through ARM reads' {
        $script:cliTestCommand = {
            [Console]::Out.WriteLine('Privacy notice: first invocation')
            [Console]::Out.WriteLine('{"name":"cluster"}')
            exit 0
        }.ToString()
        @(Invoke-LocalBoxAz @('aksarc', 'create') -NoOutput).Count | Should -Be 0
    }
    It 'rejects a failed exit-code-only command and retains command context and stderr' {
        $script:cliTestCommand = {
            [Console]::Out.WriteLine('Privacy notice: first invocation')
            [Console]::Error.WriteLine('AuthorizationFailed: test failure')
            exit 17
        }.ToString()
        { Invoke-LocalBoxAz @('aksarc', 'create', '--validate') -NoOutput } | Should -Throw '*az aksarc create --validate*exit code 17*AuthorizationFailed*'
    }
    It 'rejects a nonzero exit even when stdout contains valid JSON' {
        $script:cliTestCommand = {
            [Console]::Out.WriteLine('{"name":"not-success"}')
            [Console]::Error.WriteLine('Resource read failed')
            exit 9
        }.ToString()
        { Invoke-LocalBoxAz @('resource', 'show') } | Should -Throw '*az resource show*exit code 9*Resource read failed*'
    }
    It 'rejects malformed read output with context but without exposing raw stdout' {
        $script:cliTestCommand = {
            [Console]::Out.WriteLine('mock-sensitive-payload')
            exit 0
        }.ToString()
        $failure = $null
        try { Invoke-LocalBoxAz @('resource', 'show') }
        catch { $failure = $_ }
        $failure | Should -Not -BeNullOrEmpty
        $failure.Exception.Message | Should -Match 'az resource show.*non-JSON stdout'
        $failure.Exception.Message | Should -Not -Match 'mock-sensitive-payload'
        $failure.Exception.Message | Should -Match 'Inspect the resource state before retrying'
    }
    It 'limits non-JSON handling to AKS validate and create while retaining ARM verification' {
        $source = ${function:Invoke-LocalBoxPreparation}.ToString()
        $source | Should -Match 'Invoke-LocalBoxAz \(\$arguments \+ @\(''--validate''\)\) -TimeoutSeconds \$timeout -NoOutput'
        $source | Should -Match 'Invoke-LocalBoxAz \$arguments -TimeoutSeconds \$timeout -NoOutput'
        $source | Should -Match 'Invoke-LocalBoxAz \(\$arguments \+ @\(''--no-wait''\)\) -TimeoutSeconds \$timeout -NoOutput'
        $completion = ${function:Complete-LocalBoxAksPreparation}.ToString()
        $completion | Should -Match 'Wait-LocalBoxResource \$instanceId'
        $completion | Should -Match 'Assert-LocalBoxProperties \$instance \$Expected'
        $completion | Should -Match 'Assert-LocalBoxProperties \$connected'
    }
}

Describe 'CLI process cleanup' {
    BeforeEach {
        Mock Get-LocalBoxAzInvocation { @{ Executable = 'az'; Prefix = @() } }
    }
    It 'cleans up read-only CLI jobs even during WhatIf' {
        Mock Start-Job { 1 }
        Mock Wait-Job { 1 }
        Mock Receive-Job { @{ name = 'read-only-result' } }
        Mock Remove-Job {}
        $WhatIfPreference = $true
        (Invoke-LocalBoxAz @('account', 'show')).name | Should -Be 'read-only-result'
        Should -Invoke Remove-Job -Times 1 -ParameterFilter { -not $WhatIf -and -not $Confirm }
    }
    It 'propagates a failed CLI job and still cleans it up' {
        Mock Start-Job { 1 }
        Mock Wait-Job { 1 }
        Mock Receive-Job { throw 'Azure CLI returned a nonzero exit code' }
        Mock Remove-Job {}
        { Invoke-LocalBoxAz @('resource', 'list') } | Should -Throw '*nonzero*'
        Should -Invoke Remove-Job -Times 1
    }
    It 'bounds a stalled CLI job without claiming the Azure operation was canceled' {
        Mock Start-Job { 1 }
        Mock Wait-Job { $null }
        Mock Receive-Job {}
        Mock Remove-Job {}
        { Invoke-LocalBoxAz @('resource', 'create') -TimeoutSeconds 1 } | Should -Throw '*may still be running*'
        Should -Invoke Receive-Job -Times 0
        Should -Invoke Remove-Job -Times 1
    }
}

Describe 'Missing CLI extension installation' {
    BeforeEach {
        Mock Invoke-LocalBoxAz {
            if ($Arguments[1] -eq 'list') { return @(@{ name = 'customlocation'; version = '0.1.4' }) }
            if ($Arguments[1] -eq 'show') { return @{ name = $Arguments[3]; version = '1.0.0' } }
        }
    }
    It 'installs only missing extensions and verifies all required versions' {
        Initialize-LocalBoxCliExtension | Should -BeTrue
        Should -Invoke Invoke-LocalBoxAz -Times 2 -Exactly -ParameterFilter { $Arguments[1] -eq 'add' }
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter { $Arguments[1] -eq 'add' -and $Arguments[3] -eq 'stack-hci-vm' }
        Should -Invoke Invoke-LocalBoxAz -Times 1 -Exactly -ParameterFilter { $Arguments[1] -eq 'add' -and $Arguments[3] -eq 'aksarc' }
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[1] -eq 'add' -and $Arguments[3] -eq 'customlocation' }
        Should -Invoke Invoke-LocalBoxAz -Times 3 -Exactly -ParameterFilter { $Arguments[1] -eq 'show' }
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments -contains '--upgrade' -or $Arguments[1] -eq 'update' }
    }
    It 'leaves an already prepared Client unchanged' {
        Mock Invoke-LocalBoxAz { @(@{ name = 'stack-hci-vm' }, @{ name = 'customlocation' }, @{ name = 'aksarc' }) } -ParameterFilter { $Arguments[1] -eq 'list' }
        Initialize-LocalBoxCliExtension | Should -BeTrue
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[1] -eq 'add' }
    }
    It 'installs all required extensions on a fresh Client' {
        Mock Invoke-LocalBoxAz { @() } -ParameterFilter { $Arguments[1] -eq 'list' }
        Initialize-LocalBoxCliExtension | Should -BeTrue
        Should -Invoke Invoke-LocalBoxAz -Times 3 -Exactly -ParameterFilter { $Arguments[1] -eq 'add' -and $TimeoutSeconds -eq 900 }
    }
    It 'honors helper-level WhatIf when the preparation override is not applied' {
        Initialize-LocalBoxCliExtension -WhatIf | Should -BeFalse
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[1] -eq 'add' }
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[1] -eq 'show' -and $Arguments[3] -in @('stack-hci-vm', 'aksarc') }
    }
    It 'installs missing prerequisites under inherited WhatIf without allowing resource creation' {
        $WhatIfPreference = $true
        Initialize-LocalBoxCliExtension -WhatIf:$false | Should -BeTrue
        $WhatIfPreference | Should -BeTrue
        Sync-LocalBoxResource -Id '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.AzureStackHCI/logicalNetworks/test-net' `
            -Expected @{} -CreateArguments @('resource', 'create')
        Should -Invoke Invoke-LocalBoxAz -Times 2 -Exactly -ParameterFilter { $Arguments[0] -eq 'extension' -and $Arguments[1] -eq 'add' }
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[0] -eq 'resource' -and $Arguments[1] -eq 'create' }
    }
    It 'limits the preparation WhatIf exception to the extension-setup call' {
        ${function:Invoke-LocalBoxPreparation}.ToString() | Should -Match 'Initialize-LocalBoxCliExtension -WhatIf:\$false'
        ${function:Invoke-LocalBoxPreparation}.ToString() | Should -Not -Match '\$WhatIfPreference\s*=\s*\$false'
    }
    It 'allows a complete dry run when all required extensions already exist' {
        Mock Invoke-LocalBoxAz { @(@{ name = 'stack-hci-vm' }, @{ name = 'customlocation' }, @{ name = 'aksarc' }) } -ParameterFilter { $Arguments[1] -eq 'list' }
        Initialize-LocalBoxCliExtension -WhatIf | Should -BeTrue
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[1] -eq 'add' }
    }
    It 'propagates discovery errors rather than assuming extensions are missing' {
        Mock Invoke-LocalBoxAz { throw 'Extension directory cannot be read' } -ParameterFilter { $Arguments[1] -eq 'list' }
        { Initialize-LocalBoxCliExtension } | Should -Throw '*cannot be read*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[1] -eq 'add' }
    }
    It 'stops after a failed installation' {
        Mock Invoke-LocalBoxAz { throw 'Download failed' } -ParameterFilter { $Arguments[1] -eq 'add' }
        { Initialize-LocalBoxCliExtension } | Should -Throw '*Download failed*'
        Should -Invoke Invoke-LocalBoxAz -Times 0 -ParameterFilter { $Arguments[1] -eq 'show' }
    }
    It 'rejects an installation that cannot be verified' {
        Mock Invoke-LocalBoxAz { @{ name = 'stack-hci-vm' } } -ParameterFilter { $Arguments[1] -eq 'show' }
        { Initialize-LocalBoxCliExtension } | Should -Throw '*could not be verified*'
    }
}

Describe 'Windows Azure CLI argument transport' {
    It 'bypasses the batch wrapper using its bundled Python' {
        Mock Test-Path { $true }
        $command = Join-Path $TestDrive 'CLI2/wbin/az.cmd'
        $invocation = Get-LocalBoxAzInvocation -CommandPath $command
        $invocation.Executable | Should -Be ([IO.Path]::GetFullPath((Join-Path $TestDrive 'CLI2/python.exe')))
        $invocation.Prefix | Should -Be @('-IBm', 'azure.cli')
    }
    It 'rejects a batch installation without its bundled Python' {
        Mock Test-Path { $false }
        { Get-LocalBoxAzInvocation -CommandPath (Join-Path $TestDrive 'az.cmd') } | Should -Throw '*bundled Python*'
    }
    It 'leaves non-batch CLI executables unchanged' {
        $invocation = Get-LocalBoxAzInvocation -CommandPath '/usr/bin/az'
        $invocation.Executable | Should -Be '/usr/bin/az'
        $invocation.Prefix.Count | Should -Be 0
    }
}

Describe 'Storage removal guard' {
    BeforeEach {
        $state = @{ NodesUp = $true; PoolHealth = 'Healthy'; StorageJobs = 0; SecondaryFiles = @(); UnhealthyPhysicalDisks = 0 }
    }
    It 'allows an empty idle lab' {
        { Assert-LocalBoxStorageRemoval $state @() } | Should -Not -Throw
    }
    It 'rejects files even when Azure has no workload record' {
        $state.SecondaryFiles = @('important.vhdx')
        { Assert-LocalBoxStorageRemoval $state @() } | Should -Throw '*not empty*'
    }
    It 'rejects existing AKS resources even if the volume appears empty' {
        { Assert-LocalBoxStorageRemoval $state @(@{ type = 'Microsoft.Kubernetes/connectedClusters' }) } | Should -Throw '*workloads*'
    }
    It 'rejects an incomplete inventory' {
        { Assert-LocalBoxStorageRemoval @{} @() } | Should -Throw
    }
    It 'rejects ongoing storage jobs' {
        $state.StorageJobs = 1
        { Assert-LocalBoxStorageRemoval $state @() } | Should -Throw '*idle*'
    }
    It 'rejects unhealthy physical disks' {
        $state.UnhealthyPhysicalDisks = 1
        { Assert-LocalBoxStorageRemoval $state @() } | Should -Throw '*healthy*'
    }
}

Describe 'Generated Azure Local storage names' {
    BeforeEach {
        Mock Get-LocalBoxResource { @{ id = $Id; extendedLocation = @{ name = '/custom/jumpstart' }; properties = @{ provisioningState = 'Succeeded' } } }
        $resources = @(@{ name = 'UserStorage1-ae41ccf444cc4b64a24de6d2a4b69e07'; type = 'Microsoft.AzureStackHCI/storageContainers'; id = '/storage/primary' })
    }
    It 'resolves a generated storage name to its real resource ID' {
        (Resolve-LocalBoxStoragePath $resources UserStorage1 '/custom/jumpstart').id | Should -Be '/storage/primary'
    }
    It 'refuses ambiguous storage paths' {
        $resources += @{ name = 'UserStorage1'; type = 'Microsoft.AzureStackHCI/storageContainers'; id = '/storage/another' }
        { Resolve-LocalBoxStoragePath $resources UserStorage1 '/custom/jumpstart' } | Should -Throw '*exactly one*'
    }
    It 'refuses storage from another custom location' {
        { Resolve-LocalBoxStoragePath $resources UserStorage1 '/custom/other' } | Should -Throw '*different custom location*'
    }
    It 'allows an absent secondary path only when explicitly requested' {
        Resolve-LocalBoxStoragePath $resources UserStorage2 '/custom/jumpstart' -AllowMissing | Should -BeNullOrEmpty
        { Resolve-LocalBoxStoragePath $resources UserStorage2 '/custom/jumpstart' } | Should -Throw '*exactly one*'
    }
}

Describe 'Kubernetes DaemonSet readiness' {
    BeforeEach {
        $controllers = @{ items = @(
            @{ kind = 'DaemonSet'; metadata = @{ name = 'calico-node' }; status = @{ desiredNumberScheduled = 4; numberReady = 4 } }
            @{ kind = 'DaemonSet'; metadata = @{ name = 'calico-node-windows' }; spec = @{ template = @{ spec = @{ nodeSelector = @{ 'kubernetes.io/os' = 'windows' } } } }; status = @{ desiredNumberScheduled = 0; numberReady = 0 } }
            @{ kind = 'Deployment'; metadata = @{ name = 'coredns' }; spec = @{ replicas = 2 }; status = @{ availableReplicas = 2 } }
        ) }
        Mock Invoke-SovereignKubectl {
            switch ($Arguments[1]) {
                'nodes' { return @{ items = @(@{ metadata = @{ name = 'linux-node' }; status = @{ conditions = @(@{ type = 'Ready'; status = 'True' }) } }) } }
                'pods' { return @{ items = @(@{ metadata = @{ name = 'calico-node-pod'; namespace = 'kube-system' }; status = @{ phase = 'Running'; conditions = @(@{ type = 'Ready'; status = 'True' }); containerStatuses = @(@{ name = 'calico-node'; ready = $true; state = @{ running = @{} } }) } }) } }
                'deployments,daemonsets' { return $controllers }
                default { throw 'Unexpected query' }
            }
        }
    }
    It 'accepts healthy Linux controllers alongside a Windows DaemonSet with no eligible nodes' {
        { Test-SovereignKubernetes 'test.kubeconfig' 1 } | Should -Not -Throw
    }
    It 'uses scheduling counts rather than a special case for Windows controller names' {
        $controllers.items[1].metadata.name = 'optional-agent'
        { Test-SovereignKubernetes 'test.kubeconfig' 1 } | Should -Not -Throw
    }
    It 'fails when a Linux DaemonSet is missing a Ready pod' {
        $controllers.items[0].status.numberReady = 3
        { Test-SovereignKubernetes 'test.kubeconfig' 1 } | Should -Throw '*calico-node is unavailable (3 Ready / 4 desired)*'
    }
    It 'fails when a Windows DaemonSet has eligible nodes but no Ready pods' {
        $controllers.items[1].status.desiredNumberScheduled = 1
        { Test-SovereignKubernetes 'test.kubeconfig' 1 } | Should -Throw '*calico-node-windows is unavailable (0 Ready / 1 desired)*'
    }
    It 'does not treat missing or invalid status as zero desired pods' -TestCases @(
        @{ Status = @{} }
        @{ Status = @{ desiredNumberScheduled = 0 } }
        @{ Status = @{ numberReady = 0 } }
        @{ Status = @{ desiredNumberScheduled = -1; numberReady = 0 } }
        @{ Status = @{ desiredNumberScheduled = 0; numberReady = -1 } }
    ) {
        param($Status)
        $controllers.items[1].status = $Status
        { Test-SovereignKubernetes 'test.kubeconfig' 1 } | Should -Throw '*missing or invalid scheduling status*'
    }
    It 'still fails an unavailable deployment alongside a zero-target DaemonSet' {
        $controllers.items[2].status.availableReplicas = 1
        { Test-SovereignKubernetes 'test.kubeconfig' 1 } | Should -Throw '*Deployment coredns is unavailable*'
    }
    It 'still rejects an empty controller collection' {
        $controllers.items = @()
        { Test-SovereignKubernetes 'test.kubeconfig' 1 } | Should -Throw '*No kube-system controllers found*'
    }
}

Describe 'Health checks do not report false readiness' {
    It 'accepts one Ready control-plane node and three Ready workers' {
        $control = @{ metadata = @{ labels = @{ 'node-role.kubernetes.io/control-plane' = '' } }; status = @{ conditions = @(@{ type = 'Ready'; status = 'True' }) } }
        $worker = @{ metadata = @{ labels = @{} }; status = @{ conditions = @(@{ type = 'Ready'; status = 'True' }) } }
        { Assert-SovereignLocalNodeCount @{ items = @($control, $worker, $worker, $worker) } 3 1 } | Should -Not -Throw
    }
    It 'rejects four Ready nodes with the wrong roles' {
        $worker = @{ metadata = @{ labels = @{} }; status = @{ conditions = @(@{ type = 'Ready'; status = 'True' }) } }
        { Assert-SovereignLocalNodeCount @{ items = @($worker, $worker, $worker, $worker) } 3 1 } | Should -Throw '*found 0 and 4*'
    }
    It 'rejects a pending worker even when the node count matches' {
        $control = @{ metadata = @{ labels = @{ 'node-role.kubernetes.io/control-plane' = '' } }; status = @{ conditions = @(@{ type = 'Ready'; status = 'True' }) } }
        $worker = @{ metadata = @{ labels = @{} }; status = @{ conditions = @(@{ type = 'Ready'; status = 'False' }) } }
        { Assert-SovereignLocalNodeCount @{ items = @($control, $worker, $worker, $worker) } 3 1 } | Should -Throw '*not Ready*'
    }
    It 'accepts a fork and branch for the health suite download' {
        . "$PSScriptRoot/../test-sovereign-cloud.ps1" -GitHubRepository 'janegilring/MicroHack' -GitHubRef 'sov-cloud-localbox-post-automation'
        $GitHubRepository | Should -Be 'janegilring/MicroHack'
        $GitHubRef | Should -Be 'sov-cloud-localbox-post-automation'
        $source = Get-Content "$PSScriptRoot/../test-sovereign-cloud.ps1" -Raw
        $source | Should -Match 'https://raw.githubusercontent.com/\$GitHubRepository/\$GitHubRef/'
    }
    It 'rejects empty node collections and NotReady nodes' {
        { Assert-SovereignNodes @{ items = @() } 1 } | Should -Throw
        { Assert-SovereignNodes @{ items = @(@{ metadata = @{ name = 'worker' }; status = @{ conditions = @(@{ type = 'Ready'; status = 'False' }) } }) } 1 } | Should -Throw '*not Ready*'
    }
    It 'accepts a ready node' {
        { Assert-SovereignNodes @{ items = @(@{ metadata = @{ name = 'worker' }; status = @{ conditions = @(@{ type = 'Ready'; status = 'True' }) } }) } 1 } | Should -Not -Throw
    }
    It 'rejects empty or pending system pods' {
        { Assert-SovereignSystemPods @{ items = @() } } | Should -Throw
        { Assert-SovereignSystemPods @{ items = @(@{ metadata = @{ namespace = 'kube-system'; name = 'dns' }; status = @{ phase = 'Pending' } }) } } | Should -Throw '*not healthy*'
    }
    It 'allows completed system jobs without accepting failed workloads' {
        { Assert-SovereignSystemPods @{ items = @(@{ metadata = @{ namespace = 'kube-system' }; status = @{ phase = 'Succeeded' } }) } } | Should -Not -Throw
    }
    It 'never calls control-plane-only results full readiness' {
        $result = @{ TotalCount = 5; PassedCount = 5; FailedCount = 0; SkippedCount = 0; NotRunCount = 0 }
        Get-SovereignReadiness $result 'ControlPlane' | Should -BeFalse
        Get-SovereignReadiness $result 'Full' | Should -BeTrue
        $result.SkippedCount = 1
        Get-SovereignReadiness $result 'Full' | Should -BeFalse
    }
    It 'rejects missing inventory instead of discovering an empty successful lab' {
        { Get-SovereignLabOutputs @{ SubscriptionId = 'test'; ResourceGroupName = 'test' } } | Should -Throw '*DeploymentName*'
    }
    It 'does not retry permission failures' {
        Mock Start-Sleep {}
        { Wait-SovereignCheck { throw 'AuthorizationFailed' } } | Should -Throw '*AuthorizationFailed*'
        Should -Invoke Start-Sleep -Times 0
    }
    It 'keeps the requested health mode when helper functions are loaded' {
        $mode = 'ControlPlane'
        . "$PSScriptRoot/../test-sovereign-cloud.ps1" -Mode $mode -AllowGuestRunCommand
        $Mode | Should -Be 'ControlPlane'
        $AllowGuestRunCommand | Should -BeTrue
    }
}

Describe 'Storage execution safety' {
    It 'uses the documented volume label parameter in nested script blocks' {
        $source = Get-Content "$PSScriptRoot/../prepare-localbox.ps1" -Raw
        $source | Should -Not -Match 'Get-Volume\s+-FriendlyName'
        $source | Should -Match 'Get-Volume\s+-FileSystemLabel'
    }
    BeforeAll {
        function Get-Volume { param($DriveLetter) }
        function Get-VHD { param($Path) }
        function New-VHD { param($Path, $SizeBytes, [switch]$Dynamic) }
        function Get-VMHardDiskDrive { param($VMName) }
        function Add-VMHardDiskDrive { param($VMName, $Path) }
    }
    BeforeEach {
        $configuration = @{ NodeHostConfig = @(@{ Hostname = 'AzLHOST1' }, @{ Hostname = 'AzLHOST2' }); HostVMDriveLetter = 'V'; HostVMPath = $TestDrive }
        $credential = [pscredential]::new('test-user', [Security.SecureString]::new())
        Mock Get-Volume { @{ HealthStatus = 'Healthy'; SizeRemaining = 300GB } }
        Mock Test-Path { $false }
        Mock Get-VHD { @{ Size = 1TB; VhdType = 'Dynamic' } }
        Mock Get-VMHardDiskDrive { @() }
        Mock New-VHD {}
        Mock Add-VMHardDiskDrive {}
        Mock Invoke-Command {}
        Mock Get-LocalBoxPartitionState { @{ Size = 1TB - 2MB; NeedsExpansion = $false } }
        Mock Get-LocalBoxNodeState { @{ PoolHealth = 'Healthy'; DiskHealth = 'Healthy'; VolumeHealth = 'Healthy'; NodesUp = $true; StorageJobs = 0; UnhealthyPhysicalDisks = 0; Size = 679GB } }
    }
    It 'does not create, attach or resize anything during WhatIf' {
        Initialize-LocalBoxStorage -Configuration $configuration -Credential $credential -DesiredSizeGB 1024 -WhatIf
        Should -Invoke New-VHD -Times 0
        Should -Invoke Add-VMHardDiskDrive -Times 0
        Should -Invoke Invoke-Command -Times 0
    }
    It 'does not duplicate disks or grow an already sized virtual disk on rerun' {
        Mock Test-Path { $true }
        Mock Get-VMHardDiskDrive { @(@{ Path = Join-Path $TestDrive "$VMName-microhack-s2d.vhdx" }) }
        Mock Get-LocalBoxNodeState { @{ PoolHealth = 'Healthy'; DiskHealth = 'Healthy'; VolumeHealth = 'Healthy'; NodesUp = $true; StorageJobs = 0; UnhealthyPhysicalDisks = 0; Size = 1TB } }
        Initialize-LocalBoxStorage -Configuration $configuration -Credential $credential -DesiredSizeGB 1024 -Confirm:$false
        Should -Invoke New-VHD -Times 0
        Should -Invoke Add-VMHardDiskDrive -Times 0
        Should -Invoke Invoke-Command -Times 0
    }
    It 'resumes partition expansion after an interrupted virtual-disk resize, then skips it on the next run' {
        Mock Test-Path { $true }
        Mock Get-VMHardDiskDrive { @(@{ Path = Join-Path $TestDrive "$VMName-microhack-s2d.vhdx" }) }
        Mock Get-LocalBoxNodeState { @{ PoolHealth = 'Healthy'; DiskHealth = 'Healthy'; VolumeHealth = 'Healthy'; NodesUp = $true; StorageJobs = 0; UnhealthyPhysicalDisks = 0; Size = 1TB } }
        $script:partitionReads = 0
        Mock Get-LocalBoxPartitionState {
            $script:partitionReads++
            @{ Size = 679GB; NeedsExpansion = $script:partitionReads -eq 1 }
        }
        Initialize-LocalBoxStorage -Configuration $configuration -Credential $credential -DesiredSizeGB 1024 -Confirm:$false
        Initialize-LocalBoxStorage -Configuration $configuration -Credential $credential -DesiredSizeGB 1024 -Confirm:$false
        Should -Invoke New-VHD -Times 0
        Should -Invoke Add-VMHardDiskDrive -Times 0
        Should -Invoke Invoke-Command -Times 0 -ParameterFilter { $ScriptBlock.ToString() -match 'Resize-VirtualDisk' }
        Should -Invoke Invoke-Command -Times 1 -Exactly -ParameterFilter { $ScriptBlock.ToString() -match 'Resize-Partition' }
    }
    It 'reports an incomplete partition expansion instead of claiming completion' {
        Mock Get-LocalBoxPartitionState { @{ Size = 679GB; NeedsExpansion = $true } }
        { Initialize-LocalBoxStorage -Configuration $configuration -Credential $credential -DesiredSizeGB 1024 -Confirm:$false } |
            Should -Throw '*still has unexpanded partition space*'
    }
    It 'does not expand an unfinished partition during WhatIf' {
        Mock Get-LocalBoxPartitionState { @{ Size = 679GB; NeedsExpansion = $true } }
        Initialize-LocalBoxStorage -Configuration $configuration -Credential $credential -DesiredSizeGB 1024 -WhatIf
        Should -Invoke Invoke-Command -Times 0
    }
}

Describe 'LocalBox partition capacity detection' {
    BeforeAll {
        function Get-Volume { param($FileSystemLabel) }
        function Get-Partition { param([Parameter(ValueFromPipeline)]$InputObject) }
        function Get-Disk { param([Parameter(ValueFromPipeline)]$InputObject) }
        function Get-PartitionSupportedSize { throw 'Unexpected expensive supported-size query' }
    }
    BeforeEach {
        $partition = @{ Size = 1TB - 2MB; Offset = 1MB }
        $credential = [pscredential]::new('test-user', [Security.SecureString]::new())
        Mock Invoke-Command { & $ScriptBlock }
        Mock Get-Volume { @{ FileSystemLabel = 'UserStorage_1' } }
        Mock Get-Partition { $partition }
        Mock Get-Disk { @{ Size = 1TB } }
        Mock Get-PartitionSupportedSize { throw 'Unexpected expensive supported-size query' }
    }
    It 'ignores an alignment/GPT tail of at most 1 MiB' -TestCases @(
        @{ Tail = 0 }; @{ Tail = 512KB }; @{ Tail = 1MB }
    ) {
        param($Tail)
        $partition.Size = 1TB - 1MB - $Tail
        (Get-LocalBoxPartitionState 'node' $credential).NeedsExpansion | Should -BeFalse
        Should -Invoke Get-PartitionSupportedSize -Times 0
    }
    It 'detects actual unfinished expansion above the alignment allowance' -TestCases @(
        @{ Tail = 1MB + 1 }; @{ Tail = 345GB }
    ) {
        param($Tail)
        $partition.Size = 1TB - 1MB - $Tail
        (Get-LocalBoxPartitionState 'node' $credential).NeedsExpansion | Should -BeTrue
        Should -Invoke Get-PartitionSupportedSize -Times 0
    }
    It 'rejects ambiguous partitions and missing remoting output' {
        Mock Get-Partition { @($partition, $partition) }
        { Get-LocalBoxPartitionState 'node' $credential } | Should -Throw '*uniquely resolve*'
        Mock Invoke-Command {}
        { Get-LocalBoxPartitionState 'node' $credential } | Should -Throw '*No valid*'
    }
    It 'rejects invalid disk geometry rather than silently skipping work' {
        $partition.Size = 2TB
        { Get-LocalBoxPartitionState 'node' $credential } | Should -Throw '*Invalid*'
    }
}

Describe 'Storage convergence' {
    It 'ignores retained completed storage jobs' {
        Mock Invoke-Command { @{ StorageJobs = 0; StorageJobStates = @('Completed', 'Completed') } }
        $credential = [pscredential]::new('test-user', [Security.SecureString]::new())
        (Get-LocalBoxNodeState 'node' $credential).StorageJobs | Should -Be 0
    }
    It 'does not ignore active, failed or suspended storage jobs' {
        Mock Invoke-Command { @{ StorageJobs = 0; StorageJobStates = @('Completed', 'Running', 'Exception', 'Suspended') } }
        $credential = [pscredential]::new('test-user', [Security.SecureString]::new())
        (Get-LocalBoxNodeState 'node' $credential).StorageJobs | Should -Be 3
    }
    It 'waits for post-attachment storage jobs without ignoring health' {
        $script:storagePoll = 0
        Mock Start-Sleep {}
        Mock Get-LocalBoxNodeState {
            $script:storagePoll++
            @{ PoolHealth = 'Healthy'; DiskHealth = 'Healthy'; VolumeHealth = 'Healthy'; NodesUp = $true; UnhealthyPhysicalDisks = 0; StorageJobs = $(if ($script:storagePoll -eq 1) { 1 } else { 0 }) }
        }
        (Wait-LocalBoxStorageReady 'node').StorageJobs | Should -Be 0
        Should -Invoke Start-Sleep -Times 1
    }
    It 'fails when storage never becomes healthy' {
        Mock Get-LocalBoxNodeState { @{ PoolHealth = 'Warning'; StorageJobs = 1 } }
        { Wait-LocalBoxStorageReady 'node' -TimeoutSeconds 0 } | Should -Throw '*Timed out*'
    }
}
Describe 'LocalBox image import retry within one preparation run' {
    BeforeEach {
        $importParameters = @{
            Id = '/subscriptions/test/resourceGroups/localbox/providers/Microsoft.AzureStackHCI/marketplaceGalleryImages/windows'
            Expected = @{}; ClusterId = 'cluster'; TimeoutSeconds = 60; CreateArguments = @('stack-hci-vm', 'image', 'create')
        }
        $import = @{ Calls = 0; FailUntil = 1; State = 'Failed' }
        Mock Sync-LocalBoxImage {
            $import.Calls++
            if ($import.Calls -le $import.FailUntil) {
                throw "$($importParameters.Id) is Failed. moc-operator galleryimage: connection reset by peer"
            }
            @{ properties = @{ provisioningState = 'Succeeded'; version = @{ name = '1.0' } } }
        }
        Mock Get-LocalBoxResource { @{ properties = @{ provisioningState = $import.State } } }
        Mock Start-Sleep {}
        Mock Write-Warning {}
    }
    It 'deletes and reimports a Failed image in the same run with backoff' {
        $image = Invoke-LocalBoxImageImport -Parameters $importParameters -Confirm:$false
        $image.properties.provisioningState | Should -Be 'Succeeded'
        Should -Invoke Sync-LocalBoxImage -Times 2 -Exactly -ParameterFilter { $Id -eq $importParameters.Id }
        Should -Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 300 }
        Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like '*attempt 1/3 failed*connection reset by peer*' }
    }
    It 'stops after the bounded number of attempts and keeps the last error' {
        $import.FailUntil = 10
        { Invoke-LocalBoxImageImport -Parameters $importParameters -Confirm:$false } | Should -Throw '*connection reset by peer*'
        Should -Invoke Sync-LocalBoxImage -Times 3 -Exactly
        Should -Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 300 }
        Should -Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 600 }
    }
    It 'does not retry when the image is not in the Failed state (<State>)' -TestCases @(
        @{ State = 'Creating' }; @{ State = 'Succeeded' }
    ) {
        param($State)
        $import.State = $State
        { Invoke-LocalBoxImageImport -Parameters $importParameters -Confirm:$false } | Should -Throw '*connection reset by peer*'
        Should -Invoke Sync-LocalBoxImage -Times 1 -Exactly
        Should -Invoke Start-Sleep -Times 0
    }
    It 'does not retry when the image state cannot be read' {
        Mock Get-LocalBoxResource { throw 'ResourceNotFound' }
        { Invoke-LocalBoxImageImport -Parameters $importParameters -Confirm:$false } | Should -Throw '*connection reset by peer*'
        Should -Invoke Sync-LocalBoxImage -Times 1 -Exactly
    }
}
