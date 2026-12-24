// Microsoft IQ MicroHack (Strandvik Drives): every Azure resource of one lab.
// Deployed by deploy-lab.ps1 through Invoke-MhhDeploymentWithRegionFallback (deployment name 'lab').
// The Fabric workspace, the Kolvo agents and the Work IQ emulator are added by deploy-lab.ps1 afterwards.

@description('Region for every resource. The platform helper creates the resource group in the region it chooses.')
param location string = resourceGroup().location

@description('12 character suffix of the Search, storage, monitoring and Fabric names.')
@minLength(12)
@maxLength(12)
param resourceSuffix string

@description('Foundry account name and custom subdomain. deploy-lab.ps1 makes it unique per region and capacity tier, so a retry never re-creates a just-purged subdomain.')
param foundryAccountName string

@description('Entra object ids of the lab users.')
@minLength(1)
param participantObjectIds array

@description('Object id of the identity that runs deploy-lab.ps1, when it is not a lab user. It builds the Kolvo agents through the Foundry data plane.')
param deployerObjectId string = ''

@allowed(['User', 'ServicePrincipal'])
param deployerPrincipalType string = 'ServicePrincipal'

@description('gpt-5.4-mini capacity in thousands of tokens per minute. deploy-lab.ps1 picks one of its fixed tiers.')
@minValue(1)
param chatCapacity int = 200

@description('gpt-5.6-luna (judge) capacity in thousands of tokens per minute.')
@minValue(1)
param judgeCapacity int = 100

@description('text-embedding-3-large capacity in thousands of tokens per minute.')
@minValue(1)
param embeddingCapacity int = 50

@allowed(['F2', 'F4', 'F8', 'F16', 'F32', 'F64'])
param fabricSkuName string = 'F4'

@description('Fabric capacity admins (lab user UPNs). Empty skips the capacity.')
param fabricAdminMembers array = []

param tags object = { SecurityControl: 'Ignore', microhack: '15_Microsoft_IQ' }

var roles = {
  foundryUser: '53ca6127-db72-4b80-b1b0-d745d6d5456d'
  foundryProjectManager: 'eadc314b-1a2d-4efa-be10-5d325db5065e'
  cognitiveServicesUser: 'a97b65f3-24c7-4388-baec-2e87135dc908'
  openAIUser: '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd'
  searchServiceContributor: '7ca78c08-252a-4471-8644-bb5ff32d4ba0'
  searchIndexDataContributor: '8ebe5a00-799e-43f5-93ac-243d3dce84a7'
  searchIndexDataReader: '1407120a-92aa-4202-b7e9-c0e197c71c8f'
  blobDataContributor: 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
  blobDataReader: '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'
  logAnalyticsReader: '73c42c96-874c-492b-b04d-ab87d138a893'
  monitoringReader: '43d0d8ad-25c7-4714-9337-8ba259a9fe05'
}

var projectDefs = [
  {
    name: 'strandvik'
    displayName: 'Strandvik Drives'
    description: 'Microsoft IQ MicroHack: Strandvik Drives (build your agents here)'
  }
  {
    name: 'kolvo'
    displayName: 'Kolvo'
    description: 'Microsoft IQ MicroHack: Kolvo, the customer (pre-built, do not change)'
  }
]

var models = [
  { name: 'gpt-5.4-mini', version: '2026-03-17', capacity: chatCapacity }
  { name: 'gpt-5.6-luna', version: '2026-07-09', capacity: judgeCapacity }
  { name: 'text-embedding-3-large', version: '1', capacity: embeddingCapacity }
]

// Foundry Project Manager lets the lab user build agents, create connections and (through its
// built-in condition) assign Foundry Agent Consumer or Foundry User in challenge 2.
var userAccountRoles = [roles.foundryProjectManager, roles.foundryUser, roles.cognitiveServicesUser, roles.openAIUser]
var userSearchRoles = [roles.searchServiceContributor, roles.searchIndexDataContributor]
var projectSearchRoles = [roles.searchIndexDataReader, roles.searchIndexDataContributor, roles.searchServiceContributor]
var searchAccountRoles = [roles.openAIUser, roles.cognitiveServicesUser]
var userCount = length(participantObjectIds)

resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'iq-log-${resourceSuffix}'
  location: location
  tags: tags
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 30
  }
}

resource insights 'Microsoft.Insights/components@2020-02-02' = {
  name: 'iq-appi-${resourceSuffix}'
  location: location
  kind: 'web'
  tags: tags
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: logs.id
  }
}

resource foundry 'Microsoft.CognitiveServices/accounts@2025-06-01' = {
  name: foundryAccountName
  location: location
  kind: 'AIServices'
  sku: { name: 'S0' }
  tags: tags
  identity: { type: 'SystemAssigned' }
  properties: {
    customSubDomainName: foundryAccountName
    publicNetworkAccess: 'Enabled'
    allowProjectManagement: true
    disableLocalAuth: true
  }
}

// Foundry accepts one change per account at a time: projects, then models, then connections, one by one.
@batchSize(1)
resource projects 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' = [
  for p in projectDefs: {
    parent: foundry
    name: p.name
    location: location
    tags: tags
    identity: { type: 'SystemAssigned' }
    properties: {
      displayName: p.displayName
      description: p.description
    }
  }
]

@batchSize(1)
resource deployments 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = [
  for m in models: {
    parent: foundry
    name: m.name
    dependsOn: [projects]
    sku: { name: 'GlobalStandard', capacity: m.capacity }
    properties: {
      model: { format: 'OpenAI', name: m.name, version: m.version }
      versionUpgradeOption: 'OnceNewDefaultVersionAvailable'
    }
  }
]

// One Application Insights connection per project (agent tracing). The names differ because a
// same-named connection in a second project collides with the first.
@batchSize(1)
resource tracing 'Microsoft.CognitiveServices/accounts/projects/connections@2025-06-01' = [
  for (p, i) in projectDefs: {
    parent: projects[i]
    name: 'appinsights-${p.name}'
    dependsOn: [deployments]
    properties: {
      category: 'AppInsights'
      target: insights.id
      authType: 'ApiKey'
      isSharedToAll: true
      credentials: { key: insights.properties.ConnectionString }
      metadata: { ApiType: 'Azure', ResourceId: insights.id }
    }
  }
]

resource search 'Microsoft.Search/searchServices@2025-05-01' = {
  name: 'iq-srch-${resourceSuffix}'
  location: location
  tags: tags
  sku: { name: 'basic' }
  identity: { type: 'SystemAssigned' }
  properties: {
    replicaCount: 1
    partitionCount: 1
    hostingMode: 'Default'
    publicNetworkAccess: 'enabled'
    disableLocalAuth: false
    authOptions: { aadOrApiKey: { aadAuthFailureMode: 'http401WithBearerChallenge' } }
    semanticSearch: 'free'
  }
}

// Foundry IQ's entity graph needs blob soft delete on and versioning off. Shared key access is off:
// Search and the lab users use Entra RBAC.
resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: 'iqst${resourceSuffix}'
  location: location
  kind: 'StorageV2'
  sku: { name: 'Standard_LRS' }
  tags: tags
  properties: {
    accessTier: 'Hot'
    publicNetworkAccess: 'Enabled'
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    networkAcls: { defaultAction: 'Allow', bypass: 'AzureServices' }
  }
}

resource blobs 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: storage
  name: 'default'
  properties: {
    deleteRetentionPolicy: { enabled: true, days: 7 }
    isVersioningEnabled: false
  }
}

// Empty: participants upload the Strandvik documents.
resource documents 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  parent: blobs
  name: 'documents'
  properties: { publicAccess: 'None' }
}

resource fabric 'Microsoft.Fabric/capacities@2023-11-01' = if (!empty(fabricAdminMembers)) {
  name: 'iqcap${resourceSuffix}'
  location: location
  tags: tags
  sku: { name: fabricSkuName, tier: 'Fabric' }
  properties: {
    administration: { members: fabricAdminMembers }
  }
}

// Lab users. The platform gives them Owner on the group (control plane only); these are the data roles.
resource userAccount 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for i in range(0, userCount * length(userAccountRoles)): {
    name: guid(foundry.id, participantObjectIds[i / length(userAccountRoles)], userAccountRoles[i % length(userAccountRoles)])
    scope: foundry
    properties: {
      principalId: participantObjectIds[i / length(userAccountRoles)]
      principalType: 'User'
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', userAccountRoles[i % length(userAccountRoles)])
    }
  }
]

resource userSearch 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for i in range(0, userCount * length(userSearchRoles)): {
    name: guid(search.id, participantObjectIds[i / length(userSearchRoles)], userSearchRoles[i % length(userSearchRoles)])
    scope: search
    properties: {
      principalId: participantObjectIds[i / length(userSearchRoles)]
      principalType: 'User'
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', userSearchRoles[i % length(userSearchRoles)])
    }
  }
]

resource userBlobs 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for id in participantObjectIds: {
    name: guid(storage.id, id, roles.blobDataContributor)
    scope: storage
    properties: {
      principalId: id
      principalType: 'User'
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.blobDataContributor)
    }
  }
]

// Traces (challenge 7): the Foundry Traces views read Application Insights and its workspace as the user.
resource userInsights 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for id in participantObjectIds: {
    name: guid(insights.id, id, roles.logAnalyticsReader)
    scope: insights
    properties: {
      principalId: id
      principalType: 'User'
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.logAnalyticsReader)
    }
  }
]

resource userLogs 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for id in participantObjectIds: {
    name: guid(logs.id, id, roles.logAnalyticsReader)
    scope: logs
    properties: {
      principalId: id
      principalType: 'User'
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.logAnalyticsReader)
    }
  }
]

// Foundry IQ: the Search identity reads the blobs and calls the models. "Standard" content extraction
// in a blob knowledge source calls AI Services (document parsing), not only OpenAI.
resource searchAccount 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for role in searchAccountRoles: {
    name: guid(foundry.id, search.id, role)
    scope: foundry
    properties: {
      principalId: search.identity.principalId
      principalType: 'ServicePrincipal'
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', role)
    }
  }
]

resource searchBlobs 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(storage.id, search.id, roles.blobDataReader)
  scope: storage
  properties: {
    principalId: search.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.blobDataReader)
  }
}

// Each project identity connects to Foundry IQ with "Project Managed Identity" auth.
resource projectSearch 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for i in range(0, length(projectDefs) * length(projectSearchRoles)): {
    name: guid(search.id, projects[i / length(projectSearchRoles)].id, projectSearchRoles[i % length(projectSearchRoles)])
    scope: search
    properties: {
      principalId: projects[i / length(projectSearchRoles)].identity.principalId
      principalType: 'ServicePrincipal'
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', projectSearchRoles[i % length(projectSearchRoles)])
    }
  }
]

resource projectAccount 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for i in range(0, length(projectDefs)): {
    name: guid(foundry.id, projects[i].id, roles.foundryUser)
    scope: foundry
    properties: {
      principalId: projects[i].identity.principalId
      principalType: 'ServicePrincipal'
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.foundryUser)
    }
  }
]

// Evaluations on production traces read Application Insights with the project identity.
resource projectInsights 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for i in range(0, length(projectDefs)): {
    name: guid(insights.id, projects[i].id, roles.monitoringReader)
    scope: insights
    properties: {
      principalId: projects[i].identity.principalId
      principalType: 'ServicePrincipal'
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.monitoringReader)
    }
  }
]

// Owner alone has no data actions: the deployment identity needs Foundry User to build the Kolvo agents.
resource deployerAccount 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(deployerObjectId)) {
  name: guid(foundry.id, deployerObjectId, roles.foundryUser)
  scope: foundry
  properties: {
    principalId: deployerObjectId
    principalType: deployerPrincipalType
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.foundryUser)
  }
}

output FoundryAccountName string = foundry.name
output SearchServiceName string = search.name
output SearchEndpoint string = 'https://${search.name}.search.windows.net'
output StorageAccountName string = storage.name
output DocumentsContainer string = documents.name
output ApplicationInsightsName string = insights.name
output FabricCapacityName string = empty(fabricAdminMembers) ? '' : fabric.name
