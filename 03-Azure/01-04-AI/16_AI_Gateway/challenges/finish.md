# Finish: Launch day

**[< Previous Challenge](challenge-07.md)** - **[Home](../README.md)**

## Aurelis is live

It's Monday morning. Pharmacists ask the MedInfo Desk about storage, Field Sales drafts clinic notes inside its
budget, the launch agent checks stock through tools it can read but not misuse, and the platform team watches
one dashboard. Nobody holds a model key, and no app knows which model answers it.

## What you built in seven days

| Day | You built | AI Gateway capability |
|---|---|---|
| 1 | One front door | Gateway, Foundry import with managed identity, aliases, runtime API keys and rotation, streaming |
| 2 | Every model, one name | Weighted canary across providers, CEL conditions, embeddings |
| 3 | Nothing goes down | Failure rules, retries and temporary exclusion |
| 4 | Who pays for this | Token limits and cost budgets per caller, with overrides |
| 5 | Agents get tools | MCP federation, OpenAPI to MCP, tool rate limits |
| 6 | Trust no one | Blocked tools, content safety, Entra ID with scoped runtime roles, backend identity |
| 7 | Show me the money | OpenTelemetry monitoring, estimated cost, chargeback |

## Beyond the lab

These capabilities need a licence, another tenant setting or a production network, so the lab doesn't cover
them. Each has an official lab:

| Capability | Why it matters for Caldova | Lab |
|---|---|---|
| Private networking | Keep model and tool traffic off the internet | [18](https://github.com/Azure/aigateway/tree/main/labs/18-private-networking) |
| Enterprise reference | Production-shaped Bicep or Terraform, from dev to prod | [21](https://github.com/Azure/aigateway/tree/main/labs/21-enterprise-reference) |
| Agent hooks | Your own allow or deny decision on every tool call | [30](https://github.com/Azure/aigateway/tree/main/labs/30-agent-hooks) |
| Tool threat protection | Microsoft Defender and Purview evaluate tool calls | [19](https://github.com/Azure/aigateway/tree/main/labs/19-tool-threat-protection) |
| Agent 365 governance | Block a tool for every agent from the Microsoft 365 admin center | [20](https://github.com/Azure/aigateway/tree/main/labs/20-agent-365-governance) |
| Microsoft 365 Copilot on behalf of the user | Copilot calls Caldova's tools as the signed-in user | [33](https://github.com/Azure/aigateway/tree/main/labs/33-copilot-obo-mcp) |
| Coding agents | GitHub Copilot, Claude Code and others on your gateway | [17](https://github.com/Azure/aigateway/tree/main/labs/17-coding-agent-plugin), [24](https://github.com/Azure/aigateway/tree/main/labs/24-github-copilot-byok), [25](https://github.com/Azure/aigateway/tree/main/labs/25-claude-code) |
| Decision models | Typed, fast triage decisions behind the same gateway | [31](https://github.com/Azure/aigateway/tree/main/labs/31-jev-decisions) |

## Clean up

If you used your own subscription, delete the resource group. On the MicroHack platform, your coach removes the
lab environment.

## Thank you

Thank you for joining this MicroHack. Please share your feedback with your coach.
