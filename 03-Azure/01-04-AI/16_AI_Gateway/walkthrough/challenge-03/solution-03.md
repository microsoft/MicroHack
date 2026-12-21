# Walkthrough Challenge 3: Nothing goes down

**[< Back to Challenge 3](../../challenges/challenge-03.md)** - [Home](../../README.md)

Duration: about 30 minutes. Keep the variables from [challenge 2](../challenge-02/solution-02.md).

## Task 1: Watch it break

**Portal:** **Models** > **Add** > **Alias for existing models**, **Alias name** `caldova-launch`. Select
`gpt-5-mini-tiny` and `gpt-5.4-mini`. Clear **Enable session affinity**. Set **Priority** `0` for
`gpt-5-mini-tiny` and `1` for `gpt-5.4-mini`. Keep **Failure handling** without rules, and **Create**.

**CLI:**

```bash
az aigateway model-alias set -g "$RG" --gateway-name "$GATEWAY" -n caldova-launch \
  --description "Launch day: tiny primary, gpt-5.4-mini backup" \
  --backend-model resource-id="$MODELS/gpt-5-mini-tiny" priority=0 weight=1 \
  --backend-model resource-id="$MODELS/gpt-5.4-mini" priority=1 weight=1 -o none
cd 03-Azure/01-04-AI/16_AI_Gateway/src
uv run python tools/launch_traffic.py --alias caldova-launch --requests 20 --concurrency 5
```

Expected (our run):

```text
Status codes:  200: 16, 429: 4
Errors:        rate_limit_exceeded: 4
Retry-After:   30s (first throttled call)
```

A priority is an **order**, not a failover. Without a failure rule, the gateway returns whatever the chosen
backend answers, errors included.

## Task 2: Fail over

**Portal:** open `caldova-launch`, select **Edit**, go to **Failure handling** > **Add rule**:

- **Rule condition**: `response != null && response.status_code == 429`
- **Same backend retries**: `0`
- **Temporarily exclude the backend after retries**: on, **Exclusion duration (seconds)** `30`
- **Request retry limit** > **Maximum retries per request**: `3`

Select **Save**.

<img src="../../images/portal/caldova-launch-failure-rule.png" alt="The Failure rule 1 dialog of the caldova-launch alias: the CEL condition response.status_code == 429, 0 same backend retries and a 30 second temporary exclusion" width="820">

*caldova-launch > Overview > Failure handling > Show details.*

**CLI:** failure rules go through the management API:

```bash
cat > alias.json <<EOF
{"properties": {
  "description": "Launch day: tiny primary, gpt-5.4-mini backup, fail over on 429",
  "backendModels": [
    {"resourceId": "$MODELS/gpt-5-mini-tiny", "priority": 0, "weight": 1},
    {"resourceId": "$MODELS/gpt-5.4-mini", "priority": 1, "weight": 1}],
  "maxRetryAttempts": 3,
  "failures": [{"when": "@cel(response != null && response.status_code == 429)", "excludeFor": "PT30S"}]}}
EOF
az rest --method put --url "$WS/aliases/caldova-launch?$API" --body @alias.json \
  --query "properties.{retries: maxRetryAttempts, failures: failures}"
rm alias.json
uv run python tools/launch_traffic.py --alias caldova-launch --requests 20 --concurrency 5
```

Expected (our run):

```text
Status codes:  200: 20
Served models: gpt-5.4-mini-2026-03-17: 19, gpt-5-mini-2025-08-07: 1
```

## Task 3: What happened

| Setting | What it did here |
|---|---|
| **Priority** | `gpt-5-mini-tiny` is tried first for every request. |
| **Failure rule** | Its `429` matched `response.status_code == 429`, so the gateway didn't return it. |
| **Maximum retries per request** | Allowed the gateway to send the same request again, to the next backend. |
| **Temporary exclusion** (`PT30S`) | Kept the throttled tiny deployment out of later requests for 30 seconds, so they went straight to the backup. |

That's why most requests show `gpt-5.4-mini`. After 30 quiet seconds the tiny deployment is back in the pool,
and a single request is served by `gpt-5-mini` again.

> [!NOTE]
> The gateway retries only before any output reaches the client. A stream that fails after its first tokens
> isn't retried.

## Learn more

- [Model failover](https://github.com/Azure/aigateway/tree/main/labs/29-model-failover)
