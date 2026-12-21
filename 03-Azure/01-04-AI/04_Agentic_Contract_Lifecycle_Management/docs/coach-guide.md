# Coach & Facilitator Guide

Everything you need to **run** the *Agentic AI Hacks · Contract Lifecycle Management (CLM)* microhack —
timings, per-challenge coaching notes, common blockers, what "done" looks like, and reset/recovery
tips. Participants never see this file; it's for the people running the room.

> **TL;DR for coaches:** the challenge code **is** the reference solution. Every script runs
> end-to-end. Your job is to keep teams unblocked on **environment** issues (region/model
> availability, RBAC propagation, `.env`) so they spend their time on **agent** concepts, not YAML.

> **60-second brief (if you only have the day before):**
> - **The lab:** a code-first Contract Lifecycle Management assistant on Microsoft Foundry: grounded, cited
>   answers (Ch2) → tracing, evaluation and a quality gate (Ch3) → specialist agents + an MCP server on Azure
>   Container Apps (Ch4) → published to Teams (Ch5). Ch6 is the bonus safety / red-team round.
> - **Moments to protect:** a cited answer (Ch2), the bake-off (Ch3), a routed orchestrator turn (Ch4), a live
>   Teams response (Ch5).
> - **Where the time goes:** installs and CLI problems in the first labs. Send the
>   [before-you-arrive checklist](before-you-arrive.md) ahead and have teams run
>   `python src/scripts/preflight.py`. After that: region/model availability, Container Apps capacity (Ch4),
>   RBAC propagation (retry first), and Teams sideload rights + publish timing (Ch5).
> - **Tech talk:** the deck ships trimmed to 49 visible slides for a 60-minute slot; see [Tech talk: keep it to what the lab uses](#tech-talk-keep-it-to-what-the-lab-uses).

---

## 1. Who this is for

- **Lead coach** — owns the tech talk, timing, and go/no-go on Challenge 1.
- **Floating coaches** — 1 per 2–3 teams, unblock environment issues, run the checkpoints below.
- Assumes coaches have done a **full dry-run** end-to-end at least once in the target region.

---

## 2. Before the event (do this a week out)

| Task | Why it matters |
|------|----------------|
| **Pick a region with all three model deployments** (`gpt-5.4`, `gpt-5.4-nano`, `gpt-5.6-sol`). `swedencentral` is a good default. | Challenge 1 dies here if a model isn't offered. **Verify in the Foundry model catalog for your exact subscription.** Model versions drift — the repo tracks non-deprecating pins; if you re-pin, avoid versions with a near/past `deprecation.inference` date (`az cognitiveservices model list`). |
| **Check quota**: Basic Azure AI Search and GlobalStandard TPM for the three models. Each new platform lab needs 25K TPM per model (75K total). For eight new labs, budget **600K TPM total** (200K per model). Check unused quota, not just the limit; request more or lower `labsPerSubscription` if needed. | Quota denials are the #1 day-of blocker and can take hours to approve; deployment throughput limits can also cause `429` throttling during the challenges. |
| **Decide the subscription model** — one sub per team (cleanest) vs a shared sub with per-team resource groups / env names. | `azd up` uses an environment name as the RG suffix; shared subs need unique names per team. |
| **Do a full dry-run** in the target region, including `azd up` **and** `labautomation/deploy.sh`. | You'll hit the region/quota issues before the participants do. |
| **Pre-provision (optional but recommended)** a subscription per team the night before. | Saves ~20 of Challenge 1's 30 min; teams start on agents, not provisioning. |
| **Cost check** — models are pay-per-token; Search Basic + App Insights are the fixed cost. Tear down with `azd down` / delete the RG after. | Budget approval + a reminder to delete afterwards. |
| **Teams/M365 tenant** — confirm you (or the participants) can **sideload a custom Teams app** and publish to M365 Copilot. | Challenge 5's publish step needs sideload rights; many corp tenants block it. Have a coach-owned tenant as fallback. |
| **Send participants the [before-you-arrive checklist](before-you-arrive.md)** and ask them to run `python src/scripts/preflight.py`. | At the last event most of the time was lost to installs and CLI problems in the first labs. Pre-installed tools turn Challenge 1 into a check, not a setup session. |

### Pre-flight checklist (per team, morning of)

- [ ] Team has an **Azure subscription** with Owner/Contributor + rights to create role assignments.
- [ ] Region confirmed to offer all three model deployments.
- [ ] They have the **lab files** (cloned the repo **or** extracted the student ZIP; both work) and can **create a Python virtual environment** (no fork needed) — `python -m venv .venv`, activate it, then `pip install -r src/requirements.txt`.
- [ ] `python src/scripts/preflight.py` shows no ❌ (Python 3.11+, Azure CLI **2.87.0+** because 2.86.0 breaks the Ch4 deploy, and `az login`).
- [ ] `Microsoft.BotService` provider registered (needed in Ch5): `az provider register --namespace Microsoft.BotService`.

---

## 3. Run of show (4.5 h)

| Time | Block | Coach cadence |
|------|-------|---------------|
| 09:00 – 10:00 | **Tech talk** — the CLM story, the agentic architecture, multi-model GPT fleet, Foundry IQ, tracing/eval, MCP, publish. | Show the [architecture diagram](../images/diagrams/architecture.png). Set the "human always signs" guardrail expectation. |
| 10:00 – 12:30 | **Hacking — Challenges 1, 2, 3** | **Gate at Ch1:** no team moves on until `smoke_test.py` is green. Float hard here. |
| 12:30 – 13:30 | Lunch | — |
| 13:30 – 15:30 | **Hacking — Challenges 4, 5** | Ch5 builds on a working Ch4 orchestrator — make sure Ch4 runs cleanly first. Remind teams before lunch. |
| 15:30 – 16:00 | **Wrap-up / demos** | Each team demos one thing: a cited draft, a bake-off result, an MCP call, or a live Teams alert. |
| *Overflow* | **Challenge 6 (bonus)** — Safety, Red-Teaming & CI gate | For fast finishers or as a follow-up; does **not** fit inside 4.5 h. |

**Pace check:** a team should finish **Ch1 by ~10:30**, **Ch2 by ~11:30**, **Ch3 by ~12:30**. If a
team is 20+ min behind at a checkpoint, hand them a hint (below) rather than let them grind.

> **Reality check (Dec 2026 event, 10 participants):** at 12:30 most teams were finishing Ch2, not starting
> Ch3, about an hour behind this plan. The time went to environment setup and CLI friction in the first
> one or two labs, not to the challenge content, and the facilitators advised against cutting content. So the
> fixes target setup:
>
> 1. Send the **[before-you-arrive checklist](before-you-arrive.md)** a week out and have teams run
>    `python src/scripts/preflight.py` before they arrive (or during the tech talk).
> 2. Treat Ch1 as a hard gate and use the fallbacks early.
> 3. Apply the **catch-up rules** below instead of letting a team grind.

**Catch-up rules:** when a team is 20+ min behind a checkpoint, trim what can be trimmed *without* losing the
"aha" moments in §6:

| Where | Do this |
|-------|---------|
| **Ch1** (~10:30) | Hold the gate: nobody moves on without a green `smoke_test.py`. Reach for the fallbacks early (`seed_corpus.py --local`, or a pre-provisioned subscription, §2) rather than debugging a tenant. |
| **Ch3** (~12:30) | Run Tasks 1, 2, 4 and 6 (tracing → scorecard → gate). Skip Task 3 (the portal rubric build and its optional "Existing traces" run), because Task 4 runs the same rubric from code, and **demo the Task 5 bake-off on the shared screen** so every team still sees it. |
| **Ch4 → Ch5** | Don't skip Ch4 Task 4: Ch5 publishes the portal agent that Task 4 · Part B creates. Protect that time by trimming Ch3 as above. |

### Tech talk: keep it to what the lab uses

`docs/marketing/TechTalk_ContractLifecycleManagement.pptx` now ships **trimmed for a 60-minute slot: 49 of its
128 slides are visible and 79 are hidden** (about 70 seconds a slide, instead of 105 visible slides at about 35
seconds). The facilitators at the last event found the full deck overwhelming and repetitive, suggested cutting
about half, and ended up running a shorter, interactive session instead.

Nothing was deleted, so the master is intact. In Slide Sorter, select a slide and use right-click → *Hide Slide*
to toggle it. The visible slides follow the lab's order:

| Section | Visible slides |
|---|---|
| Introduction and the business problem | 1, 2, 4, 6, 8, 9 |
| Agentic AI and agent patterns (what an agent is, tools, orchestration) | 15, 17, 19, 23, 25 |
| Build: platform, code first, models | 28, 29, 35, 36, 40, 42, 43, 46, 47 |
| Build: tools and MCP, Foundry IQ, orchestration | 53, 56, 58, 63, 70, 71, 77, 85 |
| Deploy and publish | 87, 90, 91 |
| Operate: observability, guardrails, evaluation | 92, 93, 94, 99, 101, 103, 104, 108, 109, 110 |
| Recap and today's use case (CLM) | 116, 119, 120, 121, 122, 125, 126, 128 |

What was hidden, and why:

- **Duplicates and leftovers:** the earlier builds of repeated slides (for example 5 and 7), and slide 107, an
  unfinished *"Click to edit Master title style"* placeholder.
- **Theory and statistics** (slides 10 to 14, 16, 18, 20 to 22, 24, 26, 27): Ch2 to Ch4 only need what an agent
  is, tools and orchestration.
- **What the lab doesn't touch:** Work IQ (64 to 69), Voice Live, Bing grounding, memory, the model router and
  leaderboards, the agent optimizer, and the closing marketing slides (117, 118).
- Two slides that were already hidden but match the lab are **visible again:** 58 (host your own MCP server on
  Azure Container Apps, Ch4) and 77 (Foundry IQ in Foundry Agent Service, Ch2).

**Tips:** the CLM use case (slide 119 onward) comes last and leads straight into the lab. To open with it instead,
start the show at slide 119 or drag the *Today's Use Case* section to the front in Slide Sorter. Before the
event, replace the speaker and date placeholders on slide 1. The previous version of the deck, with 105 visible
slides, is in the repo history.

---

## 4. Per-challenge coaching notes

Each challenge README has the full participant instructions. Below is the **coach layer**: the point
of the challenge, what "done" looks like, where teams get stuck, and the hint to give.

### Challenge 1 · Setup & Foundry Foundations *(30 min · setup)*

- **Point:** stand up the whole Foundry environment + seed the corpus with **zero local install**.
- **Done when:** `python src/scripts/smoke_test.py` prints `✅ PASS` (a tiny agent verifies
  `gpt-5.4`, `gpt-5.6-sol`, and `gpt-5.4-nano`; drafting shares the Orchestrator's `gpt-5.4`) and the `clm-corpus` index shows documents in the portal.
- **Coach prep (before the event):** essentially **none** for the corpus. Each participant is an
  **admin of their own sandbox tenant**, so Task 6 has them run a single script —
  **`python src/scripts/setup_sharepoint_corpus.py`** — that does the *entire* SharePoint path inside
  their own tenant: registers the Entra app, **self-grants admin consent** (they're the admin, so the
  greyed-out "Grant admin consent" wall never applies), provisions a SharePoint site, uploads the 14
  corpus PDFs, and builds the `clm-corpus` indexer. It's **idempotent** and needs only `az login` plus a
  completed Task 4 deploy (`.env` with `AZURE_SEARCH_ENDPOINT`). Nothing shared to pre-stage.
- **Not an admin / no SPO license? (fallback):** teams run
  `python src/scripts/seed_corpus.py --local` (it ignores any `SHAREPOINT_*` values, needs no `.env` editing, and is the
  same command on PowerShell and bash), which extracts the local `src/data/**/*.pdf` corpus straight into
  the `clm-corpus` index (needs the Search Index Data Contributor role, granted by `azd up`). Same
  grounding outcome, no SharePoint. The older `setup_sharepoint_app.sh` / `upload_corpus_to_sharepoint.py`
  helpers still exist if you ever want a **shared** library, but the per-participant one-command path is
  the default.
- **Provisioning paths** — all produce the same resources and `.env`: **`azd up`** (Bicep in
  `labautomation/infra/`), **`labautomation/deploy.sh`** (`.ps1` on Windows), or the one-click **Deploy to
  Azure** button / `az deployment sub create` on `infra/azuredeploy.json` (then
  `python src/scripts/write_env.py --deployment <name>` for `.env`). Let teams pick one; don't mix.
  - *Optional add-ons* (all paths, off by default): Azure SQL for the renewal tool
    (`DEPLOY_SQL`/`--with-sql`/`-WithSql`) and **Grounding with Bing Search** for the Clause & Risk
    agent's optional web lookup (`DEPLOY_BING`/`--with-bing`/`-WithBing`). Bing data leaves the Azure
    compliance boundary — only suggest it for the Challenge 4 optional web-grounding track.
- **Watch for:**
  - *Model deploy fails* → the model/version isn't in their region. Switch region (`eastus2`/`westus3`)
    or adjust the version in `deploy.sh`. **This is the single most common Ch1 blocker.**
  - *`account project create` unavailable* → the CLI project command is preview. Create the project in
    the **portal**, then set `AZURE_AI_PROJECT_ENDPOINT` in `.env` by hand.
  - *`az login` with no browser (headless / remote terminal)* → use `az login --use-device-code`.
  - *RBAC not propagated* → role assignments can take a few minutes; a retry usually fixes "auth" errors
    right after `azd up`.
- **Coach hint if stuck on region:** "Open the Foundry model catalog filtered to *your* subscription and
  pick a region that lists the three deployments — don't trust a blog's default."

### Challenge 2 · Grounded Agent with Foundry IQ + Tools *(60 min · grounding · tools · guardrails)*

- **Point:** build the **Intake & Drafting agent on GPT-5.4** — grounded, cited, tool-enabled,
  and guard-railed (refuses legal advice). Establishes the pattern reused in Ch4/5.
- **Done when:** answers are **cited** from the corpus; `get_contract_status` fires for **CT-4821**; the
  legal-advice prompt is **refused**; the model shown in the portal is the **GPT-5.4** deployment shared with the Orchestrator.
- **Key teaching moment:** the agent/tool/grounding API is **identical** as you swap GPT deployments —
  that's the whole point of Foundry as a model-agnostic control plane.
- **Agents are built in-process:** with the Microsoft Agent Framework each run builds its agent against
  the Foundry chat client — nothing persists server-side, so there's no `--keep` and nothing to clean up.
- **Watch for:**
  - *No citations* → confirm `seed_corpus.py` populated the index + the semantic config exists; raise `top_k`.
  - *Function tool never called* → keep the docstring + type hints (the schema is derived from them) and
    ensure it's wrapped with `function_tool(...)` and passed in `tools=[...]`.
  - *Search connection returns nothing* → set `AZURE_SEARCH_CONNECTION_NAME` in `.env`; check portal →
    Connected resources.
- **Coach hint:** "Run `sample_prompts.md` top to bottom — it deliberately exercises draft → cited Q&A →
  status lookup → refusal, one per capability."

### Challenge 3 · Observability, Tracing & Evaluation *(60 min · tracing · eval)*

- **Point:** make the agent **observable** (OTel traces → App Insights) and **measurable** (evaluation
  scorecard + a **flagship-vs-mini bake-off** + a **quality gate**).
- **Done when:** prompt/retrieval/tool spans are visible for the agent runs; a scorecard prints
  (groundedness/relevance/coherence/fluency); the **bake-off** captures quality vs latency/cost; `--gate`
  fails when the threshold is set above the measured score.
- **The "aha":** tracing shows *what happened*; evaluation shows *how good it was*. The bake-off is the
  concrete payoff of a model-agnostic platform: compare GPT deployments without rewriting agent code.
- **Watch for:**
  - *No spans* → `APPLICATIONINSIGHTS_CONNECTION_STRING` must be set, the content-recording flag must be
    set **before** the agents SDK import (`tracing_setup` does this on import — import it first), and
    ingestion lags **1–2 min**. Tell teams to wait, not thrash.
  - *Evaluator auth error* → the judge is an **Azure OpenAI** deployment; set `AZURE_OPENAI_ENDPOINT` /
    `AZURE_OPENAI_DEPLOYMENT` or rely on the derived project endpoint + AAD.
  - *Gate exits non-zero* → read the exit code: **1** dataset missing or an unhandled error (traceback) · **2**
    rubric metric key not found (the gate prints the keys the SDK returned; SDK versions name it
    `groundedness` vs `groundedness.groundedness`; `requirements.txt` caps `azure-ai-evaluation` to the tested
    1.18.x, so have them re-run `pip install -r src/requirements.txt`) · **3** below threshold (expected for
    `--gate 5.0`) · **4** empty `clm-corpus` index (seed it).
  - *A refusal shows as a failure in the portal run* → the "Existing traces" option scores everything typed into
    the playground, legal-advice tests included, and traces carry no `category`. Point them at the curated
    `evaluation_dataset.jsonl` (it has `refusal` and `out_of_scope` rows) for any score worth trusting.
  - *Bake-off is slow* → it runs the dataset **twice** (once per model). Trim the JSONL while iterating.
- **Commands worth demoing:** `evaluators.py --bakeoff` and `evaluators.py --gate 5.0` (watch it fail
  on purpose — exit code 3).

### Challenge 4 · Orchestration + MCP Server *(60 min · orchestration · MCP)*

- **Point:** add the **Clause & Risk** specialist (GPT-5.6 Sol), stand up a **GPT-5.4 Orchestrator** that
  routes to both specialists via the **agent-as-tool pattern**, and expose the workflow as an **MCP server**.
- **Done when:** one orchestrator thread runs **draft → extract → risk** by delegating; the Clause & Risk
  agent returns a structured, cited risk assessment; the **MCP server is discoverable + callable** —
  locally (VS Code / Copilot Chat or `orchestrator_mcp.py`) and, in Task 4, as a **remote** endpoint a
  **Foundry agent calls by URL** (`#draft_contract`, `#analyze_contract`, `#get_contract_status`).
- **Ch5 builds on this orchestrator:** it publishes the Ch4 orchestrator pattern — make sure it runs cleanly.
  Call this out loudly before lunch.
- **Watch for:**
  - *Orchestrator routes wrong* → sharpen `INSTRUCTIONS` routing rules and make each specialist's
    `as_tool(description=...)` specific.
  - *`agent_framework` import error* → `pip install agent-framework-core agent-framework-foundry` (see src/requirements.txt).
  - *MCP server not listed in VS Code* → the workspace config must be at the repo-root `.vscode/mcp.json`
    and you must open the **repo root** (not `src/`); confirm the server imports cleanly first (`python src/mcp_server/server.py --list`).
  - *(Task 4) Remote deploy* → run `bash deploy/mcp-server/deploy.sh` from the **repo root** (needs the
    `containerapp` az extension). Common failures: (a) Foundry tool calls 401/403 → the Container App's
    **managed identity** needs the **Azure AI User** data-plane role on the Foundry account (the script sets
    it; allow ~1 min); (b) Foundry can't reach it → ingress must be **external** and the Server URL must end
    with `/mcp`; (c) `az containerapp up` fails on **region capacity** (Sweden Central was "under heavy load" at
    the Dec 2026 event) → re-run with `LOCATION=germanywestcentral` (bash) or `-Location germanywestcentral`
    (PowerShell), which moves only the Container App, so Part B must use the new region's URL; (d) Azure CLI
    **2.86.0** crashes `az containerapp up` → `az upgrade` to 2.87.0+ (the preflight checks this). Teams with no
    Azure quota can skip Task 4 and stay on the local path.
  - *MCP call times out* → each call spins up + tears down a Foundry agent (a few seconds); keep test
    drafts short.
- **Sample draft is rigged:** the Clause & Risk sample has deliberate red flags (uncapped liability,
  60-day auto-renew) so a **High** risk result is the expected, demo-able outcome.
- **Task 4 — remote MCP + Foundry:** `src/orchestrator_mcp.py` runs the *same* GPT-5.4
  Orchestrator but consumes the workflow over MCP instead of in-process `as_tool()` — `MCPStdioTool`
  locally, or `MCPStreamableHTTPTool` when `CLM_MCP_URL` is set. Task 4 hosts the server on **Azure
  Container Apps** (`--http` streamable HTTP at `/mcp`) and calls it from a **Foundry agent by URL** in
  the Playground. Great "aha" for portability — the tools serve editors, a Foundry-hosted agent, **and**
  your own agent from one endpoint. Note the only non-circular consumer is the Orchestrator: a specialist
  consuming the server (`analyze_contract` = Clause & Risk) would call itself. The hosted server needs its
  **own** Foundry access (managed identity + role) because its tools call Foundry agents internally.
  Slower than the in-process orchestrator (each MCP call spins up a fresh Foundry agent) — fine for a demo.

### Challenge 5 · Publish to M365 Copilot & Teams *(30 min)*

- **Point:** ship the orchestrator to **Teams / M365 Copilot** (conversational, no bot code) so people
  chat with it where they already work.
- **Done when:** the orchestrator answers **live in Teams and M365 Copilot** with grounded, cited
  responses.
- **The mechanism to teach:** publishing a Foundry agent auto-provisions an **Azure Bot Service** channel
  — the managed plumbing that brokers messages between Teams/M365 Copilot and your agent, no bot code.
- **Watch for:**
  - *Publish option missing* → `Microsoft.BotService` not registered, or no rights to create an Azure Bot.
  - *Works in Teams but not Copilot* → the app must be **approved for M365 Copilot** and manifest scopes
    must include it.
  - *Nothing appears in Teams* → publish with **Individual scope**, then look under **Apps → Your agents**
    (wait 1 to 2 min, then refresh or fully restart Teams, and if the first message fails right after publishing,
    retry: it's usually timing, not a broken deployment); if direct publish 400s, use **Download & customize**
    and sideload the zip.
- **No-tenant fallback:** re-test the same prompts in the Foundry **Playground** — teams blocked on
  sideload rights can still see the grounded answers. The manifest template + **branded placeholder icons**
  live in `src/manifest/` (regenerate via `python src/scripts/make_icons.py`), so zipping the app package
  needs no design work.

### Challenge 6 · Safety, Red-Teaming & Continuous Eval 🧪 *(bonus · optional · ~45–60 min)*

- **Point:** close the responsible-AI loop — attack the agent with the **AI Red Teaming Agent**, add
  **Content Safety / PII** guardrails, and wire a **quality + safety gate into CI**.
- **Done when:** a red-team scorecard exists with a per-category **attack success rate**; the safety eval
  prints a **guardrail defect rate**; the gate **fails** on a strict threshold; and after **hardening**
  the rate is **measurably lower**.
- **Watch for:**
  - *`ModuleNotFoundError: azure.ai.evaluation.red_team`* → install the extra: `pip install "azure-ai-evaluation[redteam]"` (pulls PyRIT, one-time).
  - *Scan is slow* → lower `--num-objectives`; run baseline before `--strategies` (each objective is a
    full agent turn).
  - *Safety evaluators 401/403* → they need the **Foundry project** endpoint + a logged-in credential.
- **Zero-Azure preview:** `safety_eval.py --dry-run --gate 0.1` shows the gate mechanics with no Azure
  calls — good for teaching CI behaviour even if they're out of time/quota.

---

## 5. Reset & recovery playbook

| Situation | Fix |
|-----------|-----|
| **`.env` looks wrong / half-populated** | Re-run the provision path (`azd up` re-runs the `write_env.py` hook), or hand-set the missing keys from the portal (project endpoint under **Overview → Endpoint**). |
| **Corpus / index empty** | Re-run `python src/scripts/seed_corpus.py` (idempotent — recreates the SharePoint indexer and re-crawls the library; add `--local` for the local-PDF path). Check the indexer run status + that the SharePoint library is populated. |
| **Legacy agents in the project** | The Microsoft Agent Framework builds agents in-process against the Foundry chat client — it registers **no** persistent server-side agents, so there's nothing to clean up. Delete any stragglers from earlier Agent-Service runs in **portal → Agents** if you like. |
| **Auth / 403 right after provisioning** | RBAC propagation lag — wait 2–3 min and retry before debugging anything else. |
| **Everything is wedged, start clean** | `azd down` (or delete the resource group), then `azd up` again. Budget ~15 min. |
| **Cross-challenge script `ModuleNotFoundError`** | Should not happen — the shared-module import paths are fixed and CI byte-compiles all six challenges. If it does, confirm the team didn't move files between folders. |

---

## 6. Facilitation tips

- **Gate Challenge 1.** Nobody advances on a red smoke test — a broken env poisons every later challenge.
- **Hint, don't solve.** Give the *smallest* nudge from the tables above; let teams keep ownership.
- **Protect the "aha" moments.** Make sure every team sees at least: a **cited** answer (Ch2), the
  **bake-off** (Ch3), a **routed** orchestrator turn (Ch4), and a **live Teams** response or alert (Ch5).
- **The code is the answer key.** If a team is truly stuck, read the relevant script *with* them — it's
  the reference implementation, fully commented.
- **Time-box the fallbacks.** No-tenant fallbacks exist precisely so one environment
  gap doesn't cost a team the whole afternoon. Reach for them early.
- **Bank Challenge 6** for the one or two teams who fly — it's a great "take it home" extension.

---

## 7. Cross-cutting gotchas (memorize these)

1. **Region + model availability** decides everything — validate against the *actual* subscription.
2. **Tracing lag** is 1–2 min; the content-recording flag must be set **before** the SDK import.
3. **RBAC propagation** lag causes false "auth" failures right after provisioning — retry first.
4. **Agents are built in-process** with the Microsoft Agent Framework — nothing persists server-side, so each challenge rebuilds its agent (no `--keep`).
5. **Sideload rights** in the M365 tenant are the Ch5 wildcard — have a coach tenant on standby.

---

➡️ Participant docs start at the **[main README](../README.md)** and **[Challenge 1](../challenges/challenge-01.md)**.
