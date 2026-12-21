# Solution 01 — Onboard a New LLM Backend

**[← Back to Challenge 1](../../challenges/challenge-01.md)** · [Home](../../README.md) · [Solution 02 →](../challenge-02/solution-02.md)

Duration: 35 min

> [!IMPORTANT]
> **Coach-facing spoiler content.** Do not share this folder with participants before they
> have attempted the challenge.

## Reference notebook

This challenge is driven by
`challenges/workshop/1. llm-backend-onboarding-runner.ipynb`.
The notebook is the upstream Citadel workshop notebook (unchanged apart from its
setup cell, which now also reads configuration from the environment) and is the
authoritative solution — it contains the working code, the expected output, and its own
`📊 Results Summary` cell.

Participants first create `challenges/workshop/.env` with `make_env.py` (see
[Challenge 1, Part A](../../challenges/challenge-01.md#part-a--set-up-your-notebook-environment-15-min)).
The notebook reads its configuration from `.env` and falls back to `azd env get-value`.

## Expected end state

- [ ] The notebook generated a `.bicepparam` file describing your backend, auth type, and per-model metadata.
- [ ] The LLM backend onboarding Bicep deployment succeeded and the backend pool + `get-available-models` policy fragment are visible in APIM.
- [ ] `GET /deployments` (Foundry integration) returns your onboarded model.
- [ ] The deployed model responds successfully via the Universal LLM API, the Azure OpenAI API, the Azure OpenAI Python SDK, and a streaming request.

## 🛠️ Task-by-task walkthrough

### Task 1 · Set up the notebook environment (Part A)

- `uv sync` in `challenges/workshop`, `az login` as the lab user, then
  `uv run python make_env.py --resource-group <ResourceGroup>`. Expected: `OK - 1 backend, 6 models`.
- The first setup cell prints the resource group, the location and
  `LLM Backends: 1 backend(s) configured`. That proves `.env` is read.

### Task 2 · Onboard the backend (sections 0 to 8)

- Sections 0 to 4 read the current APIM backend pools and find the APIM managed identity.
- Section 5 writes `llm-backends-generated-local.bicepparam`; section 6 deploys the
  `llm-backend-onboarding` Bicep into the lab resource group (2 to 3 minutes).
- Sections 7 and 8 confirm the backend pool and the `get-available-models` policy fragment.

### Task 3 · Test the models

- `GET /deployments` lists the six models.
- The chat tests pass for the five chat models. The embedding model is skipped in the chat
  tests (`Skipping 'text-embedding-3-large': embedding model, not a chat model`).
- Why it matters: onboarding is declarative. The gateway, not each application, decides which
  backends serve which models.

In the dry run the whole notebook ran in about 3 minutes without errors.

## 🧭 Coaching notes

- **Common failure:** `az account show` is not the lab user (corporate account still signed in), which shows up as `ResourceGroupNotFound`; or Jupyter was started before `.env` existed. Fix the sign-in, then restart the kernel.
- **Where teams get stuck:** Section 6 looks idle for 2 to 3 minutes while Bicep deploys. Let it finish. In the go-further task, remember that re-running the notebook replaces **all** registered backends with the ones in the config.
- **Good question to ask the room:** If `gpt-4.1` should be served from a second region first, what would you change, and who should own that change: the application team or the platform team?

## ✅ How to verify

- In the portal, APIM > **Backends** shows the hub Foundry backend pool, and APIM >
  **Policy fragments** contains `get-available-models`.
- The notebook's test cells show ✅ for every chat model and the streaming test prints tokens.
