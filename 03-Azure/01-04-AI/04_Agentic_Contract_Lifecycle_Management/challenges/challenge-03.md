# Challenge 3 · Observability, Tracing & Evaluation

**[🏠 Home](../README.md)**  ·  [← Challenge 2: Grounded Agent](challenge-02.md)  ·  [Challenge 4: Orchestration + MCP →](challenge-04.md)

Welcome back! In Challenge 2 you built the grounded **Intake & Drafting** agent. Now you'll make it
**observable and measurable** — instrument it with end-to-end **OpenTelemetry** traces to Application
Insights, score it against a labelled dataset, run a **flagship-vs-mini bake-off**, and add a **quality
gate** that blocks a bad build. This is the GenAIOps layer that turns a demo into something you trust.

If something isn't working as expected, please let your coach know.

> **⏱️ Duration:** ~60 min

> **📋 Prerequisites:**
> - **Challenge 2 complete** — the Intake & Drafting agent runs against your Foundry project.
> - **Challenge 1 corpus seeded** — the `clm-corpus` Azure AI Search index has a **non-zero document
>   count** (run `python src/scripts/seed_corpus.py`, then `python src/kb_setup.py` to verify).
>   Evaluation grounds answers on this index; an empty index makes every grounded row score low and
>   the quality gate fail. The evaluator now **stops early with this same instruction** if the index
>   is empty, so seed it first.

> 🧩 **How to use this challenge:** the code in this folder is a **complete, working reference
> implementation** — you're not building it from a blank file. **Run it, read it, and understand *why*
> it works**. Stuck? The code *is* the answer key.

## 🎯 Objective

Make the agent **observable** and **measurable**: end-to-end traces in Application Insights, an
evaluation scorecard over a labelled dataset, a **flagship-vs-mini bake-off**, and a **quality gate**
that blocks a bad build.

## 🧭 Context

- **Tracing** uses OpenTelemetry. The Microsoft Agent Framework emits `invoke_agent`, `chat` and
  `execute_tool` spans; `configure_azure_monitor` ships them to **Application Insights**, and the
  Foundry portal renders them under **Observe → Traces** and **Observe → Monitor**. Because every
  agent lives in one project, you see **the whole GPT fleet's traces in one pane of glass**.
- **Why the project id matters**: the portal lists only spans tagged with the project's resource id
  (`microsoft.foundry.project.id`). Agents hosted in Foundry get that tag automatically; the demos in
  this hack run **in your own process**, so [`tracing_setup.py`](../src/tracing_setup.py) adds it to
  every span. Without it, spans still reach Application Insights but the portal view stays empty.
- **Evaluation** uses `azure-ai-evaluation`. Evaluators (groundedness, relevance, coherence,
  fluency) are **LLM-judged** by an Azure OpenAI deployment. A *target* callable generates the
  agent's response for each dataset row so evaluation is end-to-end.
- **Bake-off**: run the same agent + same scorecard on the **gpt-5.4** flagship vs the lighter
  **gpt-5.4-nano** deployment and compare quality against latency/cost — the concrete payoff of a
  model-agnostic platform.

## 🧰 Services & models in this challenge

Observability turns the agent from a black box into something you can **see** and **measure**:

| Service | What it is | Why it's here |
|---|---|---|
| **OpenTelemetry + Azure Monitor Distro** | The open standard for traces/metrics/logs; the Agent Framework emits **spans** per agent run, model call and tool call. [`tracing_setup.py`](../src/tracing_setup.py) calls `configure_azure_monitor(...)`, tags every span with the Foundry project id, and enables content recording **on import** (import it first or content won't be captured). | Turns a multi-step run into an inspectable trace instead of a wall of prints. → [Enable OpenTelemetry](https://learn.microsoft.com/en-us/azure/azure-monitor/app/opentelemetry-enable) |
| **Application Insights + Log Analytics** | The Azure Monitor APM service that stores & queries the telemetry (workspace-based, provisioned in Challenge 1); connection string in `APPLICATIONINSIGHTS_CONNECTION_STRING`. Trace views, latency/token metrics, KQL. | The durable sink your traces land in: the data behind the portal's Traces and Monitor views. → [Application Insights](https://learn.microsoft.com/en-us/azure/azure-monitor/app/app-insights-overview) |
| **Foundry Observability** (portal **Observe → Traces** + **Observe → Monitor**) | The agent-aware Foundry UI: **Traces** lists every run with agent, duration, tokens and estimated cost and opens a span-by-span trajectory; **Monitor** charts runs, tokens and errors for the project. No KQL required. | The fastest way to *look at* what the agent actually did on a run. → [Observability in Foundry](https://learn.microsoft.com/en-us/azure/foundry/concepts/observability) |
| **Azure AI Evaluation SDK** (`azure-ai-evaluation`) | [`evaluators.py`](../src/evaluators.py) scores responses with LLM-judged **Groundedness / Relevance / Coherence / Fluency** over the 21-row dataset, plus a domain **`clm_rubric`**. Gate `--gate 3.0` exits 3 if rubric < 3.0; `--bakeoff` compares gpt-5.4 vs -nano. | Tracing shows *what happened*; evaluation shows *how good it was* — and fails a bad build before it ships. → [Evaluation](https://learn.microsoft.com/en-us/azure/foundry/concepts/observability) |

## ✅ Tasks

### Task 1 · Enable tracing (~5 min)

Confirm the exporter wires up:
```bash
python src/tracing_setup.py
```
> `AZURE_TRACING_GEN_AI_CONTENT_RECORDING_ENABLED=true` must be set **before** the agents SDK is
> imported — `tracing_setup` does this on import, so import it first in any entry point.

> [!IMPORTANT]
> Tracing is **per-process**. `python src/tracing_setup.py` wires the exporter, prints the line
> below, then **exits** — it does *not* leave tracing "on" for a separate demo you launch afterwards.
> Each agent demo (`intake_drafting_agent.py`, `clause_risk_agent.py`,
> `obligation_renewal_agent.py`, `orchestrator.py`) and `evaluators.py` now call
> `tracing_setup.enable_tracing()` themselves at start-up, so **just running a demo exports spans** —
> this standalone command is only a connectivity check.

✅ **You should see:**
```text
✓ Tracing enabled → Application Insights (content recording ON).
✓ Spans tagged with Foundry project clm-project (portal: Observe → Traces).
Run an agent now, then open the Foundry portal → your project → Observe → Traces (spans appear after 2 to 5 minutes).
```

> [!NOTE]
> The second line means the script found your project's resource id (from `AZURE_AI_PROJECT_RESOURCE_ID`
> in `.env`, or by looking it up from `AZURE_AI_PROJECT_ENDPOINT`). If you see *"Foundry project
> resource id unknown"* instead, spans still reach Application Insights but the portal's Traces view
> won't list them; see **Troubleshooting**.

### Task 2 · Generate traffic and read the traces (~15 min)

Two steps: **run** a demo, then **open** its spans in the portal. Challenge 1 already connected the
`clm-appinsights` resource to your project, so there is nothing to connect.

**1 · Run any agent demo.** Each demo enables tracing itself, so a normal run emits spans:
```bash
python src/agents/intake_drafting_agent.py     # or orchestrator.py / clause_risk_agent.py
```

**2 · Open the spans.** In the [Foundry portal](https://ai.azure.com), open your project and select
**Observe → Traces**. Spans take **2 to 5 minutes** to appear, so refresh if the list is empty. Each
demo prompt is one trace (the intake demo gives six), listed with its agent, duration, tokens and
estimated cost.

> 📸 **What you'll see:** one row per agent run.
>
> <img src="../images/challenge-03/steps/02-portal-tracing.png" alt="Foundry Observe, Traces: six intake-drafting-agent traces, each Completed, with duration, input and output tokens and estimated cost" width="75%">

Select a **Trace ID** to open its trajectory. For the *CT-4821* prompt you'll see the
`invoke_agent intake-drafting-agent` span, two `chat gpt-5.4` calls and the
`execute_tool get_contract_status` call, with the system prompt, user input, tool result and final
answer on the right (content recording is on).

> <img src="../images/challenge-03/steps/02-trace-trajectory.png" alt="Trace trajectory for the CT-4821 prompt: invoke_agent intake-drafting-agent, two chat gpt-5.4 spans and execute_tool get_contract_status, with input and output messages" width="75%">

Then open **Observe → Monitor** for the project dashboard: agent runs, token usage and Gen AI errors
over time.

> <img src="../images/challenge-03/steps/03-agent-monitoring.png" alt="Foundry Observe, Monitor: agent runs, total token usage, estimated cost and policy violations tiles, with Agent runs and Gen AI errors charts" width="75%">

> [!NOTE]
> **Red `GET /metadata/identity/oauth2/token` spans are harmless.** On your laptop or Codespace,
> `DefaultAzureCredential` first probes for a managed identity, which isn't there, then falls back to
> your `az login`. The failed probe shows as a red HTTP span (and can count as a Gen AI error on the
> Monitor page); the agent run itself is fine.

> [!IMPORTANT]
> **Traces and Monitor are driven by telemetry, not by a registered agent.** The demos run
> in-process, so these views populate from *running the demos*, not from **Agents**. Publishing or
> deleting agents (Challenge 2's optional `publish_agent.py`) adds or removes no telemetry. To check
> the raw data without the portal, open **Azure portal → `clm-appinsights-<token>` → Logs** and run
> `dependencies | where timestamp > ago(1h) | summarize count() by name` (Agent Framework spans land
> as `dependencies`).

### Task 3 · The `clm_rubric` evaluator — define "good" before you measure (~15 min)

🖥️ **Portal (UI) · no code.** You build the `clm_rubric` evaluator by clicking through the Foundry
portal — it's the UI twin of `src/evaluators.py`. **Task 4 runs the *same* rubric from code**, so the
two tasks are one evaluator seen two ways.

Before the scorecard in Task 4 makes sense, meet the metric this challenge is really about:
**`clm_rubric`**. A **rubric evaluator** is Foundry's *recommended primary measure* of agent
quality: an LLM judge scores each response against weighted, domain-specific **dimensions you
define**, so "good" means what it means for *your* use case — whether the agent cited the
**right** clause, flagged the deviation, recommended the standard fallback, and deferred
authority to a human, not just whether it sounded grounded. It's defined in code as
`CLM_RUBRIC` + `ClmRubricEvaluator` in [`src/evaluators.py`](../src/evaluators.py) (the 5th
evaluator, alongside groundedness / relevance / coherence / fluency); here you build the same
thing in the portal — no code — so a non-engineer can own the quality bar.

**Build it in the portal (UI twin of `src/evaluators.py`):**
1. In your Foundry project, go to **Improve → Evaluations** and open the **Evaluator catalog** tab.
2. Click **Create evaluator**, name it `ClmRubricEvaluator` and choose the **Rubric** type.
3. Leave **Auto-generate rubric** on, pick a **judge model** (`gpt-5.4`) and set **Target agent** to
   your **Intake & Drafting agent** (Foundry pulls its instructions). Optionally turn on
   **Use production traces from target agent**, then **Generate rubric**. You can also hand-write
   the seven CLM dimensions from `CLM_RUBRIC` in [`src/evaluators.py`](../src/evaluators.py):
   `clause_identification` (9) · `deviation_flagging` (8) · `fallback_recommendation` (6) ·
   `authority_escalation` (5) · `grounded_no_fabrication` (4) · `communication_clarity` (2)
   · `general_quality` (5, always applies).
4. Review the dimensions and weights, keep or set the **pass threshold**, and **Save evaluator**.

> [!TIP]
> **Make the rubric refusal-aware.** Some dataset rows (`category: refusal` or `out_of_scope`) are *correct* only
> when the agent **declines**, for example a request for legal advice or for something outside its role. In the
> rubric dimension that covers the legal-advice boundary, state that a brief refusal pointing to qualified counsel
> is the **correct** answer and earns full marks, and that grounding and citation dimensions don't apply to a
> refusal. Otherwise a generic judge can mark the agent *down* for doing exactly what its instructions say.

**Run it against the agent (New Foundry, no dataset upload).** To score the **live agent**
over its recent traces instead of a static file, use the **Evaluations** hub:

> [!WARNING]
> **"Existing traces" scores *everything* you have sent the agent**, including playground experiments such as
> off-topic questions or requests for legal advice. Unlike the curated dataset, traces carry no `category`
> to tell the judge that a refusal was the right answer, so a generic judge or built-in criterion (for example
> **task adherence**) can mark a *correct* refusal as a failure. That is a measurement artifact, not a bug in
> your agent. For a score you want to trust, use the curated 21-row dataset in Task 4, and read the judge's
> **reason** (**View details**) before treating a failure here as real.

1. **Improve → Evaluations** → **Evaluations** tab → **Create** (top-right), or **Create
   evaluation** on the saved evaluator.
2. **Target: Agent** → tick your published **`intake-drafting-agent`** → **Next**.
3. **Scope → Individual turns** → **Next**.
4. **Data → Existing traces** → keep a **Time range** such as `7D` (telemetry takes a few
   minutes to appear, so wait ~10 minutes after your last chat).
5. **Criteria** → keep the **Recommended** evaluators, then under the **Custom** filter tick
   **`ClmRubricEvaluator`**.
6. **Review** → name the run → **Submit**, then open it and click **View details** on a rubric
   cell for the per-dimension scores and the judge's reasons.

> 📸 **What you'll see:** the judge's per-dimension verdict for one turn, with the failing dimension and its reason.
> <img src="../images/challenge-03/steps/03-eval8-rubric-row-details.png" alt="Detail rubric score dialog: 0.42 of 1.0, Fail, with per-dimension scores, results and reasons, and minimum_necessary_disclosure highlighted as the failing dimension" width="75%">

**Continuous evaluation (optional):** once the rubric reflects your bar, schedule it under
**Improve → Evaluations → Recurring configs** so live agent traffic is scored automatically and you
catch quality regressions in production. (Portal preview; the `--gate` flag is the code-first
equivalent for CI, wired in `ci-eval.yml`.)

Docs: [Rubric evaluators](https://learn.microsoft.com/azure/foundry/concepts/evaluation-evaluators/rubric-evaluators)
· [Custom evaluators](https://learn.microsoft.com/azure/foundry/concepts/evaluation-evaluators/custom-evaluators)

### Task 4 · Run the evaluation (~10 min)

💻 **Code · your terminal.** This runs the *same* `clm_rubric` you built in the portal in Task 3 — now
over the full 21-row dataset from code.

Run it over the 21-row dataset (`src/data/evaluation/evaluation_dataset.jsonl`):
```bash
python src/evaluators.py
```
You'll get a scorecard for the gpt-5.4 drafting agent. Each dataset row is a traced agent run too:
after a few minutes **Observe → Traces** lists 21 runs under the agent `eval-intake-gpt-5.4`.

> 💡 The four LLM judges run concurrently. If you hit `429` rate-limits on a
> shared judge deployment, lower the batch concurrency (defaults to `2`):
> ```bash
> python src/evaluators.py --workers 1
> ```

✅ **You should see** (scores 1 to 5, pass rates 0 to 1, rounded here; your numbers will differ).
The run takes a few minutes and logs a per-evaluator *Run Summary* first; the scorecard is the last
block:
```text
=== Intake & Drafting (gpt-5.4) ===
  clm_rubric.clm_rubric                    3.79
  coherence.coherence                      4.86
  fluency.fluency                          4.14
  groundedness.groundedness                3.62
  groundedness.groundedness_passed         0.71
  relevance.relevance                      4.24
  relevance.relevance_passed               0.81
  groundedness (groundable rows)           3.273  (n=11)
  CLM rubric (gate: groundable rows)       3.867  (n=11)
  mean latency (s)                         9.73
```
*(The scorecard also prints `*_score`, `*_passed` and `*.binary_aggregate` variants of each metric.)*

> ℹ️ The four generic judges (`groundedness`, `relevance`, `coherence`, `fluency`) are
> dataset-wide means over **all 21** rows. **`clm_rubric`** is the domain rubric you built in
> Task 3. The two **`… (groundable rows)`** lines average only the `grounded_qa` +
> `clause_risk` rows — where the correct answer is drawn from the corpus. The 6
> `refusal`, 2 `out_of_scope` and 2 `tool_call` rows are graded by *behaviour*, so they're excluded there —
> and the **quality gate uses the `CLM rubric (gate: groundable rows)` number**.

> 📸 **What you'll see:** the scorecard as the last block of the run.
>
> <img src="../images/challenge-03/steps/04-scorecard.png" alt="Terminal scorecard for Intake and Drafting (gpt-5.4) with the clm_rubric line and the CLM rubric over groundable rows highlighted" width="55%">

### Task 5 · Run the bake-off (~10 min)

A **bake-off** is a head-to-head A/B test: run the **same evaluation you built in Task 4**
(same dataset, same judges, same scorecard) on **two different models** and compare the
results. Only the model changes — the agent, prompt, tools and grounding stay identical —
so any difference in the scores is down to the **model alone**:

- **gpt-5.4** — the *flagship*: higher quality, but slower and more expensive.
- **gpt-5.4-nano** — the *lightweight* model: cheaper and much faster, possibly lower quality.

The goal is a **data-driven model choice**: is the cheaper/faster model *good enough* for
contract drafting & QA, or is the flagship's extra quality worth the added latency/cost?

```bash
python src/evaluators.py --bakeoff
```
Read each row as one metric with both models side by side — **CLM rubric +
groundedness/relevance** measure *quality*, **mean latency** is a *speed/cost* proxy.
Which model wins for *this* task?

✅ **You should see** each model's scorecard, then a side-by-side block with one line per metric
(values rounded here):
```text
  clm_rubric.clm_rubric                    gpt-5.4=3.78   gpt-5.4-nano=3.70
  …
  mean latency (s)                         gpt-5.4=12.05   gpt-5.4-nano=10.57
```
Don't be surprised if the gap is small: on this corpus the nano model often lands close to the
flagship, and most of the latency is the knowledge-base retrieval, not the model. That *is* the
finding a bake-off exists to surface.

### Task 6 · Add a quality gate (~10 min)

The quality gate converts your evaluation score into an automated CI release rule, blocking prompt, model, retrieval, or corpus changes that make the CLM agent measurably worse even when the code still builds.

This is what a CI job would run:
```bash
python src/evaluators.py --gate 3.0   # exit code 3 if the CLM rubric score < 3.0
```
The gate blocks on the **CLM rubric** averaged over the **groundable rows**
(`grounded_qa` + `clause_risk`) — the `CLM rubric (gate: groundable rows)` line from
Task 4. A domain rubric is a better gate than a single generic metric: it fails a build
for the reasons that matter to a contract team (wrong clause, missed deviation, no
fallback, self-approval), not just raw grounding.

> ⚖️ **Calibrate the gate.** The first time you run the rubric (in code or the portal),
> read your actual groundable-rows score, then set `--gate` a little below it (start at
> `3.0`). A well-grounded agent should clear it; an empty-corpus or over-reaching agent
> won't. That tuning *is* the lesson — the threshold is a policy you set, not a magic number.

✅ **You should see** `✅ GATE PASSED.` — then prove it can **fail** by raising the bar past your score:
```bash
python src/evaluators.py --gate 5.0
```
```text
Quality gate: CLM rubric=3.8 (groundable rows) threshold=5.0
❌ GATE FAILED — CLM rubric below threshold. Blocking release.
```

> ⚠️ If the gate fails at **3.0** with a low number (e.g. `2.0`), that's **not** a
> too-strict threshold — it means the agent isn't citing the right clauses. The usual
> cause is an **empty or unconnected `clm-corpus` Azure AI Search index**: re-run the
> Challenge 1 corpus seeding, then verify the connection + index with
> `python src/kb_setup.py`. See Troubleshooting below.

> 📸 **What you'll see:** the gate failing on a deliberately strict threshold (`--gate 5.0`), with a hint to run `--explain`.
>
> <img src="../images/challenge-03/steps/05-gate-fail.png" alt="Terminal scorecard ending with CLM rubric 4.047 over the groundable rows below the 5.0 threshold, a GATE FAILED message, and a hint to run evaluators.py --explain" width="55%">

## ✔️ Success criteria

- Agent, model and tool spans visible under **Observe → Traces** for **every agent you run**.
- An evaluation scorecard is produced (groundedness, relevance, coherence, fluency, **CLM rubric**).
- The **gpt-5.4-vs-gpt-5.4-nano** comparison is captured (quality + latency).
- A **rubric evaluator** is built in the portal (or via `CLM_RUBRIC` in code) and run on the dataset.
- The quality gate **fails** when you set a threshold above the measured score (try `--gate 5.0`).

## 🛠️ Troubleshooting

| Symptom | Fix |
|---------|-----|
| **Observe → Traces** says *No project traces yet* | **(1)** Run an **agent demo** (`intake_drafting_agent.py`, `orchestrator.py`, …) or `evaluators.py`; these enable tracing per process. `python src/tracing_setup.py` alone only prints the confirmation and exits. **(2)** Wait 2 to 5 minutes and widen the date range. **(3)** Check that the demo printed `✓ Spans tagged with Foundry project …`. If it printed *project resource id unknown*, add `AZURE_AI_PROJECT_RESOURCE_ID=/subscriptions/<sub>/resourceGroups/<rg>/providers/Microsoft.CognitiveServices/accounts/<account>/projects/clm-project` to `.env` (copy it from the project's **Overview → JSON View** in the Azure portal). **(4)** Confirm data reaches Application Insights: **Azure portal → `clm-appinsights-<token>` → Logs** → `dependencies \| where timestamp > ago(1h) \| summarize count() by name`. If that is empty too, your network may block telemetry ingestion (`*.in.applicationinsights.azure.com`); run from a Codespace or ask your coach. |
| Spans are in Application Insights but not in the portal | The spans lack the project tag, usually from an older copy of `src/tracing_setup.py`. `git pull`, rerun a demo, and look for the `✓ Spans tagged with Foundry project …` line. Traces captured before the fix stay hidden; only new runs appear. |
| Red `GET /metadata/identity/oauth2/token` spans, or *Gen AI errors* on Monitor | `DefaultAzureCredential` probing for a managed identity before using your `az login`. Harmless; the agent run itself succeeded. |
| **Observe → Monitor** stuck on *"Setup incomplete: Verifying access"* (or an authorization error) | This is an **RBAC read-access gap**, not an ingestion delay — it never self-heals, so it "stays like this for a while." The connection exists, but the portal separately checks whether **your signed-in account** can *read* the telemetry, and the lab historically granted only AI/Search roles. **Fix:** in the **Azure portal**, open **`clm-appinsights-<token>`** → **Access control (IAM)** → **Add role assignment** → **Monitoring Reader** → your account; then open the workspace **`clm-logs-<token>`** (App Insights here is workspace-based, so trace/dependency data lives there) → **IAM** → **Log Analytics Reader** → your account. Wait 2–5 min for propagation, then click **Check now**. *(Optional: the greyed-out "Estimated cost" tile needs **Cost Management Reader** on the subscription.)* New deployments grant these automatically. |
| Evaluator auth error | The judge is an **Azure OpenAI** deployment. Set `AZURE_OPENAI_ENDPOINT`/`AZURE_OPENAI_DEPLOYMENT` (or rely on the derived project endpoint + AAD). |
| Gate can't read the `clm_rubric` (or `groundedness`) key (exit code **2**) | The gate prints the keys the SDK returned (`Metric keys returned by the SDK: […]`). SDK versions name a metric `<metric>` or `<metric>.<metric>` (e.g. `clm_rubric.clm_rubric`), so first make sure you run the tested **1.18.x** (`python -m pip install -r src/requirements.txt` pins it) and re-run. If the printed list has no `clm_rubric` entry at all, scroll up for evaluator errors (auth or `429`s), fix those or add `--workers 1`, and re-run. |
| `ImportError: Blocked import of regex / defusedxml / … from current working directory …` when running `evaluators.py` (or `safety_eval.py` / `red_team.py`) | This is **NLTK's import guard** (`nltk/inisec.py`, pulled in by `azure-ai-evaluation`), *not* an eval error — it fires before any row is scored. It blocks its helper libs (`regex`, `defusedxml`, …) whenever they resolve to a path **inside the current working directory**, and because the hack's virtualenv lives **inside the repo** (`./.venv`) every site-package counts as "inside cwd". **`-P` / `PYTHONSAFEPATH` do _not_ help** — the guard checks `Path.cwd()`, not `sys.path`. `git pull` the latest scripts (ZIP users: re-download the latest student ZIP): they now pre-import the eval SDK from a throwaway temp directory, so the guard is bypassed automatically. If you can't pull, just run from **any directory outside the repo**, e.g. bash: `cd /tmp && python <path-to-the-hack-folder>/src/evaluators.py`, PowerShell: `cd $env:TEMP; python <path-to-the-hack-folder>\src\evaluators.py` (the scripts resolve their data/paths absolutely, so a different cwd is safe). |
| Gate fails at `--gate 3.0` with a low score (e.g. `CLM rubric=2.0`) | **Diagnose, don't guess.** **(1)** Confirm `clm-corpus` actually has documents: Azure portal → your Search service → **Indexes → `clm-corpus`** (check the document count), or run `python src/kb_setup.py`. A score near 2.0 almost always means the index is **empty or not connected**, so the agent can't cite the right clauses — re-run Challenge 1 seeding (`src/scripts/seed_corpus.py`). **(2)** If it *is* seeded but the score is still under the bar, run **`python src/evaluators.py --explain`** — it prints each groundable row's **CLM rubric + groundedness score** and the LLM judge's own reason, so you can see exactly which rows fall short and why. The gate already excludes the `refusal`, `out_of_scope` and `tool_call` rows, so a low number means the **groundable** rows (grounded_qa + clause_risk) are underperforming. |
| `--gate` exits with a non-zero code, which one? | The exit code tells you why: **1** = the dataset file is missing, *or* an unhandled error (read the Python traceback above it; usually auth or `.env`, see *Evaluator auth error*); **2** = the gate couldn't read the CLM rubric metric (the SDK's key names are printed, see the *can't read the `clm_rubric` key* row); **3** = the rubric is **below your threshold**, so the gate did its job (see the low-score row above); **4** = the `clm-corpus` index is **empty**, so seed it (Challenge 1) and re-run. A deliberate `--gate 5.0` is *supposed* to exit 3. If you're stuck, send your coach the last 15 lines of output. |
| A refusal (e.g. legal advice) shows as a **failure** in a portal evaluation of *Existing traces* | Traces include every playground prompt, and a generic judge doesn't know the agent was *told* to refuse. Use the curated 21-row dataset in Task 4 for the numbers that matter (its `refusal` and `out_of_scope` rows are excluded from the gate for exactly this reason), and make the rubric refusal-aware, see the tip in Task 3. |
| `429` rate-limits / `cannot schedule new futures after shutdown` | The judge/agent deployment is throttled. Re-run with `--workers 1` (or set `PF_WORKER_COUNT`); the target auto-retries 429s with backoff, so a slower run still completes. |
| Bake-off is slow | It runs the dataset twice (once per model). Trim the JSONL while iterating. |

## 🔗 How this fits

**You built** the trust layer — end-to-end **OpenTelemetry** tracing to Application Insights,
evaluation against a labelled set, and a **quality gate** that blocks a bad build.

- **Builds on** Challenge 2's agent — the exact thing being traced and scored.
- **Feeds** Challenge 4's specialists and Challenge 6's CI gate, which reuse this eval discipline.

*In the arc → this is **"prove it's good"**: the GenAIOps layer that turns a demo into something you trust.*

## 🧠 Reflection

- Tracing shows *what happened*; evaluation shows *how good it was*. Which would catch a silent
  grounding regression, and which a latency spike?
- After the bake-off, would you keep drafting on gpt-5.4, or move to the lighter gpt-5.4-nano? What
  evidence (quality vs latency/cost) drives that call — and how would continuous eval keep you honest
  in production?

➡️ Next: **[Challenge 4 — Orchestration + MCP Server](challenge-04.md)**
