# Solution 07 — Build a Governed Hosted Agent with AGT

**[← Back to Challenge 7](../../challenges/challenge-07.md)** · [Home](../../README.md) · [← Solution 06](../challenge-06/solution-06.md) · [Solution 08 →](../challenge-08/solution-08.md)

Duration: 40 min

> [!NOTE]
> This is a **follow-on / optional** challenge. Teams that complete challenges 1–6
> are already successful; treat this as a stretch goal.

> [!IMPORTANT]
> **Coach-facing spoiler content.** Do not share this folder with participants before they
> have attempted the challenge.

## Reference notebook

This challenge is driven by
`challenges/workshop/7. citadel-hosted-agent-with-agt.ipynb`.
The notebook is the upstream Citadel workshop notebook (unchanged apart from its
setup cell, which now also reads configuration from the environment) and is the
authoritative solution — it contains the working code, the expected output, and its own
`📊 Results Summary` cell.

Participants first create `challenges/workshop/.env` with `make_env.py` (see
[Challenge 1, Part A](../../challenges/challenge-01.md#part-a--set-up-your-notebook-environment-15-min)).
The notebook reads its configuration from `.env` and falls back to `azd env get-value`.

## Expected end state

- [ ] The hosted agent container built and pushed via `az acr build`, and the agent deployed to your spoke Foundry project.
- [ ] The agent's managed identity received the RBAC it needs (step `5a`) and the agent responds to a basic invocation (step `6️⃣`).
- [ ] Step `6a` proves the AGT policy actually enforces governance — an SSN-disclosure or 3rd-party salary request is denied rather than answered.
- [ ] A multi-turn conversation and a streaming response both work end-to-end.
- [ ] You can find `agt.audit.event` trace records in Application Insights for a denied request.

## 🛠️ Task-by-task walkthrough

### Task 1 · Build and deploy the hosted agent

- The notebook generates the agent source, builds the image with `az acr build` (no local Docker)
  and deploys it as a hosted agent version in the spoke Foundry project.
- Step `5a` assigns the RBAC the agent identity needs.

### Task 2 · Prove the governance

- Step `6a` sends three requests the AGT policy must refuse: an SSN, another employee's salary,
  and a user deletion. In the dry run all three returned `BLOCKED → Policy violation`.
- A normal question (401(k) match) is answered.

### Task 3 · Conversations and audit

- Multi-turn and streaming conversations work end to end.
- AGT decisions are exported to Application Insights as `agt.audit.event` traces.

In the dry run the notebook ran in about 7 minutes without errors.

## 🧭 Coaching notes

- **Common failure:** A `403` right after step `5a`: role assignments take a minute or two to propagate. Wait and re-run the cell.
- **Where teams get stuck:** `az acr build` takes 2 to 4 minutes with little output.
- **Good question to ask the room:** When should a rule live in the agent (AGT policy) and when at the gateway (APIM policy)?

## ✅ How to verify

- Step `6a` shows three `BLOCKED` lines and one allowed answer.
- Application Insights > **Transaction search** finds an `agt.audit.event` record for a denied request.
