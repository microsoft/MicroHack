![Agentic AI Hacks · Contract Lifecycle Management](images/banner.png)

# Agentic AI Hacks · Contract Lifecycle Management

Build a **multi-model, multi-agent** contract assistant on **Microsoft Foundry** — grounded with
**Foundry IQ**, traced and evaluated, exposed as an **MCP server**, and published to **Microsoft 365
Copilot & Teams**.

> A 4.5-hour microhack · 5 challenges (+ optional bonus) · code-first (Python) · runs locally in VS Code.

## Introduction

Contract lifecycle management is where enterprises quietly lose time and money: slow intake,
inconsistent clause review, and missed renewals. In this microhack you'll transform CLM into an
**AI-native, enterprise-ready** system on **Microsoft Foundry** — turning a manual, weeks-long
process into a grounded, **agentic** workflow with a human always in the loop.

The build uniquely combines four things: a **multi-model GPT fleet** — orchestration and specialist
drafting share **GPT-5.4**, clause-analysis runs on **GPT-5.6 Sol**, and renewal tracking runs on
**GPT-5.4-nano**, all inside a single Foundry project; **grounded retrieval with Foundry IQ** over your own contract corpus so
every answer is cited; **tools and an MCP server** that expose the workflow to **Microsoft 365
Copilot**, **Teams**, and any MCP-compatible client; and the full **GenAIOps lifecycle** —
OpenTelemetry tracing to Application Insights, evaluation scorecards with a quality gate, and
*(bonus)* AI red-teaming plus Content Safety guardrails. From grounded single-agent drafting through
multi-agent orchestration to an observable, governed, published assistant, you'll master the full
stack of enterprise agentic AI — and ship something your legal and procurement teams would actually
use.

---

## The scenario — Contoso Global

<p align="center">
  <img src="images/diagrams/user-journey.png" alt="User journey in five steps plus the outcome. Step 1, request a draft: the manager asks for a mutual NDA with Acme for two years; the Intake and Drafting agent on gpt-5.4 drafts from an approved template, built in Challenge 2. Step 2, check their draft: the manager shares Acme's counter-draft MSA; the Clause and Risk agent on gpt-5.6-sol compares every clause with the standard clause library and scores the risk, built in Challenge 4. Step 3, ask with citations: the manager asks for the standard indemnity cap; Foundry IQ over the knowledge base clm-contracts-kb answers with sources, built in Challenge 2. Step 4, review and sign off: the manager reads the flags and citations and approves; nothing is finalized without a human, and Foundry guardrails block unsafe requests, Challenges 2 and 4. Step 5, track obligations: the Obligation and Renewal agent on gpt-5.4-nano reads contract status and upcoming renewals from contracts_seed.json, with Azure SQL optional; it ships ready to run in src/agents. Outcome: every step is traced in Application Insights and scored by evaluations in Challenge 3, red-teamed in bonus Challenge 6, and published to Teams and Microsoft 365 Copilot in Challenge 5." width="100%">
</p>

This microhack uses a fictitious multinational, **Contoso Global**, but the scenario applies to any
enterprise that manages contracts at scale. The points below illustrate the conceptual scenario.

❶ Contoso signs **hundreds of contracts a month** — NDAs, MSAs, procurement and partnership
agreements — each moving through the same lifecycle: intake → drafting → clause review → approval →
obligation tracking → renewal.

❷ The business runs on two numbers: **cycle time** and **renewal capture**. Today that's a **~17-day**
turnaround and **~11% of auto-renewals missed** — and every missed renewal is lost revenue or
unwanted lock-in.

❸ Reviewing a counterparty draft means **manually comparing every clause to the enterprise Standard
Clause Library** — slow, inconsistent between reviewers, and impossible to scale.

❹ Contracts and their obligations are **scattered across SharePoint, email, and legacy systems** —
there's no single source of truth for status, owners, and key dates.

❺ Legal and Procurement can't hand this to a black box: **human sign-off, citations, and a full audit
trail are non-negotiable.** Trust, traceability, and safety are requirements, not extras.

The process is complex and coordination-heavy. Common challenges include:

- Drafting consistently from **approved templates** instead of ad-hoc copy-paste.
- **Risk-scoring** counterparty clauses against the standard — quickly and repeatably.
- Answering *"what's our standard position on X?"* with **cited** sources, not tribal knowledge.
- Keeping a human **in the loop** on every finalization, with a reviewable trail.
- Never missing a **renewal or obligation** date across thousands of live contracts.

Agents help by coordinating these steps — drafting, reviewing, answering, tracking, and alerting —
while keeping a person in control. You'll build an **Agentic CLM** system: an **Orchestrator**
coordinating grounded specialist agents, all inside one Microsoft Foundry project with **human
sign-off and full tracing**.

### Meet the contract manager

> 👤 **Persona** — a **Legal / Procurement contract manager** at Contoso Global, drowning in intake,
> clause review, and renewals. They live in **Microsoft 365 Copilot & Teams** — not in a new tool.
> The whole system meets them there.

### The end-to-end journey

Here's a single day in that manager's life once the Agentic CLM assistant is live. Each step maps
directly to what you build in the challenges — follow the [user-journey
diagram](images/diagrams/user-journey.png) alongside this table.

| # | What the manager does | What happens under the hood | Foundry capability | Built in |
|---|-----------------------|-----------------------------|--------------------|----------|
| **1 · Request a draft** | *"Draft a mutual NDA with Acme, 2-yr term."* | **Intake & Drafting** agent (GPT-5.4, shared with the Orchestrator) drafts from an **approved template** | Grounded agent + tools | [C2](challenges/challenge-02.md) |
| **2 · Check their draft** | Uploads Acme's counter-draft MSA | **Clause & Risk** agent (GPT-5.6 Sol) scores every clause against the **Standard Clause Library** and flags deviations | Specialist agent + orchestration | [C4](challenges/challenge-04.md) |
| **3 · Ask, with citations** | *"What's our standard indemnity cap?"* | **Foundry IQ** answers over the Contoso corpus — **with sources** | Agentic retrieval (Foundry IQ) | [C2](challenges/challenge-02.md) |
| **4 · Review & sign off** | Reads flags + citations, edits, **approves** | **Human-in-the-loop** — nothing is finalized without sign-off | HITL + guardrails | [C2](challenges/challenge-02.md) · [C4](challenges/challenge-04.md) |
| **5 · Track obligations** | Reviews upcoming renewals | **Obligation & Renewal** agent (GPT-5.4-nano) **reads** contract status and upcoming renewals via function tools, from `contracts_seed.json` (Azure SQL only if configured) | Function tools | Ready to run in [`src/agents/`](src/agents/obligation_renewal_agent.py) |

> 🔒 **Under the hood, every step runs in one Microsoft Foundry project** — traced (Application
> Insights), scored by **evaluations** *([C3](challenges/challenge-03.md))*, and guarded by **Content Safety**
> *(bonus [C6](challenges/challenge-06.md))*. That observability + safety layer is what turns a demo into something
> legal and procurement teams would actually trust.

📊 Prefer a visual? The user-journey diagram above is saved in
[`images/diagrams/`](images/diagrams/) as [`user-journey.png`](images/diagrams/user-journey.png), alongside
[`architecture.png`](images/diagrams/architecture.png).

---

## Architecture

The diagram below shows the end-to-end architecture you'll build: the published agent the contract manager uses
on top, your in-process agents in the middle, grounding and data on the right, and observability underneath. Its
source spec is [`images/diagrams/src/architecture.json`](images/diagrams/src/architecture.json).

<img src="images/diagrams/architecture.png" alt="Architecture of the CLM hack. A Contract Manager chats in Microsoft 365 Copilot or Teams with the Foundry agent clm-contract-agent on gpt-5.4, published in Challenge 5. That agent calls the clm-mcp server on Azure Container Apps over MCP and HTTPS; the server builds its own specialist instances, which retrieve from the knowledge base. In your process, you run the Orchestrator on gpt-5.4, which calls Intake and Drafting on gpt-5.4 and Clause and Risk on gpt-5.6-sol as tools. Obligation and Renewal on gpt-5.4-nano is a standalone agent that the orchestrator does not call. Intake and Drafting and Clause and Risk retrieve from the Foundry IQ knowledge base clm-contracts-kb, which plans queries with gpt-5.4 at low effort over the Azure AI Search index clm-corpus, seeded by seed_corpus.py from local PDFs, with SharePoint optional. Intake and Drafting and Obligation and Renewal read contract status from contracts_seed.json, with Azure SQL optional. Clause and Risk can use Bing web grounding, which is optional and off by default. The orchestrator and its agents send OpenTelemetry traces to Application Insights (Challenge 3), which feed evaluations with the rubric and the quality gate. Foundry guardrails on the published agents and red-team scans (Challenges 2 and 6) protect the system." width="100%">

❶ **Where the manager works.** The Contract Manager chats in **Microsoft 365 Copilot and Teams** with
`clm-contract-agent`, a **Foundry agent** you publish in [Challenge 5](challenges/challenge-05.md). Its only tool is the
**clm-mcp server** you host on Azure Container Apps in [Challenge 4](challenges/challenge-04.md); the server builds its own
instances of your specialist agents. No new app to learn.

❷ **Your code, in process.** In [Challenges 2 to 4](challenges/challenge-02.md) you build the agents in Python. The
**Orchestrator (GPT-5.4)** routes each request and recommends human review; it calls two specialists as tools:
**Intake & Drafting** (GPT-5.4) for template drafting and cited answers, and **Clause & Risk** (GPT-5.6 Sol) for
clause comparison and risk scoring. **Obligation & Renewal** (GPT-5.4-nano) is a standalone agent for renewal dates;
the orchestrator does not route to it. Three model deployments serve four agent roles.

❸ **Grounding and data.** **Foundry IQ** (`clm-contracts-kb`) gives the drafting and clause agents agentic retrieval
with citations: it plans queries with GPT-5.4 at low effort over the **Azure AI Search** index `clm-corpus`, which
`seed_corpus.py` fills from the local PDFs (a SharePoint library is an optional source). Contract status comes from
`contracts_seed.json`, with **Azure SQL** used only if you deploy it (off by default). **Bing grounding** for
Clause & Risk is optional and also off by default.

❹ **Observe and protect.** Every run of your code streams **OpenTelemetry traces to Application Insights**, which feed
**evaluations**, the CLM rubric and the quality gate ([Challenge 3](challenges/challenge-03.md)). **Foundry guardrails** on
the published agents and **red-team** scans ([Challenges 2 and 6](challenges/challenge-06.md)) keep it safe. That layer
turns a demo into something legal and procurement teams would trust.

### Multi-model GPT fleet

The fleet uses four agent roles across three distinct GPT deployments in **one** Foundry project:
the Orchestrator and Intake & Drafting share GPT-5.4, Clause & Risk uses GPT-5.6 Sol, and
Obligation & Renewal uses GPT-5.4-nano. The platform remains model-agnostic — teams can swap GPT
deployments through configuration without changing the agent or tool code.

| Agent | Model | Why this model |
|-------|-------|----------------|
| **Orchestrator** | GPT-5.4 | Fast, deterministic routing + tool/hand-off calls |
| **Intake & Drafting** | **GPT-5.4** | High-fidelity, template-grounded drafting; shares the Orchestrator deployment |
| **Clause & Risk** | **GPT-5.6 Sol** | Structured clause comparison + nuanced risk rationale |
| **Obligation & Renewal** | GPT-5.4-nano | Cheap, high-frequency structured extraction + alerts |

---

## Learning Objectives 🎯

By participating in this hackathon, you will learn how to:

- **Build grounded, tool-using agents with the [Microsoft Agent Framework](https://learn.microsoft.com/agent-framework/overview/agent-framework-overview)** — author agents with instructions, tools, and safety on Foundry as the chat-client provider, and run the *same* patterns across multiple **GPT** deployments from the [Foundry model catalog](https://learn.microsoft.com/azure/ai-foundry/concepts/foundry-models-overview). *(Challenges [2](challenges/challenge-02.md), [4](challenges/challenge-04.md))*
- **Ground answers with [Foundry IQ](https://learn.microsoft.com/azure/ai-foundry/agents/concepts/what-is-foundry-iq)** — connect a knowledge source over your contract corpus and use [agentic retrieval](https://learn.microsoft.com/azure/search/search-agentic-retrieval-concept) on [Azure AI Search](https://learn.microsoft.com/azure/search/search-what-is-azure-search) so every answer is **cited**, not hallucinated. *(Challenge [2](challenges/challenge-02.md))*
- **Connect tools and expose an [MCP server](https://learn.microsoft.com/azure/ai-foundry/agents/how-to/tools/model-context-protocol)** — add a [function tool](https://learn.microsoft.com/azure/ai-foundry/agents/how-to/tools/function-calling) that reads contract status from [Azure SQL](https://learn.microsoft.com/azure/azure-sql/database/sql-database-paas-overview), then publish the workflow as a **Model Context Protocol** server any MCP client can call. *(Challenge [4](challenges/challenge-04.md))*
- **Orchestrate a multi-agent system with the [Microsoft Agent Framework](https://learn.microsoft.com/agent-framework/overview/agent-framework-overview) agent-as-tool pattern** — an **Orchestrator** delegating to specialist drafting, clause-risk, and renewal agents via `agent.as_tool(...)` (reinforced by this [multi-agent training module](https://learn.microsoft.com/training/modules/develop-multi-agent-azure-ai-foundry/)). *(Challenge [4](challenges/challenge-04.md))*
- **Practice GenAIOps — [tracing](https://learn.microsoft.com/azure/ai-foundry/how-to/develop/trace-agents-sdk) & [observability](https://learn.microsoft.com/azure/ai-foundry/concepts/observability)** — emit **OpenTelemetry** traces to **Application Insights**, then run [evaluations](https://learn.microsoft.com/azure/ai-foundry/how-to/develop/evaluate-sdk) to score quality, add a **quality gate**, and run a **flagship-vs-mini bake-off**. *(Challenge [3](challenges/challenge-03.md))*
- **Publish to [Microsoft 365 Copilot & Teams](https://learn.microsoft.com/azure/ai-foundry/agents/how-to/agent-365)** — surface the assistant where contract managers already work. *(Challenge [5](challenges/challenge-05.md))*
- **Apply Responsible AI** *(bonus)* — [red-team the agent](https://learn.microsoft.com/azure/ai-foundry/how-to/develop/run-scans-ai-red-teaming-agent), add [Azure AI Content Safety](https://learn.microsoft.com/azure/ai-services/content-safety/overview) / PII guardrails, and gate releases on a **quality + safety** check in CI. *(Challenge [6](challenges/challenge-06.md))*

---

## The logic of this hack

Every challenge adds **one capability** to the **same Foundry project** — read top to bottom, the six
challenges are a single story:

1. **Ground it** *(C1–C2)* — deploy Foundry, seed the Contoso corpus, and build an agent that answers
   **from the documents, with citations** — not from model memory.
2. **Prove it's good** *(C3)* — trace every run and score it against a labelled set, with a **quality
   gate** that blocks a bad build.
3. **Orchestrate a team** *(C4)* — add a second specialist and an **Orchestrator** that routes to both,
   then expose the whole workflow as a reusable **MCP server**.
4. **Deliver it** *(C5)* — **publish** the Orchestrator to M365 Copilot & Teams so legal uses it where
   they already work.
5. **Make it safe** *(C6, bonus)* — **red-team** it, add **Content Safety**, and gate CI so a risky
   change can never ship.

> In one line: **a grounded assistant → proven trustworthy → scaled into a team → delivered to users →
> hardened for production.** Each challenge closes with a **🔗 How this fits** note tying its piece back
> to this arc.

## Challenges

| # | Challenge | Focus | Duration |
|---|-----------|-------|----------|
| [1](challenges/challenge-01.md) | Resource deployment · local venv setup · `.env` · corpus seeding | Setup | 30 min |
| [2](challenges/challenge-02.md) | Intake & Drafting agent + Foundry IQ + tools | Grounding · tools · guardrails | 60 min |
| [3](challenges/challenge-03.md) | Observability, tracing & evaluation | Tracing · eval | 60 min |
| [4](challenges/challenge-04.md) | Clause & Risk agent + Orchestrator + MCP server | Orchestration · MCP | 55 min |
| [5](challenges/challenge-05.md) | Publish to M365 Copilot & Teams | Publish | 30 min |
| [6](challenges/challenge-06.md) 🧪 | *Bonus:* Safety, Red-Teaming & Continuous Eval | Responsible AI · CI gate | optional |

## Suggested agenda (4.5h)

| Time | Activity |
|------|----------|
| 09:00 – 10:00 | Tech Talk |
| 10:00 – 12:30 | Team hacking — Challenges 1, 2, 3 |
| 12:30 – 13:30 | Lunch break |
| 13:30 – 15:30 | Team hacking — Challenges 4, 5 |
| 15:30 – 16:00 | Final discussion / wrap up |

> 🧪 **Bonus [Challenge 6](challenges/challenge-06.md)** (Safety, Red-Teaming & Continuous Eval) is optional — for
> teams who finish early. It doesn't fit inside the 4.5h; tackle it if you have time or as follow-up.

> 👩‍🏫 **Running this event?** See the **[Coach & Facilitator Guide](docs/coach-guide.md)** — before-the-day
> checklist, run-of-show, per-challenge blockers & hints, and a reset/recovery playbook.

---

## Prerequisites

> 💡 **Set these up before the event.** At the last event, most of the time lost went to installing tools in the
> first lab. The **[before-you-arrive checklist](docs/before-you-arrive.md)** has the install links, and
> `python src/scripts/preflight.py` verifies everything below in a few seconds.

- An **Azure subscription** with rights to create a Foundry project and deploy GPT models (confirm
  availability in your target region via the model catalog).
- **The lab files:** **clone this repo** (needs **Git** and a free **GitHub account**) **or** download and extract the **student ZIP** (no GitHub account or Git needed). Both are fine.
- **Python 3.11+**, **VS Code** (with the Python extension) and the **Azure CLI** (`az`) **2.87.0 or newer** installed locally. The **Azure Developer CLI** (`azd`) is only needed if you self-host with `azd up`. Basic Python knowledge; a virtual environment keeps the pinned deps isolated.
- For Challenge 5: a Microsoft 365 tenant where you can sideload a Teams app (or a coach-provided one).

## Getting started

1. **Get the lab files (clone this repo or extract the student ZIP) and open the folder in VS Code** (no fork needed — the optional Challenge 6 CI bonus is the only part that needs a fork). Create a virtual environment and install the dependencies:
   ```bash
   python -m venv .venv
   source .venv/bin/activate            # Windows (PowerShell): .venv\Scripts\Activate.ps1
   python -m pip install --upgrade pip
   pip install -r src/requirements.txt
   ```
2. `az login` (and `azd auth login` if you use the `azd up` path)
3. Do **[Challenge 1](challenges/challenge-01.md)** to deploy resources and seed the corpus — provision with
   **`azd up`** (run from `src/`; Bicep in `labautomation/infra/`), the **`labautomation/deploy`** script, or the one-click
   **Deploy to Azure** button (`infra/azuredeploy.json`). The first two autofill your `.env`.
   - **Seeding the corpus — default is Path B** (Challenge 1 · Task 5): **Path B (local-PDF)** needs
     no SharePoint and no admin consent, works in every tenant, and builds the `clm-corpus` index —
     just run `python src/scripts/seed_corpus.py --local` (no `.env` editing). **Path A**
     (real SharePoint corpus) is optional and needs **tenant-admin** rights; both build the identical index.
4. Work through Challenges 2 → 5.

---

## Repo layout

```
.
├── README.md                 # this file
├── challenges/               # challenge-01 … challenge-06 (one markdown brief per challenge)
├── walkthrough/              # challenge-0N/solution-0N.md — reference solution per challenge
├── src/                      # all source code + build/config: agents/, clm_common/, mcp_server/, data/, scripts/ …
│   ├── azure.yaml            # azd config (points at ../labautomation/infra, write-.env hook) — run `cd src && azd up`
│   ├── Dockerfile            # Challenge 4 MCP server image (.dockerignore alongside; build context = src/)
│   ├── requirements.txt      # Python dependencies
│   └── data/                 # CLM corpus (PDF contracts/templates/clauses/policies) + eval datasets
├── labautomation/            # infra (Bicep) + deploy, seed corpus/SQL, write .env, smoke test
├── images/                   # rendered images + per-challenge screenshots + diagrams
└── docs/                     # coach guide, before-you-arrive checklist, marketing
```

> Generate the banner with `python src/scripts/make_banner.py`. The diagrams in `images/diagrams/` are rendered from
> the JSON specs in `images/diagrams/src/`. Regenerate the Teams app icons with `python src/scripts/make_icons.py`.

Each challenge README follows the same anatomy: **🎯 Objective · 🧭 Context · ✅ Tasks · ✔️ Success
criteria · 🛠️ Troubleshooting · 🧠 Reflection**.

> **On "solutions":** each challenge folder ships a **complete, working reference implementation** —
> there's no separate `solutions/` folder. The challenge is to **run it, understand *why* it works, and
> extend it**, not to type it from a blank file. The code *is* the answer key.

---

> **Guardrail:** the agents assist Legal & Procurement — they draft, analyze, and recommend, but they
> **do not give legal advice** and **never execute a contract**. A human always approves and signs.

---

## Contributing

This project welcomes contributions and suggestions. Most contributions require you to agree to a
Contributor License Agreement (CLA) declaring that you have the right to, and actually do, grant us
the rights to use your contribution. For details, visit [https://cla.opensource.microsoft.com](https://cla.opensource.microsoft.com).

When you submit a pull request, a CLA bot will automatically determine whether you need to provide
a CLA and decorate the PR appropriately (e.g., status check, comment). Simply follow the instructions
provided by the bot. You will only need to do this once across all repos using our CLA.

This project has adopted the [Microsoft Open Source Code of Conduct](https://opensource.microsoft.com/codeofconduct/).
For more information see the [Code of Conduct FAQ](https://opensource.microsoft.com/codeofconduct/faq/) or
contact [opencode@microsoft.com](mailto:opencode@microsoft.com) with any additional questions or comments.

## Trademarks

This project may contain trademarks or logos for projects, products, or services. Authorized use of Microsoft
trademarks or logos is subject to and must follow
[Microsoft's Trademark & Brand Guidelines](https://www.microsoft.com/legal/intellectualproperty/trademarks/usage/general).
Use of Microsoft trademarks or logos in modified versions of this project must not cause confusion or imply Microsoft sponsorship.
Any use of third-party trademarks or logos are subject to those third-party's policies.