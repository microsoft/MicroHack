# Solution 03 — Access Contracts: Model RBAC & Capacity

**[← Back to Challenge 3](../../challenges/challenge-03.md)** · [Home](../../README.md) · [← Solution 02](../challenge-02/solution-02.md) · [Solution 04 →](../challenge-04/solution-04.md)

Duration: 35 min

> [!IMPORTANT]
> **Coach-facing spoiler content.** Do not share this folder with participants before they
> have attempted the challenge.

## Reference notebook

This challenge is driven by
`challenges/workshop/3. citadel-access-contracts-tests.ipynb`.
The notebook is the upstream Citadel workshop notebook (unchanged apart from its
setup cell, which now also reads configuration from the environment) and is the
authoritative solution — it contains the working code, the expected output, and its own
`📊 Results Summary` cell.

Participants first create `challenges/workshop/.env` with `make_env.py` (see
[Challenge 1, Part A](../../challenges/challenge-01.md#part-a--set-up-your-notebook-environment-15-min)).
The notebook reads its configuration from `.env` and falls back to `azd env get-value`.

## Expected end state

- [ ] All three access contracts (APIM products + subscriptions) deployed successfully via Bicep, each with its own dynamically generated product policy.
- [ ] Requests against each contract respect its `allowedModels` RBAC list.
- [ ] The load test shows throttling behaviour consistent with each contract's `llm-token-limit` capacity allocation.
- [ ] The Foundry connection name(s) for HR-ChatAgent were printed and noted for Challenge 4.

## 🛠️ Task-by-task walkthrough

### Task 1 · Deploy three access contracts

- Sales-Assistant, HR-ChatAgent and Support-Bot each get an APIM product, a subscription and a
  generated product policy with their own `allowedModels` list and `llm-token-limit`.

### Task 2 · Check model RBAC (section 6)

- Sales and HR answer `2 + 2 = 4` with `gpt-5.4-mini`.
- Support-Bot returns `403 access_error`: that contract does not allow `gpt-5.4-mini`. This is the
  expected result, not a bug.

### Task 3 · Load test (section 7)

- In the dry run Sales and HR were not throttled, while Support-Bot returned about 13 successes
  and 15 throttled requests, matching its smaller token budget.
- Note the HR-ChatAgent Foundry connection name printed at the end; challenge 4 uses it.

## 🧭 Coaching notes

- **Common failure:** Treating the Support-Bot 403 as an error. Point teams to the troubleshooting row in the challenge.
- **Where teams get stuck:** A flat load test (no 429s) usually means the team tested the wrong subscription key for the contract.
- **Good question to ask the room:** How would you size `llm-token-limit` per business unit, and who approves a new entry in `allowedModels`?

## ✅ How to verify

- APIM > **Products** shows `LLM-Sales-Assistant-DEV`, `LLM-HR-ChatAgent-DEV` and
  `LLM-Support-Bot-DEV`, each with a subscription.
- The load-test chart shows throttling for Support-Bot only.
