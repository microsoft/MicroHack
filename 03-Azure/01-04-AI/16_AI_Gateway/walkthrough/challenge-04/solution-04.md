# Walkthrough Challenge 4: Who pays for this?

**[< Back to Challenge 4](../../challenges/challenge-04.md)** - [Home](../../README.md)

Duration: about 40 minutes. Keep the variables from [challenge 2](../challenge-02/solution-02.md).

## Task 1: A key for Field Sales

```bash
az aigateway api-key create -g "$RG" --gateway-name "$GATEWAY" -n field-sales --display-name "Field Sales" -o none
echo "FIELD_SALES_API_KEY=$(az aigateway api-key list-secrets -g "$RG" --gateway-name "$GATEWAY" -n field-sales --query primaryKey -o tsv)" >> 03-Azure/01-04-AI/16_AI_Gateway/.env
```

## Task 2 and 3: Limits on the alias

**Portal, token limit:** **Policies** > **Add policy**. On **Type**, under **Cost and rate limits**, select
**Token rate limit**. On **Scope**, select **Individual assets** and the `caldova-chat` alias. On **Details**,
set **Time period** **Per minute**, **Allowed tokens** `2000`, **Counter dimensions** **Identity**, and
**Create**.

**Portal, cost limit:** **Policies** > **Add policy** > **Cost limit**. Scope: the `caldova-chat` alias. On
**Details**, **Budget amount** `5`, **Renewal period** **Daily**, **Counter dimensions** **Identity**. On
**Overrides**, under **API keys**, select **Add**, pick `field-sales` and set **Budget amount** `0.002`. Select
**Create**.

**CLI:** alias policies live in the alias's `properties.policies`. Read the alias, add the policies and write it
back, so its routing stays as it is:

```bash
az rest --method get --url "$WS/aliases/caldova-chat?$API" > alias.json
jq --arg key "$GATEWAY_ID/apiKeys/field-sales" '{properties: (.properties | {description, backendModels, selectionOrder}
  + {policies: [
      {type: "tokenLimit", count: 2000, period: "minute", counterKey: ["identity"]},
      {type: "costLimit", id: "default", amount: 5, period: "day", counterKey: ["identity"],
       overrides: [{apiKeyResourceId: $key, amount: 0.002}]}]})}' alias.json > alias-new.json
az rest --method put --url "$WS/aliases/caldova-chat?$API" --body @alias-new.json \
  --query "properties.policies[].{type:type, tokens:count, dollars:amount}" -o table
rm alias.json alias-new.json
```

Wait about a minute for the policies to apply.

<img src="../../images/portal/policies.png" alt="The Policies page listing content safety on gpt-5-mini, and a cost limit of 5 dollars a day and a token rate limit of 2000 tokens a minute on the caldova-chat alias" width="820">

*Policies: the two limits sit on the caldova-chat alias. The content safety policy comes in challenge 6.*

### Run the traffic

```bash
cd 03-Azure/01-04-AI/16_AI_Gateway/src
uv run python tools/launch_traffic.py --alias caldova-chat --requests 20 --concurrency 5
uv run python tools/launch_traffic.py --alias caldova-agent --requests 10 --concurrency 5
uv run python tools/launch_traffic.py --alias caldova-chat --requests 20 --concurrency 2 --key-env FIELD_SALES_API_KEY
```

Expected (our runs):

| Run | Result |
|---|---|
| MedInfo Desk on `caldova-chat` | `200: 10, 429: 10`, error `Token limit is exceeded. Try again in N seconds.`, `Retry-After: 10s` |
| MedInfo Desk on `caldova-agent` | `200: 10`: the limit is on `caldova-chat` only |
| Field Sales on `caldova-chat` | `200: 4, 403: 16`, error `LLM cost quota is exceeded. Try again in N hours, N minutes...` |

The `403` body is:

```json
{ "statusCode": 403, "message": "LLM cost quota is exceeded. Try again in 23 hours, 52 minutes, and 16 seconds." }
```

and the response carries `x-cost-per-day-retry-after` in seconds. MedInfo Desk is unaffected: each key has its
own counter.

## Task 4: In the app

With **Caller** set to `field-sales`, the inspector shows **HTTP 403** and the message, and with `medinfo-desk`
you see **HTTP 429** when you click fast enough.

## Why on the alias

| Attach to | Applies to | Use for |
|---|---|---|
| A **backend model** | Every alias that uses that model | Protecting a deployment's capacity |
| An **alias** | Every request to that name, whatever model serves it | A team or product budget, as here: it also covers the Mistral share |
| The **gateway** (baseline) | Every model and MCP server, now and later | Guardrails nobody may skip |

Putting the 2,000-token limit on `gpt-5-mini` would also throttle the launch agent in challenge 5 and would leave
the Mistral share of `caldova-chat` unlimited.

## Stretch: a baseline

A sensible Caldova baseline: a generous token limit and a request rate limit per caller, content safety at
**Balanced**, and an IP filter for the corporate network. Team budgets and tighter limits go on the aliases.

## Learn more

- [Token limits](https://github.com/Azure/aigateway/tree/main/labs/06-token-limits)
- [Cost budgets with overrides](https://github.com/Azure/aigateway/tree/main/labs/07-cost-budgets)
- [Gateway baselines](https://github.com/Azure/aigateway/tree/main/labs/09-gateway-baselines)
