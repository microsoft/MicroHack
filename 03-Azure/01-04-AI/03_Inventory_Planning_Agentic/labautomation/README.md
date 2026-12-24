# labautomation: Agentic Inventory hack

Everything works out of the box, with **no facilitator pre-setup**:
[`deploy-lab.ps1`](deploy-lab.ps1) gives each attendee a per-user Foundry project and
Cosmos DB.

## What gets provisioned per attendee

All resources and role assignments are in [`main.bicep`](main.bicep), deployed into the
attendee's resource group by one call to the platform helper
`Invoke-MhhDeploymentWithRegionFallback` (deployment name `lab`).

| Resource | Purpose |
|----------|---------|
| Azure AI Services account (`AIServices` kind) | The Foundry account (custom subdomain `inva-<hash>`; the Fabric hack (02) uses `invf-<hash>`, so one person can run both) |
| Azure AI Foundry project (`inventory-hack`) | Hosts the attendee's agents |
| `gpt-5.4-mini` deployment (GlobalStandard) | Low-cost GPT-5 model with Functions/Tools + Structured Outputs; longest support horizon among the low-cost GPT-5 tier (retires 2027-03-18) |
| Log Analytics workspace + Application Insights | Observability backend, connected to the Foundry account so the native agents' runs are **traced server-side** (Agents > Traces) |
| Azure Cosmos DB for NoSQL (`inv-cos-<hash>`, serverless, keyless) | The governed data store (`inventory` DB + seven containers pre-created); local auth disabled |
| RBAC: **Azure AI User** + **Cognitive Services User** (Foundry) | Lets the attendee create/deploy hosted agents from their Codespace |
| RBAC: **Cosmos DB Built-in Data Contributor** (Cosmos) | Lets the attendee read/write the governed data keylessly (`DefaultAzureCredential`) |

Every role is granted to every object ID in `AllowedEntraUserIds`. The Zava data is
**seeded into Cosmos by the app on first run** (idempotent, data-plane upserts using
the attendee's identity), with no keys or connection strings.

## What the attendee receives on their dashboard

| Credential | Goes into |
|------------|-----------|
| `FoundryProjectEndpoint` | `src/.env` > `PROJECT_ENDPOINT` |
| `ModelDeploymentName` | `src/.env` > `MODEL_DEPLOYMENT_NAME` |
| `CosmosEndpoint` | `src/.env` > `COSMOS_ENDPOINT` |
| `ResourceGroupName` | Where to find their resources in the portal |

The credentials are emitted only after the deployment and the checks below succeed.

## Configuration

Edit [`lab-defaults.json`](lab-defaults.json) to tune region priority, labs per
subscription, and the per-user daily cost estimate. No IDs or secrets are stored
in this folder.

`"groups": ["GHCPUsers"]` is **required**: the platform adds each lab Entra user to the
lab GitHub organization (with access to the `microhack` repository and a Copilot
seat). Attendees sign in to GitHub via **single sign-on** with the same lab account;
`deploy-lab.ps1` does **not** emit any GitHub credentials. Attendees fork that
repository and create their Codespace from the fork in Challenge 1. Without this
group they cannot access GitHub and the setup cannot be completed.

## Deployment robustness

| Concern | How the script handles it |
|---------|---------------------------|
| Reruns and interrupted runs | The stable deployment name `lab` makes reruns safe: a lab that deployed returns its recorded outputs without redeploying, and a failed or interrupted run retries in place first. |
| Cosmos control-plane operations are serialised per account | The template creates the seven containers and the data role assignments one at a time. After the deployment, a final gate lists the containers and fails the lab if any is missing, so a partial data store is never published. |
| MCAPS subscriptions force Cosmos `publicNetworkAccess=Disabled` via a management-group `Modify` policy | The helper merges the tag `SecurityControl = Ignore` onto the resource group (the standard MCAPS exemption), and the Cosmos account carries the same tag and `publicNetworkAccess = Enabled`. After the deployment the script verifies the effective setting and repairs it before returning credentials. If the endpoint cannot be made reachable, provisioning fails instead of publishing a broken lab. Security is unchanged: the account stays keyless (`disableLocalAuth = true`), so the endpoint still requires an Entra token with the data role. On non-MCAPS subscriptions the tag is a harmless no-op. |
| A soft-deleted Foundry account keeps its name reserved | Before the deployment the script purges a soft-deleted account with this lab's own name. If the name is held by another live account (`CustomDomainInUse`), the error says so instead of reporting a quota problem. |
| Long runs outlive a token | The script calls `Update-MhhToken` before and after the deployment and in every wait loop (a no-op under `run-local.ps1`). Every wait is bounded. |

**Environment note:** The demo/attendee subscriptions this hack runs on are
Microsoft-internal (MCAPS) subscriptions, which apply the Cosmos public-access policy
described above. **The script handles this automatically; no manual tagging or portal
step is required.** A normal (non-MCAPS) lab subscription simply ignores the extra tag.

## Capacity and scale

Per lab footprint:

| Scarce item | Per lab | Per subscription at `labsPerSubscription: 8` |
|---|---|---|
| gpt-5.4-mini GlobalStandard quota | 100 units (100K TPM), or 60 or 30 when the region is short | 800 units at 100 (240 at the minimum) |
| Cosmos DB | 1 serverless account (no provisioned RU/s) | 8 accounts (default limit is 50 per subscription) |
| Fabric, VMs / vCPU | none | none |

How the script uses quota:

- **One region for the whole lab.** `Invoke-MhhDeploymentWithRegionFallback` tries the
  preferred regions in order and deploys `main.bicep` into the resource group's region.
  If a deployment fails for capacity or quota (for example a Cosmos "high demand"
  error), it tries the next tier, then the next region (recreating the resource group
  there).
- **Model.** Each lab gets one of three fixed capacity tiers: 100, 60 and 30, largest
  first. It does not divide the live free quota by the labs left: labs deploy in
  parallel, so that reading is out of date by the time it is used. Per region,
  `Get-MhhFoundryModelCapacity` keeps the tiers that fit. A region where even 30 does
  not fit, or where the model is not offered, is skipped with a warning. When quota
  cannot be read, all tiers are tried.
- **When all regions are short**, the lab fails with a clear message instead of
  returning a dashboard that does not work. Free quota or request more, then re-run.

Regions (`swedencentral, westeurope, norwayeast`) were checked for gpt-5.4-mini
2026-03-17 on GlobalStandard and for Cosmos DB. Quota differs per subscription, so the
script checks it at deploy time.

Designed for 8 labs per subscription; not load-tested beyond 8 parallel labs.

## Local dry run

`deploy-lab.ps1` uses the platform helper module `MicrohackJobRunner`
(`Get-MhhStableHash`, `Get-MhhFoundryModelCapacity`,
`Invoke-MhhDeploymentWithRegionFallback`). Run it inside the platform image
(`ghcr.io/qxsch/adminpwsh`), or with that module installed, through the local wrapper,
which pre-creates the RG and passes your signed-in user id:

```powershell
# Requires: Connect-AzAccount to the test subscription and the MicrohackJobRunner module.
./run-local.ps1 -SubscriptionId <sub> -ResourceGroupName <rg> `
    -Location swedencentral -AllowedEntraUserIds <your-object-id>
```

> `run-local.ps1` is a **local-only helper** (not used by the platform). It mirrors
> the `resourcegroup` deployment path.