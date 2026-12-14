// Per-participant lab for the AI Gateway MicroHack: Foundry models plus the Caldova Ops backend.
// Participants create the AI Gateway themselves on Day 1, so it is not deployed here.

@minLength(6)
param suffix string
param userObjectId string
param location string = resourceGroup().location
@description('Raw GitHub folder with the Caldova Ops service code (src/services).')
param sourceBaseUrl string
@description('Capacity per deployment name, in thousands of tokens per minute, sized by deploy-lab.ps1 from free quota. Missing names keep the defaults in modules/foundry.bicep.')
param modelCapacities object = {}

var tags = { hack: 'ai-gateway', SecurityControl: 'Ignore' }

module foundry 'modules/foundry.bicep' = {
  name: 'foundry'
  params: {
    suffix: suffix
    location: location
    userObjectId: userObjectId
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
