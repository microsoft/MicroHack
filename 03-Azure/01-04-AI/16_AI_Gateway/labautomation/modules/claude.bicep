// Claude deployments on the same Foundry account. Deployed separately from main.bicep because Claude needs
// Azure Marketplace terms that some subscriptions block; the lab still works without it (Day 2 then uses GPT only).

param accountName string
@description('Claude deployments. Capacity is thousands of tokens per minute per lab.')
param deployments array = [
  { name: 'claude-haiku-5-5', version: '2', capacity: 30 }
  { name: 'claude-sonnet-5-5', version: '2', capacity: 50 }
]

resource account 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = {
  name: accountName
}

@batchSize(1)
resource claude 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = [for d in deployments: {
  parent: account
  name: d.name
  sku: { name: 'GlobalStandard', capacity: d.capacity }
  properties: {
    model: { format: 'Anthropic', name: d.name, version: d.version }
    versionUpgradeOption: 'NoAutoUpgrade'
  }
}]

output names array = [for d in deployments: d.name]
