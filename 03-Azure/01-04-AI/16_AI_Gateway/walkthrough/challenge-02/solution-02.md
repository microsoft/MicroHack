# Walkthrough Challenge 2: Every model, one name

**[< Back to Challenge 2](../../challenges/challenge-02.md)** - [Home](../../README.md)

Duration: about 45 minutes. Keep the variables from [challenge 1](../challenge-01/solution-01.md#set-your-variables),
plus:

```bash
export GATEWAY_ID="$(az aigateway show -g "$RG" -n "$GATEWAY" --query id -o tsv)"
export MODELS="$GATEWAY_ID/workspaces/default/modelProviders/$PROVIDER/models"
export WS="https://management.azure.com$GATEWAY_ID/workspaces/default"
export API="api-version=2026-11-01"
```

## Task 1 and 2: Canary plus condition

You can build both in one alias. The condition model sits at priority 0 and is only included when its condition
matches; everything else falls through to the canary pair at priority 1.

**Portal:** open **Models** > **Aliases** > `caldova-chat` and select **Edit** (or delete it and create it again
with **Models** > **Add** > **Alias for existing models**):

1. On **Select models**, select `gpt-6.1-sol`, `gpt-5-mini` and `mistral-medium-3-5`. In the `gpt-6.1-sol` row,
   select **...** > **Set condition** > **Include conditionally**, enter
   `'x-caldova-team' in request.headers && request.headers['x-caldova-team'][0] == 'pharmacovigilance'`
   and select **Apply**.
2. On **Session affinity**, clear **Enable session affinity**, so that the weights alone split the requests.
3. On **Priorities and weights**: `gpt-6.1-sol` priority `0`, weight `1`; `gpt-5-mini` priority `1`, weight
   `80`; `mistral-medium-3-5` priority `1`, weight `20`.
4. Keep **Failure handling** at its defaults, then **Save**.

<img src="../../images/portal/caldova-chat-routing.png" alt="The Backend models tab of the caldova-chat alias: gpt-6.1-sol with a condition at priority 0, gpt-5-mini weight 80 and mistral-medium-3-5 weight 20 at priority 1" width="820">

*caldova-chat > Backend models: the condition, priorities, weights and the resulting share.*

**CLI:** conditions go through the management API, in a JSON body:

```bash
PV="@cel('x-caldova-team' in request.headers && request.headers['x-caldova-team'][0] == 'pharmacovigilance')"
cat > alias.json <<EOF
{"properties": {
  "description": "Pharmacovigilance gets the larger model, everyone else an 80/20 canary",
  "selectionOrder": ["priority"],
  "backendModels": [
    {"resourceId": "$MODELS/gpt-6.1-sol", "priority": 0, "weight": 1, "when": "$PV"},
    {"resourceId": "$MODELS/gpt-5-mini", "priority": 1, "weight": 80},
    {"resourceId": "$MODELS/mistral-medium-3-5", "priority": 1, "weight": 20}]}}
EOF
az rest --method put --url "$WS/aliases/caldova-chat?$API" --body @alias.json \
  --query "properties.backendModels[].{priority:priority, weight:weight, when:when}" -o table
rm alias.json
```

For a canary **without** a condition, `az aigateway model-alias set` is enough:

```bash
az aigateway model-alias set -g "$RG" --gateway-name "$GATEWAY" -n caldova-chat \
  --backend-model resource-id="$MODELS/gpt-5-mini" priority=0 weight=80 \
  --backend-model resource-id="$MODELS/mistral-medium-3-5" priority=0 weight=20 -o none
```

### Prove it

```bash
cd 03-Azure/01-04-AI/16_AI_Gateway/src
uv run python tools/launch_traffic.py --alias caldova-chat --requests 20 --concurrency 4
```

Expected (the split varies from run to run):

```text
Status codes:  200: 20
Served models: gpt-5-mini-2025-08-07: 16, mistral-medium-3-5: 4
```

`gpt-5-mini` answers set the `x-ms-served-model` header. **Mistral doesn't**, so the tool reads the `model`
field of the response body instead. In our test, 15 calls split 12 to 3.

Now the condition:

```bash
source ../.env
for team in pharmacovigilance field-sales; do
  curl -s "$AI_GATEWAY_URL/default/models/openai/v1/chat/completions" \
    -H "Authorization: Bearer $AI_GATEWAY_API_KEY" -H "Content-Type: application/json" -H "x-caldova-team: $team" \
    -d '{"model":"caldova-chat","messages":[{"role":"user","content":"One word: ready?"}]}' | jq -r --arg t "$team" '"\($t): \(.model)"'
done
```

Expected: `pharmacovigilance: gpt-6.1-sol-2026-09-29`, and `field-sales:` one of the canary models.

## Task 3: Embeddings

**Portal:** **Models** > **Add** > **Alias for existing models**, **Alias name** `caldova-embed`, select
`text-embedding-3-small` (its **API formats** column says **Embeddings**), keep the defaults and **Create**.

**CLI:**

```bash
az aigateway model-alias set -g "$RG" --gateway-name "$GATEWAY" -n caldova-embed \
  --backend-model resource-id="$MODELS/text-embedding-3-small" priority=0 weight=100 -o none
curl -s "$AI_GATEWAY_URL/default/models/openai/v1/embeddings" \
  -H "Authorization: Bearer $AI_GATEWAY_API_KEY" -H "Content-Type: application/json" \
  -d '{"model":"caldova-embed","input":"Aurelis storage below 25 C"}' | jq '{dims: (.data[0].embedding | length), usage}'
```

Expected: `"dims": 1536` and 8 tokens. Same URL, same key, different API format.

## Stretch: auto model selection and session affinity

- **Auto model selection** puts Model Router behind an alias: the gateway picks a model per prompt, optimised for
  cost or quality, and callers can override it per request. Good for a general assistant whose prompts vary from
  trivial to hard.
- **Session affinity** keeps a conversation on the model that started it. Use it when answers must stay
  consistent within a conversation, for example a Medical Information case that a person reviews later.

## Learn more

- [Priority and weighted routing](https://github.com/Azure/aigateway/tree/main/labs/22-model-routing)
- [Conditions and session affinity](https://github.com/Azure/aigateway/tree/main/labs/27-conditional-routing)
- [Embeddings](https://github.com/Azure/aigateway/tree/main/labs/26-embeddings)
