# Solution 04 — Orchestration + MCP Server

**[← Back to Challenge 4](../../challenges/challenge-04.md)** · [Home](../../README.md)

Add the **2nd specialist** (Clause & Risk on GPT-5.6 Sol), stand up an **Orchestrator
agent** (GPT-5.4) that delegates via the `agent.as_tool(...)` pattern, then expose the
whole workflow as an **MCP server** — locally, then **hosted on Azure Container Apps** and
called from a **Foundry** agent by URL.

## Expected end state

- [`src/agents/clause_risk_agent.py`](../../src/agents/clause_risk_agent.py) scores
  clauses against the Standard Clause Library and flags deviations.
- [`src/orchestrator.py`](../../src/orchestrator.py) routes a request to the right
  specialist(s) in-process — agents built as tools.
- [`src/mcp_server/server.py`](../../src/mcp_server/server.py) serves
  `draft_contract` · `analyze_contract` · `get_contract_status` over **stdio** (local) and
  **streamable HTTP** (`--http`, for hosting); VS Code loads the stdio server from
  [`.vscode/mcp.json`](../../.vscode/mcp.json) (repo root).
- [`Dockerfile`](../../src/Dockerfile) + [`deploy/mcp-server/deploy.sh`](../../deploy/mcp-server/deploy.sh)
  host it on **Azure Container Apps** as a remote `https://…/mcp` endpoint a Foundry agent can call.
- [`src/orchestrator_mcp.py`](../../src/orchestrator_mcp.py) runs the same GPT-5.4
  orchestrator as an **MCP client** — local stdio, or the remote server via `CLM_MCP_URL`.

## 🛠️ Task-by-task walkthrough

### Task 1 · Build the Clause & Risk agent
[`src/agents/clause_risk_agent.py`](../../src/agents/clause_risk_agent.py) reuses the Ch2 grounding pattern on GPT-5.6 Sol, and conditionally attaches web search for counterparty due-diligence:
```python
# src/agents/clause_risk_agent.py
def create_agent(model=None, *, connection_id=None):
    tools = [build_knowledge_tool(connection_id=connection_id)]   # clause library + policy
    web_search = build_web_search_tool()      # None unless AZURE_BING_CONNECTION_NAME is set
    if web_search is not None:
        tools.append(web_search)
    return Agent(
        client=build_chat_client(model or settings.model_clause_risk),  # gpt-5.6-sol
        name=AGENT_NAME, instructions=INSTRUCTIONS, tools=tools,
    )
```
```bash
python src/agents/clause_risk_agent.py     # analyzes BOTH sample drafts (deliberately red-flag)
```
✅ **You should see** (format varies — the analysis is the point):
```text
✓ Built clause-risk-agent on model 'gpt-5.6-sol'
DRAFT: acme_msa_draft.pdf
  • Limitation of liability — UNCAPPED vs standard 12-month cap [CL-04]  → ❌ deviation
  • Auto-renewal — 60-day vs standard 30-day notice [CL-07]             → ⚠️ deviation
Risk: HIGH · Top issues: uncapped liability, long auto-renew, one-sided indemnity
Required approver: VP Legal (delegation-of-authority matrix)
```

> 📸 **What you'll see:** the overall risk verdict, then a clause table with deviations, fallbacks, approvers and citations. This capture analyzes one draft with `--draft src/data/counterparty_drafts/globex_nda_redline.pdf`; without `--draft` it runs both samples.
>
> <img src="../../images/challenge-04/steps/01-clause-risk.png" alt="Clause and Risk agent (gpt-5.6-sol) on globex_nda_redline.pdf: Overall risk High, then a clause table where governing law is flagged Unacceptable with counter-position order, approver and citations" width="80%">

### Task 2 · Build the Orchestrator
[`src/orchestrator.py`](../../src/orchestrator.py) builds both specialists once and exposes each as a tool via `agent.as_tool(...)` — the GPT-5.4 front door then routes:
```python
# src/orchestrator.py
intake_tool = intake.as_tool(name="intake_drafting", arg_name="request",
    description="Draft NDA/MSA/SOW…; answer cited questions about clauses/policies/status.")
clause_tool = clause_risk.as_tool(name="clause_risk", arg_name="request",
    description="Analyze a counterparty draft: extract clauses, compare to standard, flag deviations, score risk.")

return Agent(
    client=build_chat_client(settings.model_orchestrator),   # gpt-5.4
    name=ORCHESTRATOR_NAME, instructions=INSTRUCTIONS,
    tools=[intake_tool, clause_tool],                        # specialists as tools of a GPT agent
)
```
```bash
python src/orchestrator.py
```
```text
✓ Orchestrator on 'gpt-5.4' with 2 specialists as tools
ORCHESTRATOR: [→ intake_drafting] Draft ready... [→ clause_risk] Acme draft is HIGH risk...
              [→ get_contract_status] CT-4821 is Active, renews 2026-09-01.
```

> 📸 **What you'll see:** the orchestrator thread routing each turn to a specialist (draft → Intake & Drafting, risk score → Clause & Risk, contract status → Intake & Drafting).
>
> <img src="../../images/challenge-04/steps/02-orchestrator.png" alt="Orchestrator (gpt-5.4) thread: the NDA request routed to intake_drafting, the Acme MSA risk request routed to clause_risk with a HIGH score, and the CT-4821 status answered via intake_drafting" width="80%">

### Task 3 · Run the MCP server (local)

**Why build this.** Tasks 1–2 gave you specialists and an orchestrator that only *your* Python can call. Wrapping the same capabilities as an **MCP server** turns them into an open standard any client — VS Code, the Foundry Playground, another team's agent — can discover and call **without your code**. Same brain as the orchestrator; only *where the tools live* changes (in-process → behind MCP).

[`src/mcp_server/server.py`](../../src/mcp_server/server.py) wraps the workflow as three MCP tools over stdio using FastMCP. Each agent tool builds its own instance of a specialist you already built, from the same code, inside the server process (`draft_contract` → **Intake & Drafting** · `analyze_contract` → **Clause & Risk**), while `get_contract_status` reads the contract data directly (`contracts_seed.json`, or Azure SQL if configured):
```python
# src/mcp_server/server.py
mcp = FastMCP("clm-mcp")

@mcp.tool()
def draft_contract(contract_type: str, party: str, term: str = "1 year") -> str:
    return _run_agent(create_agent,  # Intake & Drafting
        f"Draft a {contract_type} between Contoso Global and {party} for a {term} term.")

@mcp.tool()
def analyze_contract(draft_text: str) -> str: ...   # Clause & Risk
@mcp.tool()
def get_contract_status(contract_id: str) -> str: ...

if __name__ == "__main__":
    # --list prints the tools and exits; --http (or MCP_TRANSPORT=streamable-http) serves
    # streamable HTTP at /mcp for remote hosting; otherwise serve over stdio for local clients.
    mcp.run(transport="streamable-http") if _http_requested() else mcp.run(transport="stdio")
```
```bash
python src/mcp_server/server.py --list   # verify the 3 tools, then exit
python src/mcp_server/server.py          # stdio: waits for a local client (VS Code / orchestrator_mcp.py)
```

**Consume it locally (optional):** run `python src/orchestrator_mcp.py` — a terminal MCP **client** that
spawns the stdio server for you (no IDE) and runs draft → analyze → status over MCP. Prefer an IDE? Open the
**repo root** in VS Code (it loads [`.vscode/mcp.json`](../../.vscode/mcp.json)) → **MCP: List Servers** →
start **clm-mcp** → call `#analyze_contract` in Copilot Chat.

### Task 4 · Host it remotely + call it from Foundry
**Part A — host on Azure Container Apps.** The src/ [`Dockerfile`](../../src/Dockerfile) runs
`server.py --http` (streamable HTTP at `/mcp`). Deploy from the repo root — the image builds in the
cloud (from the `src/` context), no local Docker:
```bash
bash deploy/mcp-server/deploy.sh    # reads .env, auto-discovers RG/account/region → https://clm-mcp.<region>.azurecontainerapps.io/mcp
```
The script reads the repo-root `.env` and auto-discovers the resource group, Foundry account and region
(all overridable via env vars; `deploy.ps1` is the Windows twin). It gives the app a **system-assigned
managed identity** and grants it a data-plane role on the Foundry account so the server's own tools can
call your models.

**Capacity error?** If Sweden Central is temporarily out of Container Apps capacity (it happened at a previous
event), deploy just this app to another region; the models stay put:
`LOCATION=germanywestcentral bash deploy/mcp-server/deploy.sh` (PowerShell: `./deploy/mcp-server/deploy.ps1 -Location germanywestcentral`).
Use the region-specific URL the script prints in Part B.

Watch the tail of the output; it prints the exact endpoint to paste into **Part B**:

<img src="../../images/challenge-04/steps/parta-01-deploy.png" alt="deploy.sh output: discovery of the Foundry account, cloud build, Container App clm-mcp created, system-assigned managed identity enabled and role assigned, ending with the live MCP endpoint URL" width="90%">

The run builds and pushes the image to an Azure Container Registry, creates the **`clm-mcp`** Container App, and
turns on its **system-assigned managed identity**, finishing with the banner
`clm-mcp is live. Use this MCP endpoint in Foundry / CLM_MCP_URL: https://clm-mcp.<random>.<region>.azurecontainerapps.io/mcp`.
**Copy that `…/mcp` URL**; Part B step 5 consumes it. *(Role propagation takes ~1 minute, so if a
later model call returns 401, wait a moment and retry.)*

**Part B · Foundry Playground.** In [ai.azure.com](https://ai.azure.com):

1. **Agents → New agent → Build an agent.**

   <img src="../../images/challenge-04/steps/partb-01-new-agent.png" alt="Agents page with the New agent menu open and Build an agent highlighted" width="70%">

2. In the **Create an agent** dialog, set **Agent name** = `clm-contract-agent`, keep **Interaction mode = Text**, and click **Create agent and open playground**.

   <img src="../../images/challenge-04/steps/partb-02-create-agent.png" alt="Create an agent dialog with name clm-contract-agent, Text interaction mode and the Create agent and open playground button" width="70%">

3. In the Playground, set **Model** to **`gpt-5.4`** (new agents default to `model-router`). If a default **Web search** tool is listed under **Tools**, remove it (**⋯ → Remove**) so the MCP server is the agent's only tool.

   <img src="../../images/challenge-04/steps/partb-02b-select-model.png" alt="Playground model dropdown open with gpt-5.4 highlighted" width="70%">

4. Under **Tools**, click **Add → Add tools**, then open the **Custom** tab, select **Model Context Protocol (MCP)** and click **Create**.

   <img src="../../images/challenge-04/steps/partb-03a-add-tools.png" alt="Playground with model gpt-5.4 and the Tools Add menu open with Add tools highlighted" width="70%">

   <img src="../../images/challenge-04/steps/partb-03-select-tool-mcp.png" alt="Select a tool dialog on the Custom tab with Model Context Protocol (MCP) selected and the Create button" width="90%">

5. In **Add Model Context Protocol tool**, set **Name** = `clm-mcp`, **Remote MCP Server endpoint** =
   `https://clm-mcp.<random>.<region>.azurecontainerapps.io/mcp`, **Authentication** = **Unauthenticated**
   (it defaults to Key-based; Unauthenticated matches Part A) → **Connect**. Adding the tool saves a new agent version.

   <img src="../../images/challenge-04/steps/partb-04-add-mcp-tool.png" alt="Add Model Context Protocol tool dialog: Name clm-mcp, Remote MCP Server endpoint, Authentication Unauthenticated, Connect button" width="80%">

6. In the Playground chat, ask it to analyze a clause. The agent proposes an `analyze_contract` call; open the **Approve** dropdown and choose **Approve once**.

   <img src="../../images/challenge-04/steps/partb-05-approve.png" alt="Playground showing the analyze_contract tool call awaiting approval with the Approve dropdown open on Approve once" width="80%">

7. The agent calls `analyze_contract` on your remote server and returns the risk assessment (Overall risk **HIGH**); the run footer lists the `clm-mcp` tool.

   <img src="../../images/challenge-04/steps/06-foundry-playground.png" alt="Playground: Request has been approved, Overall risk HIGH with clause breakdown and fallback, and clm-mcp in the run footer" width="80%">

## Key files

| Path | Role |
|------|------|
| [`src/agents/clause_risk_agent.py`](../../src/agents/clause_risk_agent.py) | Clause & Risk specialist (GPT-5.6 Sol) |
| [`src/orchestrator.py`](../../src/orchestrator.py) | Orchestrator with specialists as tools |
| [`src/mcp_server/server.py`](../../src/mcp_server/server.py) | MCP server exposing the CLM workflow (stdio **and** streamable HTTP via `--http`) |
| [`.vscode/mcp.json`](../../.vscode/mcp.json) | VS Code MCP client config (`clm-mcp`, repo root) |
| [`src/orchestrator_mcp.py`](../../src/orchestrator_mcp.py) | Orchestrator as MCP client — local stdio, or remote via `CLM_MCP_URL` |
| [`Dockerfile`](../../src/Dockerfile) + [`deploy/mcp-server/deploy.sh`](../../deploy/mcp-server/deploy.sh) | Containerize + deploy the server to Azure Container Apps as a remote `/mcp` endpoint |

## Run it

```bash
python src/agents/clause_risk_agent.py       # analyze a counterparty draft
python src/orchestrator.py                    # route a request to specialists in-process
python src/mcp_server/server.py               # serve over stdio (Ctrl-C to stop)
python src/mcp_server/server.py --http        # serve streamable HTTP at /mcp (what the container runs)
python src/orchestrator_mcp.py                # launch the stdio server and call it as a client
bash deploy/mcp-server/deploy.sh              # host it on Azure Container Apps → https://…/mcp
CLM_MCP_URL=https://…/mcp python src/orchestrator_mcp.py   # drive the remote server
#   PowerShell:  $env:CLM_MCP_URL='https://…/mcp'; python src/orchestrator_mcp.py
```

## Common issues

| Symptom | Cause / fix |
|---------|-------------|
| `orchestrator_mcp.py` finds no tools / hangs | The stdio server failed to import — confirm `python src/mcp_server/server.py` starts standalone; run from repo root (`PYTHONPATH=src`). |
| MCP server not listed in VS Code | VS Code reads `.vscode/mcp.json` only from the **root of the opened folder** — open the repo root (not `src/`) and confirm the file is at `<repo>/.vscode/mcp.json`. |
| Remote tools return `401/403` from Foundry | The Container App's **managed identity** needs a data-plane role (**Azure AI User / Foundry User**, GUID `53ca6127-db72-4b80-b1b0-d745d6d5456d`) on the Foundry account — `deploy.ps1`/`deploy.sh` sets it; allow ~1 min to propagate. |
| `az provider register … AuthorizationFailed` (Microsoft.App) | Registering a provider is a **subscription-scope** action; in a resource-group lab you only own the RG. It's **harmless** — the platform already registered these providers, so the current script checks first and skips. On an older download, comment out the two `az provider register` lines and re-run, or ask a coach to register once at subscription scope. |
| `deploy.ps1`/`deploy.sh` exits with **`AZURE_AI_PROJECT_ENDPOINT is not set`** | It couldn't find your `.env`. The script checks repo-root `.env` then `src/.env`; if yours is elsewhere pass `-EnvFile .\src\.env` (PS) / `ENV_FILE=src/.env` (bash), or copy it to the repo root. Make sure the value isn't blank/placeholder. |
| `az containerapp up` fails or stalls in **Sweden Central** with a **capacity** or "under heavy load" error | Temporary regional capacity (seen at a previous event), not your lab or the script. Deploy only the Container App to another region: `LOCATION=germanywestcentral bash deploy/mcp-server/deploy.sh` (PowerShell: `./deploy/mcp-server/deploy.ps1 -Location germanywestcentral`); models stay in their region. Use the new URL the script prints. If the retry still lands in the old region, delete the leftover app and environment (`az containerapp delete -n clm-mcp -g <rg> --yes`, then `az containerapp env delete -n clm-mcp-env -g <rg> --yes`) and re-run. |
| `az containerapp up` → **`ManagedEnvironmentNotProvisioned`** (`clm-mcp-env` not provisioned), then `clm-mcp does not exist` / empty `principalId` | A prior failed run left the env `clm-mcp-env` stuck; `up` reuses it by name. Delete it and re-run: `az containerapp env delete -n clm-mcp-env -g <rg> --yes` (the current script auto-deletes a non-`Succeeded` env). If the fresh env also fails, it's usually region capacity: see the row above (`LOCATION` or `-Location` set to e.g. `germanywestcentral`). |
| `az role assignment create` → **`Role 'Azure AI User' doesn't exist.`** (final step, app already created) | "Azure AI User" was **renamed to "Foundry User"** — the display name no longer resolves, but the GUID is stable. Assign by GUID: `--role 53ca6127-db72-4b80-b1b0-d745d6d5456d`. Current script does this automatically (falls back to `Cognitive Services User` / `Cognitive Services OpenAI User`). The app is already live; this just grants its identity model access. |
| `az containerapp up` → **`'NoneType' object has no attribute 'linux'`** (then `clm-mcp does not exist`, empty `principalId`, `--assignee-object-id: expected one argument`) | Azure CLI **core 2.86.0** regression in the cloud-build path ([#33369](https://github.com/Azure/azure-cli/issues/33369)); fixed in **2.87.0+**. Run **`az upgrade`** then `az extension update -n containerapp` and re-run — the partial ACR/env are reused and the follow-on errors are pure cascade that clear once the app is created. |
| Foundry can't reach the server | Ingress must be **external** and the Server URL must end with `/mcp`; open `https://<app>.azurecontainerapps.io/mcp` to confirm it responds. |
