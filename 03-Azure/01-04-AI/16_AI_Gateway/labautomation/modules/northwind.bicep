// Northwind Expeditions backend: one Container App serving the booking REST API (OpenAPI) and the
// northwind-ops MCP server. No image build: a stock Microsoft Python image downloads the code from GitHub at start.
// One replica only, because the demo data lives in memory.

@minLength(6)
param suffix string
param location string = resourceGroup().location
param sourceBaseUrl string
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

resource env 'Microsoft.App/managedEnvironments@2024-03-01' = {
  name: 'cae-${suffix}'
  location: location
  tags: tags
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: law.properties.customerId
        sharedKey: law.listKeys().primarySharedKey
      }
    }
  }
}

var bootstrap = 'python3 -c "import os,ssl,urllib.request as u; from pip._vendor import certifi; open(\'/tmp/start.sh\',\'wb\').write(u.urlopen(os.environ[\'SOURCE_BASE_URL\'].rstrip(\'/\')+\'/start.sh\', context=ssl.create_default_context(cafile=certifi.where())).read())" && sh /tmp/start.sh'

var appName = 'northwind-${take(suffix, 8)}'

resource app 'Microsoft.App/containerApps@2024-03-01' = {
  name: appName
  location: location
  tags: tags
  properties: {
    managedEnvironmentId: env.id
    configuration: {
      ingress: {
        external: true
        targetPort: 8000
        transport: 'auto'
      }
    }
    template: {
      containers: [
        {
          name: 'northwind'
          image: 'mcr.microsoft.com/azurelinux/base/python:3.12'
          command: [ 'sh', '-c', bootstrap ]
          env: [
            { name: 'SOURCE_BASE_URL', value: sourceBaseUrl }
            // Absolute server URL in the OpenAPI document, which the gateway's OpenAPI import needs.
            { name: 'PUBLIC_BASE_URL', value: 'https://${appName}.${env.properties.defaultDomain}' }
          ]
          resources: { cpu: json('0.5'), memory: '1Gi' }
          probes: [
            {
              type: 'Startup'
              httpGet: { path: '/healthz', port: 8000 }
              initialDelaySeconds: 10
              periodSeconds: 10
              failureThreshold: 30
            }
            {
              type: 'Liveness'
              httpGet: { path: '/healthz', port: 8000 }
              periodSeconds: 30
            }
          ]
        }
      ]
      scale: { minReplicas: 1, maxReplicas: 1 }
    }
  }
}

output url string = 'https://${app.properties.configuration.ingress.fqdn}'
output workspaceName string = law.name
