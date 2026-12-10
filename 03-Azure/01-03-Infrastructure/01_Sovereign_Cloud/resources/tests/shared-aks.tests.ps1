BeforeAll {
    $root = (Resolve-Path "$PSScriptRoot/../..").Path
    $workloadScript = "$root/walkthrough/challenge-05/Deploy-VotingAppCC.ps1"
    function az {}
    function kubectl {}
    function kubelogin {}
    $scope = @{ Subscription = 'shared-subscription'; ResourceGroup = 'rg-sovereign-shared'; ClusterName = 'aks-sovereign-shared-12345678'; Namespace = 'lab-0e972bf1' }
}

AfterAll {
    Remove-Variable -Name SharedAks_* -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Challenge 5 workloads on the shared event cluster' {
    BeforeEach {
        $global:SharedAks_azCalls = [Collections.Generic.List[object]]::new()
        $global:SharedAks_kubeCalls = [Collections.Generic.List[object]]::new()
        $global:SharedAks_kubeloginCalls = [Collections.Generic.List[object]]::new()
        $global:SharedAks_canDeploy = 'yes'
        $global:SharedAks_pool = @{ provisioningState = 'Succeeded'; count = 2; osSKU = 'Ubuntu'; vmSize = 'Standard_DC8as_v6'; mode = 'User'; nodeLabels = @{ workload = 'confidential' } }
        Mock az {
            $global:SharedAks_azCalls.Add(@($args))
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'account') { return 'shared-subscription' }
            if ($args[1] -eq 'show') { return '{"location":"northeurope","provisioningState":"Succeeded"}' }
            if ($args[1] -eq 'nodepool') { return ($global:SharedAks_pool | ConvertTo-Json -Depth 5 -Compress) }
            if ($args[1] -eq 'get-credentials') {
                $path = $args[[array]::IndexOf($args, '--file') + 1]
                [IO.File]::WriteAllText($path, 'mock-kubeconfig')
            }
        }
        Mock kubelogin { $global:SharedAks_kubeloginCalls.Add(@($args)); $global:LASTEXITCODE = 0 }
        Mock kubectl {
            $global:SharedAks_kubeCalls.Add(@($args))
            $global:LASTEXITCODE = 0
            if ($args[6] -eq 'auth') { return $global:SharedAks_canDeploy }
            if ($args[6] -eq 'get' -and $args[7] -eq 'service') { return '192.0.2.1' }
            if ($args[6] -eq 'create' -and $args[7] -eq 'configmap') { return 'apiVersion: v1' }
        }
        Mock Invoke-WebRequest { @{ StatusCode = 200; Content = 'Azure Voting App' } }
        Mock Start-Sleep {}
    }

    It 'deploys only workloads into the participant namespace on the shared cluster' {
        & $workloadScript -Deploy -Subscription $scope.Subscription -ResourceGroup $scope.ResourceGroup -ClusterName $scope.ClusterName -Namespace $scope.Namespace
        @($global:SharedAks_azCalls | Where-Object { $_[1] -in @('create', 'delete') -or $_ -contains 'add' }).Count | Should -Be 0
        foreach ($call in $global:SharedAks_kubeCalls) {
            $call[0] | Should -Be '--kubeconfig'
            $call[2] | Should -Be '--context'
            $call[3] | Should -Be "challenge-05-$($scope.ClusterName)"
            $call[4] | Should -Be '--namespace'
            $call[5] | Should -Be $scope.Namespace
            Test-Path -LiteralPath $call[1] | Should -BeFalse
        }
        $applies = @($global:SharedAks_kubeCalls | Where-Object { $_[6] -eq 'apply' })
        $applies.Count | Should -Be 3
        ($applies[-1] -join ' ') | Should -Match 'challenge-05[\\/]attestation[\\/]manifest\.yaml'
        @($global:SharedAks_kubeCalls | Where-Object { $_ -contains 'namespace' -and $_[6] -in @('create', 'apply', 'label') }).Count | Should -Be 0
    }
    It 'converts the kubeconfig for Microsoft Entra ID sign-in through the Azure CLI' {
        & $workloadScript -Deploy -Subscription $scope.Subscription -ResourceGroup $scope.ResourceGroup -ClusterName $scope.ClusterName -Namespace $scope.Namespace
        $global:SharedAks_kubeloginCalls.Count | Should -Be 1
        $global:SharedAks_kubeloginCalls[0] | Should -Contain 'azurecli'
        @($global:SharedAks_azCalls | Where-Object { $_[1] -eq 'get-credentials' })[0] | Should -Contain $scope.Subscription
    }
    It 'stops before deploying when the participant cannot deploy into the namespace' {
        $global:SharedAks_canDeploy = 'no'
        { & $workloadScript -Deploy -Subscription $scope.Subscription -ResourceGroup $scope.ResourceGroup -ClusterName $scope.ClusterName -Namespace $scope.Namespace } | Should -Throw '*cannot deploy into namespace*'
        @($global:SharedAks_kubeCalls | Where-Object { $_[6] -eq 'apply' }).Count | Should -Be 0
        Test-Path $global:SharedAks_kubeCalls[0][1] | Should -BeFalse
    }
    It 'rejects a namespace that is not a participant Challenge 5 namespace' -TestCases @(
        @{ Namespace = 'challenge-05' }; @{ Namespace = 'cc-system' }; @{ Namespace = 'lab-0e972bf1-azure' }
    ) {
        param($Namespace)
        { & $workloadScript -Deploy -Subscription $scope.Subscription -ResourceGroup $scope.ResourceGroup -ClusterName $scope.ClusterName -Namespace $Namespace } | Should -Throw '*LAB_NAMESPACE*'
        $global:SharedAks_azCalls.Count | Should -Be 0
    }
    It 'cleanup removes only named applications, not the cluster, pools, namespace or Radius' {
        & $workloadScript -Cleanup -Subscription $scope.Subscription -ResourceGroup $scope.ResourceGroup -ClusterName $scope.ClusterName -Namespace $scope.Namespace
        $deletes = @($global:SharedAks_kubeCalls | Where-Object { $_[6] -eq 'delete' })
        $deletes.Count | Should -Be 1
        $deletes[0][5] | Should -Be $scope.Namespace
        $deletes[0] | Should -Contain 'deployment/azure-vote-front'
        $deletes[0] | Should -Contain 'deployment/cc-attest'
        $deletes[0] | Should -Not -Contain 'namespace'
        @($global:SharedAks_azCalls | Where-Object { $_ -contains 'delete' }).Count | Should -Be 0
    }
    It 'accepts any AMD SEV-SNP pool size the preflight can select' -TestCases @(
        @{ Size = 'Standard_DC8as_v6' }; @{ Size = 'Standard_EC8as_v5' }; @{ Size = 'Standard_DC4ads_v5' }; @{ Size = 'Standard_DC2as_v5' }
    ) {
        param($Size)
        $global:SharedAks_pool.vmSize = $Size
        $global:SharedAks_pool.count = 1
        & $workloadScript -Deploy -Subscription $scope.Subscription -ResourceGroup $scope.ResourceGroup -ClusterName $scope.ClusterName -Namespace $scope.Namespace
        @($global:SharedAks_kubeCalls | Where-Object { $_[6] -eq 'apply' }).Count | Should -Be 3
    }
    It 'stops if the confidential pool cannot be read instead of provisioning another one' {
        Mock az { $global:LASTEXITCODE = 1 } -ParameterFilter { $args[1] -eq 'nodepool' }
        { & $workloadScript -Deploy -Subscription $scope.Subscription -ResourceGroup $scope.ResourceGroup -ClusterName $scope.ClusterName -Namespace $scope.Namespace } | Should -Throw '*pool is missing*'
        $global:SharedAks_kubeCalls.Count | Should -Be 0
    }
    It 'cleans the private kubeconfig when application cleanup fails' {
        Mock kubectl {
            $global:SharedAks_kubeCalls.Add(@($args))
            if ($args[6] -eq 'auth') { $global:LASTEXITCODE = 0; return 'yes' }
            $global:LASTEXITCODE = 1
        }
        { & $workloadScript -Cleanup -Subscription $scope.Subscription -ResourceGroup $scope.ResourceGroup -ClusterName $scope.ClusterName -Namespace $scope.Namespace } | Should -Throw '*application cleanup failed*'
        Test-Path $global:SharedAks_kubeCalls[0][1] | Should -BeFalse
    }
    It 'rejects incompatible pools without mutating infrastructure' -TestCases @(
        @{ Property = 'osSKU'; Value = 'AzureLinux' }
        @{ Property = 'count'; Value = 0 }
        @{ Property = 'vmSize'; Value = 'Standard_D4s_v5' }
        @{ Property = 'provisioningState'; Value = 'Failed' }
        @{ Property = 'nodeLabels'; Value = @{} }
    ) {
        param($Property, $Value)
        $global:SharedAks_pool[$Property] = $Value
        { & $workloadScript -Deploy -Subscription $scope.Subscription -ResourceGroup $scope.ResourceGroup -ClusterName $scope.ClusterName -Namespace $scope.Namespace } | Should -Throw '*Expected a ready Ubuntu AMD SEV-SNP*'
        $global:SharedAks_kubeCalls.Count | Should -Be 0
    }
    It 'requires the shared cluster name from the dashboard' {
        { & $workloadScript -Deploy -Subscription $scope.Subscription -ResourceGroup $scope.ResourceGroup -ClusterName '' -Namespace $scope.Namespace } | Should -Throw '*AKS_CLUSTER*'
        $global:SharedAks_azCalls.Count | Should -Be 0
    }
    It 'has no unscoped kubectl or infrastructure mutation commands' {
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($workloadScript, [ref]$null, [ref]$errors)
        $errors.Count | Should -Be 0
        $commands = $ast.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true)
        foreach ($command in $commands) {
            if ($command.GetCommandName() -eq 'kubectl') { $command.Extent.Text | Should -Match 'kubectl @kubectlScope' }
            if ($command.GetCommandName() -eq 'az') { $command.Extent.Text | Should -Not -Match 'az (aks (create|delete|nodepool (add|delete))|group delete)' }
        }
    }
}

Describe 'Challenge 5 shared-cluster contract' {
    It 'documents workload-only deployment into the participant namespace' {
        $guide = Get-Content "$root/walkthrough/challenge-05/solution-05.md" -Raw
        $guide | Should -Not -Match 'Cleanup deletes the cluster|two separate sign-ins|Set-AzContext|CcNodeCount|-n challenge-05'
        foreach ($value in 'AKS_CLUSTER', 'AKS_SUBSCRIPTION', 'LAB_NAMESPACE', 'kubelogin', 'internalTrafficPolicy: Local') {
            $guide | Should -Match ([regex]::Escape($value))
        }
    }
    It 'registers ACI and ACR before participant deployment' {
        $providers = Get-Content "$root/labautomation/resource-providers.ps1" -Raw
        $providers | Should -Match 'Microsoft.ContainerInstance'
        $providers | Should -Match 'Microsoft.ContainerRegistry'
        $providers | Should -Not -Match 'AzureLinuxCVMPreview'
        $manualProviders = Get-Content "$root/resources/manual-setup/subscription-preparations/1-resource-providers.ps1" -Raw
        $manualProviders | Should -Match 'Microsoft.ContainerInstance'
        $manualProviders | Should -Match 'Microsoft.ContainerRegistry'
        $manualProviders | Should -Not -Match 'AzureLinuxCVMPreview'
    }
}