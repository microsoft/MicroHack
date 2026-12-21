# Challenge 7: Show me the money

**[< Previous Challenge](challenge-06.md)** - **[Home](../README.md)** - [Finish >](finish.md)

## The story: Day 7, Sunday, launch eve

Aurelis launches tomorrow. The CFO has one slide left to fill in for the launch review: **what did AI cost this
week, and who used it?** The head of Quality wants to see the failovers from Wednesday and the blocked tool calls
from Saturday. And the platform team wants a dashboard to watch during launch day.

Everything already goes through one gateway. Now make it tell you what happened.

## What you'll build and learn

<img src="../images/challenge-07.png" alt="Day 7: traffic from medinfo-desk, field-sales and the launch agent passes the gateway, which exports OpenTelemetry to Application Insights and Log Analytics. The Monitoring page and a KQL chargeback per API key and alias answer the CFO: what did AI cost this week, and who used it?" width="960">

| | |
|---|---|
| You build | OpenTelemetry export from your gateway to Application Insights, the built-in **Monitoring** dashboard, and a **chargeback** report per caller and alias in Log Analytics |
| You learn | The three signals the gateway exports (metrics, logs, traces), estimated cost per model and key, how to follow one request through the trace waterfall, and how to attribute tokens and cost with KQL |

## Before you start

Your lab includes an Application Insights resource prepared for OpenTelemetry (**Application Insights** on your
dashboard).

## Tasks

### Task 1: Turn on monitoring (10 min)

In the [AI Gateway portal](https://ai.gateway.azure.com), configure **Monitoring** to send metrics, logs and
traces to your **existing** Application Insights resource, with the gateway's managed identity. Keep the
recommended token claims.

### Task 2: Make some launch traffic (5 min)

Telemetry starts when you turn it on. Run traffic for each caller and alias:

```bash
cd 03-Azure/01-04-AI/16_AI_Gateway/src
uv run python tools/launch_traffic.py --alias caldova-chat --requests 10 --concurrency 3
uv run python tools/launch_traffic.py --alias caldova-launch --requests 10 --concurrency 3
uv run python tools/launch_traffic.py --alias caldova-chat --requests 4 --key-env FIELD_SALES_API_KEY
uv run python agent/launch_agent.py "Is Aurelis ready to launch?"
```

Wait a few minutes for the data to arrive.

### Task 3: Read the dashboard (15 min)

On the **Monitoring** page, find:

- Calls, outcomes and the **estimated model cost**, per model and per API key.
- The **policy impact**: how many calls the token limit and the cost limit stopped.
- One `caldova-launch` request in **Traces**: can you see the failover attempt?
- One MCP tool call from the agent.

### Task 4: The CFO's slide (15 min)

In Log Analytics (from your Application Insights resource, **Logs**), write a query on the `OTelLogs` table
that shows, per **API key** and **alias**: requests, failed requests, tokens and estimated cost in US dollars.

### Stretch: chargeback by Entra identity

Callers with Entra ID tokens show up with their tenant and object IDs (`tid`, `oid`) when the token claims are
exported. Extend your report to cover keyless callers from challenge 6.

## Success criteria

- [ ] **Monitoring** shows the **Overview**, **Models**, **Tools**, **Policies** and **Traces** tabs with your
      traffic.
- [ ] You found a trace with a failover, and one with a tool call.
- [ ] Your KQL report shows `medinfo-desk` and `field-sales` with their requests, tokens and estimated cost.
- [ ] You can explain why estimated cost is useful for chargeback but isn't your Azure bill.

## Troubleshooting

| Symptom | Fix |
|---|---|
| The wizard can't assign the role | Pick your lab's **existing** Application Insights resource: your account has rights on its Data Collection Rule. |
| No data after 10 minutes | Only traffic after the exporter was created is exported. Send more requests. |
| A request appears twice in the logs | A failed-over request logs one record per attempt, with `azure.ai_gateway.routing.attempt` 1, 2 and so on. |
| `tokens` is empty for some rows | Failed calls and some streamed calls report no usage. The gateway's cost estimate is still there. |

## What you learned

Because every model and tool call goes through one gateway, one place answers **who used what, what it cost,
and what the policies did**. The gateway exports OpenTelemetry with GenAI semantic conventions plus its own
attributes (API key, routing, estimated cost), so the same data feeds the built-in dashboard, KQL reports or
any OpenTelemetry backend.

## Learning resources

- [AI Gateway labs: monitoring](https://github.com/Azure/aigateway/tree/main/labs/13-monitoring)
- [AI Gateway labs: OpenTelemetry chargeback](https://github.com/Azure/aigateway/tree/main/labs/14-otel-chargeback)

[Walkthrough and expected results](../walkthrough/challenge-07/solution-07.md)
