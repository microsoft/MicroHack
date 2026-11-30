# Solution 02 — Universal LLM API Across Every Model

**[← Back to Challenge 2](../../challenges/challenge-02.md)** · [Home](../../README.md) · [← Solution 01](../challenge-01/solution-01.md) · [Solution 03 →](../challenge-03/solution-03.md)

Duration: 25 min

> [!IMPORTANT]
> **Coach-facing spoiler content.** Do not share this folder with participants before they
> have attempted the challenge.

## Reference notebook

This challenge is driven by
`challenges/workshop/2. citadel-universal-llm-api-all-models-tests.ipynb`.
The notebook is the upstream Citadel workshop notebook (unchanged apart from its
setup cell, which now also reads configuration from the environment) and is the
authoritative solution — it contains the working code, the expected output, and its own
`📊 Results Summary` cell.

Participants first create `challenges/workshop/.env` with `make_env.py` (see
[Challenge 1, Part A](../../challenges/challenge-01.md#part-a--set-up-your-notebook-environment-15-min)).
The notebook reads its configuration from `.env` and falls back to `azd env get-value`.

## Expected end state

- [ ] An access contract (APIM product + subscription) with `allowedModels = ""` deployed successfully via Bicep.
- [ ] `GET /models/models` returned the live catalogue of models the gateway serves.
- [ ] Every discovered model was classified correctly (embedding vs. `gpt`-style vs. other) and exercised the matching operation — `POST /models/embeddings`, `POST /models/chat/completions`, or the Responses API trio (`/models/responses`, `GET /models/responses/{id}`, `GET /models/responses/{id}/input_items`).
- [ ] The final per-model results table shows no unexpected failures, confirming `allowedModels = ""` does not block any model.

## 🛠️ Task-by-task walkthrough

### Task 1 · Deploy an all-models access contract

- The notebook deploys an access contract (APIM product + subscription) with `allowedModels = ""`,
  which means every model the gateway serves.

### Task 2 · Discover the catalogue

- `GET /models/models` returns the live list of six models. The notebook classifies each one as
  chat or embedding before testing it.

### Task 3 · Test every model

- Chat models get a chat completion, the embedding model gets an embeddings call.
- The bogus-model check is a negative test: `Bogus model correctly rejected by gateway: 400` is a pass.
- In the dry run the per-model results were `total=15, success=15, failure=0` in about 1.5 minutes.

## 🧭 Coaching notes

- **Common failure:** Running this before challenge 1 finished, so the backend pool does not exist yet. Run challenge 1 to the end first.
- **Where teams get stuck:** Reading the bogus-model 400 as a failure. It is the gateway doing its job.
- **Good question to ask the room:** Why expose a model catalogue at the gateway instead of letting each application call Foundry directly?

## ✅ How to verify

- The per-model results cell reports `failure=0`.
- APIM > **Products** shows the all-models contract with an active subscription.
