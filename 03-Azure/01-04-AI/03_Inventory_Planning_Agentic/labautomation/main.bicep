// One participant's lab for the Agentic Inventory Planning (hosted agents) MicroHack.
// deploy-lab.ps1 deploys it with Invoke-MhhDeploymentWithRegionFallback, which picks the region and creates the
// resource group there, so every resource follows the resource group location.

@description('Stable per-participant hash from deploy-lab.ps1, used in every resource name.')
@minLength(12)
@maxLength(12)
param stableHash string

@description('Entra object IDs of the participants. Each gets the data-plane roles below.')
@minLength(1)
param participantObjectIds array

param modelName string = 'gpt-5.4-mini'
param modelVersion string = '2026-03-17'
param modelDeploymentName string = 'gpt-5.4-mini'

@description('Model capacity in GlobalStandard units. deploy-lab.ps1 picks one of its fixed capacity tiers.')
@minValue(1)
param chatCapacity int = 100

var location = resourceGroup().location
var foundryName = 'inva-${stableHash}'
var projectName = 'inventory-hack'
var azureAiUser = '53ca6127-db72-4b80-b1b0-d745d6d5456d'
var cognitiveServicesUser = 'a97b65f3-24c7-4388-baec-2e87135dc908'
// Container name and partition key path. The app seeds the documents on first run.
var containers = [
  { name: 'products', key: '/productId' }
  { name: 'stores', key: '/storeId' }
  { name: 'suppliers', key: '/supplierId' }
  { name: 'signals', key: '/signalId' }
  { name: 'inventory', key: '/productId' }
  { name: 'demand', key: '/productId' }
  { name: 'orders', key: '/orderId' }
]

resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'inv-log-${stableHash}'
  location: location
  properties: {
    retentionInDays: 30
    sku: { name: 'PerGB2018' }
  }
}

resource insights 'Microsoft.Insights/components@2020-02-02' = {
  name: 'inv-appi-${stableHash}'
  location: location
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: logs.id
  }
}

// The custom subdomain gives the {name}.services.ai.azure.com endpoint. A project needs a managed identity.
resource foundry 'Microsoft.CognitiveServices/accounts@2025-06-01' = {
  name: foundryName
  location: location
  kind: 'AIServices'
  identity: { type: 'SystemAssigned' }
  sku: { name: 'S0' }
  properties: {
    allowProjectManagement: true
    customSubDomainName: foundryName
    publicNetworkAccess: 'Enabled'
  }
}

resource project 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' = {
  parent: foundry
  name: projectName
  location: location
  identity: { type: 'SystemAssigned' }
  properties: {
    description: 'Agentic Inventory Planning MicroHack'
  }
}

// Foundry accepts one change per account at a time: create the project, then the model, then the connection.
resource chat 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = {
  parent: foundry
  name: modelDeploymentName
  dependsOn: [project]
  sku: { name: 'GlobalStandard', capacity: chatCapacity }
  properties: {
    model: { format: 'OpenAI', name: modelName, version: modelVersion }
  }
}

// Server-side agent tracing: the agents' runs show in the portal's Agents > Traces tab.
resource tracing 'Microsoft.CognitiveServices/accounts/connections@2025-06-01' = {
  parent: foundry
  name: '${foundryName}-appinsights'
  dependsOn: [chat]
  properties: {
    category: 'AppInsights'
    target: insights.id
    authType: 'ApiKey'
    isSharedToAll: true
    credentials: { key: insights.properties.ConnectionString }
    metadata: { ApiType: 'Azure', ResourceId: insights.id }
  }
}

// The governed data store: serverless and keyless (local auth disabled). The tag is the MCAPS exemption from the
// policy that disables public network access; the app reaches Cosmos from the attendee's machine with Entra ID.
resource cosmos 'Microsoft.DocumentDB/databaseAccounts@2024-11-15' = {
  name: 'inv-cos-${stableHash}'
  location: location
  kind: 'GlobalDocumentDB'
  tags: { SecurityControl: 'Ignore' }
  properties: {
    databaseAccountOfferType: 'Standard'
    disableLocalAuth: true
    publicNetworkAccess: 'Enabled'
    capabilities: [{ name: 'EnableServerless' }]
    locations: [{ locationName: location, failoverPriority: 0 }]
  }
}

resource cosmosDb 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases@2024-11-15' = {
  parent: cosmos
  name: 'inventory'
  properties: { resource: { id: 'inventory' } }
}

// Cosmos serialises control-plane operations per account, so create one container at a time.
@batchSize(1)
resource cosmosContainers 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers@2024-11-15' = [for c in containers: {
  parent: cosmosDb
  name: c.name
  properties: {
    resource: {
      id: c.name
      partitionKey: { paths: [c.key], kind: 'Hash' }
    }
  }
}]

// Cosmos DB Built-in Data Contributor, to read and write the governed data.
@batchSize(1)
resource participantCosmos 'Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments@2024-11-15' = [for id in participantObjectIds: {
  parent: cosmos
  name: guid(cosmos.id, id, 'data-contributor')
  dependsOn: [cosmosContainers]
  properties: {
    roleDefinitionId: '${cosmos.id}/sqlRoleDefinitions/00000000-0000-0000-0000-000000000002'
    principalId: id
    scope: cosmos.id
  }
}]

// Azure AI User for agent operations and Cognitive Services User for inference, so attendees can deploy hosted agents.
resource participantAiUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for id in participantObjectIds: {
  name: guid(foundry.id, id, azureAiUser)
  scope: foundry
  properties: { principalId: id, principalType: 'User', roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', azureAiUser) }
}]

resource participantCognitive 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for id in participantObjectIds: {
  name: guid(foundry.id, id, cognitiveServicesUser)
  scope: foundry
  properties: { principalId: id, principalType: 'User', roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', cognitiveServicesUser) }
}]

output FoundryAccountName string = foundry.name
output FoundryProjectEndpoint string = 'https://${foundry.name}.services.ai.azure.com/api/projects/${project.name}'
output ModelDeploymentName string = chat.name
output CosmosAccountName string = cosmos.name
output CosmosEndpoint string = 'https://${cosmos.name}.documents.azure.com:443/'
