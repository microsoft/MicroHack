// ==========================================================================
// Citadel Agentic Governance Hub — resource-group scoped deployment
// Adapted from: https://github.com/mohamedsaif/ai-hub-gateway-solution-accelerator
//
// Deploys Hub + Spoke resources into a single pre-created resource group.
// Entry point: labautomation/deploy-lab.ps1 (MicroHack platform entry point).
// ==========================================================================

targetScope = 'resourceGroup'

@minLength(1)
@description('Azure region for all resources. Validated for Foundry model availability.')
param location string

@minLength(1)
@description('Deterministic suffix for resource naming (DNS-safe, lowercase).')
param resourceToken string

@maxLength(6)
@description('''Extra suffix appended to the two Azure AI Foundry account names only.
An `AIServices` account with `allowProjectManagement` is backed by a hidden AML
(`AmlRp`) workspace. Deleting the account soft-deletes that workspace for ~14 days,
and purging the Cognitive Services account does NOT purge it -- Azure exposes no API
to list or purge it at all. The account name is therefore unusable for two weeks after
any delete: recreating it always lands in `provisioningState: Failed` with
"Soft-deleted workspace exists. Please purge or recover it.".
Because `resourceToken` is derived from subscription id + resource group name and the
platform reuses both, every re-run of an event would otherwise be guaranteed to fail.
`labautomation/deploy-lab.ps1` supplies a fresh suffix whenever the previous account is
not healthy, and reuses the existing one when it is. Foundry accounts are the only
resources affected: Key Vault and APIM purge correctly and keep their stable names.''')
param foundryNameSuffix string = ''

// Participant RBAC is applied by labautomation/deploy-lab.ps1 AFTER this deployment,
// so that EVERY id in $AllowedEntraUserIds is granted the roles (a template can only
// conveniently grant the first one) and so that hub AND spoke resources are both
// covered. This template therefore takes no principalId: it exports the resource ids
// the script needs as RBAC scopes (see the *_RESOURCE_ID outputs at the bottom).

@description('Tags to apply to all resources.')
param tags object = {}

@minValue(1)
@maxValue(500)
@description('''TPM capacity (thousands of tokens/min) for each chat + embedding model
deployment. Sized so that a full subscription of labs fits inside the default
Cognitive Services GlobalStandard quota: the platform packs `labsPerSubscription`
(8) labs into one subscription and region, so the per-region cost of this lab is
`modelCapacity x 5 x 8`. At the default of 20 that is 800 of the typical 1000-unit
per-model quota, leaving headroom for other labs sharing the subscription. Raise it
only after confirming quota with `az cognitiveservices usage list -l <region>`.
The spoke account adds one gpt-4.1 deployment of 10 per lab (challenge 8).''')
param modelCapacity int = 20

// ===== Hub Resource Naming =====
var hubFoundryAccountName = 'aif-hub-${resourceToken}${foundryNameSuffix}'
var hubFoundryProjectName = 'citadel-hub-project'
var apimName = 'apim-citadel-${resourceToken}'
var cosmosAccountName = 'cos-citadel-${resourceToken}'
var eventHubNamespace = 'evh-citadel-${resourceToken}'
var eventHubName = 'usage-events'
var piiEventHubName = 'pii-usage-events'
var keyVaultName = 'kv-hub-${resourceToken}'
var laName = 'law-citadel-${resourceToken}'
var aiName = 'appi-citadel-${resourceToken}'
var storageAccountName = 'stcitadel${replace(resourceToken, '-', '')}'
var logicAppName = 'la-usage-ingestion-${resourceToken}'
var apimMIName = 'mi-apim-${resourceToken}'
var logicAppMIName = 'mi-logicapp-${resourceToken}'

// ===== Spoke Resource Naming =====
var spokeFoundryAccountName = 'aif-spoke-${resourceToken}${foundryNameSuffix}'
var spokeFoundryProjectName = 'citadel-agents-project'
var spokeLaName = 'law-spoke-${resourceToken}'
var spokeAiName = 'appi-spoke-${resourceToken}'
var spokeKeyVaultName = 'kv-spoke-${resourceToken}'
var spokeAcrName = 'acrcitadel${replace(resourceToken, '-', '')}'

// ===== Computed Values =====
var cosmosApi = '2024-11-15'
var aiServicesApi = '2025-04-01-preview'
var cosmosDatabaseName = 'ai-usage-db'
var cosmosContainers = [
  { name: 'usage-events', partitionKey: '/eventId' }
  { name: 'contracts', partitionKey: '/contractId' }
  { name: 'models', partitionKey: '/modelId' }
  { name: 'config', partitionKey: '/configId' }
]

// ===== Managed Identities =====
resource apimMI 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: apimMIName
  location: location
  tags: tags
}

resource logicAppMI 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: logicAppMIName
  location: location
  tags: tags
}

// ===== Hub: Observability (Log Analytics + Application Insights) =====
resource laHub 'Microsoft.OperationalInsights/workspaces@2022-10-01' = {
  name: laName
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
  }
}

resource aiHub 'Microsoft.Insights/components@2020-02-02' = {
  name: aiName
  location: location
  tags: tags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: laHub.id
  }
}

// ===== Hub: Key Vault =====
resource kvHub 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: keyVaultName
  location: location
  tags: tags
  properties: {
    tenantId: subscription().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
    publicNetworkAccess: 'Enabled'
  }
}

// ===== Hub: Azure AI Foundry Account (AIServices) =====
resource hubFoundryAccount 'Microsoft.CognitiveServices/accounts@2025-04-01-preview' = {
  name: hubFoundryAccountName
  location: location
  kind: 'AIServices'
  tags: tags
  sku: {
    name: 'S0'
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    customSubDomainName: hubFoundryAccountName
    publicNetworkAccess: 'Enabled'
    allowProjectManagement: true
  }
}

// ===== Hub: Foundry Project =====
resource hubFoundryProject 'Microsoft.CognitiveServices/accounts/projects@2025-04-01-preview' = {
  parent: hubFoundryAccount
  name: hubFoundryProjectName
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    description: 'Citadel Agentic Governance Hub - Primary project for governance demonstrations'
  }
}

// ===== Hub: Cosmos DB Account (NoSQL, serverless, keyless) =====
resource cosmosAccount 'Microsoft.DocumentDB/databaseAccounts@2024-11-15' = {
  name: cosmosAccountName
  location: location
  tags: tags
  kind: 'GlobalDocumentDB'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    databaseAccountOfferType: 'Standard'
    disableLocalAuth: true
    publicNetworkAccess: 'Enabled'
    capabilities: [
      {
        name: 'EnableServerless'
      }
    ]
    locations: [
      {
        locationName: location
        failoverPriority: 0
      }
    ]
  }
}

// ===== Hub: Cosmos DB Database =====
resource cosmosDb 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases@2024-11-15' = {
  parent: cosmosAccount
  name: cosmosDatabaseName
  properties: {
    resource: {
      id: cosmosDatabaseName
    }
  }
}

// ===== Hub: Cosmos DB Containers (expanded with AI Governance containers) =====
var cosmosContainersPhase4 = concat(cosmosContainers, [
  { name: 'ai-usage-container', partitionKey: '/productName' }
  { name: 'pii-usage-container', partitionKey: '/type' }
  { name: 'llm-usage-container', partitionKey: '/productName' }
])

resource cosmosContainers_resource 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers@2024-11-15' = [for container in cosmosContainersPhase4: {
  parent: cosmosDb
  name: container.name
  properties: {
    resource: {
      id: container.name
      partitionKey: {
        paths: [
          container.partitionKey
        ]
        kind: 'Hash'
      }
    }
  }
}]

// ==========================================================================
// PHASE 4: CITADEL AI GOVERNANCE HUB
// Model Deployments, APIM Infrastructure, Policies, Products, Subscriptions
// ==========================================================================

// ===== Phase 4: Model Configuration =====
// 7 models deployed to hub Foundry for Notebooks 1-6
var aiFoundryModels = [
  {
    name: 'gpt-4.1'
    publisher: 'OpenAI'
    version: '2025-04-14'
    sku: 'GlobalStandard'
    capacity: modelCapacity
    retirementDate: '2027-04-14'
  }
  {
    name: 'gpt-5.4-mini'
    publisher: 'OpenAI'
    version: '2026-03-17'
    sku: 'GlobalStandard'
    capacity: modelCapacity
    retirementDate: '2027-09-21'
  }
  {
    name: 'gpt-5.2'
    publisher: 'OpenAI'
    version: '2025-12-11'
    sku: 'GlobalStandard'
    capacity: modelCapacity
    retirementDate: '2027-06-08'
  }
  {
    name: 'text-embedding-3-large'
    publisher: 'OpenAI'
    version: '1'
    sku: 'GlobalStandard'
    capacity: modelCapacity
    retirementDate: '2028-02-09'
  }
  {
    name: 'Mistral-Large-3'
    publisher: 'Mistral AI'
    version: '1'
    sku: 'GlobalStandard'
    capacity: modelCapacity
    retirementDate: '2099-12-31'
  }
  {
    name: 'Phi-4'
    publisher: 'Microsoft'
    version: '7'
    sku: 'GlobalStandard'
    capacity: 1
    retirementDate: '2099-12-31'
  }
]

// ===== Phase 4: LLM Backend Config (consumed by Notebook 1 / Notebook 8) =====
// Shape must match the llmBackendConfig contract documented in
// challenges/bicep/infra/llm-backend-onboarding/main.bicep (lines 30-68).
// Notebook 1 requires backendId / backendType / endpoint / supportedModels[].
var llmSupportedModels = [for model in aiFoundryModels: {
  name: model.name
  sku: model.sku
  capacity: model.capacity
  modelFormat: model.publisher
  modelVersion: model.version
  retirementDate: model.retirementDate
}]

var llmBackendConfig = [
  {
    backendId: hubFoundryAccountName
    backendType: 'ai-foundry'
    endpoint: 'https://${hubFoundryAccountName}.openai.azure.com'
    authScheme: 'managedIdentity'
    authType: 'managed-identity'
    priority: 1
    weight: 100
    supportedModels: llmSupportedModels
  }
]

// ===== Phase 4: Model Deployments to Hub Foundry Account =====
// Each model deployed to support Notebooks 1-6
// @batchSize(1) serializes deployments to avoid Cognitive Services account conflicts
// Azure allows one write at a time on a Cognitive Services account (RequestConflict otherwise),
// so account writes are chained: project -> App Insights connection -> model deployments.
@batchSize(1)
resource hubFoundryModelDeployments 'Microsoft.CognitiveServices/accounts/deployments@2025-04-01-preview' = [for (model, index) in aiFoundryModels: {
  parent: hubFoundryAccount
  dependsOn: [
    hubFoundryProject
    hubFoundryAppInsightsConnection
  ]
  name: replace(model.name, '.', '-')
  sku: {
    name: model.sku
    capacity: model.capacity
  }
  properties: {
    model: {
      format: model.publisher
      name: model.name
      version: model.version
    }
  }
}]

// ===== Phase 4: APIM Named Values (Backend Authentication) =====
// Managed identity client ID for hub Foundry backend authentication
resource apimNamedValueUamiClientId 'Microsoft.ApiManagement/service/namedValues@2023-09-01-preview' = {
  parent: apim
  name: 'uami-client-id'
  properties: {
    displayName: 'uami-client-id'
    value: apimMI.properties.clientId
    secret: false
  }
}

// Endpoint the PII policy fragments call for Language/PII detection. The hub
// AIServices account exposes the Language PII API on its cognitiveservices host
// (note: not the openai.azure.com host used for inference).
resource namedValuePiiServiceUrl 'Microsoft.ApiManagement/service/namedValues@2023-09-01-preview' = {
  parent: apim
  name: 'piiserviceurl'
  properties: {
    displayName: 'piiServiceUrl'
    value: 'https://${hubFoundryAccountName}.cognitiveservices.azure.com'
    secret: false
  }
}

// ===== Phase 4: APIM Backends =====
// Hub Foundry backend with managed identity
resource apimBackendHubFoundry 'Microsoft.ApiManagement/service/backends@2023-09-01-preview' = {
  parent: apim
  name: 'backend-hub-foundry'
  properties: {
    title: 'Hub Foundry Backend'
    description: 'Hub Foundry AI Services backend for model inference via managed identity'
    url: 'https://${hubFoundryAccountName}.openai.azure.com'
    protocol: 'http'
    circuitBreaker: {
      rules: [
        {
          name: 'serverErrorRule'
          tripDuration: 'PT1M'
          failureCondition: {
            count: 5
            interval: 'PT1M'
            statusCodeRanges: [
              { min: 500, max: 599 }
            ]
          }
        }
      ]
    }
  }
}

// RBAC: allow the APIM managed identity to call the hub Foundry account (Cognitive Services OpenAI User)
resource roleAssignmentApimMiOpenAiUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(hubFoundryAccount.id, apimMI.id, 'CognitiveServicesOpenAIUser')
  scope: hubFoundryAccount
  properties: {
    principalId: apimMI.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd')
  }
}

// RBAC: the PII fragments call the Language service on the same account, which is
// gated by Cognitive Services User rather than the OpenAI-specific role above.
resource roleAssignmentApimMiCognitiveServicesUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(hubFoundryAccount.id, apimMI.id, 'CognitiveServicesUser')
  scope: hubFoundryAccount
  properties: {
    principalId: apimMI.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'a97b65f3-24c7-4388-baec-2e87135dc908')
  }
}

// RBAC: the Event Hub logger below authenticates as the APIM managed identity.
resource roleAssignmentApimMiEventHubSender 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(eventHubNamespace_resource.id, apimMI.id, 'AzureEventHubsDataSender')
  scope: eventHubNamespace_resource
  properties: {
    principalId: apimMI.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '2b629674-e913-4c01-ae53-ef4638d8f975')
  }
}

// RBAC: challenge 8 publishes the spoke's A2A agent through APIM, which calls the agent
// with this identity. Without Foundry Agent Consumer the agent endpoint answers 404 Agent Not Found.
resource roleAssignmentApimMiSpokeAgentConsumer 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(spokeFoundryAccount.id, apimMI.id, 'FoundryAgentConsumer')
  scope: spokeFoundryAccount
  properties: {
    principalId: apimMI.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'eed3b665-ab3a-47b6-8f48-c9382fb1dad6')
  }
}

// ===== Phase 4: APIM Policy Fragments =====
// The routing fragments (set-backend-pools, set-backend-authorization,
// set-target-backend-pool, set-llm-requested-model, set-llm-usage,
// validate-model-access, get-available-models, metadata-config,
// responses-id-*) are generated from llmBackendConfig by the same modules
// notebook 1 runs, so the hub matches a full Citadel deployment from the start
// and notebook 1 simply updates them in place.
module llmBackends '../../challenges/bicep/infra/llm-backend-onboarding/modules/llm-backends.bicep' = {
  name: 'llm-backends-${resourceToken}'
  params: {
    apimServiceName: apim.name
    managedIdentityClientId: apimMI.properties.clientId
    llmBackendConfig: llmBackendConfig
    configureCircuitBreaker: true
  }
}

module llmBackendPools '../../challenges/bicep/infra/llm-backend-onboarding/modules/llm-backend-pools.bicep' = {
  name: 'llm-backend-pools-${resourceToken}'
  params: {
    apimServiceName: apim.name
    backendDetails: llmBackends.outputs.backendDetails
  }
}

module llmPolicyFragments '../../challenges/bicep/infra/llm-backend-onboarding/modules/llm-policy-fragments.bicep' = {
  name: 'llm-policy-fragments-${resourceToken}'
  params: {
    apimServiceName: apim.name
    policyFragmentConfig: llmBackendPools.outputs.policyFragmentConfig
    managedIdentityClientId: apimMI.properties.clientId
    llmBackendConfig: llmBackendConfig
  }
  dependsOn: [
    apimNamedValueUamiClientId
  ]
}

// ===== Phase 4: PII policy fragments (challenge 5) =====
// These are the real fragments from the workshop, not placeholders. Challenge 5
// deploys access contracts whose product policy includes all three by id, so if
// they are absent the contract deployment fails outright with
// "Policy fragment with id 'pii-anonymization' could not be found".
// They are loaded from the workshop sources so the two copies cannot drift.
resource policyFragmentPiiAnonymization 'Microsoft.ApiManagement/service/policyFragments@2023-09-01-preview' = {
  parent: apim
  name: 'pii-anonymization'
  properties: {
    format: 'rawxml'
    description: 'Detects PII with the Language service and masks it before the request reaches the model'
    value: loadTextContent('../../challenges/bicep/infra/modules/apim/policies/frag-pii-anonymization.xml')
  }
  dependsOn: [
    namedValuePiiServiceUrl
  ]
}

resource policyFragmentPiiDeanonymization 'Microsoft.ApiManagement/service/policyFragments@2023-09-01-preview' = {
  parent: apim
  name: 'pii-deanonymization'
  properties: {
    format: 'rawxml'
    description: 'Restores the original PII values in the response returned to the caller'
    value: loadTextContent('../../challenges/bicep/infra/modules/apim/policies/frag-pii-deanonymization.xml')
  }
}

resource policyFragmentPiiStateSaving 'Microsoft.ApiManagement/service/policyFragments@2023-09-01-preview' = {
  parent: apim
  name: 'pii-state-saving'
  properties: {
    format: 'rawxml'
    description: 'Emits PII handling events to Event Hub for audit'
    value: loadTextContent('../../challenges/bicep/infra/modules/apim/policies/frag-pii-state-saving.xml')
  }
  // The fragment uses log-to-eventhub with this logger id. Without the logger,
  // APIM accepts the PUT and then discards the fragment, leaving no error behind.
  dependsOn: [
    apimLoggerPiiUsageEventHub
  ]
}

// ===== Phase 4: APIM API - Universal LLM API =====
// Universal endpoint for all LLM backends (/models/*)
resource apiUniversalLlm 'Microsoft.ApiManagement/service/apis@2023-09-01-preview' = {
  parent: apim
  name: 'universal-llm-api'
  properties: {
    displayName: 'Universal LLM API'
    description: 'Gateway for Azure OpenAI and AI Foundry models - supports GPT, embedding, and other inference types'
    path: 'models'
    protocols: [
      'https'
    ]
    subscriptionRequired: true
    subscriptionKeyParameterNames: {
      header: 'api-key'
      query: 'api-key'
    }
  }
}

// Universal LLM API: Operation - GET /models/models (list available models)
resource apiUniversalLlmOpGetModels 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiUniversalLlm
  name: 'get-models'
  properties: {
    displayName: 'List Available Models'
    method: 'GET'
    urlTemplate: '/models'
    description: 'Returns list of available model deployments'
  }
}

// Universal LLM API: Operation policy - GET /models/models
// Delegates to the get-available-models fragment rather than hardcoding the list,
// so the response honours each access contract's allowedModels and stays correct
// once challenge 1 regenerates it from real deployments.
// Shape is the OpenAI list form { "object": "list", "data": [...] } that the
// notebooks parse; a bare array causes discovery to silently find zero models.
resource apiUniversalLlmOpGetModelsPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiUniversalLlmOpGetModels
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: loadTextContent('policies/op-universal-llm-get-models.xml')
  }
  dependsOn: [
    llmPolicyFragments
  ]
}

// Universal LLM API: Operation - POST /models/chat/completions
resource apiUniversalLlmOpChatCompletions 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiUniversalLlm
  name: 'post-chat-completions'
  properties: {
    displayName: 'Create Chat Completion'
    method: 'POST'
    urlTemplate: '/chat/completions'
    description: 'Generate chat completions using requested model'
  }
}

// Model-routing policy: read the requested "model" from the request body, validate it
// against the chat-capable models deployed to backend-hub-foundry, then route to that
// model's own deployment. Auth via APIM managed identity. No access-contract/token-limit/
// PII fragments are referenced here - those remain disabled.
resource apiUniversalLlmOpChatCompletionsPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiUniversalLlmOpChatCompletions
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><authentication-managed-identity resource="https://cognitiveservices.azure.com" client-id="{{uami-client-id}}" output-token-variable-name="msi-access-token" ignore-error="false"/><set-header name="Authorization" exists-action="override"><value>@("Bearer " + (string)context.Variables["msi-access-token"])</value></set-header><set-variable name="requestedModel" value="@{var body = context.Request.Body?.As&lt;JObject&gt;(preserveContent: true); string m = body != null ? (string)body[&quot;model&quot;] : null; return string.IsNullOrEmpty(m) ? &quot;gpt-4.1&quot; : m;}"/><choose><when condition="@{string[] allowed = new string[] {&quot;gpt-4.1&quot;,&quot;gpt-5.4-mini&quot;,&quot;gpt-5.2&quot;,&quot;Mistral-Large-3&quot;,&quot;Phi-4&quot;}; string requested = (string)context.Variables[&quot;requestedModel&quot;]; return !allowed.Contains(requested);}"><return-response><set-status code="400" reason="Bad Request"/><set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>@{return new JObject(new JProperty("error","unsupported model requested for chat completions"),new JProperty("requestedModel",(string)context.Variables["requestedModel"])).ToString();}</set-body></return-response></when></choose><set-variable name="deploymentName" value="@(((string)context.Variables[&quot;requestedModel&quot;]).Replace(&quot;.&quot;, &quot;-&quot;))"/><set-backend-service backend-id="backend-hub-foundry"/><rewrite-uri template="@(&quot;/openai/deployments/&quot; + (string)context.Variables[&quot;deploymentName&quot;] + &quot;/chat/completions?api-version=2024-10-21&quot;)"/></inbound><backend><base/></backend><outbound><base/></outbound><on-error><base/></on-error></policies>'
  }
  dependsOn: [
    apimNamedValueUamiClientId
    apimBackendHubFoundry
  ]
}

// Universal LLM API: Operation - POST /models/embeddings
resource apiUniversalLlmOpEmbeddings 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiUniversalLlm
  name: 'post-embeddings'
  properties: {
    displayName: 'Create Embeddings'
    method: 'POST'
    urlTemplate: '/embeddings'
    description: 'Generate embeddings using text-embedding-3-large'
  }
}

// Embeddings policy: same shape as chat-completions, but only one embedding model is
// deployed (text-embedding-3-large), so routing is a straight validate-then-route.
resource apiUniversalLlmOpEmbeddingsPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiUniversalLlmOpEmbeddings
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><authentication-managed-identity resource="https://cognitiveservices.azure.com" client-id="{{uami-client-id}}" output-token-variable-name="msi-access-token" ignore-error="false"/><set-header name="Authorization" exists-action="override"><value>@("Bearer " + (string)context.Variables["msi-access-token"])</value></set-header><set-variable name="requestedModel" value="@{var body = context.Request.Body?.As&lt;JObject&gt;(preserveContent: true); string m = body != null ? (string)body[&quot;model&quot;] : null; return string.IsNullOrEmpty(m) ? &quot;text-embedding-3-large&quot; : m;}"/><choose><when condition="@{return (string)context.Variables[&quot;requestedModel&quot;] != &quot;text-embedding-3-large&quot;;}"><return-response><set-status code="400" reason="Bad Request"/><set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>@{return new JObject(new JProperty("error","unsupported model requested for embeddings"),new JProperty("requestedModel",(string)context.Variables["requestedModel"])).ToString();}</set-body></return-response></when></choose><set-backend-service backend-id="backend-hub-foundry"/><rewrite-uri template="/openai/deployments/text-embedding-3-large/embeddings?api-version=2024-10-21"/></inbound><backend><base/></backend><outbound><base/></outbound><on-error><base/></on-error></policies>'
  }
  dependsOn: [
    apimNamedValueUamiClientId
    apimBackendHubFoundry
  ]
}

// Universal LLM API: Operation - POST /models/responses (response tracking)
resource apiUniversalLlmOpPostResponses 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiUniversalLlm
  name: 'post-responses'
  properties: {
    displayName: 'Record LLM Response'
    method: 'POST'
    urlTemplate: '/responses'
    description: 'Log LLM response for audit trail'
  }
}

// Universal LLM API: Operation - GET /models/responses/{response_id}
resource apiUniversalLlmOpGetResponse 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiUniversalLlm
  name: 'get-response'
  properties: {
    displayName: 'Get Response'
    method: 'GET'
    urlTemplate: '/responses/{response_id}'
    templateParameters: [
      {
        name: 'response_id'
        required: true
        type: 'string'
        description: 'Response UUID'
      }
    ]
    description: 'Retrieve stored LLM response'
  }
}

// Universal LLM API: Operation - GET /models/responses/{response_id}/input_items
resource apiUniversalLlmOpGetResponseInputItems 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiUniversalLlm
  name: 'get-response-input-items'
  properties: {
    displayName: 'Get Response Input Items'
    method: 'GET'
    urlTemplate: '/responses/{response_id}/input_items'
    templateParameters: [
      {
        name: 'response_id'
        required: true
        type: 'string'
        description: 'Response UUID'
      }
    ]
    description: 'Retrieve input items for stored response'
  }
}


// Universal LLM API: Operation - GET /models/deployments
// Challenge 1 tests /deployments against both the Universal LLM API and the
// Azure OpenAI API, so both surfaces expose the deployment inventory.
resource apiUniversalLlmOpGetDeployments 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiUniversalLlm
  name: 'get-deployments'
  properties: {
    displayName: 'List Deployments'
    method: 'GET'
    urlTemplate: '/deployments'
    description: 'Returns available model deployments'
  }
}

resource apiUniversalLlmOpGetDeploymentsPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiUniversalLlmOpGetDeployments
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><return-response><set-status code="200" reason="OK"/><set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>{"value":[{"id":"/deployments/gpt-4.1","name":"gpt-4.1","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":20},"properties":{"model":{"name":"gpt-4.1","format":"OpenAI","version":"2025-04-14"},"deploymentName":"gpt-4-1","capabilities":{"chatCompletion":"true"},"provisioningState":"Succeeded"}},{"id":"/deployments/gpt-5.4-mini","name":"gpt-5.4-mini","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":20},"properties":{"model":{"name":"gpt-5.4-mini","format":"OpenAI","version":"2026-03-17"},"deploymentName":"gpt-5-4-mini","capabilities":{"chatCompletion":"true"},"provisioningState":"Succeeded"}},{"id":"/deployments/gpt-5.2","name":"gpt-5.2","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":20},"properties":{"model":{"name":"gpt-5.2","format":"OpenAI","version":"2025-12-11"},"deploymentName":"gpt-5-2","capabilities":{"chatCompletion":"true"},"provisioningState":"Succeeded"}},{"id":"/deployments/text-embedding-3-large","name":"text-embedding-3-large","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":20},"properties":{"model":{"name":"text-embedding-3-large","format":"OpenAI","version":"1"},"deploymentName":"text-embedding-3-large","capabilities":{"embeddings":"true"},"provisioningState":"Succeeded"}},{"id":"/deployments/Mistral-Large-3","name":"Mistral-Large-3","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":20},"properties":{"model":{"name":"Mistral-Large-3","format":"Mistral AI","version":"1"},"deploymentName":"Mistral-Large-3","capabilities":{"chatCompletion":"true"},"provisioningState":"Succeeded"}},{"id":"/deployments/Phi-4","name":"Phi-4","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":1},"properties":{"model":{"name":"Phi-4","format":"Microsoft","version":"7"},"deploymentName":"Phi-4","capabilities":{"chatCompletion":"true"},"provisioningState":"Succeeded"}}]}</set-body></return-response></inbound><backend><base/></backend><outbound><base/></outbound><on-error><base/></on-error></policies>'
  }
}

// ===== Phase 4: APIM API - Unified AI API =====
// Multi-backend routing API for OpenAI, Foundry, Gemini formats
resource apiUnifiedAi 'Microsoft.ApiManagement/service/apis@2023-09-01-preview' = {
  parent: apim
  name: 'unified-ai-api'
  properties: {
    displayName: 'Unified AI API'
    description: 'Multi-backend routing for Azure OpenAI, AI Foundry, and Gemini (Notebook 6 support)'
    path: 'unified-ai'
    protocols: [
      'https'
    ]
    subscriptionRequired: true
    subscriptionKeyParameterNames: {
      header: 'api-key'
      query: 'api-key'
    }
  }
}

// Unified AI API: Operation - GET /unified-ai/deployments
resource apiUnifiedAiOpGetDeployments 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiUnifiedAi
  name: 'get-deployments'
  properties: {
    displayName: 'List Deployments'
    method: 'GET'
    urlTemplate: '/deployments'
    description: 'Returns available deployments across backends'
  }
}

// Unified AI API: Operation - GET /unified-ai/deployments/{model_name}
resource apiUnifiedAiOpGetDeployment 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiUnifiedAi
  name: 'get-deployment'
  properties: {
    displayName: 'Get Deployment Details'
    method: 'GET'
    urlTemplate: '/deployments/{model_name}'
    templateParameters: [
      {
        name: 'model_name'
        required: true
        type: 'string'
        description: 'Model deployment name'
      }
    ]
    description: 'Get details for specific deployment'
  }
}

// Unified AI API: Operation - POST /unified-ai/openai/deployments/{model}/chat/completions
resource apiUnifiedAiOpOpenAiCompletions 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiUnifiedAi
  name: 'post-openai-chat-completions'
  properties: {
    displayName: 'OpenAI Chat Completions'
    method: 'POST'
    urlTemplate: '/openai/deployments/{model}/chat/completions'
    templateParameters: [
      {
        name: 'model'
        required: true
        type: 'string'
        description: 'Model deployment name (gpt-5.2, Mistral-Large-3, etc.)'
      }
    ]
    description: 'Create chat completions in OpenAI format'
  }
}

// Unified AI API: Operation - POST /unified-ai/models/chat/completions
resource apiUnifiedAiOpFoundryCompletions 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiUnifiedAi
  name: 'post-foundry-chat-completions'
  properties: {
    displayName: 'Foundry Inference API Chat Completions'
    method: 'POST'
    urlTemplate: '/models/chat/completions'
    description: 'Create chat completions in AI Foundry inference format'
  }
}

// Unified AI API: Operation - POST /unified-ai/v1beta/openai/chat/completions (Gemini optional)
resource apiUnifiedAiOpGeminiCompletions 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiUnifiedAi
  name: 'post-gemini-chat-completions'
  properties: {
    displayName: 'Gemini Chat Completions (Optional)'
    method: 'POST'
    urlTemplate: '/v1beta/openai/chat/completions'
    description: 'Create chat completions using Google Gemini (optional, deferred to Phase 5)'
  }
}


// ===== Phase 4: Operation policies for the remaining APIM operations =====
// Every APIM operation needs a policy; without one the operation has no backend
// and returns HTTP 500. These eight complete the surface exercised by
// challenges 1, 2 and 6.

// POST /models/responses -> Foundry Responses API
resource apiUniversalLlmOpPostResponsesPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiUniversalLlmOpPostResponses
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><set-variable name="requestedModel" value="@{var body = context.Request.Body?.As&lt;JObject&gt;(preserveContent: true); string m = body != null ? (string)body[&quot;model&quot;] : null; return string.IsNullOrEmpty(m) ? &quot;gpt-4.1&quot; : m;}"/><choose><when condition="@{ var allowed = new string[]{&quot;gpt-4.1&quot;,&quot;gpt-5.4-mini&quot;,&quot;gpt-5.2&quot;,&quot;text-embedding-3-large&quot;,&quot;Mistral-Large-3&quot;,&quot;Phi-4&quot;}; return !allowed.Contains((string)context.Variables[&quot;requestedModel&quot;]); }"><return-response><set-status code="400" reason="Bad Request"/><set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>{"error":"unsupported model requested for responses"}</set-body></return-response></when></choose><authentication-managed-identity resource="https://cognitiveservices.azure.com" client-id="{{uami-client-id}}" output-token-variable-name="msi-access-token" ignore-error="false"/><set-header name="Authorization" exists-action="override"><value>@(&quot;Bearer &quot; + (string)context.Variables[&quot;msi-access-token&quot;])</value></set-header><set-backend-service backend-id="backend-hub-foundry"/><set-body>@{var body = context.Request.Body.As&lt;JObject&gt;(preserveContent: true); string m = (string)body[&quot;model&quot;]; if (string.IsNullOrEmpty(m)) { m = &quot;gpt-4.1&quot;; } body[&quot;model&quot;] = m.Replace(&quot;.&quot;, &quot;-&quot;); return body.ToString();}</set-body><rewrite-uri template="/openai/responses?api-version=2025-03-01-preview"/></inbound><backend><base/></backend><outbound><base/></outbound><on-error><base/></on-error></policies>'
  }
}

// GET /models/responses/{response_id}
resource apiUniversalLlmOpGetResponsePolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiUniversalLlmOpGetResponse
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><authentication-managed-identity resource="https://cognitiveservices.azure.com" client-id="{{uami-client-id}}" output-token-variable-name="msi-access-token" ignore-error="false"/><set-header name="Authorization" exists-action="override"><value>@(&quot;Bearer &quot; + (string)context.Variables[&quot;msi-access-token&quot;])</value></set-header><set-backend-service backend-id="backend-hub-foundry"/><rewrite-uri template="@(&quot;/openai/responses/&quot; + context.Request.MatchedParameters[&quot;response_id&quot;] + &quot;?api-version=2025-03-01-preview&quot;)"/></inbound><backend><base/></backend><outbound><base/></outbound><on-error><base/></on-error></policies>'
  }
}

// GET /models/responses/{response_id}/input_items
resource apiUniversalLlmOpGetResponseInputItemsPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiUniversalLlmOpGetResponseInputItems
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><authentication-managed-identity resource="https://cognitiveservices.azure.com" client-id="{{uami-client-id}}" output-token-variable-name="msi-access-token" ignore-error="false"/><set-header name="Authorization" exists-action="override"><value>@(&quot;Bearer &quot; + (string)context.Variables[&quot;msi-access-token&quot;])</value></set-header><set-backend-service backend-id="backend-hub-foundry"/><rewrite-uri template="@(&quot;/openai/responses/&quot; + context.Request.MatchedParameters[&quot;response_id&quot;] + &quot;/input_items?api-version=2025-03-01-preview&quot;)"/></inbound><backend><base/></backend><outbound><base/></outbound><on-error><base/></on-error></policies>'
  }
}

// GET /unified-ai/deployments (static deployment inventory)
resource apiUnifiedAiOpGetDeploymentsPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiUnifiedAiOpGetDeployments
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><return-response><set-status code="200" reason="OK"/><set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>{"value":[{"id":"/deployments/gpt-4.1","name":"gpt-4.1","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":20},"properties":{"model":{"name":"gpt-4.1","format":"OpenAI","version":"2025-04-14"},"deploymentName":"gpt-4-1","capabilities":{"chatCompletion":"true"},"provisioningState":"Succeeded"}},{"id":"/deployments/gpt-5.4-mini","name":"gpt-5.4-mini","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":20},"properties":{"model":{"name":"gpt-5.4-mini","format":"OpenAI","version":"2026-03-17"},"deploymentName":"gpt-5-4-mini","capabilities":{"chatCompletion":"true"},"provisioningState":"Succeeded"}},{"id":"/deployments/gpt-5.2","name":"gpt-5.2","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":20},"properties":{"model":{"name":"gpt-5.2","format":"OpenAI","version":"2025-12-11"},"deploymentName":"gpt-5-2","capabilities":{"chatCompletion":"true"},"provisioningState":"Succeeded"}},{"id":"/deployments/text-embedding-3-large","name":"text-embedding-3-large","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":20},"properties":{"model":{"name":"text-embedding-3-large","format":"OpenAI","version":"1"},"deploymentName":"text-embedding-3-large","capabilities":{"embeddings":"true"},"provisioningState":"Succeeded"}},{"id":"/deployments/Mistral-Large-3","name":"Mistral-Large-3","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":20},"properties":{"model":{"name":"Mistral-Large-3","format":"Mistral AI","version":"1"},"deploymentName":"Mistral-Large-3","capabilities":{"chatCompletion":"true"},"provisioningState":"Succeeded"}},{"id":"/deployments/Phi-4","name":"Phi-4","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":1},"properties":{"model":{"name":"Phi-4","format":"Microsoft","version":"7"},"deploymentName":"Phi-4","capabilities":{"chatCompletion":"true"},"provisioningState":"Succeeded"}}]}</set-body></return-response></inbound><backend><base/></backend><outbound><base/></outbound><on-error><base/></on-error></policies>'
  }
}

// GET /unified-ai/deployments/{model_name} (404 when unknown)
resource apiUnifiedAiOpGetDeploymentPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiUnifiedAiOpGetDeployment
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><choose><when condition="@{ var n = context.Request.MatchedParameters[&quot;model_name&quot;]; var allowed = new string[]{&quot;gpt-4.1&quot;,&quot;gpt-5.4-mini&quot;,&quot;gpt-5.2&quot;,&quot;text-embedding-3-large&quot;,&quot;Mistral-Large-3&quot;,&quot;Phi-4&quot;}; return !allowed.Contains(n); }"><return-response><set-status code="404" reason="Not Found"/><set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>{"error":{"code":"DeploymentNotFound","message":"The specified deployment was not found."}}</set-body></return-response></when><otherwise><return-response><set-status code="200" reason="OK"/><set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>@{ var n = context.Request.MatchedParameters["model_name"]; string fmt = "OpenAI"; if (n == "Mistral-Large-3") { fmt = "Mistral AI"; } if (n == "Phi-4") { fmt = "Microsoft"; } var m = new JObject(); m["name"] = n; m["format"] = fmt; var o = new JObject(); o["id"] = "/deployments/" + n; o["name"] = n; o["type"] = "Microsoft.CognitiveServices/accounts/deployments"; o["properties"] = new JObject(new JProperty("model", m)); return o.ToString(); }</set-body></return-response></otherwise></choose></inbound><backend><base/></backend><outbound><base/></outbound><on-error><base/></on-error></policies>'
  }
}

// POST /unified-ai/openai/deployments/{model}/chat/completions
resource apiUnifiedAiOpOpenAiCompletionsPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiUnifiedAiOpOpenAiCompletions
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><choose><when condition="@{ var n = context.Request.MatchedParameters[&quot;model&quot;]; var allowed = new string[]{&quot;gpt-4.1&quot;,&quot;gpt-5.4-mini&quot;,&quot;gpt-5.2&quot;,&quot;text-embedding-3-large&quot;,&quot;Mistral-Large-3&quot;,&quot;Phi-4&quot;}; return !allowed.Contains(n); }"><return-response><set-status code="400" reason="Bad Request"/><set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>{"error":"unsupported model requested"}</set-body></return-response></when></choose><authentication-managed-identity resource="https://cognitiveservices.azure.com" client-id="{{uami-client-id}}" output-token-variable-name="msi-access-token" ignore-error="false"/><set-header name="Authorization" exists-action="override"><value>@(&quot;Bearer &quot; + (string)context.Variables[&quot;msi-access-token&quot;])</value></set-header><set-backend-service backend-id="backend-hub-foundry"/><rewrite-uri template="@(&quot;/openai/deployments/&quot; + context.Request.MatchedParameters[&quot;model&quot;].Replace(&quot;.&quot;,&quot;-&quot;) + &quot;/chat/completions?api-version=2024-10-21&quot;)"/></inbound><backend><base/></backend><outbound><base/><set-header name="UAIG-Backend" exists-action="override"><value>backend-hub-foundry</value></set-header><set-header name="UAIG-API-Type" exists-action="override"><value>openai</value></set-header><set-header name="UAIG-Model" exists-action="override"><value>@(context.Request.MatchedParameters[&quot;model&quot;])</value></set-header><set-header name="UAIG-Is-Streaming" exists-action="override"><value>@(context.Response.Headers.GetValueOrDefault(&quot;Content-Type&quot;,&quot;&quot;).Contains(&quot;event-stream&quot;).ToString().ToLower())</value></set-header></outbound><on-error><base/></on-error></policies>'
  }
}

// POST /unified-ai/models/chat/completions (model in body)
resource apiUnifiedAiOpFoundryCompletionsPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiUnifiedAiOpFoundryCompletions
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><set-variable name="requestedModel" value="@{var body = context.Request.Body?.As&lt;JObject&gt;(preserveContent: true); string m = body != null ? (string)body[&quot;model&quot;] : null; return string.IsNullOrEmpty(m) ? &quot;gpt-4.1&quot; : m;}"/><choose><when condition="@{ var allowed = new string[]{&quot;gpt-4.1&quot;,&quot;gpt-5.4-mini&quot;,&quot;gpt-5.2&quot;,&quot;text-embedding-3-large&quot;,&quot;Mistral-Large-3&quot;,&quot;Phi-4&quot;}; return !allowed.Contains((string)context.Variables[&quot;requestedModel&quot;]); }"><return-response><set-status code="400" reason="Bad Request"/><set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>{"error":"unsupported model requested for chat completions"}</set-body></return-response></when></choose><authentication-managed-identity resource="https://cognitiveservices.azure.com" client-id="{{uami-client-id}}" output-token-variable-name="msi-access-token" ignore-error="false"/><set-header name="Authorization" exists-action="override"><value>@(&quot;Bearer &quot; + (string)context.Variables[&quot;msi-access-token&quot;])</value></set-header><set-backend-service backend-id="backend-hub-foundry"/><rewrite-uri template="@(&quot;/openai/deployments/&quot; + ((string)context.Variables[&quot;requestedModel&quot;]).Replace(&quot;.&quot;,&quot;-&quot;) + &quot;/chat/completions?api-version=2024-10-21&quot;)"/></inbound><backend><base/></backend><outbound><base/><set-header name="UAIG-Backend" exists-action="override"><value>backend-hub-foundry</value></set-header><set-header name="UAIG-API-Type" exists-action="override"><value>foundry-inference</value></set-header><set-header name="UAIG-Model" exists-action="override"><value>@((string)context.Variables[&quot;requestedModel&quot;])</value></set-header><set-header name="UAIG-Is-Streaming" exists-action="override"><value>@(context.Response.Headers.GetValueOrDefault(&quot;Content-Type&quot;,&quot;&quot;).Contains(&quot;event-stream&quot;).ToString().ToLower())</value></set-header></outbound><on-error><base/></on-error></policies>'
  }
}

// POST /unified-ai/v1beta/openai/chat/completions (no Gemini backend in this lab)
resource apiUnifiedAiOpGeminiCompletionsPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiUnifiedAiOpGeminiCompletions
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><return-response><set-status code="501" reason="Not Implemented"/><set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>{"error":{"code":"BackendNotConfigured","message":"No Gemini backend is provisioned in this MicroHack lab. Onboard one in challenge 1 to enable this path."}}</set-body></return-response></inbound><backend><base/></backend><outbound><base/></outbound><on-error><base/></on-error></policies>'
  }
}


// ===== Unified AI API: response headers, Responses API and blocked paths (Challenge 6, tests 3, 7 and 8) =====

// API-level policy: UAIG-* debug headers on every Unified AI response
resource apiUnifiedAiPolicy 'Microsoft.ApiManagement/service/apis/policies@2023-09-01-preview' = {
  parent: apiUnifiedAi
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><set-variable name="uaigModel" value="@{ if (context.Request.MatchedParameters.ContainsKey(&quot;model&quot;)) { return context.Request.MatchedParameters[&quot;model&quot;]; } var body = context.Request.Body?.As&lt;JObject&gt;(preserveContent: true); var m = body?[&quot;model&quot;]?.ToString(); return string.IsNullOrEmpty(m) ? &quot;none&quot; : m; }"/><set-variable name="uaigProcessedPath" value="@(context.Request.OriginalUrl.Path)"/></inbound><backend><base/></backend><outbound><base/><set-header name="UAIG-Auth-Type" exists-action="override"><value>api-key</value></set-header><set-header name="UAIG-User-Id" exists-action="override"><value>@(context.User?.Id ?? context.Subscription?.Id ?? &quot;anonymous&quot;)</value></set-header><set-header name="UAIG-Subscription" exists-action="override"><value>@(context.Subscription?.Name ?? &quot;none&quot;)</value></set-header><set-header name="UAIG-Model-Id" exists-action="override"><value>@((string)context.Variables.GetValueOrDefault(&quot;uaigModel&quot;, &quot;none&quot;))</value></set-header><set-header name="UAIG-Processed-Path" exists-action="override"><value>@((string)context.Variables.GetValueOrDefault(&quot;uaigProcessedPath&quot;, &quot;&quot;))</value></set-header><set-header name="UAIG-API-Version" exists-action="override"><value>@(context.Request.OriginalUrl.Query.GetValueOrDefault(&quot;api-version&quot;, &quot;none&quot;))</value></set-header><set-header name="UAIG-Final-Path" exists-action="override"><value>@(context.Request.Url.Path)</value></set-header><set-header name="UAIG-Cache-Operation" exists-action="override"><value>cache-miss</value></set-header></outbound><on-error><base/></on-error></policies>'
  }
}

// Unified AI API: Operation - POST /unified-ai/openai/responses
resource apiUnifiedAiOpResponses 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiUnifiedAi
  name: 'post-openai-responses'
  properties: {
    displayName: 'OpenAI Responses'
    method: 'POST'
    urlTemplate: '/openai/responses'
    description: 'Create a response with the Responses API'
  }
}

resource apiUnifiedAiOpResponsesPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiUnifiedAiOpResponses
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><set-variable name="requestedModel" value="@{var body = context.Request.Body?.As&lt;JObject&gt;(preserveContent: true); string m = body != null ? (string)body[&quot;model&quot;] : null; return string.IsNullOrEmpty(m) ? &quot;gpt-4.1&quot; : m;}"/><choose><when condition="@{ var allowed = new string[]{&quot;gpt-4.1&quot;,&quot;gpt-5.4-mini&quot;,&quot;gpt-5.2&quot;,&quot;text-embedding-3-large&quot;,&quot;Mistral-Large-3&quot;,&quot;Phi-4&quot;}; return !allowed.Contains((string)context.Variables[&quot;requestedModel&quot;]); }"><return-response><set-status code="400" reason="Bad Request"/><set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>{"error":"unsupported model requested for responses"}</set-body></return-response></when></choose><authentication-managed-identity resource="https://cognitiveservices.azure.com" client-id="{{uami-client-id}}" output-token-variable-name="msi-access-token" ignore-error="false"/><set-header name="Authorization" exists-action="override"><value>@(&quot;Bearer &quot; + (string)context.Variables[&quot;msi-access-token&quot;])</value></set-header><set-backend-service backend-id="backend-hub-foundry"/><set-body>@{var body = context.Request.Body.As&lt;JObject&gt;(preserveContent: true); string m = (string)body[&quot;model&quot;]; if (string.IsNullOrEmpty(m)) { m = &quot;gpt-4.1&quot;; } body[&quot;model&quot;] = m.Replace(&quot;.&quot;, &quot;-&quot;); return body.ToString();}</set-body><rewrite-uri template="/openai/responses?api-version=2025-03-01-preview"/></inbound><backend><base/></backend><outbound><base/><set-header name="UAIG-Backend" exists-action="override"><value>backend-hub-foundry</value></set-header><set-header name="UAIG-API-Type" exists-action="override"><value>responses</value></set-header><set-header name="UAIG-Is-Streaming" exists-action="override"><value>@(context.Response.Headers.GetValueOrDefault(&quot;Content-Type&quot;,&quot;&quot;).Contains(&quot;event-stream&quot;).ToString().ToLower())</value></set-header></outbound><on-error><base/></on-error></policies>'
  }
}

// Unified AI API: catch-all operations reject any path that is not a known API pattern
resource apiUnifiedAiOpBlockedPost 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiUnifiedAi
  name: 'blocked-path-post'
  properties: {
    displayName: 'Blocked path (POST)'
    method: 'POST'
    urlTemplate: '/*'
    description: 'Returns 403 PathNotAllowed for unknown paths'
  }
}

resource apiUnifiedAiOpBlockedPostPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiUnifiedAiOpBlockedPost
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><return-response><set-status code="403" reason="Forbidden"/><set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>{"error":{"code":"PathNotAllowed","message":"The requested path is not allowed by the Unified AI API."}}</set-body></return-response></inbound><backend><base/></backend><outbound><base/></outbound><on-error><base/></on-error></policies>'
  }
}

resource apiUnifiedAiOpBlockedGet 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiUnifiedAi
  name: 'blocked-path-get'
  properties: {
    displayName: 'Blocked path (GET)'
    method: 'GET'
    urlTemplate: '/*'
    description: 'Returns 403 PathNotAllowed for unknown paths'
  }
}

resource apiUnifiedAiOpBlockedGetPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiUnifiedAiOpBlockedGet
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><return-response><set-status code="403" reason="Forbidden"/><set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>{"error":{"code":"PathNotAllowed","message":"The requested path is not allowed by the Unified AI API."}}</set-body></return-response></inbound><backend><base/></backend><outbound><base/></outbound><on-error><base/></on-error></policies>'
  }
}


// ===== Phase 4: APIM API - Azure OpenAI API =====
// Azure OpenAI compatible surface (deployment name in the URL path). Challenge 1
// discovers an API on the `openai` path to exercise the Azure OpenAI request
// format, the AzureOpenAI Python SDK and streaming; without it those cells skip.
// Products intentionally do not include this API - it is reached with the master
// subscription, leaving product membership governed by the challenge 3 contracts.
resource apiAzureOpenAi 'Microsoft.ApiManagement/service/apis@2023-09-01-preview' = {
  parent: apim
  name: 'azure-openai-api'
  properties: {
    displayName: 'Azure OpenAI API'
    description: 'Azure OpenAI compatible surface (deployment name in URL path)'
    path: 'openai'
    protocols: [
      'https'
    ]
    subscriptionRequired: true
    subscriptionKeyParameterNames: {
      header: 'api-key'
      query: 'api-key'
    }
  }
}

// Azure OpenAI API: Operation - GET /openai/deployments
resource apiAzureOpenAiOpGetDeployments 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiAzureOpenAi
  name: 'get-deployments'
  properties: {
    displayName: 'List Deployments'
    method: 'GET'
    urlTemplate: '/deployments'
    description: 'Returns available model deployments'
  }
}

resource apiAzureOpenAiOpGetDeploymentsPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiAzureOpenAiOpGetDeployments
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><return-response><set-status code="200" reason="OK"/><set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>{"value":[{"id":"/deployments/gpt-4.1","name":"gpt-4.1","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":20},"properties":{"model":{"name":"gpt-4.1","format":"OpenAI","version":"2025-04-14"},"deploymentName":"gpt-4-1","capabilities":{"chatCompletion":"true"},"provisioningState":"Succeeded"}},{"id":"/deployments/gpt-5.4-mini","name":"gpt-5.4-mini","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":20},"properties":{"model":{"name":"gpt-5.4-mini","format":"OpenAI","version":"2026-03-17"},"deploymentName":"gpt-5-4-mini","capabilities":{"chatCompletion":"true"},"provisioningState":"Succeeded"}},{"id":"/deployments/gpt-5.2","name":"gpt-5.2","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":20},"properties":{"model":{"name":"gpt-5.2","format":"OpenAI","version":"2025-12-11"},"deploymentName":"gpt-5-2","capabilities":{"chatCompletion":"true"},"provisioningState":"Succeeded"}},{"id":"/deployments/text-embedding-3-large","name":"text-embedding-3-large","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":20},"properties":{"model":{"name":"text-embedding-3-large","format":"OpenAI","version":"1"},"deploymentName":"text-embedding-3-large","capabilities":{"embeddings":"true"},"provisioningState":"Succeeded"}},{"id":"/deployments/Mistral-Large-3","name":"Mistral-Large-3","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":20},"properties":{"model":{"name":"Mistral-Large-3","format":"Mistral AI","version":"1"},"deploymentName":"Mistral-Large-3","capabilities":{"chatCompletion":"true"},"provisioningState":"Succeeded"}},{"id":"/deployments/Phi-4","name":"Phi-4","type":"Microsoft.CognitiveServices/accounts/deployments","sku":{"name":"GlobalStandard","capacity":1},"properties":{"model":{"name":"Phi-4","format":"Microsoft","version":"7"},"deploymentName":"Phi-4","capabilities":{"chatCompletion":"true"},"provisioningState":"Succeeded"}}]}</set-body></return-response></inbound><backend><base/></backend><outbound><base/></outbound><on-error><base/></on-error></policies>'
  }
}

// Azure OpenAI API: Operation - POST /openai/deployments/{model}/chat/completions
resource apiAzureOpenAiOpChatCompletions 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  parent: apiAzureOpenAi
  name: 'post-chat-completions'
  properties: {
    displayName: 'Create Chat Completion'
    method: 'POST'
    urlTemplate: '/deployments/{model}/chat/completions'
    templateParameters: [
      {
        name: 'model'
        required: true
        type: 'string'
        description: 'Deployment/model name'
      }
    ]
    description: 'Azure OpenAI style chat completions (supports streaming)'
  }
}

resource apiAzureOpenAiOpChatCompletionsPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  parent: apiAzureOpenAiOpChatCompletions
  name: 'policy'
  properties: {
    format: 'xml'
    value: '<policies><inbound><base/><choose><when condition="@{ var n = context.Request.MatchedParameters[&quot;model&quot;]; var allowed = new string[]{&quot;gpt-4.1&quot;,&quot;gpt-5.4-mini&quot;,&quot;gpt-5.2&quot;,&quot;text-embedding-3-large&quot;,&quot;Mistral-Large-3&quot;,&quot;Phi-4&quot;}; return !allowed.Contains(n); }"><return-response><set-status code="400" reason="Bad Request"/><set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header><set-body>{"error":"unsupported model requested"}</set-body></return-response></when></choose><authentication-managed-identity resource="https://cognitiveservices.azure.com" client-id="{{uami-client-id}}" output-token-variable-name="msi-access-token" ignore-error="false"/><set-header name="Authorization" exists-action="override"><value>@(&quot;Bearer &quot; + (string)context.Variables[&quot;msi-access-token&quot;])</value></set-header><set-backend-service backend-id="backend-hub-foundry"/><rewrite-uri template="@(&quot;/openai/deployments/&quot; + context.Request.MatchedParameters[&quot;model&quot;].Replace(&quot;.&quot;,&quot;-&quot;) + &quot;/chat/completions?api-version=2024-10-21&quot;)"/></inbound><backend><base/></backend><outbound><base/><set-header name="UAIG-Backend" exists-action="override"><value>backend-hub-foundry</value></set-header><set-header name="UAIG-API-Type" exists-action="override"><value>azure-openai</value></set-header><set-header name="UAIG-Model" exists-action="override"><value>@(context.Request.MatchedParameters[&quot;model&quot;])</value></set-header><set-header name="UAIG-Is-Streaming" exists-action="override"><value>@(context.Response.Headers.GetValueOrDefault(&quot;Content-Type&quot;,&quot;&quot;).Contains(&quot;event-stream&quot;).ToString().ToLower())</value></set-header></outbound><on-error><base/></on-error></policies>'
  }
}

// Access-contract products and subscriptions are intentionally NOT provisioned here:
// the challenge notebooks (citadel-access-contracts) create them.

// ===== Hub: Event Hub Namespace =====
resource eventHubNamespace_resource 'Microsoft.EventHub/namespaces@2022-10-01-preview' = {
  name: eventHubNamespace
  location: location
  tags: tags
  sku: {
    name: 'Basic'
    capacity: 1
  }
  properties: {
    minimumTlsVersion: '1.2'
    publicNetworkAccess: 'Enabled'
    kafkaEnabled: false
  }
}

// ===== Hub: Event Hub =====
resource eventHub 'Microsoft.EventHub/namespaces/eventhubs@2022-10-01-preview' = {
  parent: eventHubNamespace_resource
  name: eventHubName
  properties: {
    messageRetentionInDays: 1
    partitionCount: 1
  }
}

// Separate hub for PII audit events so each ingestion workflow reads its own stream.
resource eventHubPii 'Microsoft.EventHub/namespaces/eventhubs@2022-10-01-preview' = {
  parent: eventHubNamespace_resource
  name: piiEventHubName
  properties: {
    messageRetentionInDays: 1
    partitionCount: 1
  }
}

// ===== Hub: Storage Account for Logic App =====
resource storageAccount 'Microsoft.Storage/storageAccounts@2023-01-01' = {
  name: storageAccountName
  location: location
  // Logic App Standard needs shared-key storage access; the tag asks the subscription's security policy to skip this account.
  tags: union(tags, { SecurityControl: 'Ignore' })
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    accessTier: 'Hot'
    minimumTlsVersion: 'TLS1_2'
    publicNetworkAccess: 'Enabled'
  }
}

// ===== Hub: Usage-ingestion Logic App (Event Hub -> Cosmos DB) =====
// Workflows (labautomation/logicapp) are zip-deployed after the infra by deploy-lab.ps1.
// Logic App Standard needs shared-key storage access and a reachable storage account.
resource logicAppShare 'Microsoft.Storage/storageAccounts/fileServices/shares@2023-01-01' = {
  name: '${storageAccount.name}/default/${logicAppName}'
}

resource logicAppPlan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: 'asp-${logicAppName}'
  location: location
  tags: tags
  sku: {
    name: 'WS1'
    tier: 'WorkflowStandard'
    capacity: 1
  }
  kind: 'elastic'
}

resource logicApp 'Microsoft.Web/sites@2023-12-01' = {
  name: logicAppName
  location: location
  tags: tags
  kind: 'functionapp,workflowapp'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    serverFarmId: logicAppPlan.id
    httpsOnly: true
    siteConfig: {
      minTlsVersion: '1.2'
      ftpsState: 'Disabled'
      appSettings: [
        { name: 'FUNCTIONS_EXTENSION_VERSION', value: '~4' }
        { name: 'FUNCTIONS_WORKER_RUNTIME', value: 'node' }
        { name: 'WEBSITE_NODE_DEFAULT_VERSION', value: '~20' }
        { name: 'APP_KIND', value: 'workflowapp' }
        { name: 'AzureFunctionsJobHost__extensionBundle__id', value: 'Microsoft.Azure.Functions.ExtensionBundle.Workflows' }
        { name: 'AzureFunctionsJobHost__extensionBundle__version', value: '[1.*, 2.0.0)' }
        { name: 'AzureWebJobsStorage', value: 'DefaultEndpointsProtocol=https;AccountName=${storageAccount.name};AccountKey=${storageAccount.listKeys().keys[0].value};EndpointSuffix=${environment().suffixes.storage}' }
        { name: 'WEBSITE_CONTENTAZUREFILECONNECTIONSTRING', value: 'DefaultEndpointsProtocol=https;AccountName=${storageAccount.name};AccountKey=${storageAccount.listKeys().keys[0].value};EndpointSuffix=${environment().suffixes.storage}' }
        { name: 'WEBSITE_CONTENTSHARE', value: logicAppName }
        { name: 'APPLICATIONINSIGHTS_CONNECTION_STRING', value: aiHub.properties.ConnectionString }
        { name: 'eventHub_fullyQualifiedNamespace', value: '${eventHubNamespace}.servicebus.windows.net' }
        { name: 'eventHub_name', value: eventHubName }
        { name: 'eventHub_pii_name', value: piiEventHubName }
        { name: 'CosmosDB_accountEndpoint', value: cosmosAccount.properties.documentEndpoint }
        { name: 'CosmosDBDatabase', value: cosmosDatabaseName }
        { name: 'CosmosDBContainerUsage', value: 'ai-usage-container' }
        { name: 'CosmosDBContainerPII', value: 'pii-usage-container' }
      ]
    }
  }
  dependsOn: [
    logicAppShare
  ]
}

resource roleAssignmentsLogicAppStorage 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for roleId in [
  'b7e6dc6d-f1e8-4753-8033-0f276bb0955b' // Storage Blob Data Owner
  '974c5e8b-45b9-4653-ba55-5f855dd0fb88' // Storage Queue Data Contributor
  '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3' // Storage Table Data Contributor
]: {
  name: guid(storageAccount.id, logicApp.id, roleId)
  scope: storageAccount
  properties: {
    principalId: logicApp.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleId)
  }
}]

resource roleAssignmentLogicAppEventHubReceiver 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(eventHubNamespace_resource.id, logicApp.id, 'AzureEventHubsDataReceiver')
  scope: eventHubNamespace_resource
  properties: {
    principalId: logicApp.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'a638d3c7-ab3a-418d-83e6-5f17a39d4fde')
  }
}

// Cosmos DB Built-in Data Contributor (data-plane RBAC; the account is keyless)
resource cosmosLogicAppDataContributor 'Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments@2024-11-15' = {
  parent: cosmosAccount
  name: guid(cosmosAccount.id, logicApp.id, 'DataContributor')
  properties: {
    principalId: logicApp.identity.principalId
    roleDefinitionId: '${cosmosAccount.id}/sqlRoleDefinitions/00000000-0000-0000-0000-000000000002'
    scope: cosmosAccount.id
  }
}

// ===== Hub: API Management =====
resource apim 'Microsoft.ApiManagement/service@2023-09-01-preview' = {
  name: apimName
  location: location
  tags: tags
  sku: {
    name: 'StandardV2'
    capacity: 1
  }
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${apimMI.id}': {}
    }
  }
  properties: {
    publisherEmail: 'governance@citadel.ai'
    publisherName: 'Citadel Governance'
    virtualNetworkType: 'None'
    publicNetworkAccess: 'Enabled'
  }
}

// ===== Hub: APIM Logger (Application Insights) =====
resource apimLoggerAppInsights 'Microsoft.ApiManagement/service/loggers@2023-09-01-preview' = {
  parent: apim
  name: 'appinsights-logger'
  properties: {
    loggerType: 'applicationInsights'
    resourceId: aiHub.id
    credentials: {
      instrumentationKey: aiHub.properties.InstrumentationKey
    }
    isBuffered: true
  }
}

// Referenced by the pii-state-saving fragment. It must exist before that fragment
// is created, otherwise APIM accepts the fragment and then silently drops it.
resource apimLoggerPiiUsageEventHub 'Microsoft.ApiManagement/service/loggers@2023-09-01-preview' = {
  parent: apim
  name: 'pii-usage-eventhub-logger'
  properties: {
    loggerType: 'azureEventHub'
    description: 'PII handling audit events'
    credentials: {
      endpointAddress: '${eventHubNamespace}.servicebus.windows.net'
      identityClientId: apimMI.properties.clientId
      name: piiEventHubName
    }
    isBuffered: true
  }
  dependsOn: [
    eventHubPii
    roleAssignmentApimMiEventHubSender
  ]
}

// Referenced by the ai-usage fragment (token usage events).
resource apimLoggerUsageEventHub 'Microsoft.ApiManagement/service/loggers@2023-09-01-preview' = {
  parent: apim
  name: 'usage-eventhub-logger'
  properties: {
    loggerType: 'azureEventHub'
    description: 'LLM usage events'
    credentials: {
      endpointAddress: '${eventHubNamespace}.servicebus.windows.net'
      identityClientId: apimMI.properties.clientId
      name: eventHubName
    }
    isBuffered: true
  }
  dependsOn: [
    eventHub
    roleAssignmentApimMiEventHubSender
  ]
}

// ===== Hub: APIM observability (Application Insights + Azure Monitor) =====
resource apimLoggerAzureMonitor 'Microsoft.ApiManagement/service/loggers@2023-09-01-preview' = {
  parent: apim
  name: 'azuremonitor'
  properties: {
    loggerType: 'azureMonitor'
    isBuffered: false
    description: 'Azure Monitor logger for Log Analytics'
  }
}

resource apimDiagnosticAppInsights 'Microsoft.ApiManagement/service/diagnostics@2023-09-01-preview' = {
  parent: apim
  name: 'applicationinsights'
  properties: {
    alwaysLog: 'allErrors'
    httpCorrelationProtocol: 'W3C'
    verbosity: 'information'
    logClientIp: true
    loggerId: apimLoggerAppInsights.id
    metrics: true
    sampling: {
      samplingType: 'fixed'
      percentage: 100
    }
  }
}

resource apimDiagnosticAzureMonitor 'Microsoft.ApiManagement/service/diagnostics@2023-09-01-preview' = {
  parent: apim
  name: 'azuremonitor'
  properties: {
    alwaysLog: 'allErrors'
    verbosity: 'information'
    logClientIp: true
    loggerId: apimLoggerAzureMonitor.id
    sampling: {
      samplingType: 'fixed'
      percentage: 100
    }
  }
}

// Per-API diagnostics: Application Insights (with metrics) and Azure Monitor with
// LLM request/response logging, for every API the lab publishes.
var diagnosticApis = [
  apiUniversalLlm.name
  apiUnifiedAi.name
  apiAzureOpenAi.name
]

resource apiDiagnosticsAppInsights 'Microsoft.ApiManagement/service/apis/diagnostics@2023-09-01-preview' = [for apiName in diagnosticApis: {
  name: '${apim.name}/${apiName}/applicationinsights'
  properties: {
    alwaysLog: 'allErrors'
    httpCorrelationProtocol: 'W3C'
    verbosity: 'information'
    logClientIp: true
    loggerId: apimLoggerAppInsights.id
    metrics: true
    sampling: {
      samplingType: 'fixed'
      percentage: 100
    }
    frontend: {
      request: { body: { bytes: 0 } }
      response: { body: { bytes: 0 } }
    }
    backend: {
      request: { body: { bytes: 0 } }
      response: { body: { bytes: 0 } }
    }
  }
  dependsOn: [
    apimDiagnosticAppInsights
  ]
}]

resource apiDiagnosticsAzureMonitor 'Microsoft.ApiManagement/service/apis/diagnostics@2024-06-01-preview' = [for apiName in diagnosticApis: {
  name: '${apim.name}/${apiName}/azuremonitor'
  properties: {
    alwaysLog: 'allErrors'
    verbosity: 'information'
    logClientIp: true
    loggerId: apimLoggerAzureMonitor.id
    sampling: {
      samplingType: 'fixed'
      percentage: 100
    }
    frontend: {
      request: { body: { bytes: 0 } }
      response: { body: { bytes: 0 } }
    }
    backend: {
      request: { body: { bytes: 0 } }
      response: { body: { bytes: 0 } }
    }
    largeLanguageModel: {
      logs: 'enabled'
      requests: {
        messages: 'all'
        maxSizeInBytes: 262144
      }
      responses: {
        messages: 'all'
        maxSizeInBytes: 262144
      }
    }
  }
  dependsOn: [
    apimDiagnosticAzureMonitor
  ]
}]

// Gateway logs (incl. LLM logs) and metrics to the hub Log Analytics workspace.
resource apimDiagnosticSettings 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: apim
  name: 'apimDiagnosticSettings'
  properties: {
    workspaceId: laHub.id
    logAnalyticsDestinationType: 'Dedicated'
    logs: [
      {
        categoryGroup: 'allLogs'
        enabled: true
      }
    ]
    metrics: [
      {
        category: 'AllMetrics'
        enabled: true
      }
    ]
  }
}

// ===== Hub: additional gateway policy fragments =====
// Hub-level fragments that no challenge deploys. The routing/authorization/model
// fragments are intentionally left to challenge 1 (llm-backend-onboarding).
resource policyFragmentAiUsage 'Microsoft.ApiManagement/service/policyFragments@2023-09-01-preview' = {
  parent: apim
  name: 'ai-usage'
  properties: {
    format: 'rawxml'
    description: 'Emits LLM token usage events to Event Hub'
    value: loadTextContent('../../challenges/bicep/infra/modules/apim/policies/frag-ai-usage.xml')
  }
  dependsOn: [
    apimLoggerUsageEventHub
  ]
}

resource policyFragmentRaiseThrottlingEvents 'Microsoft.ApiManagement/service/policyFragments@2023-09-01-preview' = {
  parent: apim
  name: 'raise-throttling-events'
  properties: {
    format: 'rawxml'
    description: 'Raises throttling events when a backend or product limit is hit'
    value: loadTextContent('../../challenges/bicep/infra/modules/apim/policies/frag-raise-throttling-events.xml')
  }
}

resource policyFragmentAiFoundryCompatibility 'Microsoft.ApiManagement/service/policyFragments@2023-09-01-preview' = {
  parent: apim
  name: 'ai-foundry-compatibility'
  properties: {
    format: 'rawxml'
    description: 'Normalizes Azure OpenAI and Foundry request/response shapes'
    value: loadTextContent('../../challenges/bicep/infra/modules/apim/policies/frag-ai-foundry-compatibility.xml')
  }
}

resource policyFragmentStripBackendHeaders 'Microsoft.ApiManagement/service/policyFragments@2023-09-01-preview' = {
  parent: apim
  name: 'strip-backend-headers'
  properties: {
    format: 'rawxml'
    description: 'Removes backend-identifying headers from responses'
    value: loadTextContent('../../challenges/bicep/infra/modules/apim/policies/frag-strip-backend-headers.xml')
  }
}

resource policyFragmentCentralCacheManager 'Microsoft.ApiManagement/service/policyFragments@2023-09-01-preview' = {
  parent: apim
  name: 'central-cache-manager'
  properties: {
    format: 'rawxml'
    description: 'Caches metadata configuration for Unified AI API performance'
    value: loadTextContent('../../challenges/bicep/infra/modules/apim/policies/frag-central-cache-manager.xml')
  }
}

resource policyFragmentRequestProcessor 'Microsoft.ApiManagement/service/policyFragments@2023-09-01-preview' = {
  parent: apim
  name: 'request-processor'
  properties: {
    format: 'rawxml'
    description: 'Analyzes incoming Unified AI requests to extract routing context'
    value: loadTextContent('../../challenges/bicep/infra/modules/apim/policies/frag-request-processor.xml')
  }
}

resource policyFragmentPathBuilder 'Microsoft.ApiManagement/service/policyFragments@2023-09-01-preview' = {
  parent: apim
  name: 'path-builder'
  properties: {
    format: 'rawxml'
    description: 'Reconstructs backend URI paths for Unified AI API routing'
    value: loadTextContent('../../challenges/bicep/infra/modules/apim/policies/frag-path-builder.xml')
  }
}

resource policyFragmentSetResponseHeaders 'Microsoft.ApiManagement/service/policyFragments@2023-09-01-preview' = {
  parent: apim
  name: 'set-response-headers'
  properties: {
    format: 'rawxml'
    description: 'Adds UAIG-* response headers when enableResponseHeaders is true'
    value: loadTextContent('../../challenges/bicep/infra/modules/apim/policies/frag-set-response-headers.xml')
  }
}

// ===== Spoke: Azure AI Foundry Account (AIServices) =====
resource spokeFoundryAccount 'Microsoft.CognitiveServices/accounts@2025-04-01-preview' = {
  name: spokeFoundryAccountName
  location: location
  kind: 'AIServices'
  tags: tags
  sku: {
    name: 'S0'
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    customSubDomainName: spokeFoundryAccountName
    publicNetworkAccess: 'Enabled'
    allowProjectManagement: true
  }
}

// ===== Spoke: Foundry Project =====
resource spokeFoundryProject 'Microsoft.CognitiveServices/accounts/projects@2025-04-01-preview' = {
  parent: spokeFoundryAccount
  name: spokeFoundryProjectName
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    description: 'Citadel Agentic Governance - Attendee agent development environment'
  }
}

// ===== Spoke: Observability (Log Analytics + Application Insights) =====
resource laSpoke 'Microsoft.OperationalInsights/workspaces@2022-10-01' = {
  name: spokeLaName
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
  }
}

resource aiSpoke 'Microsoft.Insights/components@2020-02-02' = {
  name: spokeAiName
  location: location
  tags: tags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: laSpoke.id
  }
}

// ===== Spoke: Key Vault =====
resource kvSpoke 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: spokeKeyVaultName
  location: location
  tags: tags
  properties: {
    tenantId: subscription().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
    publicNetworkAccess: 'Enabled'
  }
}

// ===== Spoke: Azure Container Registry =====
resource acrSpoke 'Microsoft.ContainerRegistry/registries@2023-07-01' = {
  name: replace(spokeAcrName, '-', '')
  location: location
  tags: tags
  sku: {
    name: 'Basic'
  }
  properties: {
    // Challenge 7 builds with `az acr build` (cloud build) and the hosted agent pulls via
    // the project managed identity below, so no admin username/password is ever needed.
    // Matches the workshop's `--admin-enabled false`.
    adminUserEnabled: false
    publicNetworkAccess: 'Enabled'
  }
}

// ===== Spoke: AcrPull for the Foundry project managed identity =====
// Challenge 7 deploys a hosted agent whose image lives in the spoke ACR. The Foundry
// project's managed identity is what pulls that image at agent-start time, so without
// this grant the agent version deploys and then fails to start with an image-pull error.
// The original workshop applies this in deploy-spoke-foundry.ps1 ("Assigning AcrPull to
// Foundry project managed identity"); it is reproduced here because this lab has no
// separate spoke script. Participant-facing RBAC stays in deploy-lab.ps1 — this one is
// service-to-service, so it belongs with the resources.
resource acrPullForSpokeProject 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: acrSpoke
  name: guid(acrSpoke.id, spokeFoundryProject.id, '7f951dda-4ed3-4680-a7ca-43fe172d538d')
  properties: {
    roleDefinitionId: subscriptionResourceId(
      'Microsoft.Authorization/roleDefinitions',
      '7f951dda-4ed3-4680-a7ca-43fe172d538d' // AcrPull
    )
    principalId: spokeFoundryProject.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// ===== Connect App Insights to Hub Foundry for Agent Tracing =====
resource hubFoundryAppInsightsConnection 'Microsoft.CognitiveServices/accounts/connections@2025-04-01-preview' = {
  parent: hubFoundryAccount
  dependsOn: [
    hubFoundryProject
  ]
  name: '${hubFoundryAccountName}-appinsights'
  properties: {
    category: 'AppInsights'
    target: aiHub.id
    authType: 'ApiKey'
    isSharedToAll: true
    credentials: {
      key: aiHub.properties.ConnectionString
    }
    metadata: {
      ApiType: 'Azure'
      ResourceId: aiHub.id
    }
  }
}

// ===== Connect App Insights to Spoke Foundry for Agent Tracing =====
resource spokeFoundryAppInsightsConnection 'Microsoft.CognitiveServices/accounts/connections@2025-04-01-preview' = {
  parent: spokeFoundryAccount
  dependsOn: [
    spokeFoundryProject
  ]
  name: '${spokeFoundryAccountName}-appinsights'
  properties: {
    category: 'AppInsights'
    target: aiSpoke.id
    authType: 'ApiKey'
    isSharedToAll: true
    credentials: {
      key: aiSpoke.properties.ConnectionString
    }
    metadata: {
      ApiType: 'Azure'
      ResourceId: aiSpoke.id
    }
  }
}

// ===== Spoke: gpt-4.1 for the challenge 8 prompt agent =====
// The A2A notebook creates its HR prompt agent on this account with a deployment named
// 'gpt-4.1'. Chained after the App Insights connection: one write at a time per account.
resource spokeFoundryAgentModel 'Microsoft.CognitiveServices/accounts/deployments@2025-04-01-preview' = {
  parent: spokeFoundryAccount
  dependsOn: [
    spokeFoundryProject
    spokeFoundryAppInsightsConnection
  ]
  name: 'gpt-4.1'
  sku: {
    name: 'GlobalStandard'
    capacity: 10
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: 'gpt-4.1'
      version: '2025-04-14'
    }
  }
}

// ===== Outputs (returned to deploy-lab.ps1 for HackboxCredential) =====

output HUB_FOUNDRY_PROJECT_ENDPOINT string = 'https://${hubFoundryAccountName}.services.ai.azure.com/api/projects/${hubFoundryProjectName}'
output SPOKE_FOUNDRY_PROJECT_ENDPOINT string = 'https://${spokeFoundryAccountName}.services.ai.azure.com/api/projects/${spokeFoundryProjectName}'

output APIM_GATEWAY_URL string = 'https://${apim.name}.azure-api.net'

// Phase 4: LLM Backend Config (JSON array for Notebook 1 dynamic discovery)
// Emitted as raw JSON (NOT base64) because the notebooks call json.loads() directly.
output LLM_BACKEND_CONFIG string = string(llmBackendConfig)

// Foundry account hosting agents (Notebook 8 override: A2A_FOUNDRY_ACCOUNT_NAME)
output A2A_FOUNDRY_ACCOUNT_NAME string = spokeFoundryAccountName

output COSMOS_ENDPOINT string = cosmosAccount.properties.documentEndpoint
output COSMOS_DATABASE string = cosmosDatabaseName

output KEY_VAULT_URL string = kvHub.properties.vaultUri
output KEY_VAULT_NAME string = kvHub.name

output LOG_ANALYTICS_WORKSPACE_ID string = laHub.properties.customerId
output LOG_ANALYTICS_WORKSPACE_NAME string = laHub.name
output LOG_ANALYTICS_WORKSPACE_RESOURCE_ID string = laHub.id

output APPLICATIONINSIGHTS_CONNECTION_STRING string = aiHub.properties.ConnectionString
output APPLICATIONINSIGHTS_INSTRUMENTATION_KEY string = reference(aiHub.id, '2020-02-02').InstrumentationKey

output SPOKE_LOG_ANALYTICS_WORKSPACE_ID string = laSpoke.properties.customerId
output SPOKE_LOG_ANALYTICS_WORKSPACE_NAME string = laSpoke.name

output SPOKE_APP_INSIGHTS_CONNECTION_STRING string = aiSpoke.properties.ConnectionString

output EVENT_HUB_NAMESPACE string = eventHubNamespace_resource.name
output EVENT_HUB_CONNECTION_STRING string = listKeys('${eventHubNamespace_resource.id}/AuthorizationRules/RootManageSharedAccessKey', eventHubNamespace_resource.apiVersion).primaryConnectionString

output LOGIC_APP_NAME string = logicApp.name
output STORAGE_ACCOUNT_NAME string = storageAccount.name
output STORAGE_ACCOUNT_CONNECTION_STRING string = 'DefaultEndpointsProtocol=https;AccountName=${storageAccount.name};AccountKey=${listKeys(storageAccount.id, storageAccount.apiVersion).keys[0].value};EndpointSuffix=core.windows.net'

output APIM_NAME string = apim.name
output APIM_IDENTITY_PRINCIPAL_ID string = apimMI.properties.principalId

output HUB_FOUNDRY_ACCOUNT_RESOURCE_ID string = hubFoundryAccount.id
output HUB_FOUNDRY_MANAGED_IDENTITY_PRINCIPAL_ID string = hubFoundryAccount.identity.principalId

output SPOKE_FOUNDRY_ACCOUNT_RESOURCE_ID string = spokeFoundryAccount.id
output SPOKE_FOUNDRY_MANAGED_IDENTITY_PRINCIPAL_ID string = spokeFoundryAccount.identity.principalId

// Phase 4: Spoke Foundry details for agent deployment (Notebook 4, 7)
output SPOKE_FOUNDRY_ACCOUNT_NAME string = spokeFoundryAccountName
output SPOKE_FOUNDRY_PROJECT_NAME string = spokeFoundryProjectName
output SPOKE_KEY_VAULT_NAME string = spokeKeyVaultName
output SPOKE_ACR_NAME string = spokeAcrName
output SPOKE_ACR_LOGIN_SERVER string = '${replace(spokeAcrName, '-', '')}.azurecr.io'

output RESOURCE_GROUP_NAME string = resourceGroup().name
output LOCATION string = location

// ==========================================================================
// RBAC scopes consumed by labautomation/deploy-lab.ps1
//
// The lab packs a hub AND a spoke of four resource types (Foundry account, Key
// Vault, Log Analytics workspace, Application Insights) into ONE resource group,
// so the script must not discover them with `Get-AzResource ... | Select -First 1`
// — that grants the participant access to only one of each pair. These outputs
// give it the exact scope for every grant.
// ==========================================================================
output COSMOS_ACCOUNT_RESOURCE_ID string = cosmosAccount.id
output APIM_RESOURCE_ID string = apim.id

output KEY_VAULT_RESOURCE_ID string = kvHub.id
output APP_INSIGHTS_RESOURCE_ID string = aiHub.id

output SPOKE_FOUNDRY_PROJECT_RESOURCE_ID string = spokeFoundryProject.id
output SPOKE_KEY_VAULT_RESOURCE_ID string = kvSpoke.id
output SPOKE_LOG_ANALYTICS_WORKSPACE_RESOURCE_ID string = laSpoke.id
output SPOKE_APP_INSIGHTS_RESOURCE_ID string = aiSpoke.id
output SPOKE_ACR_RESOURCE_ID string = acrSpoke.id
