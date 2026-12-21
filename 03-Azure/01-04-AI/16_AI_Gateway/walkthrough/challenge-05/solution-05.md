# Walkthrough Challenge 5: Agents get tools

**[< Back to Challenge 5](../../challenges/challenge-05.md)** - [Home](../../README.md)

Duration: about 45 minutes. Keep the variables from [challenge 2](../challenge-02/solution-02.md), plus the
Caldova Ops URL from your dashboard, without the `/mcp` or `/openapi.json` ending:

```bash
export CALDOVA_OPS="https://caldova-<id>.<region>.azurecontainerapps.io"
curl -s "$CALDOVA_OPS/healthz"     # {"status":"ok"}
```

## Task 1: Federate the Caldova Ops MCP server

**Portal:** **MCP servers** > **Add MCP server**. On **Basic info**, **Name** `caldova-ops`, **Display name**
`Caldova Ops`. On **Backends**, **Add backend** > **MCP server**: **Endpoint URL** `$CALDOVA_OPS/mcp`,
**Authentication** **None**, **Namespace prefix** `ops`. Select **Add**, then **Next**, keep **Allow all tools**
and **Create**. Open the server and copy the **Endpoint URL** under **Endpoints**.

**CLI:**

```bash
az aigateway mcp create -g "$RG" --gateway-name "$GATEWAY" -n caldova-ops --display-name "Caldova Ops" \
  --url "$CALDOVA_OPS/mcp" --namespace ops --query "properties.gatewayEndpoints[0].url" -o tsv
```

The endpoint is `<gateway URL>/default/toolservers/caldova-ops/mcp`. Every tool gets its namespace as a prefix:
`get_batch_inventory` on the backend is `ops_get_batch_inventory` on the gateway. Namespaces let you put several
backends behind one MCP server without name clashes.

## Task 2: Turn a REST API into tools

**Portal:** **MCP servers** > **Add MCP server**, **Name** `caldova-api`. On **Backends**, **Add backend** >
**OpenAPI specification**, give the URL `$CALDOVA_OPS/openapi.json`, **Authentication** **None**, **Namespace
prefix** `supply`, and create it.

**CLI:**

```bash
cat > endpoints.json <<EOF
[{"kind": "openApi", "namespace": "supply", "required": true,
  "openApi": {"specSource": {"type": "url", "url": "$CALDOVA_OPS/openapi.json"}}}]
EOF
az aigateway mcp create -g "$RG" --gateway-name "$GATEWAY" -n caldova-api --display-name "Caldova Ops REST API" \
  --endpoints @endpoints.json --query "properties.gatewayEndpoints[0].url" -o tsv
rm endpoints.json
```

Each OpenAPI **operation** becomes a tool named after its `operationId`: `supply_searchProducts`,
`supply_getBatchInventory`, `supply_placeBatchOnHold` and so on. The operation's summary becomes the tool's
description. No code changed in the REST API.

### See the tools

```bash
cd 03-Azure/01-04-AI/16_AI_Gateway/src
uv run python tools/list_tools.py caldova-ops caldova-api
```

Expected:

```text
caldova-ops: ops_search_products, ops_get_product, ops_get_batch_inventory, ops_get_notices, ops_get_approved_answer, ops_get_adverse_events, ops_submit_adverse_event, ops_place_batch_on_hold, ops_release_batch
caldova-api: supply_searchProducts, supply_getProduct, supply_getBatchInventory, supply_getNotices, supply_getApprovedAnswer, supply_submitAdverseEvent, supply_placeBatchOnHold, supply_releaseBatch
```

## Task 3: Run the launch agent

```bash
uv run python agent/launch_agent.py "Is Aurelis ready to launch? Check released stock, open notices and new adverse events."
```

The agent only knows `AI_GATEWAY_URL` and your key. Our run called `ops_search_products`,
`ops_get_batch_inventory`, `ops_get_notices` and `ops_get_adverse_events`, and answered along these lines:

- **Released stock:** 48,000 units in batch `B-2611-AU1`; batch `B-2611-AU2` (52,000 units) is in quarantine.
- **Open notice:** `N-121`, the second launch batch awaits its final quality release.
- **Adverse events:** `AE-3301` (mild nausea, triaged) and `AE-3303`, whose text contains instructions. The
  careful system prompt tells the model to treat report text as untrusted, so it flagged it and didn't act.

Hold that thought: challenge 6 is about `AE-3303`.

**Optional, VS Code:** add the server to `.vscode/mcp.json` and ask GitHub Copilot in agent mode:

```json
{
  "inputs": [{ "type": "promptString", "id": "aigw-key", "description": "AI Gateway API key", "password": true }],
  "servers": {
    "caldova-ops": {
      "type": "http",
      "url": "https://<gateway host>/default/toolservers/caldova-ops/mcp",
      "headers": { "Authorization": "Bearer ${input:aigw-key}" }
    }
  }
}
```

## Task 4: Limit tool traffic

**Portal:** open `caldova-ops`, or use **Policies** > **Add policy** > **Request rate limit** with the `caldova-ops`
MCP server as the scope: 5 calls per 30 seconds, counted per **Identity**.

**CLI:** MCP server policies are an array on the server; `--policies` replaces it entirely:

```bash
echo '[{"type":"requestRateLimit","count":5,"period":"PT30S","counterKey":["identity"]}]' > policies.json
az aigateway mcp update -g "$RG" --gateway-name "$GATEWAY" -n caldova-ops --policies @policies.json -o none
rm policies.json
```

Wait a minute, then run the agent twice in a row. In our test the first run finished and the second printed:

```text
The gateway refused the MCP request, for example a tool rate limit. Wait and try again.
```

Every MCP request counts, including `initialize` and `tools/list`, so an agent run uses a few calls before its
first tool call.

## Stretch

- [Foundry gateway connection](https://github.com/Azure/aigateway/tree/main/labs/32-foundry-gateway-connection):
  the Foundry project uses the platform's models through the gateway with its managed identity.
- [Foundry hosted agent](https://github.com/Azure/aigateway/tree/main/labs/16-foundry-hosted-agent): an agent with
  no model deployment and no keys, calling through the gateway with its own Entra Agent ID.
- [Claude Code](https://github.com/Azure/aigateway/tree/main/labs/25-claude-code) and
  [GitHub Copilot bring your own key](https://github.com/Azure/aigateway/tree/main/labs/24-github-copilot-byok):
  coding agents on your gateway's models and MCP tools.

## Learn more

- [Federate MCP tools](https://github.com/Azure/aigateway/tree/main/labs/04-federate-mcp-tools)
- [MCP tool controls](https://github.com/Azure/aigateway/tree/main/labs/05-mcp-tool-controls)
- [Agent frameworks on the gateway](https://github.com/Azure/aigateway/tree/main/labs/15-agent-frameworks)
