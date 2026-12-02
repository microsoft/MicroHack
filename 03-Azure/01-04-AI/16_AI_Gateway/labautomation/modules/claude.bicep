// Optional Claude deployments on the same Foundry account. Deployed separately from main.bicep because Claude is bought
// through Azure Marketplace, which internal and sandbox subscriptions cannot do. The hack works without it.

param accountName string
@description('Claude deployments. Capacity is thousands of tokens per minute per lab.')
param deployments array = [
  { name: 'claude-haiku-5-5', version: '2', capacity: 30 }
  { name: 'claude-sonnet-5-5', version: '2', capacity: 50 }
]

@description('Attestation that accepts the Anthropic Azure Marketplace terms: legal name of the organization that owns the subscription.')
param organizationName string
@description('Two-letter country code of that organization.')
param countryCode string
@description('Industry, lowercase: technology, finance, healthcare, education, retail, manufacturing, government, media or other.')
param industry string

resource account 'Microsoft.CognitiveServices/accounts@2025-12-01' existing = {
  name: accountName
}

@batchSize(1)
resource claude 'Microsoft.CognitiveServices/accounts/deployments@2025-12-01' = [for d in deployments: {
  parent: account
  name: d.name
  sku: { name: 'GlobalStandard', capacity: d.capacity }
  properties: {
    model: { format: 'Anthropic', name: d.name, version: d.version }
    versionUpgradeOption: 'NoAutoUpgrade'
    // Accepted by the resource provider but missing from the Bicep type definitions.
    #disable-next-line BCP037
    modelProviderData: {
      organizationName: organizationName
      countryCode: countryCode
      industry: industry
    }
  }
}]

output names array = [for d in deployments: d.name]
