# Challenge 3: Nothing goes down

**[< Previous Challenge](challenge-02.md)** - **[Home](../README.md)** - [Next Challenge >](challenge-04.md)

## The story: Day 3, Wednesday

Supply Chain wants a dedicated alias for launch day, `caldova-launch`. Finance gave it a small, cheap
deployment, `gpt-5-mini-tiny`, with a quota of a thousand tokens a minute. At the dress rehearsal, the launch
dashboards turn red: the tiny deployment throttles and the apps show errors to pharmacists.

There is plenty of capacity on `gpt-5.4-mini`. The apps shouldn't need to know that. The gateway should.

## What you'll build and learn

<img src="../images/challenge-03.png" alt="Day 3: without a failure rule, the throttled gpt-5-mini-tiny returns 429 to the apps and the backup is never tried. With a failure rule, the gateway retries a 429 on gpt-5.4-mini, all requests succeed, and the tiny deployment is excluded for 30 seconds." width="960">

| | |
|---|---|
| You build | `caldova-launch` with `gpt-5-mini-tiny` preferred and `gpt-5.4-mini` as backup, then a **failure rule** that fails over on `429` and keeps the throttled backend out for 30 seconds |
| You learn | Why priorities alone don't fail over, how failure rules, retries and temporary exclusion work, and how to prove a failover from the client side |

## Tasks

### Task 1: Watch it break (10 min)

Create `caldova-launch` with `gpt-5-mini-tiny` at priority 0 and `gpt-5.4-mini` at priority 1, **without**
failure rules. Then send launch traffic:

```bash
cd 03-Azure/01-04-AI/16_AI_Gateway/src
uv run python tools/launch_traffic.py --alias caldova-launch --requests 20 --concurrency 5
```

How many requests failed, with which status, and what does `Retry-After` say? Why didn't the gateway use the
backup?

### Task 2: Fail over (15 min)

Add a failure rule to `caldova-launch`: when the backend answers `429`, try the next backend and keep the
throttled one out for 30 seconds. Allow up to 3 retries per request. Run the same traffic again.

### Task 3: Prove it (5 min)

Which models served the requests now? Wait a minute and send a single request: which model serves it, and why?

## Success criteria

- [ ] Without failure rules, some requests failed with `429`.
- [ ] With the failure rule, all 20 requests succeed, and most are served by `gpt-5.4-mini`.
- [ ] You can explain priority, failure rule, retry limit and temporary exclusion in one sentence each.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Still `429` with the rule in place | Set **Maximum retries per request** (`maxRetryAttempts`) above 0. With 0, a matching rule has nowhere to send the request. |
| Empty `503` responses | Same cause: the retry limit is 0. |
| No `429` in task 1 | The tiny deployment recovered between runs. Raise `--requests` to 30 and `--concurrency` to 8. |
| Can't tell the tiny model from the backup | That's why the backup is `gpt-5.4-mini`: the served model header shows a different model name. |

## What you learned

Priorities decide **who goes first**, failure rules decide **when to move on**. A CEL rule on the backend
response, a retry limit and a temporary exclusion turn a throttled deployment into a non-event for every app
behind the alias.

## Learning resources

- [AI Gateway labs: model failover](https://github.com/Azure/aigateway/tree/main/labs/29-model-failover)

[Walkthrough and expected results](../walkthrough/challenge-03/solution-03.md)
