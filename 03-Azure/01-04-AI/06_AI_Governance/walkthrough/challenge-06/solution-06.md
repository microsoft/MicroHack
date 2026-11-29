# Solution 06 — Unified AI API Across Providers

**[← Back to Challenge 6](../../challenges/challenge-06.md)** · [Home](../../README.md) · [← Solution 05](../challenge-05/solution-05.md) · [Solution 07 →](../challenge-07/solution-07.md)

Duration: 35 min

> [!IMPORTANT]
> **Coach-facing spoiler content.** Do not share this folder with participants before they
> have attempted the challenge.

## Reference notebook

This challenge is driven by
`challenges/workshop/6. citadel-unified-ai-api-tests.ipynb`.
The notebook is the upstream Citadel workshop notebook (unchanged apart from its
setup cell, which now also reads configuration from the environment) and is the
authoritative solution — it contains the working code, the expected output, and its own
`📊 Results Summary` cell.

Participants first create `challenges/workshop/.env` with `make_env.py` (see
[Challenge 1, Part A](../../challenges/challenge-01.md#part-a--set-up-your-notebook-environment-15-min)).
The notebook reads its configuration from `.env` and falls back to `azd env get-value`.

## Expected end state

- [ ] An access contract deployed successfully and model/deployment discovery lists your models, with a `404` for a non-existent deployment.
- [ ] `POST /unified-ai/openai/deployments/{model}/chat/completions` (Azure OpenAI pattern) and `POST /unified-ai/models/chat/completions` (Foundry inference pattern) both return `200`.
- [ ] A missing API key returns `401`; an invalid API key also returns `401`.
- [ ] A request to an unrecognized path returns `403 PathNotAllowed`, and a request for a model outside `allowedModels` is rejected.
- [ ] The load test shows a mix of `200`/`429` responses, and every `UAIG-*` debug header is present and populated on responses.
- [ ] A streaming request (`stream: true`) returns a `200` SSE response with `UAIG-Is-Streaming: true`.

## 🛠️ Task-by-task walkthrough

### Task 1 · One API, many patterns

- The notebook deploys a test contract (allowed models `gpt-5.2` and `Mistral-Large-3`) on the
  Unified AI API and lists deployments.
- Test 1 (Azure OpenAI pattern) and test 2 (Foundry inference pattern) both route to the hub
  Foundry backend.
- Test 3 creates a response with the Responses API.
- Test 4 (Gemini) is skipped: the lab has no Gemini backend, so that path returns `501 BackendNotConfigured`.

### Task 2 · Gateway behaviour

- Missing and invalid keys return `401` (tests 5 and 10).
- Every response carries `UAIG-*` debug headers (test 7), set by the lab's API-level policy.
- Unknown paths return `403 PathNotAllowed` (test 8), and a model outside the contract is rejected (test 9).
- Streaming returns a `200` server-sent events response (test 11).

In the dry run every test passed except the intentionally skipped Gemini test.

## 🧭 Coaching notes

- **Common failure:** Reading the Gemini skip or its 501 as a failure. No Gemini backend is provisioned in this lab.
- **Where teams get stuck:** The load test (test 6) can show only `200`s if the burst is too small; raise the burst size in that cell to see `429`s.
- **Good question to ask the room:** Which `UAIG-*` headers would you keep in production, and which should be stripped before responses leave the gateway?

## ✅ How to verify

- Test 7 prints `All UAIG debug headers are present and populated!`.
- Test 8 prints three `Correctly blocked with 403 PathNotAllowed` lines.
