// One participant's lab for the Agentic Inventory Planning (Fabric) MicroHack.
// deploy-lab.ps1 deploys it with Invoke-MhhDeploymentWithRegionFallback, which picks the region and creates the
// resource group there, so every resource follows the resource group location.

@description('Stable per-participant hash from deploy-lab.ps1, used in every resource name.')
@minLength(12)
@maxLength(12)
param stableHash string

@description('Entra object IDs of the participants. Each gets the data-plane roles below.')
@minLength(1)
param participantObjectIds array

@description('UPNs of the participants. Fabric capacity admins must be UPNs, not object IDs.')
@minLength(1)
param fabricAdminMembers array

@allowed(['F2', 'F4', 'F8', 'F16', 'F32', 'F64'])
param fabricSkuName string = 'F4'

param modelName string = 'gpt-5.4-mini'
param modelVersion string = '2026-03-17'
param modelDeploymentName string = 'gpt-5.4-mini'

@description('Model capacity in GlobalStandard units. deploy-lab.ps1 picks one of its fixed capacity tiers.')
@minValue(1)
param chatCapacity int = 200

var location = resourceGroup().location
var foundryName = 'invf-${stableHash}'
var projectName = 'inventory-hack'
var foundryUser = '53ca6127-db72-4b80-b1b0-d745d6d5456d'

resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'inv-la-${stableHash}'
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
    displayName: 'Inventory Planning MicroHack'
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

// Agent and Fabric Data Agent traces show in the project's Traces tab once Application Insights is connected.
resource tracing 'Microsoft.CognitiveServices/accounts/projects/connections@2025-06-01' = {
  parent: project
  name: 'appinsights'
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

// One Fabric capacity per participant, who is its admin and assigns their own workspace to it in Challenge 1.
resource fabric 'Microsoft.Fabric/capacities@2023-11-01' = {
  name: 'invcap${stableHash}'
  location: location
  sku: { name: fabricSkuName, tier: 'Fabric' }
  properties: {
    administration: { members: fabricAdminMembers }
  }
}

// Foundry User (formerly Azure AI User) enables project access and agent operations.
resource participantFoundry 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for id in participantObjectIds: {
  name: guid(foundry.id, id, foundryUser)
  scope: foundry
  properties: { principalId: id, principalType: 'User', roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', foundryUser) }
}]

resource projectFoundry 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(foundry.id, project.id, foundryUser)
  scope: foundry
  properties: { principalId: project.identity.principalId, principalType: 'ServicePrincipal', roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', foundryUser) }
}

output FoundryAccountName string = foundry.name
output FoundryProjectName string = project.name
output FoundryProjectEndpoint string = 'https://${foundry.name}.services.ai.azure.com/api/projects/${project.name}'
output ModelDeploymentName string = chat.name
output FabricCapacityName string = fabric.name
output FabricSkuName string = fabric.sku.name
