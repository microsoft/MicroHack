# Solution 04 — Drive Access Contracts from Agent Frameworks

**[← Back to Challenge 4](../../challenges/challenge-04.md)** · [Home](../../README.md) · [← Solution 03](../challenge-03/solution-03.md) · [Solution 05 →](../challenge-05/solution-05.md)

Duration: 30 min

> [!IMPORTANT]
> **Coach-facing spoiler content.** Do not share this folder with participants before they
> have attempted the challenge.

## Reference notebook

This challenge is driven by
`challenges/workshop/4. citadel-agent-frameworks-tests.ipynb`.
The notebook is the upstream Citadel workshop notebook (unchanged apart from its
setup cell, which now also reads configuration from the environment) and is the
authoritative solution — it contains the working code, the expected output, and its own
`📊 Results Summary` cell.

Participants first create `challenges/workshop/.env` with `make_env.py` (see
[Challenge 1, Part A](../../challenges/challenge-01.md#part-a--set-up-your-notebook-environment-15-min)).
The notebook reads its configuration from `.env` and falls back to `azd env get-value`.

## Expected end state

- [ ] All three agent frameworks are installed and each successfully authenticates against its access contract's API key.
- [ ] Each agent completes a multi-turn conversation relevant to its business domain (sales pricing, HR policies, technical support).
- [ ] The agent-statistics comparison and token-efficiency analysis produce a table comparing all three frameworks.

## 🛠️ Task-by-task walkthrough

### Task 1 · Three frameworks, three contracts

- Microsoft Agent Framework runs the Sales agent with credentials from Key Vault.
- A Foundry agent runs the HR agent through the HR-ChatAgent Foundry connection from challenge 3.
- LangChain runs the Support agent directly against the endpoint with the Support-Bot key.

### Task 2 · Multi-turn conversations

- Each agent completes a short conversation in its own domain (pricing, HR policy, VPN support).
- The Support-Bot contract has the smallest token budget, so the LangChain agent can print
  `Rate limited (429)` and wait for the gateway's `Retry-After` (up to 90 seconds) before it
  continues. That is the contract working.

### Task 3 · Compare the agents

- The statistics cell prints a comparison table and saves `agent_metrics_comparison.png`.
- In the dry run the notebook took about 2.5 minutes plus any throttling waits.

## 🧭 Coaching notes

- **Common failure:** Running this before challenge 3, so the subscription keys do not exist. The notebook does not create contracts.
- **Where teams get stuck:** The 429 waits look like a hang. Let the cell run. *Key Vault unreachable; using APIM credentials instead* is a harmless fallback.
- **Good question to ask the room:** Three frameworks, one gateway: which controls stay identical whatever framework a team picks?

## ✅ How to verify

- The comparison table lists all three agents with token counts.
- No agent printed `failed after 3 attempts`.
