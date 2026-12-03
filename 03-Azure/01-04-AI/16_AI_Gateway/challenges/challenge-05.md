# Challenge 5: Agents get tools

**[< Previous Challenge](challenge-04.md)** - **[Home](../README.md)** - [Next Challenge >](challenge-06.md)

## The story: Day 5, Friday

Two days to launch. Supply Chain and Pharmacovigilance want an **agent** that checks stock, quality notices and
adverse events on its own. The tools exist: the **Caldova Ops** service has an MCP server and a REST API. But
the security team has one condition: agents reach tools through the **same front door** as models, with the same
keys, limits and logs.

## What you'll build and learn

<img src="../images/challenge-05.png" alt="Day 5: the launch agent asks the caldova-agent model, then calls ops_search_products, ops_get_batch_inventory, ops_get_notices and ops_get_adverse_events through the caldova-ops MCP server on the gateway, each labelled with its result, and answers the user. caldova-ops and caldova-api federate the Caldova Ops MCP endpoint and OpenAPI document." width="960">

| | |
|---|---|
| You build | The `caldova-ops` MCP server on your gateway (federating Caldova's MCP backend), a `caldova-api` MCP server generated from the **OpenAPI** document of the REST API, the launch agent running entirely through the gateway, and a tool **rate limit** |
| You learn | MCP federation and namespaces, OpenAPI to MCP, how an agent finds tools through the gateway, and how tool traffic is limited per caller |

## Before you start

Find **Caldova Ops MCP server** and **Caldova Ops API** on your lab dashboard. The service is fictional and
keeps its data in memory; `POST <service>/api/reset` restores it.

## Tasks

### Task 1: Federate the Caldova Ops MCP server (10 min)

Register an MCP server named `caldova-ops` on your gateway with Caldova's MCP endpoint as its backend, under the
namespace `ops`. Copy the gateway's endpoint for it. How are the tool names different from the backend's?

### Task 2: Turn a REST API into tools (10 min)

Register a second MCP server named `caldova-api`, whose backend is the **OpenAPI document** of the Caldova Ops
REST API, under the namespace `supply`. Which tools appear, and where do their names come from?

### Task 3: Run the launch agent (15 min)

The agent in `src/agent/launch_agent.py` lists the tools of `caldova-ops` through the gateway, offers them to the
`caldova-agent` model alias and runs the tool calls the model asks for. Run it:

```bash
cd 03-Azure/01-04-AI/16_AI_Gateway/src
uv run python agent/launch_agent.py "Is Aurelis ready to launch? Check released stock, open notices and new adverse events."
```

Which tools did it call? Is Aurelis ready? Optionally, connect **VS Code** or **GitHub Copilot** to the same
`caldova-ops` endpoint and ask the same question in chat.

### Task 4: Limit tool traffic (10 min)

Agents loop. Add a **request rate limit** to `caldova-ops`: 5 calls per 30 seconds per caller. Run the agent
twice quickly. What happens to the second run?

### Stretch: agents that live in Foundry

Read how a **Foundry project connects to the gateway** (no model deployments or keys in the project) and how a
**Foundry hosted agent** calls models and tools through the gateway with its own Entra Agent ID. Or point
**Claude Code** or **GitHub Copilot** (bring your own key) at your gateway's models and `caldova-ops` tools.

## Success criteria

- [ ] `caldova-ops` and `caldova-api` are listed under **MCP servers**, each with one backend.
- [ ] Through the gateway, `caldova-ops` lists tools such as `ops_get_batch_inventory`, and `caldova-api` lists
      tools such as `supply_getBatchInventory`.
- [ ] The launch agent answered with released stock (48,000 units), the open notice for the second batch, and the
      adverse events, using only the gateway URL and your key.
- [ ] A fast second run hits the tool rate limit.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `0` tools | The backend URL must end in `/mcp`. Check it with `curl <service>/healthz`. |
| The OpenAPI server has no tools | The gateway must reach `<service>/openapi.json`, and the document needs absolute `servers` URLs (Caldova Ops sets them). |
| The agent stops with "Tool call refused" | That's the rate limit from task 4. Wait 30 seconds. |
| The agent says `Blocked before the model answered` | A content filter stopped the conversation. Challenge 6 explains why. |
| The rate limit doesn't trigger | Policies take about a minute to apply. |

## What you learned

The gateway is a front door for **tools** too. It federates MCP servers under **namespaces**, turns an
**OpenAPI** document into MCP tools without code, and applies keys, limits and logging to tool calls exactly as it
does to model calls. The agent only knows one URL and one credential.

## Learning resources

- [AI Gateway labs: federate MCP tools](https://github.com/Azure/aigateway/tree/main/labs/04-federate-mcp-tools)
- [AI Gateway labs: MCP tool controls](https://github.com/Azure/aigateway/tree/main/labs/05-mcp-tool-controls)
- [AI Gateway labs: agent frameworks](https://github.com/Azure/aigateway/tree/main/labs/15-agent-frameworks)
- [AI Gateway labs: Foundry gateway connection](https://github.com/Azure/aigateway/tree/main/labs/32-foundry-gateway-connection)
- [AI Gateway labs: Foundry hosted agent](https://github.com/Azure/aigateway/tree/main/labs/16-foundry-hosted-agent)
- [AI Gateway labs: Claude Code](https://github.com/Azure/aigateway/tree/main/labs/25-claude-code)
- [AI Gateway labs: GitHub Copilot bring your own key](https://github.com/Azure/aigateway/tree/main/labs/24-github-copilot-byok)

[Walkthrough and expected results](../walkthrough/challenge-05/solution-05.md)
