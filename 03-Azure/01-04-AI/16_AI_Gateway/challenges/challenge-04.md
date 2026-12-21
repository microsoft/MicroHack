# Challenge 4: Who pays for this?

**[< Previous Challenge](challenge-03.md)** - **[Home](../README.md)** - [Next Challenge >](challenge-05.md)

## The story: Day 4, Thursday

Field Sales got its own key on Tuesday. On Wednesday night, someone ran a script that drafted talking points for
every clinic in Germany, and the MedInfo Desk slowed to a crawl. Finance asks two questions: how do you stop one
team from starving the others, and how do you keep a team inside its budget?

## What you'll build and learn

<img src="../images/challenge-04.png" alt="Day 4: limits on caldova-chat count per caller. The medinfo-desk key gets 429 with Retry-After above 2,000 tokens a minute, the field-sales key gets 403 once its $0.002 budget is spent, and caldova-agent, which has no limits, keeps answering." width="960">

| | |
|---|---|
| You build | A `field-sales` API key; a **token limit** on `caldova-chat` per caller; a **cost limit** of $5 a day per caller, with a much smaller budget for `field-sales` |
| You learn | How limits count per caller identity, what `429` with `Retry-After` and `403` with an exhausted budget look like, where limits attach (model, alias or gateway), and why estimated cost isn't a billing cap |

## Tasks

### Task 1: A key for Field Sales (5 min)

Create a runtime API key `field-sales` and put its value in `.env` as `FIELD_SALES_API_KEY`.

### Task 2: A token limit per caller (15 min)

Add a **token rate limit** of 2,000 tokens per minute, counted per caller identity, to the `caldova-chat` alias.
Run launch traffic as MedInfo Desk:

```bash
cd 03-Azure/01-04-AI/16_AI_Gateway/src
uv run python tools/launch_traffic.py --alias caldova-chat --requests 20 --concurrency 5
```

What happens, and what does the client get back? Then run the same traffic against `caldova-agent`: why is it
unaffected?

### Task 3: A daily budget, with an override (15 min)

Add a **cost limit** to `caldova-chat`: $5 per day per caller, with an override of **$0.002** for the
`field-sales` key (a tiny budget, so you see it run out). Then run traffic as Field Sales:

```bash
uv run python tools/launch_traffic.py --alias caldova-chat --requests 20 --concurrency 2 --key-env FIELD_SALES_API_KEY
```

When does Field Sales stop, with which status, and when can it try again? Does MedInfo Desk still work?

### Task 4: Try it in the app (5 min)

In the MedInfo Desk, switch **Caller** to `field-sales` and ask a question. What does the Gateway inspector show?

### Stretch: a baseline for everything

Read about **gateway baselines**: limits and guardrails at **Gateway** scope, which apply to every model and MCP
server, including the ones you add later. Which policies would you put in Caldova's baseline, and which on
individual aliases?

## Success criteria

- [ ] MedInfo Desk traffic gets `429` responses with `Retry-After` once it passes 2,000 tokens a minute.
- [ ] `caldova-agent` traffic with the same key is not throttled.
- [ ] Field Sales gets `403` once its budget is spent, while MedInfo Desk keeps working.
- [ ] You can explain why the limits sit on the alias and not on the `gpt-5-mini` backend model.

## Troubleshooting

| Symptom | Fix |
|---|---|
| No `429` | Policies take about a minute to apply. Wait, then run more requests or raise `--concurrency`. |
| Every caller is throttled together | Use **Identity** as the counter dimension: each key and each Entra identity gets its own counter. |
| The Mistral share isn't limited | You put the limit on the `gpt-5-mini` backend model. Put it on the alias to cover every model behind it. |
| `403` for MedInfo Desk too | Your override is on the wrong key. Each key can have one override, and the first match wins. |

## What you learned

Limits belong where the **business decision** lives. A token limit per caller protects everyone from a noisy
neighbour; a cost limit per caller keeps a team inside its budget and answers with `403` when it's spent.
Both count per **identity**, and estimated cost is observed tokens times public prices: a control, not an
invoice.

## Learning resources

- [AI Gateway labs: token limits](https://github.com/Azure/aigateway/tree/main/labs/06-token-limits)
- [AI Gateway labs: cost budgets](https://github.com/Azure/aigateway/tree/main/labs/07-cost-budgets)
- [AI Gateway labs: gateway baselines](https://github.com/Azure/aigateway/tree/main/labs/09-gateway-baselines)

[Walkthrough and expected results](../walkthrough/challenge-04/solution-04.md)
