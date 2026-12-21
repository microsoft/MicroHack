# Challenge 1 · Setup & Foundry Foundations

**[🏠 Home](../README.md)**  ·  [Challenge 2: Grounded Agent →](challenge-02.md)

Welcome to your very first challenge! Here you lay the foundation for the whole microhack: you'll
deploy the Azure resources, wire up your development environment, and seed the contract corpus the
later challenges build on. By the end you'll have the full **Microsoft Foundry** environment
wired up to **VS Code** on your own machine — so the rest of the hack is pure agent-building.

If something isn't working as expected, please let your coach know.

> **⏱️ Duration:** ~30 min

> **📋 Prerequisites:** set these up **before the event**. The [before-you-arrive checklist](../docs/before-you-arrive.md) has the install links, and `python src/scripts/preflight.py` verifies everything below:
> - An **Azure subscription** your lab was provisioned in *(or, if self-hosting, one with rights to create a Foundry project and deploy GPT models)*.
> - **The lab files:** **clone the repo** (needs **Git** and a free **GitHub account**) **or** download and extract the **student ZIP** (no GitHub account or Git needed). Both work; see [Task 1](#task-1--get-the-lab-files-and-set-up-your-environment-7-min).
> - **VS Code** with the **Python** extension.
> - Installed locally: **Python 3.11+** and the **Azure CLI** (`az`) **2.87.0 or newer**. The **Azure Developer CLI** (`azd`) is only needed if you self-host with `azd up`.

> 🧩 **How to use this challenge:** for a MicroHack event your Azure resources are **provisioned for
> you** — you just point your `.env` at them (Task 3) and **confirm you understand what got created**:
> the Foundry project, the three-model GPT fleet, and the search index the later challenges depend on.
> *(Running outside the platform? One `azd up` provisions the same resources — see Task 3.)*

## 🎯 Objective

- Provision the Azure resources needed for the upcoming challenges into a single resource group.
- Seed the **Contoso Global** contract corpus from a **SharePoint** document library into Azure AI
  Search (via a SharePoint Online indexer) so **Foundry IQ** can ground the agents with **cited** answers.
- Smoke-test the environment so you *know* the GPT model fleet runs before you build.

## 🧭 Context

You run everything from a local copy of the lab files (a clone of this repo, or the extracted student ZIP) in **VS Code**, inside a Python **virtual environment** (Python 3.11+, plus the Azure CLI, and `azd` only if you self-host). For a MicroHack event the resources below are **already provisioned** into **one
resource group** and their endpoints appear on your **lab dashboard**; you copy them into `.env` in
Task 3. *(Self-hosting? One **`azd up`** — Bicep in [`infra/`](../labautomation/infra/) — provisions the
same resource group and autofills `.env`.)*

The following image illustrates the complete setup — every Azure resource, the LLM model fleet, and
the identity + delivery plane around them:

<img src="../images/challenge-01/challenge-0-azure-resources.png" alt="Azure resources for the CLM microhack" width="85%">

All resources reside in a **single resource group** (default name `rg-clm-microhack`, region
`swedencentral`):

- A **Microsoft Foundry** account (Azure AI Services · S0) with a **Foundry project** (`clm-project`)
  — one identity, billing, tracing, and governance plane for the whole system.
- Three **model deployments** — the multi-model GPT fleet the agents run on: **`gpt-5.4`**
  (Orchestrator + Intake & Drafting share it), **`gpt-5.6-sol`** (Clause & Risk), and **`gpt-5.4-nano`**
  (Obligation & Renewal).
- **Azure AI Search** (Basic) — the backing store for the **Foundry IQ** knowledge base (`clm-corpus`
  index, `clm-search` connection).
- **SharePoint document library** *(bring-your-own · Microsoft 365, not an Azure resource)* — the source
  contract corpus. An Azure AI Search **SharePoint Online indexer** crawls it into the `clm-corpus` index.
- **Application Insights** + a **Log Analytics** workspace — OpenTelemetry tracing (Challenge 3).
- *(Optional)* **Azure SQL Database** (Basic) — backs the contract-status / renewal function tool.
- *(Optional)* **Grounding with Bing Search** — public web grounding for the Clause & Risk agent
  (Challenge 4). Off by default; enable with `DEPLOY_BING`/`--with-bing`. Bing data leaves the Azure
  compliance boundary.

Identity is **keyless** for Azure data planes: system-assigned managed identities plus Microsoft Entra
ID RBAC (Azure AI Developer, Cognitive Services User, Search data roles) — all assigned for you during
provisioning. *(The SharePoint indexer authenticates with a separate Entra app registration — see below.)*

<details>
<summary><strong>📦 Resource inventory</strong> (what gets created)</summary>

| Resource | Type / SKU | Default name | Purpose |
|----------|------------|--------------|---------|
| Foundry account | Azure AI Services · `S0` | `clmfoundry****` | Hosts the project + model deployments |
| Foundry project | AI Foundry project | `clm-project` | Agents, connections, tracing |
| Azure AI Search | `Basic` | `clmsearch****` | Foundry IQ knowledge base (`clm-corpus` index) |
| SharePoint library *(BYO · M365)* | document library | *your site* | Source contract corpus → AI Search indexer |
| Application Insights | `web` | `clm-appinsights****` | OpenTelemetry traces |
| Log Analytics | `PerGB2018` | `clm-logs****` | Backing store for App Insights |
| Azure SQL *(optional)* | `Basic` | `clmsql****` | Contract status / renewal dates |
| Grounding with Bing Search *(optional)* | `G1` · `Bing.Grounding` | `clm-bing****` | Public web grounding for Clause & Risk (C3) |

`****` is a short random token so globally-unique names don't collide.

</details>

<details>
<summary><strong>🤖 Model fleet</strong> (the LLM deployments)</summary>

| Deployment | Model · format | SKU | Agent it powers | Challenge |
|------------|----------------|-----|-----------------|-----------|
| `gpt-5.4` | OpenAI `gpt-5.4` (`2026-03-05`) | GlobalStandard · 30 | **Orchestrator** (routing + hand-offs) + **Intake & Drafting** | C1, C3 |
| `gpt-5.6-sol` | OpenAI `gpt-5.6-sol` (`2026-07-09`) | GlobalStandard · 30 | **Clause & Risk** — clause comparison + risk | C4 |
| `gpt-5.4-nano` | OpenAI `gpt-5.4-nano` (`2026-03-17`) | GlobalStandard · 30 | **Obligation & Renewal** — cheap, high-frequency | C3 |

> Every agent runs on **GPT** deployments — all inside **one** Foundry project. That's the multi-model
> GPT fleet you'll build agents on: Intake & Drafting shares the `gpt-5.4` orchestrator deployment,
> while Clause & Risk runs on `gpt-5.6-sol` and Obligation & Renewal on `gpt-5.4-nano`.

</details>

<details>
<summary><strong>📚 CLM corpus</strong> (the data you seed)</summary>

`python src/scripts/seed_corpus.py` creates an Azure AI Search **SharePoint Online indexer** that crawls the
[`data/`](../src/data/) corpus (hosted in your SharePoint library) into Azure AI Search so Foundry IQ can
ground answers with citations. The contract corpus is delivered as **PDF** (the indexer extracts the
text at crawl time); regenerate the PDFs with `python src/scripts/make_corpus_pdfs.py` (needs
`pip install reportlab`) and upload them to the library:

| Folder | Contents | Used by |
|--------|----------|---------|
| `contract_templates/` | Approved NDA / MSA / SOW templates (PDF) | Intake & Drafting (C1) |
| `clause_library/` | `standard_clauses.pdf` — standard positions CL-01…CL-12 | Clause & Risk (C3) |
| `policies/` | Contracting policy + delegation-of-authority matrix (PDF) | All agents (grounding + guardrails) |
| `contracts/` | 5 executed contracts (PDF), one per `contracts_seed.json` row | Clause & Risk (C3), tools (C1/C4) |
| `counterparty_drafts/` | `acme_msa_draft.pdf`, `globex_nda_redline.pdf` — inbound drafts full of red flags | Clause & Risk (C3) |
| `playbooks/` | `negotiation_playbook.pdf` — fallback positions | Intake & Drafting (C1) |
| `evaluation/` | `evaluation_dataset.jsonl` — 16 labelled cases | Evaluation (C2) |

</details>

## ✅ Tasks

> [!NOTE]
> **New to Azure or the terminal? Read this first.** This challenge is 100% click-and-paste — you
> never write code. Do the tasks **in order**, and after each command check the **✅ You should see**
> block before moving on. The **📸 Screenshot slot** boxes show *what the screen looks like* at that
> moment (swap in your own screenshots later). If a step doesn't match, jump to
> [🛠️ Troubleshooting](#️-troubleshooting) — don't push past a red error.

**Before you begin — tick these off:**

- [ ] You can sign in to the [Azure Portal](https://portal.azure.com) with the account your lab was provisioned for (or, if self-hosting, one that can **create resources**).
- [ ] *(Self-hosting only)* Your Azure subscription can deploy **GPT** models (ask your coach if unsure).

### Task 1 · Get the lab files and set up your environment (~7 min)

**No fork needed for the main hack (Challenges 1–5)** — the code you run lives in this repo. **Get the lab files one of two ways (both are fine; pick one and stick with it):**

| | **Option A: clone the repo** | **Option B: student ZIP** |
|---|---|---|
| **Needs** | **Git** and a free **GitHub account** | Nothing extra (no Git, no GitHub account) |
| **How** | `git clone <repo-url>` (copy the URL from the green **Code** button on the repo page), then `cd` into the folder | Download the **student ZIP** from your coach / the MicroHack platform and **extract** it |
| **Updating later** | `git pull` | Download the latest ZIP again and copy your `.env` into it |

Then open the folder (the repo root, the one containing `README.md`) in **VS Code** and create a Python **virtual environment** for the dependencies. *(The **one exception** to "no GitHub account" is the optional **Challenge 6** CI bonus — it runs in **GitHub Actions**, so it needs a **GitHub account and your own fork**; you'll create it there, not now.)*

> [!NOTE]
> Wherever a challenge says **`git pull`** to get the latest fixes, **ZIP users** re-download the latest student ZIP instead (and keep their `.env`).

1. **Clone the repo and open the hack folder** in a **VS Code Terminal** (`` Ctrl+` ``). Every command in
   this hack runs from the hack folder, which the challenges call the **repo root**:

   ```bash
   git clone https://github.com/microsoft/MicroHack.git
   cd MicroHack/03-Azure/01-04-AI/04_Agentic_Contract_Lifecycle_Management
   code .
   ```

   *(Already cloned? `git pull` and `cd` into the same folder.)*

2. **Create and activate a virtual environment** in that terminal, from the repo root:

   ```bash
   python -m venv .venv
   ```

   ```powershell
   # Windows (PowerShell)
   .venv\Scripts\Activate.ps1
   ```

   ```bash
   # macOS / Linux
   source .venv/bin/activate
   ```

   Your prompt should now start with `(.venv)`.

3. **Install the dependencies** into the venv:

   ```bash
   python -m pip install --upgrade pip
   pip install -r src/requirements.txt
   ```

   When the terminal stops scrolling and shows a prompt, it's ready.

4. **Point VS Code at the venv:** open the Command Palette (`Ctrl+Shift+P` / `Cmd+Shift+P`) → **Python: Select Interpreter** → choose the interpreter under **`.venv`**. This makes the editor, terminal, and later tasks use the same environment.

✅ **You'll know it worked when:** the terminal prompt shows **`(.venv)`**, `pip install` finishes with no red errors, and **Python: Select Interpreter** shows `.venv` selected.

> [!NOTE]
> **Why a virtual environment?** It isolates this hack's pinned dependencies from your system Python — and on macOS/Linux with Python 3.12+ it avoids the `externally-managed-environment` error that blocks a global `pip install`. The `.venv` folder lives at the repo root, is already git-ignored, and is where some later scripts (evaluation, red-team) expect it.
>
> While `pip install` runs, skim the [scenario & architecture](../README.md#the-scenario--contoso-global) so the pieces you deploy here make sense.

---

### Task 2 · Log in to Azure (~3 min)

Now connect the terminal to your Azure account. In the **VS Code Terminal**, type this and press Enter:

```bash
az login --use-device-code
```

It prints a short code and a URL. **Open [microsoft.com/devicelogin](https://microsoft.com/devicelogin)**
in a new browser tab, paste the code, and sign in with your Azure account.

> 📸 **Screenshot slot — what you'll see:** the device-login page where you paste the code from the terminal.
>
> <img src="../images/challenge-01/steps/04-az-login-device.png" alt="Screenshot slot: device-code login" width="80%">

✅ **You should see** (your subscriptions listed, then a table like this):

```text
Retrieving tenants and subscriptions for the selection...
[Tenant and subscription selection]
No     Subscription name        Subscription ID                       Tenant
-----  -----------------------  ------------------------------------  -------------
[1] *  My Azure Subscription    2942123c-....-...                     Contoso
```

Then pick the subscription you want to deploy into (replace the id with yours):

```bash
az account set --subscription "<your-subscription-id>"
```

> [!TIP]
> List your subscriptions any time with `az account list --output table`. Copy the **Subscription ID**
> (the long `xxxxxxxx-xxxx-...` value), not the name.

---

### Task 3 · Connect to your provisioned resources (~5 min)

For a **MicroHack event your Azure resources are already provisioned** — a resource group with the
Foundry project, the three-model GPT fleet, and Azure AI Search. You don't deploy anything; you just
point your `.env` at them using the values on your **lab dashboard**.

**Step 3a — create your `.env`** from the template (VS Code terminal, at the repo root):

```bash
cp src/.env.example .env
```

**Step 3b — copy your dashboard values into `.env`.** Open `.env` in the VS Code editor and fill in
the values shown on your lab dashboard:

| Lab dashboard credential | `.env` variable | Example value |
|--------------------------|-----------------|---------------|
| **FoundryProjectEndpoint** | `AZURE_AI_PROJECT_ENDPOINT` | `https://clmfoundry****.services.ai.azure.com/api/projects/clm-project` |
| **SearchEndpoint** | `AZURE_SEARCH_ENDPOINT` | `https://clmsearch****.search.windows.net` |
| **AppInsightsConnectionString** | `APPLICATIONINSIGHTS_CONNECTION_STRING` | `InstrumentationKey=...;IngestionEndpoint=...` |
| **ModelOrchestrator** | `MODEL_ORCHESTRATOR` | `gpt-5.4` |
| **ModelDrafting** | `MODEL_DRAFTING` | `gpt-5.4` |
| **ModelClauseRisk** | `MODEL_CLAUSE_RISK` | `gpt-5.6-sol` |
| **ModelRenewal** | `MODEL_RENEWAL` | `gpt-5.4-nano` |

> [!TIP]
> The model names plus `AZURE_SEARCH_INDEX` (`clm-corpus`) and `AZURE_SEARCH_CONNECTION_NAME`
> (`clm-search`) already have the right defaults in `src/.env.example`, so at minimum you only need to
> paste the two **endpoints** and the **App Insights connection string**. Paste the model names too if
> your dashboard shows different values.

✅ **You'll know it worked when:** `.env` has real values for `AZURE_AI_PROJECT_ENDPOINT` and
`AZURE_SEARCH_ENDPOINT` (not blank). Leave the `SHAREPOINT_*` and the Challenge 5 `MICROSOFT_APP_*` /
`TEAMS_*` variables blank for now — you fill those later.

<details>
<summary><strong>Running outside the MicroHack platform? Self-provision with <code>azd up</code></strong></summary>

If you're **not** on a provisioned lab (e.g. testing in your own subscription), one command creates
everything. First pick a region that offers **all three** models — this repo's infra is pre-pinned for
**`swedencentral`** (`gpt-5.4`, `gpt-5.6-sol`, `gpt-5.4-nano`), so use it unless you know another works.

> [!IMPORTANT]
> **Preflight (30 seconds, saves 10 minutes):** confirm your copy of the lab files has the current model pins
> *before* you provision:
> ```bash
> grep -nE "gptOrchestratorVersion|gptMiniModel|gptMiniVersion|gpt56solVersion" labautomation/infra/resources.bicep
> ```
> ```powershell
> Select-String -Path labautomation/infra/resources.bicep -Pattern "gptOrchestratorVersion|gptMiniModel|gptMiniVersion|gpt56solVersion"
> ```
> ✅ You should see orchestrator `gpt-5.4` `2026-03-05`, renewal `gpt-5.4-nano` `2026-03-17`, and
> clause-risk `gpt-5.6-sol` `2026-07-09`. ❌ If you see older values, run `git pull` first (**ZIP users:** re-download
> the latest student ZIP) — deploying an old template is what triggers `DeploymentModelNotSupported` /
> `ServiceModelDeprecating`.

```bash
cd src                  # azure.yaml (the azd project) lives here
azd auth login          # separate from az login above
azd up                  # answer: environment name (e.g. clm-microhack), your subscription, region = Sweden Central
```

It provisions for **5–10 minutes**, assigns the RBAC roles the later challenges need, creates the
`clm-search` Search connection, the `clm-knowledge-mcp` Foundry IQ connection, and runs the
`postprovision` hook (`src/scripts/write_env.py`) to
**write your `.env` automatically** — so you can skip Step 3b above. Add Azure SQL with
`azd env set DEPLOY_SQL true` (+ `azd env set SQL_ADMIN_PASSWORD '<StrongP@ssw0rd!>'`) or Bing web
grounding with `azd env set DEPLOY_BING true` before `azd up`.

> **Prefer not to use `azd`?** The deploy script provisions the same resources and writes `.env` too
> (add `--with-sql` / `--with-bing`; in PowerShell `-WithSql` / `-WithBing`):
> ```bash
> LOCATION=swedencentral ./labautomation/deploy.sh                 # Linux / macOS / WSL / Cloud Shell
> ```
> ```powershell
> $env:LOCATION = 'swedencentral'; ./labautomation/deploy.ps1      # Windows: needs PowerShell 7+ (run it with `pwsh`)
> ```
> If it fails with `DeploymentModelNotSupported`, a model/version
> isn't offered in your region — see [🛠️ Troubleshooting](#️-troubleshooting).

</details>

---

### Task 4 · Verify your resources (~3 min)

Let's confirm everything landed. Do all three checks:

**4a — Resource group in the Azure Portal.** Open the [Azure Portal](https://portal.azure.com/) →
search for **your resource group** (its name is on your dashboard as **ResourceGroup**; the
self-hosted default is **`rg-clm-microhack`**) → click it. You should see ~7 resources (Foundry account, Azure AI Search,
Application Insights, Log Analytics, and the model deployments live inside the Foundry account).

> 📸 **Screenshot slot — what you'll see:** the `rg-clm-microhack` overview listing the resources.
>
> <img src="../images/challenge-01/steps/07-portal-resource-group.png" alt="Screenshot slot: resource group" width="80%">

**4b — Model deployments in the Foundry portal.** Open [ai.azure.com](https://ai.azure.com) → select
your **`clm-project`** → **Models** (the **Deployments** tab). Confirm the deployments show **Succeeded**:
`gpt-5.4`, `gpt-5.6-sol`, and `gpt-5.4-nano` (**three** model deployments).

> 📸 **What you'll see:** the three model deployments, all "Succeeded".
>
> <img src="../images/challenge-01/steps/08-foundry-deployments.png" alt="Foundry portal Models page, Deployments tab: gpt-5.6-sol, gpt-5.4-nano and gpt-5.4, each Succeeded" width="80%">

**4c — Your `.env` file.** In the VS Code file explorer, open **`.env`** at the repo root. Confirm the
values are filled in (every entry has a value **except** the `SHAREPOINT_*` corpus and the Challenge 5
`MICROSOFT_APP_*` / `TEAMS_*` variables, which you fill later).

> [!CAUTION]
> For convenience, this hackathon keeps secrets (e.g. the SharePoint app secret) in `.env` and uses
> public network access. **Never commit `.env`** — it's already in [`.gitignore`](../.gitignore). In
> production, prefer managed identities, private endpoints, and Key Vault.

---

### Task 5 · Seed the corpus (~7 min)

Build the `clm-corpus` search index that grounds every later challenge (2–6). **The default is
Path B (local-PDF) — it needs no SharePoint, no admin consent, and works in every tenant.** Path A
(SharePoint) is an optional, advanced path for tenant admins who want the real SharePoint-shaped corpus.

> [!NOTE]
> **Which path is mine?**
> - **Path B (local-PDF) — the default; everyone can run this.** It extracts the local corpus PDFs
>   straight into `clm-corpus` — the fastest, most reliable route. **If you're unsure, use Path B.**
> - **Path A (SharePoint) — optional / advanced (tenant admins only).** Builds the real,
>   production-shaped SharePoint corpus in one command, but needs **tenant-admin** rights (Global
>   Administrator / Privileged Role Administrator / Application Administrator). In **shared or managed
>   sandbox tenants** (e.g. `t-…@MngEnv…onmicrosoft.com`) its admin consent silently fails — that's
>   expected; just use Path B.
>
> Both paths build the **identical `clm-corpus` index**, so Challenges 2–6 are unaffected either way.

> [!IMPORTANT]
> **Path B — local-PDF corpus (default · no SharePoint · no admin consent · works in any tenant).**
> It skips SharePoint entirely and extracts the local `src/data/**/*.pdf` corpus straight into the
> `clm-corpus` index — the **same Foundry IQ grounding** the agents use.
>
> 1. **Check `.env`:** `AZURE_SEARCH_ENDPOINT=` must still be set from Task 3. You do **not** need to
>    edit the `SHAREPOINT_*` values: the `--local` flag in the next step makes the script ignore them
>    (they're blank by default anyway), so there's no shell-specific command to run.
> 2. **Seed the corpus** (same command on Windows PowerShell, macOS and Linux):
>    ```bash
>    python src/scripts/seed_corpus.py --local
>    ```
>    You should see `· --local: using the LOCAL-PDF fallback` followed by
>    `✓ uploaded 14/14 local PDF(s) into 'clm-corpus'`, then confirmations for knowledge source
>    **`clm-corpus-ks`** and knowledge base **`clm-contracts-kb`**. *(This needs the **Search Index Data
>    Contributor** role, which provisioning already granted you — if a doc fails, wait a minute for
>    role propagation and re-run; the script is idempotent.)*
> 3. Confirm a **non-zero document count** (Azure Portal → Search service → Indexes → `clm-corpus`), then
>    **jump to [Task 6](#task-6--smoke-test).**
>
> **This has zero impact on Challenges 2–6** — Foundry IQ reads the same `clm-corpus` index through
> `clm-corpus-ks`, never SharePoint directly. Both paths produce the identical knowledge base.

<details>
<summary><strong>Path A — SharePoint corpus (optional · advanced · tenant admins only)</strong></summary>

> [!IMPORTANT]
> **Path A — SharePoint corpus, one command (tenant admins only).** One script does the
> *entire* SharePoint path — Entra app registration, **admin consent**, a SharePoint site,
> uploading the 14 corpus PDFs, and building the index — with **no portal clicks**:
> ```bash
> python src/scripts/setup_sharepoint_corpus.py
> ```
> It reuses your existing `az login`, so admin consent is granted **as you** (the tenant admin) —
> the greyed-out **"Grant admin consent"** wall never applies in your own tenant. When it finishes
> you'll see:
> ```text
> ✓ admin consent confirmed for both Graph permissions
> ✓ site ready: https://<tenant>.sharepoint.com/sites/clm-microhack-corpus
> ✅ Done. SharePoint is now your corpus source: https://<tenant>.sharepoint.com/sites/clm-microhack-corpus
> ```
> Confirm a **non-zero document count** (portal → Search service → Indexes → `clm-corpus`), then
> **jump to [Task 6](#task-6--smoke-test).**
>
> **Prerequisites:** `az login` as your sandbox admin, and Task 3's deploy already wrote `.env`
> (so `AZURE_SEARCH_ENDPOINT` is set). The script is **idempotent** — safe to re-run — and takes
> flags `--dry-run` (preview only), `--skip-upload`, `--skip-index`, and
> `--site-url https://<tenant>.sharepoint.com/sites/<name>` (to reuse a site you already have).

</details>

<details>
<summary><strong>Manual SharePoint setup (advanced · click-by-click — only if you can't run the Path A script)</strong></summary>

> [!TIP]
> **You almost certainly don't need this.** Path A above (`setup_sharepoint_corpus.py`) automates
> every step below. Use this manual walkthrough only if the script can't run in your environment,
> or if you want to see exactly what it does under the hood.

The production-shaped path: the corpus lives in a **SharePoint document library** (bring-your-own —
it's Microsoft 365, **not** created by `azd`) and an Azure AI Search **SharePoint Online indexer**
crawls it into `clm-corpus`. One-time setup: create the library, authorize an app, upload the PDFs,
then index. Work through **B.1 → B.5 in order**.

> [!WARNING]
> **This manual path needs tenant-admin rights** at **B.2** ("Grant admin consent"). In your own
> sandbox tenant you have them — and the **Path A script grants that consent for you automatically**,
> which is why it's the default. If you ever see the button greyed out (or Graph returns *"Tenant
> does not have a SPO license"*), fall back to the **local-PDF path** — it produces the identical
> `clm-corpus` index.

> [!NOTE]
> In this hack you run everything yourself in **your own** admin tenant — there's no coach handing
> you `SHAREPOINT_*` values. If you'd rather not click through this by hand, use the **Path A**
> one-command script above instead.

#### B.1 · Create the SharePoint site + document library

1. Go to **[SharePoint](https://www.office.com/launch/sharepoint)** → **+ Create site** → **Team site**.
2. Name it e.g. **`CLMCorpus`** and finish — it comes with a default **Documents** library.
3. Copy the site URL from your browser bar, e.g. `https://<tenant>.sharepoint.com/sites/CLMCorpus`
   (this becomes `SHAREPOINT_SITE_URL`; the library name `Documents` becomes `SHAREPOINT_DOC_LIBRARY`).

#### B.2 · Authorize an app (Microsoft Entra app registration)

The upload script and the AI Search indexer sign in as an **app** (not as you), so they need an Entra
app registration with two Microsoft Graph **application** permissions:

| Permission | Why it's needed | Used by |
|---|---|---|
| `Sites.ReadWrite.All` | upload PDFs into the library (and read it back) | `upload_corpus_to_sharepoint.py` |
| `Files.Read.All` | read document content while crawling | `seed_corpus.py` indexer |

<details open>
<summary><strong>Option A — automate just the app registration (one script)</strong></summary>

> [!NOTE]
> These helpers do **only** the app + consent + secret. The **Path A** script
> (`setup_sharepoint_corpus.py`) already does this *and* the site, upload, and index — prefer it
> unless you specifically want the app-registration step on its own.

Requires the Azure CLI signed in (`az login`) **and** rights to grant admin consent (Global Admin /
Privileged Role Admin / Application Administrator — in your own sandbox tenant, that's you):

```bash
bash src/scripts/setup_sharepoint_app.sh          # Linux / macOS / WSL
# — or on Windows PowerShell —
pwsh src/scripts/setup_sharepoint_app.ps1
```

It creates the app, adds **both** permissions, **grants admin consent**, mints a **client secret**, and
prints the three `SHAREPOINT_*` values to paste into `.env`. If you lack consent rights it still creates
everything and prints the single `az ad app permission admin-consent …` command an admin must run.

✅ **You should see** a block like:
```text
SHAREPOINT_TENANT_ID=8f9a...c21
SHAREPOINT_APP_ID=3d2b...9f4
SHAREPOINT_APP_SECRET=Xy7Q~....(shown once)
```
</details>

<details>
<summary><strong>Option B — do it by hand in the portal (click-by-click)</strong></summary>

1. Open the **[Microsoft Entra admin center](https://entra.microsoft.com)** → **Identity → Applications
   → App registrations → + New registration**. Name it **`CLM Microhack Corpus`**, leave the defaults,
   and click **Register**. On the **Overview** page, copy the **Application (client) ID** and the
   **Directory (tenant) ID**.

   > 📸 **Screenshot slot:** the *New registration* form / Overview with the client + tenant IDs.
   >
   > <img src="../images/challenge-01/steps/11-appreg-create.svg" alt="Screenshot slot: new app registration" width="80%">

2. In the app, open **API permissions → + Add a permission → Microsoft Graph → Application
   permissions**. Search for and tick **`Sites.ReadWrite.All`** and **`Files.Read.All`**, then click
   **Add permissions**. *(Application, not Delegated.)*

   > 📸 **Screenshot slot:** the API permissions list showing both Graph **Application** permissions added.
   >
   > <img src="../images/challenge-01/steps/12-api-permissions.svg" alt="Screenshot slot: Graph API permissions" width="80%">

3. Click **Grant admin consent for &lt;tenant&gt;** and confirm — both rows must turn to green
   **"Granted for &lt;tenant&gt;"**. **If this button is greyed out you are _not_ a tenant admin: stop
   and switch to the local-PDF fallback (Path B) — you don't need SharePoint to finish the hack.**
   (In your own sandbox tenant the Path A script grants this consent for you automatically.)

   > 📸 **Screenshot slot:** green "Granted for &lt;tenant&gt;" checkmarks on both permissions.
   >
   > <img src="../images/challenge-01/steps/13-admin-consent.svg" alt="Screenshot slot: grant admin consent" width="80%">

4. Open **Certificates & secrets → + New client secret**, add one, then **copy the Value immediately**
   (it's shown only once). That value is your `SHAREPOINT_APP_SECRET`.

   > 📸 **Screenshot slot:** the new client secret with its **Value** visible (copy it now).
   >
   > <img src="../images/challenge-01/steps/14-client-secret.svg" alt="Screenshot slot: client secret" width="80%">
</details>

#### B.3 · Put the values in `.env`

Open the repo-root **`.env`** and fill in what you gathered in B.1 + B.2:

```bash
SHAREPOINT_SITE_URL=https://<tenant>.sharepoint.com/sites/CLMCorpus
SHAREPOINT_DOC_LIBRARY=Documents
SHAREPOINT_TENANT_ID=<directory (tenant) id>
SHAREPOINT_APP_ID=<application (client) id>
SHAREPOINT_APP_SECRET=<client secret value>
```

#### B.4 · Upload the corpus PDFs

Push all 14 corpus PDFs from `src/data/` into the library — the script recreates the folder
layout for you:

```bash
python src/scripts/upload_corpus_to_sharepoint.py --dry-run   # preview (no changes)
python src/scripts/upload_corpus_to_sharepoint.py             # upload for real
```

✅ **You should see** each file upload, then a summary:
```text
  uploaded  contracts/CT-4821_Acme_MSA.pdf
  ...
Done. Uploaded 14 PDF(s) to 'Documents'.
```

> [!TIP]
> Prefer to upload by hand? Skip the script and drag the **6 folders** from `src/data/` into the
> library — but leave out `evaluation/` and `contracts_seed.json` (those are read locally, not indexed).
> A `403 Forbidden` from the script means the app is missing `Sites.ReadWrite.All` **admin consent** —
> revisit B.2.

#### B.5 · Build the index from the populated library

```bash
python src/scripts/seed_corpus.py
# optional — only if you deployed Azure SQL:
python src/scripts/seed_sql.py
```

✅ **You should see** the indexer get created and start crawling (wording may vary):

```text
✓ Created data source 'clm-corpus-sharepoint'
✓ Created/updated index 'clm-corpus'
✓ Created indexer 'clm-corpus-indexer' — crawling SharePoint library...
Done. Give the indexer 1–2 minutes, then check the document count in the portal.
```

*(On the **local-PDF fallback** — no `SHAREPOINT_*` set — you'll instead see `· SharePoint settings not
set — using the LOCAL-PDF fallback` followed by `✓ uploaded 14/14 local PDF(s) into 'clm-corpus'`, and
the index is populated immediately.)*

</details>

> [!NOTE]
> The entire corpus is **PDF** — Contoso-authored templates, the clause library and policies, the 5
> executed contracts in `data/contracts/` (one per row seeded into Azure SQL) and the inbound
> counterparty drafts. `seed_corpus.py` lands each document's text in the `clm-corpus` index for
> Foundry IQ — via the SharePoint indexer (Path A) or by extracting the local PDFs directly (Path B).
> To rebuild the PDFs from source, see
> [`data/README.md`](../src/data/README.md#regenerating-the-pdfs).

---

### Task 6 · Smoke test (~2 min)

The final check — prove the project is reachable and that the GPT model fleet runs:

```bash
python src/scripts/smoke_test.py
```

> 📸 **Screenshot slot — what you'll see:** the terminal ending in **`Smoke test: ✅ PASS`**.
>
> <img src="../images/challenge-01/steps/10-smoke-pass.png" alt="Screenshot slot: smoke test PASS" width="80%">

✅ **You should see** (this is the finish line for Challenge 1):

```text
1) Checking environment…            ✓ (all vars present)
2) Pinging orchestrator deployment 'gpt-5.4'… ✓ orchestrator replied: OK
   · drafting shares deployment 'gpt-5.4' with orchestrator — already verified.
2) Pinging clause-risk deployment 'gpt-5.6-sol'… ✓ clause-risk replied: OK
2) Pinging renewal deployment 'gpt-5.4-nano'… ✓ renewal replied: OK

Smoke test: ✅ PASS
```

*(The drafting agent shares the `gpt-5.4` orchestrator deployment, so the smoke test pings it once
and notes the reuse — that's the `· drafting shares deployment` line, not a separate drafting ping.)*

🎉 If it prints **✅ PASS**, your Foundry CLM environment is ready. Got **⚠️ PARTIAL** or an error
instead? See [🛠️ Troubleshooting](#️-troubleshooting) — a failed ping is usually a regional
chat-client limitation.

## ✔️ Success criteria

- `.env` is populated (project endpoint + connection strings).
- `python src/scripts/smoke_test.py` prints **✅ PASS** — a tiny agent runs on `gpt-5.4`, `gpt-5.6-sol`
  **and** `gpt-5.4-nano`.
- In the Foundry portal you can see the project, the three model deployments, and the
  `clm-corpus` index with documents.

Expected smoke-test output:

```
1) Checking environment…            ✓ (all vars present)
2) Pinging orchestrator deployment 'gpt-5.4'… ✓ orchestrator replied: OK
   · drafting shares deployment 'gpt-5.4' with orchestrator — already verified.
2) Pinging clause-risk deployment 'gpt-5.6-sol'… ✓ clause-risk replied: OK
2) Pinging renewal deployment 'gpt-5.4-nano'… ✓ renewal replied: OK
Smoke test: ✅ PASS
```

## 🛠️ Troubleshooting

| Symptom | Fix |
|---------|-----|
| `DeploymentModelNotSupported` / `deployment failed` for a model | *(Self-provision path only — provisioned labs don't deploy.)* **First: is your checkout current?** Run the [preflight grep](#task-3--connect-to-your-provisioned-resources) — it must show `gpt-5.4`+`2026-03-05`, `gpt-5.6-sol`+`2026-07-09`, and `gpt-5.4-nano`+`2026-03-17`. If you see `gpt-5.3-chat`, `2026-03-03`, `2025-11-01`, renewal `gpt-5.4-nano` `2025-04-14`, or `gpt-4o-mini`, run `git pull` (**ZIP users:** re-download the latest student ZIP), then redeploy. **Otherwise** the model **name or version** isn't offered in your region: list what *is* available with `az cognitiveservices model list --location <region> --output table`, then update the model/version in [`infra/resources.bicep`](../labautomation/infra/resources.bicep) (and `labautomation/deploy.sh`). This repo is pre-pinned for `swedencentral`; if you changed regions, switch back or re-pin. |
| `ServiceModelDeprecating` for `gpt-4o-mini` (or another model) | Your checkout pins a **deprecating model**. The repo now uses `gpt-5.4-nano` `2026-03-17` for the renewal agent — run `git pull` (ZIP users: re-download the latest student ZIP). If you deliberately changed a version, pick a current one from `az cognitiveservices model list --location <region> --output table` (avoid ones with a near/past `deprecation.inference` date). |
| `Project can only be created under AIServices Kind account with allowProjectManagement set to true` | Fixed in the template (`account.properties.allowProjectManagement: true`). If you hit it, your checkout is behind — run `git pull` (ZIP users: re-download the latest student ZIP) and redeploy. |
| SharePoint: *"Tenant does not have a SPO license"*, or you can't grant the app's Graph **admin consent** (only Global Reader / **"Grant admin consent" greyed out**) | Only happens if you're **not** an admin of the tenant — in your own sandbox tenant the Path A script self-grants consent. If you hit it, it's **not** a failure: use the **local-PDF fallback (Path B)** — run `python src/scripts/seed_corpus.py --local` (it ignores any `SHAREPOINT_*` values, so there's nothing to edit in `.env`). It extracts `src/data/**/*.pdf` and populates `clm-corpus` directly (needs the Search Index Data Contributor role, granted during provisioning) — the **same index** the SharePoint path builds, so Challenges 2–6 are unaffected. See [Task 5, Path B](#task-5--seed-the-corpus). |
| `account project create` unavailable | The CLI project command is preview. Create the project in the **Foundry portal**, then set `AZURE_AI_PROJECT_ENDPOINT` in `.env` manually (Overview → Endpoint). |
| `az login` doesn't open a browser (headless / remote terminal) | Use `az login --use-device-code`. |
| Search / quota errors | Ensure the subscription has quota for Basic Search + the model SKUs; request quota if needed. |
| `PermissionDenied` after deploy | RBAC can take 5–10 min to propagate. Wait, run `az login --use-device-code` again, and retry. |

<details>
<summary>Re-run seeding or check the search index</summary>

```bash
# seed_corpus.py is idempotent — safe to re-run
python src/scripts/seed_corpus.py --local     # Path B (default); drop --local only if you use the SharePoint corpus (Path A)

# confirm the index has documents
az search service show --name <clmsearch****> --resource-group rg-clm-microhack --query name
```

</details>

## 🔗 How this fits

**You built** the foundation — a **Microsoft Foundry** project with the model fleet deployed and the
**Contoso CLM corpus** seeded into Azure AI Search.

- **Builds on** nothing — this is the ground everything else stands on.
- **Feeds** every later challenge: no seeded corpus means no grounding, no agents, no evaluation.

*In the arc → this is **"ground it"**: deploy the platform and load the knowledge before any agent exists.*

## 🧠 Reflection

- Why keep the corpus in **SharePoint** *and* an Azure AI Search index? *(Business system of record vs. retrieval.)*
- The fleet runs several GPT deployments in one project. What does Foundry give you that stitching
  separate model endpoints together would not? *(One identity, billing, tracing, and governance plane.)*
- The deploy assigns **data-plane** roles (Search Index Data) to a **managed identity**, while the
  SharePoint indexer uses an **Entra app registration**. Why do keyless/app-scoped credentials matter
  for an enterprise CLM system?

## 📚 Learn more

- [Microsoft Foundry](https://learn.microsoft.com/azure/ai-foundry/)
- [Microsoft Agent Framework](https://learn.microsoft.com/agent-framework/overview/agent-framework-overview)
- [Foundry IQ / agentic retrieval](https://learn.microsoft.com/azure/search/search-agentic-retrieval-concept)
- [Azure AI Search](https://learn.microsoft.com/azure/search/)
- [Azure Developer CLI (`azd`)](https://learn.microsoft.com/azure/developer/azure-developer-cli/)

---

➡️ Next: **[Challenge 2 — Intake & Drafting agent + Foundry IQ + tools](challenge-02.md)**
