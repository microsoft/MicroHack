# Walkthrough Challenge 7: Show me the money

**[< Back to Challenge 7](../../challenges/challenge-07.md)** - [Home](../../README.md)

Duration: about 45 minutes. Keep the variables from [challenge 2](../challenge-02/solution-02.md), plus the
Application Insights name from your dashboard:

```bash
export APPI="<Application Insights>"     # appi-<id>
```

## Task 1: Turn on monitoring

**Portal:** select **Monitoring** > **Configure**. The **Configure telemetry** wizard has three steps:

1. **Destination**: select **Existing Azure Application Insights resource** and pick your `appi-...` resource.
2. **Authentication**: keep **System-assigned managed identity** and **Include recommended token claims in
   telemetry** selected.
3. **Review and apply**: check that all three **Signals** were discovered, then **Apply**. The wizard assigns
   **Monitoring Metrics Publisher** to the gateway's identity on the resource's Data Collection Rule, and creates
   the exporter.

**CLI:** read the OTLP endpoints, grant the role, create the exporter:

```bash
read -r DCR METRICS LOGS TRACES < <(az resource show -g "$RG" -n "$APPI" --resource-type Microsoft.Insights/components \
  --api-version 2020-02-02 --query "[properties.DataCollectionRuleResourceId, properties.OTLPMetricsEndpoint, properties.OTLPLogsEndpoint, properties.OTLPTracesEndpoint]" -o tsv | tr '\n' ' ')
PRINCIPAL="$(az aigateway identity show -g "$RG" --gateway-name "$GATEWAY" --query principalId -o tsv)"
az role assignment create --assignee-object-id "$PRINCIPAL" --assignee-principal-type ServicePrincipal \
  --role "Monitoring Metrics Publisher" --scope "$DCR" -o none
sleep 60   # let the role assignment propagate
az aigateway telemetry-exporter create -g "$RG" --gateway-name "$GATEWAY" -n appinsights \
  --kind OpenTelemetry --payload-capture false \
  --open-telemetry "{metricsEndpoint:'$METRICS',logsEndpoint:'$LOGS',tracesEndpoint:'$TRACES',credentials:{managedIdentity:{resource:'https://monitor.azure.com'}}}" \
  --telemetry "{attributes:[{source:{kind:claims,value:tid},signals:[logs,traces,metrics]},{source:{kind:claims,value:oid},signals:[logs,traces,metrics]},{source:{kind:claims,value:appid},signals:[logs,traces]},{source:{kind:claims,value:azp},signals:[logs,traces]}]}" \
  -o none
az aigateway telemetry-exporter list -g "$RG" --gateway-name "$GATEWAY" --query "[].{name:name, state:properties.provisioningState}" -o table
```

Expected: `appinsights  Succeeded`.

> [!NOTE]
> OTLP ingestion keeps its Data Collection Rule in a **managed resource group** (`ai_appi-..._managed`), outside
> your lab resource group. The lab automation gave you Owner on that one rule, which is why the role assignment
> works.

## Task 2: Launch traffic

Run the commands from the challenge. Logs and spans arrive within a few minutes.

## Task 3: The dashboard

<img src="../../images/portal/monitoring-overview.png" alt="The Monitoring overview: estimated model cost, model calls, tool calls, trace failure rate and blocked traces, with calls over time" width="820">

*Monitoring > Overview after the launch traffic.*

| Tab | What to look for |
|---|---|
| **Overview** | Calls, success rate, tokens and **Estimated model cost** for the period. |
| **Models** | Cost and tokens per model and per API key: `gpt-5-mini`, `gpt-5.4-mini` from the failover, `mistral-medium-3-5` from the canary. |
| **Policies** | The calls the token limit (`429`) and the cost limit (`403`) stopped, per policy. |
| **Tools** | The agent's MCP calls to `caldova-ops`, with their tool names. |
| **Traces** | One root span per request, with a child span for each stage and policy. A `caldova-launch` request that failed over shows two backend attempts. |

Estimated cost is **observed tokens times public prices**. Use it to compare callers and spot trends, then
reconcile with Azure Cost Management for the invoice.

## Task 4: The CFO's slide

In Application Insights > **Logs** (KQL mode):

```kusto
OTelLogs
| where TimeGenerated > ago(1d)
| extend a = todynamic(Attributes)
| where isnotempty(a["gen_ai.request.model"])
| extend caller = tostring(a["azure.ai_gateway.api_key_id"]),
         alias = tostring(a["gen_ai.request.model"]),
         status = toint(a["http.response.status_code"]),
         tokens = tolong(a["azure.ai_gateway.client.usage.total_tokens"]),
         cost = todouble(a["azure.ai_gateway.client.token.cost"])
| summarize requests = count(), failed = countif(status >= 400), tokens = sum(tokens),
            estimated_usd = round(sum(cost), 5) by caller, alias
| order by estimated_usd desc
```

Our run (your numbers differ):

| caller | alias | requests | failed | tokens | estimated_usd |
|---|---|---:|---:|---:|---:|
| medinfo-desk | caldova-chat | 10 | 3 | 3920 | 0.00781 |
| medinfo-desk | caldova-launch | 11 | 1 | 2472 | 0.00560 |
| field-sales | caldova-chat | 4 | 1 | 1318 | 0.00285 |

`caldova-launch` has 11 records for 10 requests: a failed-over request logs one record per attempt, and its
first attempt is the `429` from the tiny deployment.

Useful attributes on each record: `gen_ai.request.model` (the alias the caller asked for),
`gen_ai.response.model` (the model that answered), `azure.ai_gateway.api_key_id`,
`azure.ai_gateway.client.usage.*` and `azure.ai_gateway.client.token.cost`.

## Stretch: Entra callers

With the recommended token claims, Entra callers carry `azure.ai_gateway.identity.claims.tid` and `.oid`. Add
`caller = coalesce(tostring(a["azure.ai_gateway.api_key_id"]), tostring(a["azure.ai_gateway.identity.claims.oid"]))`
to bill keyless callers too. Lab 14 builds a complete report, including failed requests from traces.

## Learn more

- [Monitoring](https://github.com/Azure/aigateway/tree/main/labs/13-monitoring)
- [OpenTelemetry chargeback](https://github.com/Azure/aigateway/tree/main/labs/14-otel-chargeback)
