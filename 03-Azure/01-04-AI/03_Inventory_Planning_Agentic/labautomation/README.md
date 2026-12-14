# labautomation — Agentic Inventory hack

Everything works out of the box — there is **no facilitator pre-setup**:
[`deploy-lab.ps1`](deploy-lab.ps1) gives each attendee a per-user Foundry project and
Cosmos DB.

## What gets provisioned per attendee

| Resource | Purpose |
|----------|---------|
| Azure AI Services account (`AIServices` kind) | The Foundry account (custom subdomain `inv-<hash>`) |
| Azure AI Foundry project (`inventory-hack`) | Hosts the attendee's agents |
| `gpt-5.4-mini` deployment (GlobalStandard) | Low-cost GPT-5 model with Functions/Tools + Structured Outputs; longest support horizon among the low-cost GPT-5 tier (retires 2027-03-18) |
| Log Analytics workspace + Application Insights | Observability backend, connected to the Foundry account so the native agents' runs are **traced server-side** (Agents → Traces) |
| Azure Cosmos DB for NoSQL (serverless, keyless) | The governed data store (`inventory` DB + containers pre-created); local auth disabled |
| RBAC: **Azure AI User** + **Cognitive Services User** (Foundry) | Lets the attendee create/deploy hosted agents from their Codespace |
| RBAC: **Cosmos DB Built-in Data Contributor** (Cosmos) | Lets the attendee read/write the governed data keylessly (`DefaultAzureCredential`) |

The Zava data is **seeded into Cosmos by the app on first run** (idempotent,
data-plane upserts using the attendee's identity) — no keys or connection strings.

## Implementation notes

- Foundry, Cosmos, the database and containers are created via ARM REST
  (`Invoke-AzRestMethod`) so there is **no dependency on extra Az modules**; only
  standard `Az.Accounts` / `Az.Resources` are required. RBAC is standard.
- Cosmos uses **local auth disabled** — no keys anywhere; access is purely Entra
  data-plane RBAC.

## What the attendee receives on their dashboard

| Credential | Goes into |
|------------|-----------|
| `FoundryProjectEndpoint` | `src/.env` → `PROJECT_ENDPOINT` |
| `ModelDeploymentName` | `src/.env` → `MODEL_DEPLOYMENT_NAME` |
| `CosmosEndpoint` | `src/.env` → `COSMOS_ENDPOINT` |
| `ResourceGroupName` | Where to find their resources in the portal |

## Configuration

Edit [`lab-defaults.json`](lab-defaults.json) to tune region priority, labs per
subscription, and the per-user daily cost estimate. No IDs or secrets are stored
in this folder.

`"groups": ["GHCPUsers"]` is **required**: the platform adds each lab Entra user to the
lab GitHub organization (with access to the `microhack` repository and a Copilot
seat). Attendees sign in to GitHub via **single sign-on** with the same lab account —
`deploy-lab.ps1` does **not** emit any GitHub credentials. Attendees fork that
repository and create their Codespace from the fork in Challenge 1 — without this
group they cannot access GitHub and the setup cannot be completed.

## Deployment robustness

`deploy-lab.ps1` is defensive about the failure modes that could otherwise produce a
silently-empty lab — a "successful" run with no project, database, or data-plane role:

| Concern | How the script handles it |
|---------|---------------------------|
| A control-plane call fails but returns a non-2xx status | Every ARM call goes through the `Invoke-MhhArm` helper, which **throws on any non-2xx** (with `-AllowNotFound` for existence probes) instead of printing a false `[OK] … created`. |
| Cosmos database and container creates are long-running (`202 Accepted`) and can fail in the background, for example a container PUT issued while the database is still being created | Each database and container goes through `Confirm-MhhCosmosResource`, which waits until a GET shows the resource exists, re-issues the PUT if it doesn't appear, and throws after five attempts. A final gate lists the database's containers and fails provisioning if any of the seven is missing, so a lab is never published with a partial data store. |
| Model deployment is accepted but fails or cannot get capacity | The capacity is sized from live quota first (see [Capacity and scale](#capacity-and-scale)). The script then waits for `provisioningState = Succeeded`. Any failed or timed-out deployment fails the lab instead of returning a dashboard endpoint that does not work. |
| `Invoke-AzRestMethod -Path` can drop `?api-version` on some PUT/PATCH calls | The helper uses the full `-Uri https://management.azure.com…` form, which passes the api-version reliably. |
| PowerShell 7 parses `"$var?api-version=…"` as a null-conditional and eats the value | All such URLs brace the variable — `"${var}?api-version=…"` — so the project, Cosmos, container, and role-assignment URLs stay well-formed. |
| Foundry project creation requires a managed identity | The project body includes `identity = @{ type = "SystemAssigned" }`, and the script enables `allowProjectManagement` on the account and confirms it reads back before creating the project. |
| MCAPS subscriptions force Cosmos `publicNetworkAccess=Disabled` via a management-group `Modify` policy | Before creating Cosmos, the script merges the tag `SecurityControl = Ignore` onto the resource group (the standard MCAPS exemption) and sets `publicNetworkAccess = Enabled` in the account body. It then verifies the effective setting for both new and existing accounts and retries the reconciliation before returning credentials. If the endpoint cannot be made reachable, provisioning fails instead of publishing a broken lab. Security is unchanged — the account stays keyless (`disableLocalAuth = true`), so the reachable endpoint still requires an Entra token with the data role. On non-MCAPS subscriptions the tag is a harmless no-op. |

**Environment note:** The demo/attendee subscriptions this hack runs on are
Microsoft-internal (MCAPS) subscriptions, which apply the Cosmos public-access policy
described in the last row above. **The script handles this automatically — no manual
tagging or portal step is required.** A normal (non-MCAPS) lab subscription simply
ignores the extra tag.

## Capacity and scale

Per lab footprint:

| Scarce item | Per lab | Per subscription at `labsPerSubscription: 8` |
|---|---|---|
| gpt-5.4-mini GlobalStandard quota | desired 100 units (100K TPM), minimum 30 | 800 units in the chosen region (240 at the minimum) |
| Cosmos DB | 1 serverless account (no provisioned RU/s) | 8 accounts (default limit is 50 per subscription) |
| Fabric, VMs / vCPU | none | none |

How the script uses quota:

- **Model.** Before creating the Foundry account in a region, the script reads the
  CognitiveServices `usages` API (`OpenAI.GlobalStandard.gpt-5.4-mini`) and sizes the
  deployment to `min(100, floor(free / labsLeft))`. `labsLeft` is this lab plus the
  labs of the subscription that have not deployed the model in that region yet (labs still starting in parallel count as left). The share is computed once, before the account is created, and reused for the deployment. If that is
  below the minimum (30), or the model is not offered there, the next preferred region
  is tried. A deployment that already succeeded is reused as is on a re-run.
- **Cosmos DB.** The account starts in the Foundry region. If a region rejects the
  create (for example a "high demand" capacity error), the next preferred region is
  tried. An existing account keeps its region.
- **When all regions are short**, the lab fails with a clear message instead of
  returning a dashboard that does not work. Free quota or request more, then re-run.

Regions (`swedencentral, westeurope, norwayeast`) were checked for gpt-5.4-mini
2026-03-17 on GlobalStandard and for Cosmos DB. Quota differs per subscription, so the
script checks it at deploy time. The script calls `Update-MhhToken` in every wait loop
and between phases (a no-op under `run-local.ps1`).

Designed for 8 labs per subscription; not load-tested beyond 8 parallel labs.

## Local dry run

The platform injects helpers such as `Get-MhhStableHash` and pre-creates the resource
group, so `deploy-lab.ps1` **cannot** be run directly outside the platform — it will
fail at the first `Get-MhhStableHash` call. Use the local wrapper instead, which
supplies a `Get-MhhStableHash` shim, pre-creates the RG, and passes your signed-in
user id:

```powershell
# Requires: az login + Connect-AzAccount to the test subscription,
# and the Az.Accounts / Az.Resources modules installed.
./run-local.ps1 -SubscriptionId <sub> -ResourceGroupName <rg> `
    -Location swedencentral -AllowedEntraUserIds <your-object-id>
```

> `run-local.ps1` is a **local-only helper** (not used by the platform). It mirrors
> the `resourcegroup` deployment path.

