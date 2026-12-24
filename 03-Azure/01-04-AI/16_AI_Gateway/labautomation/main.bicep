// Per-participant lab for the AI Gateway MicroHack: Foundry models plus the Caldova Ops backend.
// Participants create the AI Gateway themselves on Day 1, so it is not deployed here.

@minLength(6)
param suffix string
@description('Microsoft Entra object IDs of everyone in the lab (all hackers of the team), who receive data-plane access.')
param userObjectIds array
param location string = resourceGroup().location
@description('Raw GitHub folder with the Caldova Ops service code (src/services).')
param sourceBaseUrl string
// Model capacities in thousands of tokens per minute. deploy-lab.ps1 picks one of its fixed capacity tiers per region.
// The tiny deployment for the failover challenge keeps its default in modules/foundry.bicep.
@minValue(1)
param gpt5MiniCapacity int = 100
@minValue(1)
param gpt54MiniCapacity int = 50
@minValue(1)
param gpt61SolCapacity int = 50
@minValue(1)
param embeddingCapacity int = 50
@minValue(1)
param mistralCapacity int = 50

var tags = { hack: 'ai-gateway', SecurityControl: 'Ignore' }
var modelCapacities = {
  'gpt-5-mini': gpt5MiniCapacity
  'gpt-5.4-mini': gpt54MiniCapacity
  'gpt-6.1-sol': gpt61SolCapacity
  'text-embedding-3-small': embeddingCapacity
  'mistral-medium-3-5': mistralCapacity
}

module foundry 'modules/foundry.bicep' = {
  name: 'foundry'
  params: {
    suffix: suffix
    location: location
    userObjectIds: userObjectIds
    capacities: modelCapacities
    tags: tags
  }
}

module monitoring 'modules/monitoring.bicep' = {
  name: 'monitoring'
  params: {
    suffix: suffix
    location: location
    tags: tags
  }
}

module caldova 'modules/caldova-ops.bicep' = {
  name: 'caldova'
  params: {
    suffix: suffix
    location: location
    sourceBaseUrl: sourceBaseUrl
    workspaceName: monitoring.outputs.workspaceName
    tags: tags
  }
}

output foundryAccountName string = foundry.outputs.accountName
output foundryAccountId string = foundry.outputs.accountId
output foundryEndpoint string = foundry.outputs.endpoint
output projectEndpoint string = foundry.outputs.projectEndpoint
output caldovaOpsUrl string = caldova.outputs.url
output appInsightsName string = monitoring.outputs.appInsightsName
