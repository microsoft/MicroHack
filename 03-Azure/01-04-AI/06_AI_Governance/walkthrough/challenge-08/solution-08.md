# Solution 08 — Publish a Foundry Agent as an A2A Endpoint

**[← Back to Challenge 8](../../challenges/challenge-08.md)** · [Home](../../README.md) · [← Solution 07](../challenge-07/solution-07.md) · [Solution 09 →](../challenge-09/solution-09.md)

Duration: 35 min

> [!NOTE]
> This is a **follow-on / optional** challenge. Teams that complete challenges 1–6
> are already successful; treat this as a stretch goal.

> [!IMPORTANT]
> **Coach-facing spoiler content.** Do not share this folder with participants before they
> have attempted the challenge.

## Reference notebook

This challenge is driven by
`challenges/workshop/8. publish-and-use-a2a-endpoint.ipynb`.
The notebook is the upstream Citadel workshop notebook (unchanged apart from its
setup cell, which now also reads configuration from the environment) and is the
authoritative solution — it contains the working code, the expected output, and its own
`📊 Results Summary` cell.

Participants first create `challenges/workshop/.env` with `make_env.py` (see
[Challenge 1, Part A](../../challenges/challenge-01.md#part-a--set-up-your-notebook-environment-15-min)).
The notebook reads its configuration from `.env` and falls back to `azd env get-value`.

## Expected end state

- [ ] The HR prompt agent was created on `gpt-4.1` and its A2A endpoint was enabled, with the `v1.0` agent card verified (step 8).
- [ ] Public network access on the Foundry account was re-disabled (step 9) **before** publishing through APIM.
- [ ] An APIM API, product, and subscription were created (steps `10.1`–`10.4`) fronting the agent's A2A JSON-RPC runtime URL.
- [ ] Both calls in step 11 (agent card `GET` and JSON-RPC `message/send` `POST`) succeed through APIM using only the subscription key — with the Foundry account still privately-networked.

## 🛠️ Task-by-task walkthrough

### Task 1 · Create the agent and its A2A endpoint

- The notebook resolves the spoke Foundry account from `A2A_FOUNDRY_ACCOUNT_NAME` in `.env`,
  turns public network access on, and creates the `hr-assistant` prompt agent on `gpt-4.1`.
  The create cell can retry a few times with `403 Public access is disabled` while the network
  change propagates.
- Steps 6 to 8 enable the A2A endpoint and verify the agent card (protocol versions 0.3 and 1.0).

### Task 2 · Network posture

- Step 9 finds no private endpoint in the lab and leaves public access on. Upstream it would make
  the account private-only and APIM would use its private endpoint.

### Task 3 · Publish through APIM and call it

- Step 10 creates the APIM API (JSON-RPC and agent-card operations), attaches a policy that
  authenticates to Foundry with the APIM managed identity, and creates the access contract.
- Step 11 gets the agent card and sends `message/send` with only the subscription key. In the
  dry run the task completed and the agent answered about parental leave.

## 🧭 Coaching notes

- **Common failure:** `404 Agent Not Found` through APIM: the APIM identity lacks **Foundry Agent Consumer** on the spoke account. The lab grants it; if a team re-created resources, re-grant it.
- **Where teams get stuck:** The `403 Public access is disabled` retries during agent creation. Let the cell finish its retries.
- **Good question to ask the room:** What does publishing the agent through APIM add over calling the Foundry A2A endpoint directly?

## ✅ How to verify

- Step 8 prints `Verified agent 'hr-assistant'`.
- Step 11 prints `task state: completed` and the agent's answer.
