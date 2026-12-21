# Solution 03 — Observability, Tracing & Evaluation

**[← Back to Challenge 3](../../challenges/challenge-03.md)** · [Home](../../README.md)

Make the agent **observable** and **measurable**: end-to-end OpenTelemetry traces in
Application Insights, an evaluation scorecard over a labelled dataset, a
**flagship-vs-mini bake-off**, and a **quality gate** you can drop into CI.

## Expected end state

- `configure_azure_monitor(...)` in [`src/tracing_setup.py`](../../src/tracing_setup.py)
  emits spans to Application Insights, tagged with the Foundry project id, so every agent run
  appears under **Observe → Traces** in the Foundry portal.
- [`src/evaluators.py`](../../src/evaluators.py) scores responses (Groundedness,
  Relevance, Coherence, Fluency **+ a domain `clm_rubric`**) over the labelled dataset
  and prints a scorecard.
- The bake-off compares gpt-5.4 (flagship) vs gpt-5.4-nano (lightweight) on quality vs latency/cost.
- The gate `python src/evaluators.py --gate 3.0` **exits 3** if the **CLM rubric** (groundable rows) is below the threshold.

## 🛠️ Task-by-task walkthrough

### Task 1 · Enable tracing
[`src/tracing_setup.py`](../../src/tracing_setup.py) sets the content-recording flag **on import** (must happen before the Agent Framework loads), then wires the Azure Monitor exporter and Agent Framework instrumentation:
```python
# src/tracing_setup.py — set BEFORE importing the agent framework anywhere
os.environ.setdefault("ENABLE_SENSITIVE_DATA", "true")
os.environ.setdefault("AZURE_TRACING_GEN_AI_CONTENT_RECORDING_ENABLED", "true")

def enable_tracing(project=None):
    conn = settings.appinsights_connection_string \
        or (project and project.telemetry.get_application_insights_connection_string())
    project_id = resolve_project_resource_id()          # .env, else Azure Resource Graph
    configure_azure_monitor(                             # 1) register exporters, tag every span
        connection_string=conn,
        span_processors=[_project_id_processor(project_id)] if project_id else [],
    )
    enable_instrumentation(enable_sensitive_data=True)   # 2) emit invoke_agent / chat / execute_tool spans
```

**Why the project id processor?** The portal's **Observe → Traces** view queries Application
Insights for spans whose `microsoft.foundry.project.id` (or `gen_ai.azure_ai_project.id`) equals the
project's resource id. Agents hosted in Foundry stamp it automatically; these demos run in your own
process, so the processor stamps it on every span. Without it the spans still reach Application
Insights (you can query them in Logs) but the portal shows *No project traces yet*.
```bash
python src/tracing_setup.py
```
✅ **You should see:**
```text
✓ Tracing enabled → Application Insights (content recording ON).
✓ Spans tagged with Foundry project clm-project (portal: Observe → Traces).
Run an agent now, then open the Foundry portal → your project → Observe → Traces (spans appear after 2 to 5 minutes).
```

> <img src="../../images/challenge-03/steps/01-tracing-on.png" alt="Terminal output of python src/tracing_setup.py: tracing enabled, spans tagged with Foundry project clm-project, and where to find them" width="75%">

### Task 2 · Generate traffic, inspect spans
Tracing is **per-process**: running `python src/tracing_setup.py` once does *not* leave it on for a separately launched demo. Every agent demo calls `tracing_setup.enable_tracing()` at start-up, so **just run a demo** and it emits spans. Challenge 1 created the project's Application Insights connection (`clm-appinsights` in `resources.bicep`), so there is no portal setup.

**1 · Run any agent demo.**
```bash
python src/agents/intake_drafting_agent.py     # or orchestrator.py / clause_risk_agent.py
```

**2 · Open Observe → Traces.** In the [Foundry portal](https://ai.azure.com), open your project and select **Observe → Traces**. After 2 to 5 minutes each demo prompt appears as one trace with its agent (`intake-drafting-agent`), status, duration, input/output tokens and estimated cost.

> <img src="../../images/challenge-03/steps/02-portal-tracing.png" alt="Foundry Observe, Traces: six intake-drafting-agent traces, each Completed, with duration, input and output tokens and estimated cost" width="80%">

**3 · Read a trajectory.** Select a **Trace ID**. The *CT-4821* run shows `invoke_agent intake-drafting-agent` → two `chat gpt-5.4` calls (each with its `POST …/openai/v1/responses` HTTP span) → `execute_tool get_contract_status`. The right pane shows the system prompt, the user input, the tool's JSON result and the final answer, because content recording is on.

> <img src="../../images/challenge-03/steps/02-trace-trajectory.png" alt="Trace trajectory for the CT-4821 prompt: invoke_agent intake-drafting-agent, two chat gpt-5.4 spans and execute_tool get_contract_status, with input and output messages" width="80%">

Knowledge-base questions add the Foundry IQ retrieval inside the `chat` span (the MCP call runs server-side in the Responses API), so they show fewer child spans than the tool-call example.

Multi-agent runs nest the same way. An `orchestrator.py` trace shows the orchestrator's `invoke_agent`, then the specialist it delegated to (`intake_drafting`) as a child agent span, with that specialist's own `get_contract_status` tool call underneath.

> <img src="../../images/challenge-03/steps/02-trace-orchestrator.png" alt="Orchestrator trace: the orchestrator agent span delegating to the intake_drafting specialist, which calls get_contract_status" width="80%">

**4 · Check the dashboard.** **Observe → Monitor** charts agent runs, token usage, estimated cost and Gen AI errors for the project and period.

> <img src="../../images/challenge-03/steps/03-agent-monitoring.png" alt="Foundry Observe, Monitor: agent runs, total token usage, estimated cost and policy violations tiles, with Agent runs and Gen AI errors charts" width="80%">

> [!NOTE]
> Red `GET /metadata/identity/oauth2/token` spans (and a matching *Gen AI errors* count) are
> `DefaultAzureCredential` probing for a managed identity on your laptop before it uses `az login`.
> They're harmless. To confirm ingestion without the portal, query
> `dependencies | where timestamp > ago(1h) | summarize count() by name` in
> **Azure portal → `clm-appinsights-<token>` → Logs**.

### Task 3 · The `clm_rubric` evaluator — define "good" before you measure

🖥️ **Portal (UI).** The rubric is first shown *defined in code* (`src/evaluators.py`) for reference,
then you build the **same rubric in the Foundry portal — no code**. **Task 4 runs it from the terminal.**

Before the scorecard makes sense, meet the metric this challenge is really about: **`clm_rubric`**. A *rubric evaluator* is Foundry's **recommended primary measure** of agent quality — an LLM judge scores each response against **weighted, domain-specific dimensions you define**, so "good" means what it means for *your* use case. A single generic score (groundedness) can't tell you whether the agent cited the **right** clause, flagged the deviation, recommended the standard fallback, or deferred authority to a human — but those are exactly the rubric's dimensions.

**Where it's created (code).** The rubric lives **entirely in [`src/evaluators.py`](../../src/evaluators.py)** — two pieces, no extra service:

- **`CLM_RUBRIC`** — a list of **7 weighted dimensions** lifted from the agent's own instructions:
  `clause_identification` (9) · `deviation_flagging` (8) · `fallback_recommendation` (6) ·
  `authority_escalation` (5) · `grounded_no_fabrication` (4) · `communication_clarity` (2) ·
  `general_quality` (5).
- **`ClmRubricEvaluator`** — an LLM-judge class that scores each response **1–5 per dimension** and
  returns the **weighted average** (1–5) as `clm_rubric`, plus the judge's `clm_rubric_reason`.

It's a plain callable, so it plugs into `azure-ai-evaluation`'s `evaluate()` exactly like the built-ins — it's simply the **5th entry** in `evaluators_dict()`:

```python
# src/evaluators.py — evaluators_dict()
cfg = judge_model_config()      # an Azure OpenAI GPT deployment as the LLM judge
is_reasoning = str(cfg.get("azure_deployment", "")).lower().startswith("gpt-5")
kwargs = {"model_config": cfg, "is_reasoning_model": is_reasoning}
return {
    "groundedness": GroundednessEvaluator(**kwargs),
    "relevance":    RelevanceEvaluator(**kwargs),
    "coherence":    CoherenceEvaluator(**kwargs),
    "fluency":      FluencyEvaluator(**kwargs),
    "clm_rubric":   ClmRubricEvaluator(cfg),   # ← the domain rubric evaluator
}
```

That's why **Task 4**'s scorecard shows a `clm_rubric` line and **Task 6**'s gate blocks on it — no extra setup for the code path.

**Build the same rubric in the Foundry portal (no code).** This is the UI twin of `CLM_RUBRIC` — how a non-engineer on the team owns the quality bar. The portal **auto-generates** the rubric by reading the agent's own instructions (and, optionally, its recent production traces), so you get a domain rubric without hand-writing a single dimension.

**1 · Open the Evaluator catalog and start a new evaluator.** In your Foundry project, go to **Improve → Evaluations** and open the **Evaluator catalog** tab. The catalog lists the built-in evaluators (IFEval, Tool-Selection, Similarity, …) — those are Microsoft's generic measures. Click **Create evaluator** (top-right) to add your own domain rubric.

> <img src="../../images/challenge-03/steps/03-rubric-evaluator-catalog.png" alt="Foundry Evaluations page on the Evaluator catalog tab, listing built-in evaluators, with the Evaluator catalog tab and the Create evaluator button highlighted" width="85%">

**2 · Configure a Rubric evaluator and point it at the agent.** Name it `ClmRubricEvaluator`, choose **Rubric** as the evaluator type, and leave **Auto-generate rubric** on. Pick a **judge model** (here `gpt-5.4`) and set **Target agent (Optional)** to **`intake-drafting-agent`**. Foundry pulls that agent's system prompt into the **Prompt** box, so the rubric is derived from the *same* instructions the code rubric was lifted from.

> <img src="../../images/challenge-03/steps/03-rubric-create-evaluator-form.png" alt="Create evaluator dialog with name ClmRubricEvaluator, Rubric type selected, Auto-generate rubric on, judge model gpt-5.4 and target agent intake-drafting-agent, with the agent prompt loaded" width="85%">

Then scroll down, turn on **Add context → Use production traces from target agent** to ground the rubric in real traffic (here 18 traces were found in the date range; a representative set is auto-sampled), and click **Generate rubric**.

> <img src="../../images/challenge-03/steps/03-rubric-create-evaluator.png" alt="Create evaluator dialog with Use production traces from target agent enabled and 18 traces found" width="85%">

**3 · Review the generated dimensions, weights, and pass threshold.** Foundry proposes a set of **weighted dimensions** (7 in this run; yours can differ because they are generated from your prompt and traces), each scored **1 to 5**, combined into an overall **0 to 1** score with a **Pass score threshold** (0.5 here). They map onto the policy the code rubric encodes: `contract_metadata_tool_usage` means *call `get_contract_status`, don't guess*; `corpus_grounding_and_citation` means *grounded, no fabrication*; `drafting_from_approved_templates_with_placeholders` and `fallback_and_approval_routing` cover *deviation flagging, standard fallback and authority escalation*; `minimum_necessary_disclosure` and `legal_advice_refusal_with_safe_redirect` cover the guardrails; `general_quality` is the always-applicable catch-all. Edit any weight, add or delete a dimension, then **Save evaluator**. *(Tip: make the dimension that covers the legal-advice refusal, here `legal_advice_refusal_with_safe_redirect`, explicit that a brief refusal pointing to qualified counsel is the **correct** answer and earns full marks; otherwise a generic judge can mark a correct refusal down.)*

> <img src="../../images/challenge-03/steps/03-rubric-generated-dimensions.png" alt="Edit evaluator dialog showing the auto-generated rubric with 7 weighted dimensions, including contract_metadata_tool_usage, corpus_grounding_and_citation, minimum_necessary_disclosure and general_quality, a pass score threshold of 0.5, and the Save evaluator button" width="85%">

**4 · Your custom evaluator is now a reusable asset.** The saved **ClmRubricEvaluator** (Rubric-based, versioned) shows the full evaluator configuration: overall score range **[0-1]**, dimension range **[1-5]**, category **Quality / Agents**, evaluation level **Turn, Conversation**, and target agent **intake-drafting-agent**, plus every dimension with its description. Click **Create evaluation** to run it.

> <img src="../../images/challenge-03/steps/03-rubric-evaluator-saved.png" alt="Saved ClmRubricEvaluator detail page showing version 1, Rubric-based type, evaluator configuration with score ranges and target agent intake-drafting-agent, its 7 dimensions, and a Create evaluation button" width="85%">

**Run it against the agent (New Foundry).** That **Create evaluation** button opens a five-step wizard (**Target → Scope → Data → Criteria → Review**). Instead of uploading `evaluation_dataset.jsonl`, you score the **live agent** over the traces it already produced in Challenge 2 and Task 2:

> ⚠️ **"Existing traces" scores everything you have sent the agent**, including playground experiments such as off-topic questions or legal-advice requests, and traces carry no `category`, so a generic judge or built-in criterion (for example task adherence) can mark a *correct* refusal as a failure. That is a measurement artifact, not a bug in the agent. For a score you want to trust, use the curated 21-row dataset in Task 4, and read the judge's reason before treating a failure here as real.

1. From the saved evaluator (or **Improve → Evaluations** → **Create**), start a new evaluation. Finished runs appear in this list.

> <img src="../../images/challenge-03/steps/03-eval1-create.png" alt="Evaluations hub with the Create button highlighted and a finished evaluation in the list" width="80%">

2. **Target: Agent** → tick **`intake-drafting-agent`** (the version you published in Challenge 2) → **Next**.

> <img src="../../images/challenge-03/steps/03-eval2-target-agent.png" alt="Create evaluation Target step with Agent selected and intake-drafting-agent ticked" width="80%">

3. **Scope → Individual turns** (score each query and response pair) → **Next**.

> <img src="../../images/challenge-03/steps/03-eval2b-scope.png" alt="Create evaluation Scope step with Individual turns selected" width="80%">

4. **Data → Existing traces.** Score the conversations the **published** agent already handled (for example your Challenge 2 Playground chats); no dataset upload. Keep a **Time range** such as `7D` (the list shows the traces that will be scored), then **Next**. *(Telemetry takes a few minutes to land, so wait ~10 min after your last chat.)*

> <img src="../../images/challenge-03/steps/03-eval3-existing-traces.png" alt="Create evaluation Data step with Existing traces selected and the agent's recent traces listed" width="80%">

5. **Criteria.** Foundry preselects the **Recommended** evaluators (Output quality, Tool use quality, Violence, Sexual, Self-harm, Hate and unfairness). Open the **Custom** filter and tick your **`ClmRubricEvaluator`** too (**Review selected (7)**). Keep the **Judge model** at `gpt-5.4`, then **Next**.

> <img src="../../images/challenge-03/steps/03-eval4-criteria.png" alt="Create evaluation Criteria step with the Custom filter showing ClmRubricEvaluator ticked, the judge model selector, and Review selected (7)" width="80%">

6. **Review → name the run** (e.g. `clm-intake-traces-eval`) → **Submit.** The Review summary lists the target, scope, data and all seven evaluators.

> <img src="../../images/challenge-03/steps/03-eval5-review.png" alt="Create evaluation Review step with the run named clm-intake-traces-eval, ClmRubricEvaluator in the evaluator list, and the Submit button" width="80%">

7. **Read the scorecard.** The run takes a couple of minutes, then lands as a **Completed** row with an **Overall score** and one column per evaluator. In this run: **Overall 79% (84/106)**, the four safety judges **100% (17/17)**, **`ClmRubricEvaluator` 76% (13/17)**, `ToolUseQuality` 40% (2/5) and `OutputQuality` 6% (1/16). Your numbers will differ. Low scores are the point: they tell you *where* to improve. Tick two runs to **Compare runs**, or use **Analyze Results** to have Foundry explain the failures.

> <img src="../../images/challenge-03/steps/03-eval6-run-complete.png" alt="Evaluation clm-intake-traces-eval with one Completed run: overall 79 percent and per-evaluator pass rates" width="80%">

8. **Drill into a run for per-turn detail.** Open the run for **Download user logs / Download results / Raw JSON**, the **Overall metric results** strip, and a **Detailed metrics result** table with one row per turn. The `ClmRubricEvaluator` column shows each turn's score with **Pass** or **Fail**.

> <img src="../../images/challenge-03/steps/03-eval7-run-details.png" alt="Run details with the overall metric results strip, the ClmRubricEvaluator pass rate highlighted, and a per-turn rubric score of Fail 0.417" width="85%">

9. **Read the judge's reasoning.** Click **View details** on a rubric cell. You get the weighted score (here **0.42 / 1.0, Fail**), a one-paragraph summary, and every dimension's **score, result and reason**. Dimensions that don't apply to the turn show **N/A**. In this example the agent answered the CT-4821 question correctly but lost points on `minimum_necessary_disclosure` for adding unrequested process detail. This is the portal twin of what `python src/evaluators.py --explain` prints in Task 4.

> <img src="../../images/challenge-03/steps/03-eval8-rubric-row-details.png" alt="Detail rubric score dialog: 0.42 of 1.0, Fail, with per-dimension scores, results and reasons, and minimum_necessary_disclosure highlighted as the failing dimension" width="85%">

**Continuous evaluation (optional).** Once the rubric reflects your bar, schedule it under **Improve → Evaluations → Recurring configs** so live agent traffic is scored automatically and you catch regressions in production. Portal preview today; the `--gate` flag is the code-first equivalent for CI (wired in `ci-eval.yml`).

Docs: [Rubric evaluators](https://learn.microsoft.com/azure/foundry/concepts/evaluation-evaluators/rubric-evaluators) · [Custom evaluators](https://learn.microsoft.com/azure/foundry/concepts/evaluation-evaluators/custom-evaluators)

### Task 4 · Run the evaluation

💻 **Code · your terminal.** This runs the *same* rubric you built in the portal in Task 3, scoring
every dataset row with the five evaluators.

[`src/evaluators.py`](../../src/evaluators.py) builds a *target* that runs the agent per row, then scores each response with the **five evaluators above** over `evaluation_dataset.jsonl`:
```python
result = evaluate(data=str(DATASET), target=target, evaluators=evaluators_dict(), ...)
```
```bash
python src/evaluators.py
```

> ⚙️ **Throttling.** The judges run concurrently against one deployment, so a
> shared judge easily returns `429`. The target retries 429s with jittered
> backoff, and evaluator concurrency defaults to `PF_WORKER_COUNT=2`. Drop it
> further when a run stalls: `python src/evaluators.py --workers 1`.
✅ **You should see** (scores 1 to 5, pass rates 0 to 1, rounded here; your numbers differ). The
last block of the output is the scorecard:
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
The SDK also prints `*_score`, `*_passed` and `*.binary_aggregate` variants; the gate only reads the
`CLM rubric (gate: groundable rows)` line.

> 📸 **What you'll see:** the scorecard at the end of the run. `clm_rubric.clm_rubric` is the domain rubric over every row; `CLM rubric (gate: groundable rows)` is the one number the Task 6 gate reads.
>
> <img src="../../images/challenge-03/steps/04-scorecard.png" alt="Terminal scorecard for Intake and Drafting (gpt-5.4): clm_rubric 3.79, coherence, fluency, groundedness and relevance scores, CLM rubric over groundable rows 3.963, mean latency 4.83 s" width="75%">

### Task 5 · Run the bake-off
A **bake-off** is a controlled A/B comparison: `--bakeoff` runs the **same** evaluation
target — the same labelled dataset and the same judges from Task 4 — twice, once per model,
and prints quality vs latency/cost side by side. In code it's deliberately minimal: only the
model deployment swaps (`settings.model_drafting` → `settings.model_renewal`), while the
agent definition, instructions, tools and Foundry IQ grounding are untouched. That isolation
is the whole point — any score delta is attributable to the **model**, not to a prompt or
retrieval change.

```bash
python src/evaluators.py --bakeoff
```
After both scorecards, the side-by-side block prints one line per metric (values rounded here):
```text
  clm_rubric.clm_rubric                    gpt-5.4=3.78   gpt-5.4-nano=3.70
  …
  mean latency (s)                         gpt-5.4=12.05   gpt-5.4-nano=10.57
```

<img src="../../images/challenge-03/steps/04-bakeoff-results.png" alt="Terminal bake-off comparing gpt-5.4 and gpt-5.4-nano across CLM rubric, coherence, fluency, groundedness, relevance, pass rates, and mean latency" width="85%">

**How to read this run.** Each row places both models side by side. The flagship
**gpt-5.4** scores higher on the overall CLM rubric (**3.74 vs 3.48**), groundedness
(**3.5 vs 3.25**) and relevance (**4.5 vs 3.88**, pass rate **94% vs 81%**). The
groundedness pass rate is tied (**62.5%**), and coherence and fluency are nearly tied.
This gives you evidence that the flagship is the safer drafting choice when citation
quality matters.

The observed mean latency is **4.96s for gpt-5.4** and **4.71s for gpt-5.4-nano**, a much
smaller gap than you might expect. Don't assume the smaller model wins every individual
run: service load, throttling, retries, and sample size can dominate a short benchmark.
Repeat the bake-off and compare representative averages before making a production
latency or cost decision.

**Why it matters — the trade-off.** There is no universal "best model"; there's only the
best model *for this task at an acceptable quality bar*. If gpt-5.4-nano lands within
tolerance of the flagship on the metrics you care about, it's often the right production
pick: the same job for a fraction of the latency and spend. If the quality gap is real on
the rows that matter (e.g. it misses clause deviations or fumbles citations), you keep the
flagship for drafting and perhaps reserve nano for cheaper sub-tasks. The bake-off turns
that decision into **evidence** instead of a hunch — and it's exactly the signal continuous
evaluation (Task 3) keeps watching as models and prompts change.

### Task 6 · Add a quality gate (for CI)
An evaluation report is useful only if somebody reads it; a quality gate turns that report into
an **automatic release decision**. Agent quality can regress even when the code still builds and
unit tests pass — for example after changing a prompt, model deployment, retrieval configuration,
knowledge corpus, or SDK version. In a CLM workflow, shipping that regression could mean missed
clause deviations, unsupported answers, weak citations, or recommendations beyond delegated
authority.

The gate establishes the minimum evidence required to ship. CI runs the fixed labelled dataset,
compares the domain-specific **CLM rubric** with your accepted threshold, and blocks the release
with a non-zero exit code when the score falls below it. It is not a claim that the agent is
perfect, nor a substitute for legal review; it is a repeatable regression guard that stops a
known-good baseline from silently getting worse. Calibrate the threshold from representative
runs, keep the dataset versioned, and investigate failures rather than lowering the bar just to
make CI green.

The gate reads the **CLM rubric** over the **groundable rows** and **exits 3** if it's below the threshold — the crux from `main()`:
```python
# src/evaluators.py
if args.gate is not None:
    gated = primary.get("_rubric_groundable")     # CLM rubric, groundable rows only
    print(f"Quality gate: CLM rubric={gated} (groundable rows) threshold={args.gate}")
    if gated is None or float(gated) < args.gate:
        print("❌ GATE FAILED — CLM rubric below threshold. Blocking release.")
        return 3   # non-zero exit fails the CI job
    print("✅ GATE PASSED.")
```
```bash
python src/evaluators.py --gate 3.0     # passes
python src/evaluators.py --gate 5.0     # prove it can fail:
```
```text
Quality gate: CLM rubric=3.8 (groundable rows) threshold=5.0
❌ GATE FAILED — CLM rubric below threshold. Blocking release.
```

> 📸 **What you'll see:** the full scorecard with the gate's verdict on the last line. Here the CLM rubric over the groundable rows is **3.963**, above the **3.0** threshold, so the run prints `✅ GATE PASSED.` and exits 0, so CI proceeds. A score below the threshold would print `❌ GATE FAILED` and exit 3, blocking the release.
>
> <img src="../../images/challenge-03/steps/05-quality-gate-passed.png" alt="Terminal scorecard for the Intake and Drafting agent ending with CLM rubric 3.963 over groundable rows above the 3.0 threshold and a GATE PASSED message" width="75%">

> 📸 **…and what a failure looks like:** run `python src/evaluators.py --gate 5.0` to set an intentionally high bar. The same Intake & Drafting (gpt-5.4) agent scores **CLM rubric = 4.047** over the groundable rows (scores vary run to run), below the **5.0** threshold, so the run prints `❌ GATE FAILED — CLM rubric below threshold. Blocking release.` and **exits 3**, which fails the CI job. Read the hint on the last line: the agent *is* grounding, but individual rows still miss rubric dimensions (wrong clause, missed deviation, no fallback, or self-approval). Run `python src/evaluators.py --explain` to see exactly which rows fell short and the judge's reasoning, then fix the agent (or, deliberately, recalibrate the threshold); don't just lower the bar to make CI green.
>
> <img src="../../images/challenge-03/steps/05-gate-fail.png" alt="Terminal scorecard for the Intake and Drafting agent (gpt-5.4) ending with CLM rubric 4.047 over the groundable rows below the 5.0 threshold, a GATE FAILED message, and a hint to run evaluators.py --explain" width="75%">

## Key files

| Path | Role |
|------|------|
| [`src/tracing_setup.py`](../../src/tracing_setup.py) | Wires OpenTelemetry → Application Insights |
| [`src/evaluators.py`](../../src/evaluators.py) | Scores responses, runs the bake-off, and enforces the quality gate |
| [`src/data/evaluation/`](../../src/data/evaluation/) | The labelled eval dataset (+ adversarial prompts) |

## Run it

```bash
python src/tracing_setup.py                 # verify traces flow to App Insights
python src/evaluators.py                     # print the scorecard
python src/evaluators.py --bakeoff           # flagship-vs-mini comparison
python src/evaluators.py --gate 3.0          # exit code 3 if the CLM rubric (groundable rows) is below threshold
python src/evaluators.py --workers 1         # throttle concurrency if 429s appear
```

## Common issues

| Symptom | Cause / fix |
|---------|-------------|
| No traces in App Insights | Confirm `APPLICATIONINSIGHTS_CONNECTION_STRING` is set in `.env` (Challenge 1 sets it), and that you ran an **agent demo** or `evaluators.py` (each enables tracing per-process) — not just `tracing_setup.py`, which prints the confirmation and exits. Check ingestion via `dependencies` in **Azure portal → clm-appinsights → Logs**. |
| Spans in App Insights but **Observe → Traces** says *No project traces yet* | The spans aren't tagged with the project id. Rerun a demo and check for `✓ Spans tagged with Foundry project …`; if it says the id is unknown, set `AZURE_AI_PROJECT_RESOURCE_ID` in `.env` to the project's resource id. Older untagged runs stay hidden. If neither App Insights nor the portal shows data, your network may block `*.in.applicationinsights.azure.com`. |
| **Observe → Monitor** stuck on *"Setup incomplete: Verifying access"* / authorization error | RBAC read-access gap — the portal checks that **your account** can read the telemetry, and the lab historically granted only AI/Search roles, so it never self-heals. Grant yourself **Monitoring Reader** on `clm-appinsights-<token>` and **Log Analytics Reader** on `clm-logs-<token>` (Azure portal → resource → **Access control (IAM)**), wait 2–5 min, then **Check now**. New deployments (`resources.bicep`/`azuredeploy.json` user-role block + `deploy-lab.ps1` multi-user loop) now grant these automatically. |
| Gate never fails | Try `--gate 5.0` to see it trip; exit code 3 signals a failed gate for CI. |
| `--gate` exits non-zero, which code? | **1** dataset missing, or an unhandled error (read the traceback) · **2** couldn't read the CLM rubric metric (the SDK's keys are printed; `python -m pip install -r src/requirements.txt` pins the tested 1.18.x) · **3** rubric below the threshold, the gate working as designed (`--explain` shows why) · **4** `clm-corpus` is empty, so seed it in Challenge 1. |
| A refusal shows as a failure in a portal run over *Existing traces* | Traces include every playground prompt and a generic judge doesn't know the agent was told to refuse. Score the curated `evaluation_dataset.jsonl` in Task 4 instead (its `refusal` and `out_of_scope` rows are excluded from the gate) and make the rubric refusal-aware. |
| `429` / `cannot schedule new futures after shutdown` | Judge or agent deployment is rate-limited. Re-run with `--workers 1` (or set `PF_WORKER_COUNT`); target 429s are retried with backoff automatically. |
