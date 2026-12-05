// Log Analytics and Application Insights with OTLP ingestion, for the gateway's telemetry in challenge 7.
// OTLP ingestion makes Azure Monitor create a Data Collection Rule in a managed resource group outside the lab's
// resource group. deploy-lab.ps1 gives the participant rights on that rule, so the portal's telemetry wizard can
// grant the gateway's identity Monitoring Metrics Publisher on it.

@minLength(6)
param suffix string
param location string = resourceGroup().location
param tags object = {}

resource law 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-${suffix}'
  location: location
  tags: tags
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 30
  }
}

resource appi 'Microsoft.Insights/components@2020-02-02' = {
  name: 'appi-${suffix}'
  location: location
  tags: tags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: law.id
    // Turns on OTLP ingestion: the component gets OTLP endpoints and a managed Data Collection Rule.
    #disable-next-line BCP037
    AzureMonitorWorkspaceIngestionMode: 'Enabled'
  }
}

output workspaceName string = law.name
output appInsightsName string = appi.name
