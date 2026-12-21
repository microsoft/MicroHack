# Solution 09 — HR MCP via APIM (Optional / Instructor-Led)

**[← Back to Challenge 9](../../challenges/challenge-09.md)** · [Home](../../README.md) · [← Solution 08](../challenge-08/solution-08.md) · [Finish →](../../challenges/finish.md)

Duration: variable

> [!NOTE]
> This is a **follow-on / optional** challenge. Teams that complete challenges 1–6
> are already successful; treat this as a stretch goal.

> [!IMPORTANT]
> **Coach-facing spoiler content.** Do not share this folder with participants before they
> have attempted the challenge.

## Reference notebook

This challenge is driven by
`challenges/workshop/9. publish-and-use-hr-mcp-via-apim.ipynb`.
The notebook is the upstream Citadel workshop notebook (unchanged apart from its
setup cell, which now also reads configuration from the environment) and is the
authoritative solution — it contains the working code, the expected output, and its own
`📊 Results Summary` cell.

Participants first create `challenges/workshop/.env` with `make_env.py` (see
[Challenge 1, Part A](../../challenges/challenge-01.md#part-a--set-up-your-notebook-environment-15-min)).
The notebook reads its configuration from `.env` and falls back to `azd env get-value`.

## Expected end state

- [ ] You can explain, from section `2️⃣`'s output, which `HR_MCP_*` values are missing and why (the HR MCP backend + Entra app role aren't part of this lab's automation).
- [ ] A delegated token was acquired without ever being printed (step `3️⃣`), and the APIM access contract was created or validated (step `4️⃣`).
- [ ] MCP `initialize`, `tools/list`, and both a read and a write tool call succeed through APIM only (step `7️⃣`).
- [ ] The 6th rapid `tools/call` request within 30 seconds returns `429` (step `8️⃣`).
- [ ] The hosted agent from step `🔟` calls HR MCP tools through APIM using its own managed identity, a fresh Entra token, and the APIM subscription key — not a participant token.

## 🛠️ Task-by-task walkthrough

### Read-through path (default)

- Most teams run only sections 0 to 2. Section 2 lists which `HR_MCP_*` values are missing,
  because the lab does not deploy the HR MCP server, its Entra app registration or the
  `Mcp.Invoke` app role.
- Walk through the remaining sections as a reading exercise: the delegated token (3), the
  APIM access contract (4 and 5), the MCP calls (7), the `5 tools/call per 30 seconds` rate
  limit (8), the APIM body logs (9) and the hosted agent that uses the MCP through APIM (10).

### Instructor-led path

- The facilitator runs `workshop/mcp-hr/scripts/deploy-hr-mcp.*` and
  `publish-hr-mcp-apim.*` once (this needs permission to create an app registration), then shares
  the `HR_MCP_*` values. Teams set them in `.env` and run the whole notebook.

## 🧭 Coaching notes

- **Common failure:** Running past section 2 without the facilitator's `HR_MCP_*` values. The token cell fails by design.
- **Where teams get stuck:** Deciding whether to attempt it. Make the call for the whole room before the event: read-through, or instructor-led with the scripts run in advance.
- **Good question to ask the room:** Why does the hosted agent need both a delegated user token and an APIM subscription key?

## ✅ How to verify

- Read-through: section 2 output lists the missing `HR_MCP_*` values, and the team can explain
  each section's purpose.
- Instructor-led: the challenge's success criteria, including the `429` on the sixth rapid
  `tools/call` in section 8.
