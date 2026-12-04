# Caldova: Seven Days to Launch with Azure AI Gateway

- [**MicroHack introduction**](#microhack-introduction)
- [**The story**](#the-story)
- [**What you'll build**](#what-youll-build)
- [**Objectives**](#objectives)
- [**Challenges**](#challenges)
- [**Agenda**](#agenda)
- [**Architecture**](#architecture)
- [**Requirements**](#requirements)
- [**Glossary**](#glossary)
- [**Learn more**](#learn-more)
- [**Contributors**](#contributors)

## MicroHack introduction

**Azure AI Gateway** is one front door for the models and tools that your apps and agents use. It publishes
models from Microsoft Foundry and other providers under names you control, federates MCP tools, and applies
keys, Microsoft Entra ID roles, routing, failover, token limits, budgets and telemetry in one place.

In this MicroHack you live through one week at **Caldova Pharmaceuticals**, a fictitious company, as the AI
platform team gets ready for a product launch. Each day brings a new problem from a different team, and each
problem is solved by a gateway capability. By Sunday you have used every core capability of AI Gateway, and you
know which ones you would turn on first in your own organization.

You work in the [AI Gateway portal](https://ai.gateway.azure.com) or the Azure CLI, whichever you prefer: every
walkthrough has both. Small Python samples (a web app, a load tool and an agent) make the effects visible.

> [!NOTE]
> Caldova, its products and its data are fictional. Nothing in this hack is medical advice.

## The story

Caldova launches **Aurelis 10 mg** in seven days, in Sweden, Norway, Germany and the Netherlands. Every team
wants AI for the launch, now:

| Team | Wants |
|---|---|
| **Medical Information** | The **MedInfo Desk**, an assistant that answers pharmacists' product questions |
| **Field Sales** | Talking points for clinics, at scale |
| **Pharmacovigilance** | The biggest model for adverse-event summaries |
| **Supply Chain** | A **launch agent** that checks batches, quality notices and adverse events through tools |

You run the AI platform. Instead of handing out model keys, you put **one gateway** in front of everything.

## What you'll build

<img src="images/seven-days.png" alt="Story map of the seven days: each day's problem and the AI Gateway capabilities that solve it, from opening the front door on Monday to the CFO's cost slide on Sunday, then launch day." width="960">

| Day | Challenge | The problem | AI Gateway capabilities |
|---|---|---|---|
| 1 | [Open the front door](challenges/challenge-01.md) | Every team asks for a model key | Gateway, Foundry import with managed identity, aliases, runtime API keys and rotation, playground, streaming |
| 2 | [Every model, one name](challenges/challenge-02.md) | Try Mistral, give Pharmacovigilance the big model, add embeddings | Multi-provider aliases, weighted canary, CEL conditions, embeddings, auto model selection (stretch) |
| 3 | [Nothing goes down](challenges/challenge-03.md) | The launch deployment throttles | Failure rules, retries, temporary exclusion |
| 4 | [Who pays for this?](challenges/challenge-04.md) | One team starves the others and blows its budget | Token limits and cost budgets per caller, overrides, gateway baselines (stretch) |
| 5 | [Agents get tools](challenges/challenge-05.md) | Agents need tools, through the same front door | MCP federation, OpenAPI to MCP, tool rate limits, agent frameworks, Foundry connection (stretch) |
| 6 | [Trust no one](challenges/challenge-06.md) | A prompt injection and a social-engineered agent | Blocked tools, content safety, Entra ID with scoped runtime roles, backend managed identity |
| 7 | [Show me the money](challenges/challenge-07.md) | The CFO wants a cost slide | OpenTelemetry monitoring, estimated cost, chargeback with KQL |
| | [Finish](challenges/finish.md) | Launch day | What you built, and the capabilities beyond the lab |

## Objectives

After this MicroHack you will be able to:

- Create an AI Gateway and publish Foundry models through it with a managed identity, without keys.
- Give every app its own key or Entra ID role, and rotate keys without downtime.
- Route one model name across models and providers with weights, conditions and failover.
- Protect shared capacity and budgets with token and cost limits per caller.
- Publish MCP servers and REST APIs as governed tools for agents.
- Apply defense in depth for agents: blocked tools, content filtering and least-privilege identities.
- Monitor usage, cost and policy impact, and build a chargeback report.

## Challenges

Each challenge has a story, tasks, success criteria and troubleshooting. Coaches and stuck teams can use the
walkthroughs, which show both the portal and the CLI path and the results we got when we ran them.

| Challenge | Walkthrough |
|---|---|
| [Challenge 1: Open the front door](challenges/challenge-01.md) | [Solution 1](walkthrough/challenge-01/solution-01.md) |
| [Challenge 2: Every model, one name](challenges/challenge-02.md) | [Solution 2](walkthrough/challenge-02/solution-02.md) |
| [Challenge 3: Nothing goes down](challenges/challenge-03.md) | [Solution 3](walkthrough/challenge-03/solution-03.md) |
| [Challenge 4: Who pays for this?](challenges/challenge-04.md) | [Solution 4](walkthrough/challenge-04/solution-04.md) |
| [Challenge 5: Agents get tools](challenges/challenge-05.md) | [Solution 5](walkthrough/challenge-05/solution-05.md) |
| [Challenge 6: Trust no one](challenges/challenge-06.md) | [Solution 6](walkthrough/challenge-06/solution-06.md) |
| [Challenge 7: Show me the money](challenges/challenge-07.md) | [Solution 7](walkthrough/challenge-07/solution-07.md) |

## Agenda

About six hours, for example:

| Time | Session |
|---|---|
| 0:00 | Welcome and the [tech talk](techtalk/README.md): Caldova's week in 15 minutes |
| 0:30 | Challenge 1 |
| 1:15 | Challenge 2 |
| 2:00 | Challenge 3 |
| 2:30 | Break |
| 3:00 | Challenge 4 |
| 3:45 | Challenge 5 |
| 4:30 | Challenge 6 |
| 5:25 | Challenge 7 |
| 6:10 | Finish and wrap-up |

Challenges 1 to 4 build on each other. Challenges 5 to 7 need challenge 1 and the aliases from challenge 2.

## Architecture

<img src="images/architecture.png" alt="Architecture: the MedInfo Desk, the launch traffic tool and the launch agent call the Azure AI Gateway that you create. The gateway applies keys and Entra ID roles, policies and aliases, reaches the Microsoft Foundry models with its managed identity, federates the Caldova Ops MCP server and REST API as MCP servers, and exports OpenTelemetry to Application Insights. The lab automation deploys Foundry, Caldova Ops and Application Insights." width="960">

| Component | Provided by | Used in |
|---|---|---|
| Microsoft Foundry account with six model deployments | Lab automation | All challenges |
| Caldova Ops service (MCP server and REST API, fictional data) | Lab automation, as a Container App | Challenges 5 to 7 |
| Application Insights and Log Analytics, prepared for OpenTelemetry | Lab automation | Challenge 7 |
| **Azure AI Gateway** | **You**, in challenge 1 | All challenges |
| MedInfo Desk, launch traffic tool, launch agent | This repository, [`src/`](src/) | All challenges |

Every model call takes the same path through the gateway. Each check either stops the request with a clear status
code or hands it on:

<img src="images/request-pipeline.png" alt="One request through the gateway: authenticate (401 for a bad key, 403 without a runtime role), policies (429 token limit, 403 cost limit, 400 content safety once enforced), alias routing by priority, weight and condition, failover on 429, then the backend model; the response carries the served model and usage, and telemetry goes to Application Insights." width="960">

The diagrams are rendered from the specs in [`images/src/`](images/src/).

## Requirements

### On the MicroHack platform

Your coach gives you a lab account. Your lab dashboard shows everything you need: the region, a suggested
gateway name, the Foundry account, the Caldova Ops endpoints and the Application Insights resource. You are
**Owner** of your lab resource group. What the platform deploys is described in
[labautomation/README.md](labautomation/README.md).

### Your workstation

Use one of these, all with the Azure CLI, the `aigateway` extension, Python 3.12 and `uv` ready:

- **GitHub Codespaces:** on the repository page, select **Code** > **Codespaces** > **...** > **New with
  options**, and pick the dev container **03-azure-01-04-ai-16-ai-gateway**.
- **Dev container:** open the repository in VS Code with the Dev Containers extension and pick the same
  configuration.
- **Your own machine:** install the [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli), the
  `aigateway` extension (`curl -fsSL https://aka.ms/aigateway-cli-install | sh`, or
  `irm https://aka.ms/aigateway-cli-install-ps | iex` on Windows), Python 3.12, [uv](https://docs.astral.sh/uv/)
  and `jq`.

You also need a browser for the [AI Gateway portal](https://ai.gateway.azure.com).

### Your own subscription

You can run the hack in your own subscription with
[labautomation/deploy-lab.ps1](labautomation/deploy-lab.ps1), see
[labautomation/README.md](labautomation/README.md#run-it-yourself). You need **Owner** on a resource group in a
region where the models are available (the hack uses Sweden Central).

## Glossary

| Term | Meaning |
|---|---|
| **Gateway** | The Azure AI Gateway resource: one runtime URL for models and tools. |
| **Model provider** | A backend the gateway calls, such as a Foundry account. |
| **Backend model** | The gateway's record of one deployment at a provider. |
| **Alias** | The callable model name that apps send, routing to one or more backend models. |
| **Runtime API key** | A gateway key for one app, with a primary and a secondary value. |
| **Runtime role** | An Entra ID role to invoke models or tools: AI Gateway Models User, Tools User or User. |
| **MCP server** | A gateway endpoint that federates MCP or OpenAPI backends as tools. |
| **Policy** | A control on a model, alias, MCP server or the whole gateway: token limit, cost limit, rate limit, content safety, IP filter. |
| **Failure rule** | A CEL condition on a backend response that makes the gateway retry on another backend. |

## Learn more

- [AI Gateway portal and documentation](https://ai.gateway.azure.com)
- [AI Gateway labs](https://github.com/Azure/aigateway/tree/main/labs): one lab per capability, with portal, CLI,
  Bicep and Terraform tracks
- [Model Context Protocol](https://modelcontextprotocol.io)

## Contributors

- Digvijay Chauhan
