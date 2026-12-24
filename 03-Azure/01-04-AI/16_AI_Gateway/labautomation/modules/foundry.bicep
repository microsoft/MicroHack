// Microsoft Foundry account and project with the models the hack routes through AI Gateway.
// Entra ID only: participants and the gateway's managed identity call it with Foundry User.
// Deployments in one account are created one at a time (batchSize 1), which Foundry requires.

@minLength(6)
param suffix string
param location string = resourceGroup().location
param userObjectIds array
param tags object = {}

@description('Model deployments. Capacity is thousands of tokens per minute per lab. All are sold directly by Azure, so no Marketplace purchase is needed.')
param deployments array = [
  { name: 'gpt-5-mini', format: 'OpenAI', model: 'gpt-5-mini', version: '2025-08-07', capacity: 100 }
  { name: 'gpt-5.4-mini', format: 'OpenAI', model: 'gpt-5.4-mini', version: '2026-03-17', capacity: 50 }
  { name: 'gpt-6.1-sol', format: 'OpenAI', model: 'gpt-6.1-sol', version: '2026-09-29', capacity: 50 }
  // Deliberately tiny, so Day 3 can watch it throttle and fail over.
  { name: 'gpt-5-mini-tiny', format: 'OpenAI', model: 'gpt-5-mini', version: '2025-08-07', capacity: 1 }
  { name: 'text-embedding-3-small', format: 'OpenAI', model: 'text-embedding-3-small', version: '1', capacity: 50 }
  // A second model provider for Day 2, from Mistral AI.
  { name: 'mistral-medium-3-5', format: 'Mistral AI', model: 'mistral-medium-3-5', version: '1', capacity: 50 }
]

@description('Capacity overrides per deployment name, in thousands of tokens per minute. main.bicep passes the capacity tier deploy-lab.ps1 chose.')
param capacities object = {}

resource account 'Microsoft.CognitiveServices/accounts@2025-06-01' = {
  name: 'aif-${suffix}'
  location: location
  tags: tags
  kind: 'AIServices'
  sku: { name: 'S0' }
  identity: { type: 'SystemAssigned' }
  properties: {
    customSubDomainName: 'aif-${suffix}'
    allowProjectManagement: true
    disableLocalAuth: true
    publicNetworkAccess: 'Enabled'
  }
}

resource project 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' = {
  parent: account
  name: 'caldova'
  location: location
  identity: { type: 'SystemAssigned' }
  properties: {
    displayName: 'Caldova Pharmaceuticals'
  }
}

@batchSize(1)
resource modelDeployments 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = [for d in deployments: {
  parent: account
  name: d.name
  sku: { name: 'GlobalStandard', capacity: capacities[?d.name] ?? d.capacity }
  properties: {
    model: { format: d.format, name: d.model, version: d.version }
    versionUpgradeOption: 'NoAutoUpgrade'
  }
  dependsOn: [ project ]
}]

var foundryUser = '53ca6127-db72-4b80-b1b0-d745d6d5456d'

resource userFoundry 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for id in userObjectIds: {
  name: guid(account.id, id, foundryUser)
  scope: account
  properties: {
    principalId: id
    principalType: 'User'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', foundryUser)
  }
}]

output accountName string = account.name
output accountId string = account.id
output projectName string = project.name
output projectEndpoint string = 'https://${account.properties.customSubDomainName}.services.ai.azure.com/api/projects/${project.name}'
output endpoint string = 'https://${account.properties.customSubDomainName}.services.ai.azure.com'
