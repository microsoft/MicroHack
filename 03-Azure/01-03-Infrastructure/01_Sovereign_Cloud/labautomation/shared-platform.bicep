targetScope = 'resourceGroup'

// One shared AKS platform for every participant of an event (Challenges 5 and 7).
// Participants get their own namespace with Azure RBAC, Pod Security baseline, quotas and network
// isolation; heavy compute is shared instead of deployed once per participant.

@description('Azure region selected by the compute preflight.')
param location string = resourceGroup().location

@description('Stable suffix for resource names.')
@minLength(6)
@maxLength(12)
param nameSuffix string

@description('System pool VM size (from compute-candidates.json).')
param systemVmSize string = 'Standard_D4s_v5'

@description('General user pool VM size for participant virtual clusters and Radius (from compute-candidates.json).')
param userVmSize string = 'Standard_D8s_v5'

@description('Minimum node count of the autoscaling general user pool.')
@minValue(1)
param userMinCount int = 1

@description('Maximum node count of the autoscaling general user pool.')
@minValue(1)
param userMaxCount int = 4

@description('AMD SEV-SNP confidential VM size (from compute-candidates.json).')
param confidentialVmSize string = 'Standard_DC4as_v5'

@description('Number of confidential nodes. Challenge 5 workloads are small; the preflight sizes this from the participant count.')
@minValue(1)
param confidentialCount int = 2

@description('Object ID of the identity running the deployment. It receives cluster admin for in-cluster setup.')
param deployerObjectId string

@description('Principal type of the deploying identity.')
@allowed([
  'User'
  'ServicePrincipal'
])
param deployerPrincipalType string = 'ServicePrincipal'

@description('Effect of the Azure Policy pod security baseline initiative on the cluster.')
@allowed([
  'Audit'
  'Deny'
])
param podSecurityPolicyEffect string = 'Deny'

var aksName = 'aks-sovereign-shared-${nameSuffix}'
var tags = {
  workload: 'sovereign-shared-platform'
  challenges: '5,7'
  SecurityControl: 'Ignore'
  CostControl: 'Ignore'
}

resource aks 'Microsoft.ContainerService/managedClusters@2024-10-01' = {
  name: aksName
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    dnsPrefix: aksName
    enableRBAC: true
    disableLocalAccounts: true
    aadProfile: {
      managed: true
      enableAzureRBAC: true
      tenantID: subscription().tenantId
    }
    autoUpgradeProfile: {
      upgradeChannel: 'stable'
      nodeOSUpgradeChannel: 'NodeImage'
    }
    oidcIssuerProfile: {
      enabled: true
    }
    securityProfile: {
      workloadIdentity: {
        enabled: true
      }
    }
    serviceMeshProfile: {
      mode: 'Istio'
      istio: {}
    }
    addonProfiles: {
      azurepolicy: {
        enabled: true
      }
    }
    agentPoolProfiles: [
      {
        name: 'system'
        count: 2
        tags: tags
        vmSize: systemVmSize
        osType: 'Linux'
        osSKU: 'Ubuntu'
        mode: 'System'
        type: 'VirtualMachineScaleSets'
        osDiskType: 'Managed'
        nodeTaints: [
          'CriticalAddonsOnly=true:NoSchedule'
        ]
      }
    ]
    networkProfile: {
      networkPlugin: 'azure'
      networkPluginMode: 'overlay'
      networkPolicy: 'azure'
      loadBalancerSku: 'standard'
      outboundType: 'loadBalancer'
    }
  }
}

resource generalPool 'Microsoft.ContainerService/managedClusters/agentPools@2024-10-01' = {
  name: 'general'
  parent: aks
  properties: {
    count: userMinCount
    enableAutoScaling: true
    minCount: userMinCount
    maxCount: userMaxCount
    tags: tags
    vmSize: userVmSize
    osType: 'Linux'
    osSKU: 'Ubuntu'
    nodeLabels: {
      workload: 'general'
    }
    mode: 'User'
    type: 'VirtualMachineScaleSets'
    osDiskType: 'Managed'
  }
}

// Tainted so that only Challenge 5 workloads (which tolerate it) and the attestation agent use it.
resource confidentialPool 'Microsoft.ContainerService/managedClusters/agentPools@2024-10-01' = {
  name: 'cvmnodepool'
  parent: aks
  dependsOn: [
    generalPool
  ]
  properties: {
    count: confidentialCount
    tags: tags
    vmSize: confidentialVmSize
    osType: 'Linux'
    osSKU: 'Ubuntu'
    nodeLabels: {
      workload: 'confidential'
      sku: 'amd-sev-snp'
    }
    nodeTaints: [
      'workload=confidential:NoSchedule'
    ]
    mode: 'User'
    type: 'VirtualMachineScaleSets'
    osDiskType: 'Managed'
  }
}

// Azure Kubernetes Service RBAC Cluster Admin for the deploying identity (in-cluster setup).
resource deployerClusterAdmin 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(aks.id, deployerObjectId, 'b1ff04bb-8a4e-4dc4-8eb5-8693973ce19b')
  scope: aks
  properties: {
    principalId: deployerObjectId
    principalType: deployerPrincipalType
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'b1ff04bb-8a4e-4dc4-8eb5-8693973ce19b')
  }
}

// Kubernetes cluster pod security baseline standards for Linux-based workloads. The organizer-owned
// attestation agent namespace is the only exclusion beyond the platform defaults.
resource podSecurityBaseline 'Microsoft.Authorization/policyAssignments@2024-04-01' = {
  name: 'sovereign-pss-baseline'
  scope: aks
  properties: {
    displayName: 'MicroHack Sovereign Cloud: pod security baseline'
    policyDefinitionId: tenantResourceId('Microsoft.Authorization/policySetDefinitions', 'a8640138-9b0a-4a28-b8cb-1666c838647d')
    parameters: {
      effect: {
        value: podSecurityPolicyEffect
      }
      excludedNamespaces: {
        value: [
          'kube-system'
          'gatekeeper-system'
          'azure-arc'
          'azure-extensions-usage-system'
          'aks-istio-system'
          'cc-system'
        ]
      }
    }
  }
}

output aksClusterName string = aks.name
output aksClusterId string = aks.id
output confidentialNodePoolName string = confidentialPool.name
output generalNodePoolName string = generalPool.name
