param([hashtable]$Platform, [string]$Mode, [int]$TimeoutSeconds, [string]$ResourceRoot)

# Health of the event's shared Challenge 5/7 platform (labautomation/shared-platform.bicep and
# shared-platform.ps1). ControlPlane mode reads ARM only; Full mode also needs an organizer kubeconfig
# (Azure Kubernetes Service RBAC Cluster Admin, converted with kubelogin) in $Platform.Kubeconfig.

BeforeAll {
    . "$ResourceRoot/prepare-localbox.ps1"
    . "$ResourceRoot/test-sovereign-cloud.ps1" -Mode $Mode
    foreach ($required in @('SubscriptionId', 'ResourceGroupName', 'ClusterName')) {
        if (-not $Platform[$required]) { throw "The SharedPlatform inventory requires $required." }
    }
    $aksId = "/subscriptions/$($Platform.SubscriptionId)/resourceGroups/$($Platform.ResourceGroupName)/providers/Microsoft.ContainerService/managedClusters/$($Platform.ClusterName)"
}

Describe 'Shared platform control plane' {
    It 'is an Entra-only AKS cluster with Azure RBAC, policy, workload identity and Istio' {
        $aks = Wait-LocalBoxResource $aksId -TimeoutSeconds $TimeoutSeconds
        $aks.properties.disableLocalAccounts | Should -BeTrue
        $aks.properties.aadProfile.managed | Should -BeTrue
        $aks.properties.aadProfile.enableAzureRBAC | Should -BeTrue
        $aks.properties.addonProfiles.azurepolicy.enabled | Should -BeTrue
        $aks.properties.oidcIssuerProfile.enabled | Should -BeTrue
        $aks.properties.securityProfile.workloadIdentity.enabled | Should -BeTrue
        $aks.properties.serviceMeshProfile.mode | Should -Be 'Istio'
        $aks.properties.networkProfile.networkPluginMode | Should -Be 'overlay'
        $aks.properties.networkProfile.networkPolicy | Should -Be 'azure'
    }
    It 'has a system pool, an autoscaling general pool and a tainted AMD SEV-SNP pool' {
        $system = Wait-LocalBoxResource "$aksId/agentPools/system" -TimeoutSeconds $TimeoutSeconds
        $system.properties.mode | Should -Be 'System'
        $system.properties.count | Should -BeGreaterOrEqual 2
        $general = Wait-LocalBoxResource "$aksId/agentPools/general" -TimeoutSeconds $TimeoutSeconds
        $general.properties.enableAutoScaling | Should -BeTrue
        $general.properties.nodeLabels.workload | Should -Be 'general'
        $pool = Wait-LocalBoxResource "$aksId/agentPools/cvmnodepool" -TimeoutSeconds $TimeoutSeconds
        $pool.properties.osSKU | Should -Be 'Ubuntu'
        $pool.properties.mode | Should -Be 'User'
        $pool.properties.nodeLabels.workload | Should -Be 'confidential'
        $pool.properties.nodeTaints | Should -Contain 'workload=confidential:NoSchedule'
        $pool.properties.vmSize | Should -Match '^Standard_[DE]C\d+a(d)?s_v[56]$'
    }
    It 'enforces the pod security baseline with Azure Policy' {
        $assignment = Get-LocalBoxResource "$aksId/providers/Microsoft.Authorization/policyAssignments/sovereign-pss-baseline"
        $assignment.properties.parameters.effect.value | Should -Be 'Deny'
        $assignment.properties.parameters.excludedNamespaces.value | Should -Contain 'cc-system'
    }
}

Describe 'Shared platform runtime health' -Skip:($Mode -ne 'Full') {
    It 'has Ready nodes and healthy system workloads' {
        Wait-SovereignCheck -TimeoutSeconds $TimeoutSeconds -Check { Test-SovereignKubernetes $Platform.Kubeconfig 4 }
    }
    It 'runs one ready attestation agent per confidential node on a node-local Service' {
        Wait-SovereignCheck -TimeoutSeconds $TimeoutSeconds -Check {
            $nodes = Invoke-SovereignKubectl $Platform.Kubeconfig @('get', 'nodes', '-l', 'workload=confidential')
            $agent = Invoke-SovereignKubectl $Platform.Kubeconfig @('get', 'daemonset', 'cc-attest-agent', '-n', 'cc-system')
            @($nodes.items).Count | Should -BeGreaterThan 0
            $agent.status.numberReady | Should -Be @($nodes.items).Count
            $service = Invoke-SovereignKubectl $Platform.Kubeconfig @('get', 'service', 'cc-attest-agent', '-n', 'cc-system')
            $service.spec.internalTrafficPolicy | Should -Be 'Local'
        }
    }
    It 'gives every participant guarded namespaces with two ready virtual clusters' {
        Wait-SovereignCheck -TimeoutSeconds $TimeoutSeconds -Check {
            $namespaces = @((Invoke-SovereignKubectl $Platform.Kubeconfig @('get', 'namespaces', '-l', 'microhack-role=lab')).items)
            $namespaces.Count | Should -BeGreaterThan 0
            if ($Platform.ParticipantCount) { $namespaces.Count | Should -Be (3 * [int]$Platform.ParticipantCount) }
            foreach ($namespace in $namespaces) {
                $name = $namespace.metadata.name
                $namespace.metadata.labels['pod-security.kubernetes.io/enforce'] | Should -Be 'baseline'
                @((Invoke-SovereignKubectl $Platform.Kubeconfig @('get', 'resourcequota', 'lab-quota', '-n', $name)).spec.hard.Keys) | Should -Contain 'services.loadbalancers'
                (Invoke-SovereignKubectl $Platform.Kubeconfig @('get', 'networkpolicy', 'isolate-from-other-labs', '-n', $name)).metadata.name | Should -Be 'isolate-from-other-labs'
                if ($name -match '-(azure|edge)$') {
                    $site = $Matches[1]
                    $statefulSet = Invoke-SovereignKubectl $Platform.Kubeconfig @('get', 'statefulset', $site, '-n', $name)
                    $statefulSet.status.readyReplicas | Should -Be 1 -Because "$name/$site must be ready"
                    (Invoke-SovereignKubectl $Platform.Kubeconfig @('get', 'secret', "vc-$site", '-n', $name)).data.Keys | Should -Contain 'config'
                }
            }
        }
    }
}