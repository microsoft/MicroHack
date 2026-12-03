# Challenge 1: Open the front door

**[Home](../README.md)** - [Next Challenge >](challenge-02.md)

## The story: Day 1, Monday

Caldova Pharmaceuticals launches **Aurelis 10 mg** in seven days. Every team wants AI for the launch, and
every team has already started: Medical Information wants an assistant for pharmacists' questions, Field Sales
wants talking points, Pharmacovigilance wants help with adverse-event reports, and Supply Chain wants an agent
that checks batches. Each of them asked for "a key to the model".

You run the AI platform. Today you give them **one front door** instead: an **Azure AI Gateway** in front of
Caldova's models. Apps call a name the platform team controls, with a key the platform team can rotate, and
the models behind it can change without anyone changing code.

## What you'll build and learn

<img src="../images/challenge-01.png" alt="Day 1: the MedInfo Desk calls the caldova-chat alias with its own runtime API key, medinfo-desk. Both caldova-chat and caldova-agent point to the gpt-5-mini backend model, which the gateway imported from Microsoft Foundry and reaches with its managed identity. Numbers match the tasks, ending with key rotation." width="960">

| | |
|---|---|
| You build | Your AI Gateway, Caldova's models imported from Microsoft Foundry, the `caldova-chat` alias, a runtime API key for the MedInfo Desk app, and the MedInfo Desk running against your gateway |
| You learn | What a gateway, a backend model, an alias and a runtime API key are; how the gateway reaches Foundry with its managed identity; how to read what the gateway did with a call; streaming through the gateway |

## Before you start

Your lab environment already has (see the credentials on your lab dashboard):

- A **Microsoft Foundry** account with Caldova's model deployments: `gpt-5-mini`, `gpt-5.4-mini`, `gpt-6.1-sol`,
  `mistral-medium-3-5`, `text-embedding-3-small` and a deliberately tiny `gpt-5-mini-tiny`.
- The **Caldova Ops** service, which you use from challenge 5.
- A suggested gateway name and the region to use.

Open this repository in GitHub Codespaces or the dev container (see [the home page](../README.md#requirements)),
then sign in with `az login`.

## Tasks

### Task 1: Create the gateway (10 min)

Create an AI Gateway in your lab resource group and region, with the name from your dashboard. Use the
[AI Gateway portal](https://ai.gateway.azure.com) or the Azure CLI `aigateway` extension. Keep the system-assigned
managed identity and public network access on. Provisioning takes a few minutes.

### Task 2: Import Caldova's models (10 min)

Import the model deployments from your Foundry account into the gateway, authenticated with the gateway's
**managed identity**. Don't create an alias for each model: you publish your own names next.

Find out which role the gateway's identity got on the Foundry account, and why no Foundry key is involved.

### Task 3: Publish `caldova-chat` and `caldova-agent` (5 min)

Create a model alias named `caldova-chat` that points to `gpt-5-mini`. This is the name every Caldova app will
use. Try it in the portal's playground. Create a second alias, `caldova-agent`, also on `gpt-5-mini`: the launch
agent will use it from challenge 5.

### Task 4: Give MedInfo Desk its own key (5 min)

Create a runtime API key named `medinfo-desk`. Copy `.env.example` to `.env` at the root of this hack and set
`AI_GATEWAY_URL` (your gateway's runtime URL) and `AI_GATEWAY_API_KEY`.

> [!IMPORTANT]
> Never commit `.env`. It is in `.gitignore`.

### Task 5: Run the MedInfo Desk (10 min)

```bash
cd 03-Azure/01-04-AI/16_AI_Gateway/src
uv sync
uv run uvicorn apps.medinfo_desk.main:app --port 8000
```

Open the app (in Codespaces, the **Ports** tab opens it for you) and ask: *"How should pharmacies store
Aurelis 10 mg, and when is it available in Norway?"*

The **Gateway inspector** on the right shows what the gateway did with each call. Which model served it? How
many tokens did it use? What do the `x-ratelimit-*` headers tell you? Then tick **Stream** and ask again:
when did the first words arrive?

### Task 6: Rotate the key without downtime (5 min)

A developer pasted the `medinfo-desk` key into a chat. Rotate it without breaking the app: move the app to the
other value of the key, regenerate the leaked one, and confirm the app still works.

## Success criteria

- [ ] Your gateway shows **Succeeded**, and its backend models list Caldova's six deployments.
- [ ] `caldova-chat` answers in the playground and in the MedInfo Desk, and `caldova-agent` exists.
- [ ] You can explain the difference between `caldova-chat` (an alias) and `gpt-5-mini` (a backend model).
- [ ] You found the served model, the token usage and the rate limit headers in the Gateway inspector.
- [ ] You rotated the key and the app kept working.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `401` from the gateway | The key is wrong or was regenerated. Copy it again from **Access** > **API keys**. |
| `404` with "model not found" | The `model` in the request must be the alias name, `caldova-chat`, not the deployment name. |
| `401` or `403` from the backend right after the import | The gateway's role on Foundry takes a few minutes to propagate. Wait and retry. |
| `uv sync` cannot reach the package index | Check your proxy settings, or set `UV_DEFAULT_INDEX` to your organization's mirror. |

## What you learned

Apps no longer hold model keys or model names. They call **one gateway** with **their own key**, and they ask
for a **name you publish**. The gateway reaches Foundry with its **managed identity**, so there is no Foundry key
to leak, and the response headers tell you which model actually answered.

## Learning resources

- [AI Gateway labs: provision a gateway](https://github.com/Azure/aigateway/tree/main/labs/01-provision-gateway)
- [AI Gateway labs: first model call](https://github.com/Azure/aigateway/tree/main/labs/02-first-model-call)
- [AI Gateway labs: runtime API keys](https://github.com/Azure/aigateway/tree/main/labs/10-api-keys)
- [AI Gateway labs: streaming responses](https://github.com/Azure/aigateway/tree/main/labs/23-streaming-responses)

[Walkthrough and expected results](../walkthrough/challenge-01/solution-01.md)
