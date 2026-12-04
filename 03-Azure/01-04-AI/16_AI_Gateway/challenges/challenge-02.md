# Challenge 2: Every model, one name

**[< Previous Challenge](challenge-01.md)** - **[Home](../README.md)** - [Next Challenge >](challenge-03.md)

## The story: Day 2, Tuesday

The MedInfo Desk works, and now everyone has opinions. The European team wants to try **Mistral** for the
German and Dutch markets. Pharmacovigilance says their case summaries need the **largest model** Caldova has.
And the search team needs **embeddings** for the approved-answer library.

Nobody wants to change their app every time the platform team changes its mind. So the apps keep calling one
name, `caldova-chat`, and the gateway decides which model answers.

## What you'll build and learn

<img src="../images/challenge-02.png" alt="Day 2: caldova-chat becomes a routing pool. Pharmacovigilance requests match a condition and go to gpt-6.1-sol at priority 0; everyone else gets an 80/20 canary between gpt-5-mini and mistral-medium-3-5 at priority 1. The search team calls caldova-embed for text-embedding-3-small." width="960">

| | |
|---|---|
| You build | `caldova-chat` as a routing pool: an 80/20 **canary** between `gpt-5-mini` and `mistral-medium-3-5`, plus a **condition** that sends Pharmacovigilance requests to `gpt-6.1-sol`; and a `caldova-embed` alias for embeddings |
| You learn | Priorities and weights, CEL backend conditions, how to prove which model served a request, and how one gateway URL serves chat and embeddings from different providers |

## Tasks

### Task 1: Canary a second provider (15 min)

Change `caldova-chat` so that about 80% of requests go to `gpt-5-mini` and about 20% to `mistral-medium-3-5`,
without changing anything in the MedInfo Desk.

Send 20 requests and count which model answered each one. Hint: the launch-traffic tool does the counting:

```bash
cd 03-Azure/01-04-AI/16_AI_Gateway/src
uv run python tools/launch_traffic.py --alias caldova-chat --requests 20 --concurrency 4
```

Which header tells you the served model, and what do you do for a provider that doesn't set it?

### Task 2: Pharmacovigilance gets the big model (15 min)

Requests that carry the header `x-caldova-team: pharmacovigilance` must always go to `gpt-6.1-sol`. Everything
else keeps the canary. Prove both paths with `curl`, or with the MedInfo Desk and a header of your choice.

### Task 3: Embeddings behind their own name (10 min)

Publish `text-embedding-3-small` as `caldova-embed`. Create an embedding for *"Aurelis storage below 25 C"*
through the gateway and note its size and token count.

### Stretch: let the gateway choose (optional)

Read about **auto model selection** (Model Router behind an alias) and **session affinity**. When would
Caldova want the gateway to pick the model per prompt, and when must a conversation stay on one model?

## Success criteria

- [ ] `caldova-chat` has three backend models: `gpt-6.1-sol` with a condition at priority 0, and `gpt-5-mini`
      (weight 80) and `mistral-medium-3-5` (weight 20) at priority 1.
- [ ] Your 20-request run shows both `gpt-5-mini` and `mistral-medium-3-5`.
- [ ] Pharmacovigilance requests are served by `gpt-6.1-sol`, and other requests are not.
- [ ] `caldova-embed` returns a 1536-dimension vector.
- [ ] The MedInfo Desk never changed.

## Troubleshooting

| Symptom | Fix |
|---|---|
| All 20 requests went to one model | Weights are relative within the **same priority**. Put both canary models at the same priority. |
| The condition never matches | Header names are lowercase in CEL: `request.headers['x-caldova-team'][0]`. Over the API, wrap the expression in `@cel(...)`; the portal adds it for you. |
| The served model is empty for some calls | Some providers, like Mistral, don't set `x-ms-served-model`. Read the `model` field of the response body. |
| `caldova-embed` refuses chat requests | An alias only accepts the API formats its models share. Embeddings and chat need separate aliases. |

## What you learned

An alias is a **routing pool**. **Priority** picks the tier, **weight** splits traffic inside a tier, and a CEL
**condition** includes a model only for the requests that match. You can canary a new provider or give one team a
bigger model without touching any app.

## Learning resources

- [AI Gateway labs: priority and weighted routing](https://github.com/Azure/aigateway/tree/main/labs/22-model-routing)
- [AI Gateway labs: conditions and session affinity](https://github.com/Azure/aigateway/tree/main/labs/27-conditional-routing)
- [AI Gateway labs: embeddings](https://github.com/Azure/aigateway/tree/main/labs/26-embeddings)
- [AI Gateway labs: auto model selection](https://github.com/Azure/aigateway/tree/main/labs/28-auto-model-selection)
- [AI Gateway labs: multi-provider aliases](https://github.com/Azure/aigateway/tree/main/labs/03-multi-provider-aliases)

[Walkthrough and expected results](../walkthrough/challenge-02/solution-02.md)
