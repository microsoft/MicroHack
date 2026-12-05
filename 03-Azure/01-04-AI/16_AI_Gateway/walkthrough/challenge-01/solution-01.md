# Walkthrough Challenge 1: Open the front door

**[< Back to Challenge 1](../../challenges/challenge-01.md)** - [Home](../../README.md)

Duration: about 45 minutes. Every step has a **portal** path and an **Azure CLI** path; pick one. The commands
are Bash, as in Codespaces and the dev container.

## Set your variables

Take the values from your lab dashboard.

```bash
az login                                    # use the lab account from your dashboard
export RG="<your lab resource group>"       # for example rg-labuser-0017
export LOCATION="swedencentral"             # Region on the dashboard
export GATEWAY="<AI Gateway name>"          # AI Gateway name on the dashboard
export FOUNDRY="<Foundry account>"          # Foundry account on the dashboard
export FOUNDRY_ID="$(az cognitiveservices account show -g "$RG" -n "$FOUNDRY" --query id -o tsv)"

# The AI Gateway commands live in an Azure CLI extension (already installed in the dev container)
az aigateway version || curl -fsSL https://aka.ms/aigateway-cli-install | sh
```

## Task 1: Create the gateway

**Portal:** open [ai.gateway.azure.com](https://ai.gateway.azure.com), select **Create AI gateway**, enter the
**Name** from your dashboard, your subscription, **Existing** resource group and the **Region**. Under
**Advanced**, keep **Enable system-assigned managed identity** selected and **Public network access** set to
**Enabled**. Select **Create gateway** and wait for **Succeeded**.

**CLI:**

```bash
az aigateway create -g "$RG" -n "$GATEWAY" -l "$LOCATION" -o none
export AI_GATEWAY_URL="https://$(az aigateway show -g "$RG" -n "$GATEWAY" --query properties.frontend.defaultHostname -o tsv)"
echo "$AI_GATEWAY_URL"
```

> [!NOTE]
> The runtime URL is in `properties.frontend.defaultHostname`. You can't build it from the gateway name.

## Task 2: Import Caldova's models

**Portal:** select **Models** > **Add** > **Models from Microsoft Foundry**. Select your lab resource group,
keep **Managed identity** as the **Authentication method**, clear **Create an alias for each model**, select
your Foundry account and select **Add models**.

**CLI:** one command imports every deployment, turns on the gateway's identity and grants it **Foundry User** on
the account:

```bash
az aigateway model-provider import -g "$RG" --gateway-name "$GATEWAY" --foundry-resource-id "$FOUNDRY_ID" \
  --query summary
export PROVIDER="$FOUNDRY"   # the import names the provider after the Foundry account
az aigateway model list -g "$RG" --gateway-name "$GATEWAY" --provider-name "$PROVIDER" --query "[].name" -o tsv
```

Expected: `"created": 6, "failed": 0` (8 when your subscription could also deploy Claude), and the deployment
names.

**Why no key:** the gateway calls Foundry with its system-assigned managed identity, which has the **Foundry
User** role on the account. The Foundry account has local (key) authentication turned off, so there is no key to
copy or leak.

## Task 3: Publish `caldova-chat` and `caldova-agent`

**Portal:** select **Models** > **Add** > **Alias for existing models**. On **Basics**, set **Alias name** to
`caldova-chat`. Keep **Auto model selection (preview)** off. On **Select models**, select `gpt-5-mini`. Keep the
other steps at their defaults and select **Create**. Open the alias and try it in the playground. Repeat for
`caldova-agent`.

**CLI:**

```bash
export GATEWAY_ID="$(az aigateway show -g "$RG" -n "$GATEWAY" --query id -o tsv)"
export MODELS="$GATEWAY_ID/workspaces/default/modelProviders/$PROVIDER/models"
az aigateway model-alias create -g "$RG" --gateway-name "$GATEWAY" -n caldova-chat --routing-name caldova-chat \
  --backend-model resource-id="$MODELS/gpt-5-mini" priority=0 weight=100 -o none
az aigateway model-alias create -g "$RG" --gateway-name "$GATEWAY" -n caldova-agent --routing-name caldova-agent \
  --backend-model resource-id="$MODELS/gpt-5-mini" priority=0 weight=100 -o none
```

An **alias** is the callable name, the `model` that apps send. A **backend model** is the gateway's record of a
deployment at a provider. One alias can point to up to 30 backend models, which challenge 2 uses.

<img src="../../images/portal/models-aliases.png" alt="The Models page in the AI Gateway portal, Aliases tab, listing caldova-agent, caldova-chat, caldova-embed and caldova-launch with their backend models" width="820">

*Models > Aliases at the end of the hack: apps call these names, never a deployment.*

## Task 4: Give MedInfo Desk its own key

**Portal:** select **Access** > **API keys** > **Create API key**, set **Key name** to `medinfo-desk`, select
**Create**, then **Copy & done**.

**CLI:**

```bash
az aigateway api-key create -g "$RG" --gateway-name "$GATEWAY" -n medinfo-desk --display-name "MedInfo Desk" -o none
cd 03-Azure/01-04-AI/16_AI_Gateway
cp .env.example .env
sed -i "s|^AI_GATEWAY_URL=.*|AI_GATEWAY_URL=$AI_GATEWAY_URL|" .env
sed -i "s|^AI_GATEWAY_API_KEY=.*|AI_GATEWAY_API_KEY=$(az aigateway api-key list-secrets -g "$RG" --gateway-name "$GATEWAY" -n medinfo-desk --query primaryKey -o tsv)|" .env
```

Check it with one call. The gateway takes the key in an `Authorization: Bearer` header (or an `api-key` header,
but not both):

```bash
source .env
curl -s "$AI_GATEWAY_URL/default/models/openai/v1/chat/completions" \
  -H "Authorization: Bearer $AI_GATEWAY_API_KEY" -H "Content-Type: application/json" \
  -d '{"model":"caldova-chat","messages":[{"role":"user","content":"Say hello to the Caldova launch team."}]}' \
  -D - -o /dev/null | grep -i '^x-ms-served-model\|^x-ratelimit-remaining'
```

Expected: `x-ms-served-model: gpt-5-mini-2025-08-07` and the remaining requests and tokens.

## Task 5: Run the MedInfo Desk

```bash
cd src
uv sync
uv run uvicorn apps.medinfo_desk.main:app --port 8000
```

The app keeps the key on the server and calls `caldova-chat` through the gateway. The **Gateway inspector** shows
for each call:

| Field | What it tells you |
|---|---|
| **HTTP 200** and the duration | The call went through. Later you will see `429` (throttled), `403` (budget or access) and `400` (blocked) here. |
| **served model** | The model and version that answered, from the `x-ms-served-model` header. |
| **tokens** | Prompt and completion tokens, which policies count in challenge 4. |
| `x-ratelimit-*` | The backend deployment's own limits and what remains. |

With **Stream** ticked, the answer arrives in pieces and the inspector shows **first token** next to the total
time. `gpt-5-mini` is a reasoning model: it thinks before it writes, so the first words arrive late in the call
(about 3.0 s of 3.4 s in our test), and the usage shows `reasoning_tokens`. The gateway passes the server-sent
events through and still counts every token, reasoning included.

## Task 6: Rotate the key without downtime

Every key has a primary and a secondary value. Move the app to the secondary value, then regenerate the primary:

```bash
SECONDARY="$(az aigateway api-key list-secrets -g "$RG" --gateway-name "$GATEWAY" -n medinfo-desk --query secondaryKey -o tsv)"
sed -i "s|^AI_GATEWAY_API_KEY=.*|AI_GATEWAY_API_KEY=$SECONDARY|" ../.env    # then restart the app
az aigateway api-key regenerate -g "$RG" --gateway-name "$GATEWAY" -n medinfo-desk --key-type primary -o none
```

In the portal: **Access** > **API keys**, the **...** menu of `medinfo-desk`, **View keys**, then regenerate the
primary value. The old primary value now gets `401`, and the app keeps working on the secondary value.

## Learn more

- [How AI Gateway works](https://github.com/Azure/aigateway/tree/main/labs/00-how-ai-gateway-works)
- [Runtime API keys and rotation](https://github.com/Azure/aigateway/tree/main/labs/10-api-keys)
