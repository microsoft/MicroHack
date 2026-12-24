# Solution 1 — Set Up and Explore

**[← Back to Challenge 1](../../challenges/challenge-01.md)** · [Home](../../README.md)

This walkthrough confirms a correct setup. There is no agent to build yet.

## Expected end state

- Signed in to the Azure portal and GitHub with the Hackbox lab account; the
  `microhack` repository forked under a unique name (e.g. `microhack-labuser-0001`).
- Codespace (or local Dev Container) built from the
  **Azure / AI / Inventory Planning Agentic** configuration — `python --version`
  shows 3.12, `uv --version` and `az --version` work, and `src/.venv` exists.
- `az login` completed in the Codespace terminal.
- `src/.env` populated from the lab dashboard:
  ```
  PROJECT_ENDPOINT=https://inva-xxxxxxxxxxxx.services.ai.azure.com/api/projects/inventory-hack
  MODEL_DEPLOYMENT_NAME=gpt-5.4-mini
  COSMOS_ENDPOINT=https://inv-cos-xxxxxxxxxxxx.documents.azure.com:443/
  REASONING_EFFORT=minimal
  ```
- The Foundry portal shows `gpt-5.4-mini` = *Succeeded* under **Models + endpoints**.
- The planner console loads on port 8000 and shows populated **Current exposure**
  and **Order book** panels (from Cosmos, seeded on first load — no agent required).

## Verify the data layer without any agent

The console's **Current exposure** panel is served straight from the governed Cosmos
store (the `/api/state` endpoint → `list_low_stock`) — no agent required. Expect leaf
blowers (`P004`) and chainsaws (`P005`) at Portland (`ST03`) and Seattle (`ST04`)
flagged `CRITICAL`, plus a few `AT_RISK` rows. These numbers are seeded
deterministically by `inventory_store.py`, so they are stable every run.

## Why the console still works before Challenge 2

`ui/app.py` serves the page and the `/api/state` snapshot from the bundled data.
The `/api/sense|plan|propose|approve` endpoints create the orchestrator lazily and
return a friendly `503 {"error": ...}` until the agents exist — so the shell loads,
and each step lights up as you build its agent.

## Common issues

| Symptom | Cause / fix |
|---------|-------------|
| `python` / `uv` not found, no `src/.venv` | Codespace created with the default config (*Create codespace on main*). Recreate it via **New with options...** → **Azure / AI / Inventory Planning Agentic**. |
| `PROJECT_ENDPOINT is not set` | `.env` missing or not in `src/` — the console reads it via `config.py`. |
| Panels say `not connected`, or Cosmos returns 403 | Confirm `COSMOS_ENDPOINT` is set and the Codespace is signed in with the Hackbox account. New Cosmos data-role assignments can take up to 15 minutes to propagate; keep `uvicorn` running, wait, and reload. If the error persists, capture the terminal traceback before manually repairing anything. |
| `uvicorn` fails at startup with Cosmos `Resource Not Found` | A container is missing from the `inventory` database. Labs provisioned before the lab automation verified each container could occasionally miss one (usually `products`). Run `az cosmosdb sql container list -a <account> -g <rg> -d inventory --query "[].name" -o tsv` and create any missing one with its exact partition key: `az cosmosdb sql container create -a <account> -g <rg> -d inventory -n <name> -p <key>`. Keys: `products`, `inventory`, `demand` use `/productId`; `stores` `/storeId`; `suppliers` `/supplierId`; `signals` `/signalId`; `orders` `/orderId`. Restart `uvicorn`; the app seeds the new container. |
| Panels are empty for another reason | A Python import error is the likely cause — check the `uvicorn` terminal output. |
| Port 8000 not forwarded | Open the **Ports** tab and forward 8000 manually. |
