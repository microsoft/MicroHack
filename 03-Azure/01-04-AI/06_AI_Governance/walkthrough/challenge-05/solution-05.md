# Solution 05 — PII Anonymization, Blocking & Analytics

**[← Back to Challenge 5](../../challenges/challenge-05.md)** · [Home](../../README.md) · [← Solution 04](../challenge-04/solution-04.md) · [Solution 06 →](../challenge-06/solution-06.md)

Duration: 35 min

> [!IMPORTANT]
> **Coach-facing spoiler content.** Do not share this folder with participants before they
> have attempted the challenge.

## Reference notebook

This challenge is driven by
`challenges/workshop/5. citadel-pii-processing-tests.ipynb`.
The notebook is the upstream Citadel workshop notebook (unchanged apart from its
setup cell, which now also reads configuration from the environment) and is the
authoritative solution — it contains the working code, the expected output, and its own
`📊 Results Summary` cell.

Participants first create `challenges/workshop/.env` with `make_env.py` (see
[Challenge 1, Part A](../../challenges/challenge-01.md#part-a--set-up-your-notebook-environment-15-min)).
The notebook reads its configuration from `.env` and falls back to `azd env get-value`.

## Expected end state

- [ ] The PII masking access contract anonymizes detected PII (names, emails, phone numbers, credit cards, IBANs, custom regex patterns) and can deanonymize it back.
- [ ] The PII blocking access contract detects and blocks requests containing PII, reporting what was detected.
- [ ] Your Cosmos DB query returns recent PII processing records, and the quantitative report/visualizations render successfully.
- [ ] The PII analytics access contract successfully sends the usage summary to an LLM through its own governed contract.

## 🛠️ Task-by-task walkthrough

### Task 1 · Masking and blocking contracts

- The masking contract replaces names, emails and phone numbers with placeholders before the
  model sees them, then restores them in the response.
- The blocking contract returns `400` for requests that contain an email and name or a credit
  card number.

### Task 2 · Prove the model never saw the PII

- The masking verification probe asks the model to repeat what it received; it sees a
  placeholder, not the real value.

### Task 3 · Analytics

- PII events flow to the `usage-events` Event Hub and on to Cosmos DB through the Logic App.
- In the dry run the test summaries were `Tests: 6 | Successful: 6` and `Tests: 8 | Passed: 8`,
  in about 7 minutes.

## 🧭 Coaching notes

- **Common failure:** An empty analytics DataFrame. Usage records take a few minutes to reach Cosmos DB; if it stays empty, check network access (challenge 1, Part A.4 fallback).
- **Where teams get stuck:** `❌ Failed: 0` in the summary is a count of failures, not a failure.
- **Good question to ask the room:** Mask or block: which data classes justify blocking a request outright?

## ✅ How to verify

- Both test summaries report zero failures.
- Event Hub > **Metrics** > *Incoming Messages* shows traffic for the `usage-events` hub.
