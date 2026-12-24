# labautomation: Microsoft IQ hack v2 (Strandvik Drives)

[`deploy-lab.ps1`](deploy-lab.ps1) gives every lab (one team, or one solo hacker) a complete,
isolated environment for the Microsoft IQ hackathon: one Foundry resource with two projects
(`strandvik`, empty, and `kolvo`, pre-built), Foundry IQ (Azure AI Search) with an empty
`documents` container, Application Insights on both projects, a Fabric capacity and workspace,
and the Work IQ emulator with Kolvo's procurement board. There is no shared backend and no
coach step per lab. One-time tenant settings are listed under
[Platform admin prerequisites](#platform-admin-prerequisites-once-per-tenant).

Participants build everything else themselves in the browser: the portals, plus one script in
Azure Cloud Shell ([`scripts/enable-a2a.py`](../scripts/enable-a2a.py)). They need no Codespace and
no local install, and they never run these scripts. Several labs share one subscription
(`labsPerSubscription`), so every `enable-a2a.py` command in the challenges passes
`--resource-group <your lab resource group>` with the name from the lab dashboard.

| File | Purpose |
|------|---------|
| [`deploy-lab.ps1`](deploy-lab.ps1) | Run by the MicroHack platform once per lab, unattended |
| [`infra/main.bicep`](infra/main.bicep) | Every Azure resource and role assignment of one lab, deployed by `deploy-lab.ps1` |
| [`setup-kolvo.ps1`](setup-kolvo.ps1) | Kolvo pre-build (agents, A2A, role). Called by `deploy-lab.ps1`; safe to run again on its own |
| [`workiq-emulator/`](workiq-emulator/) | Work IQ emulator (MCP server, viewer, procurement board), deployed by `Deploy-WorkIQEmulator.ps1` |
| [`run-local.ps1`](run-local.ps1) | Local test wrapper (platform helper stand-ins). Never run by the platform |
| [`lab-defaults.json`](lab-defaults.json) | Platform settings (groups, region list, cost, labs per subscription) |

## Platform contract

- Parameters: `DeploymentType`, `SubscriptionId`, `ResourceGroupName`, `PreferredLocation`,
  `AllowedEntraUserIds` (from the platform) plus `FabricSkuName` (default `F4`),
  `ChatModelCapacity` (200), `GraphModelCapacity` (100), `EmbeddingModelCapacity` (50). The
  capacities are targets: see [Capacity and scale](#capacity-and-scale).
- The platform pre-sets the Az context and pre-creates the resource group. The scripts never
  call `Connect-AzAccount`, `Set-AzContext`, `az login` or `az account set`, and never create
  or delete the resource group themselves.
- Helper files are found through `$PSScriptRoot`.
- Platform helpers used: `Invoke-MhhDeploymentWithRegionFallback`, `Get-MhhFoundryModelCapacity`,
  `Get-MhhStableHash`, `New-MhhStablePassword`, `Get-MhhLabUser`, `Update-MhhToken`.
- Outputs are `@{ HackboxCredential = @{ name; value; note } }` objects (see
  [Outputs](#outputs)).

## How a deployment runs

1. **Template.** [`infra/main.bicep`](infra/main.bicep) holds every Azure resource and role
   assignment in the table below (except the Work IQ emulator). One
   `Invoke-MhhDeploymentWithRegionFallback` call deploys it with deployment name `lab`. The
   template uses `resourceGroup().location`, so the helper's region choice moves the whole lab.
2. **Post-deploy steps**, from the template outputs. They are not ARM, or they deploy code:
   - Fabric capacity: resumed if paused; the deployment identity (service principal only) is
     added as capacity admin.
   - Fabric workspace on the capacity (Fabric REST API).
   - Kolvo pre-build ([`setup-kolvo.ps1`](setup-kolvo.ps1), Foundry data plane).
   - Work IQ emulator (`Deploy-WorkIQEmulator.ps1`). It stays a script: it publishes the code
     package, holds the persona keys in its app settings and only touches a working app when
     something changed, because an app update restarts it and resets its in-memory story.
   - Storage and Search public access are read back and repaired if a policy changed them.
   - The final Kolvo check waits for the rivals' A2A agent cards.

## What gets provisioned per lab

Everything lives in one region (the "lab region", normally `swedencentral`), Fabric included.

| Resource | Name | Notes |
|----------|------|-------|
| Log Analytics workspace | `iq-log-<hash>` | PerGB2018, 30 days |
| Application Insights (workspace-based) | `iq-appi-<hash>` | Connected to both projects as `appinsights-strandvik` and `appinsights-kolvo` (category `AppInsights`, `ApiKey` = connection string). The names differ because a same-named connection in a second project collides. Also used by the Work IQ emulator. |
| Foundry account (`AIServices`, S0) | `iq-<account-hash>` | Own hash: user ids plus the resource group name and creation time, the region and the capacity tier. So a re-provisioned lab, and every region or tier the fallback tries, gets a fresh subdomain (a purged and re-created subdomain can hang in `Creating` and keeps answering A2A "Project not found" for a long time). Custom subdomain, system identity, `allowProjectManagement = true`, public network access on, local auth disabled (Entra only) |
| Foundry project | `strandvik` | System identity. **Empty**: participants build all Strandvik agents here |
| Foundry project | `kolvo` | System identity. **Pre-built** by `setup-kolvo.ps1`, see [Kolvo pre-build](#kolvo-pre-build) |
| Model `gpt-5.4-mini` (version `2026-03-17`) | GlobalStandard, 200K TPM | Agents, rubric generation |
| Model `gpt-5.6-luna` (version `2026-07-09`) | GlobalStandard, 100K TPM | Evaluation judge, knowledge graph extraction |
| Model `text-embedding-3-large` (version `1`) | GlobalStandard, 50K TPM | Foundry IQ knowledge sources |
| Azure AI Search (Foundry IQ) | `iq-srch-<hash>` | **Basic**, system identity, `aadOrApiKey` with `http401WithBearerChallenge`, semantic ranker `free`, public network access on |
| Storage account | `iqst<hash>` | StorageV2, Standard_LRS, TLS 1.2, no anonymous access, shared key off, blob soft delete on (7 days), versioning off (the knowledge graph stretch needs both) |
| Blob container | `documents` | **Empty**. Participants upload the Strandvik documents (portal or notebook 00) |
| Fabric capacity | `iqcap<hash>` | Default **F4**, lab users (and a service principal deployment identity) are **capacity admins**, left **Active** |
| Fabric workspace | `strandvik-<hash>` | On the lab capacity, lab user is **Admin**, Spark starter pool limited to 1 node per job and idle sessions end after 10 minutes (so table loads do not queue on F4). Best effort: if the deployment identity cannot call the Fabric API, the lab user creates it in the Fabric portal; if it cannot see the capacity, the workspace stays on Power BI Pro and the lab user switches it to Fabric (challenge 1, Part B) |
| Work IQ emulator | `iq-wiq-<hash>` | Azure Functions Flex Consumption. MCP server (`/mcp`), viewer (`/viewer`), Kolvo procurement board (`/board`). Persona keys `alex` (participant) and `sam`; admin key stays in the app settings |

Model versions are fixed in `infra/main.bicep` (and in the capacity check in `deploy-lab.ps1`),
with `versionUpgradeOption = OnceNewDefaultVersionAvailable`, so a deployed lab follows a new
default version. Update both places when a version is retired.

## Kolvo pre-build

[`setup-kolvo.ps1`](setup-kolvo.ps1) builds Kolvo's side of the story through the Foundry
REST API (`https://<account>.services.ai.azure.com/api/projects/kolvo`, `api-version=v1`,
token audience `https://ai.azure.com`) and ARM:

| Item | Details |
|------|---------|
| `nordic-drive-parts` | Prompt agent (gpt-5.4-mini). Answers at once from its stock list: "In stock, ships today." Cannot hold or reserve a unit, no installation. **Incoming A2A on** |
| `hallberg-repair` | Prompt agent. Repair shop, office hours 08:00 to 17:00 CET; at night it replies that a person answers after 08:45. **Incoming A2A on** |
| A2A connections | `nordic-drive-parts-a2a`, `hallberg-repair-a2a`, `strandvik-a2a` in the kolvo project. Category `RemoteA2A`, auth `AgenticIdentityToken`, audience `https://ai.azure.com`. `strandvik-a2a` points at `.../api/projects/strandvik/agents/strandvik-customer-service/endpoint/protocols/a2a`, which participants create in challenge 2 |
| `maria-procurement` | Prompt agent with the three A2A tools (`a2a`, version 1.0). Maria's standing instruction: ask the approved suppliers for price, delivery time and whether they can hold the unit for SD9-K-0412 on press line 2, needed before Thursday 06:00; summarise per supplier; never order |
| Role | Maria's agent identity (`instance_identity.principal_id`) gets **Foundry Agent Consumer** on the **kolvo** project, so it can call the rivals. It deliberately does **not** get it on the strandvik project: granting that is the participants' task in challenge 2 |

Incoming A2A is enabled with `PATCH /agents/<name>` (`agent_card` plus
`agent_endpoint.protocol_configuration` `responses` and `a2a`). The script is idempotent: an
unchanged agent is left alone, a changed definition becomes a new version, and incoming A2A,
connections and the role assignment are read first and only written when missing or different
(stable names).

## Outputs

| Credential | Value |
|------------|-------|
| `StrandvikProjectUrl` | Foundry portal deep link to the `strandvik` project |
| `KolvoProjectUrl` | Foundry portal deep link to the `kolvo` project |
| `StrandvikProjectEndpoint` | `https://iq-<hash>.services.ai.azure.com/api/projects/strandvik` |
| `KolvoProjectEndpoint` | `https://iq-<hash>.services.ai.azure.com/api/projects/kolvo` |
| `FoundryAccountName` | `iq-<hash>` |
| `ModelDeploymentName` | `gpt-5.4-mini` |
| `JudgeModelDeploymentName` | `gpt-5.6-luna` |
| `EmbeddingDeploymentName` | `text-embedding-3-large` |
| `SearchEndpoint` | `https://iq-srch-<hash>.search.windows.net` |
| `StorageAccountName` | `iqst<hash>` |
| `DocumentsContainer` | `documents` |
| `FabricCapacityName` | `iqcap<hash>` (only when the capacity is Active) |
| `FabricPortalUrl` | Fabric portal link (the workspace when it exists) |
| `FabricWorkspaceId` | Workspace id (only when the workspace was created) |
| `WorkIQEmulatorEndpoint` | `https://<emulator host>/mcp` |
| `WorkIQViewerUrl` | `https://<emulator host>/viewer` |
| `WorkIQBoardUrl` | `https://<emulator host>/board` |
| `WorkIQKey` | Alex's persona key (MCP tool header and viewer) |
| `WorkIQKeySam` | Sam's persona key, for whoever plays Sam |
| `ApplicationInsightsName` | `iq-appi-<hash>` |
| `LabRegion` | The lab region |

Participants read these on the lab dashboard. Developers who use the optional Codespace or a
local clone run [`create-env.sh`](../create-env.sh) (or `create-env.ps1`), which reads the same
values from Azure and writes `.env` for the notebooks.

The emulator **admin key** is not an output. Coaches read `WORKIQ_ADMIN_KEY` from the Function
App's environment variables (Azure portal > the lab resource group > `iq-wiq-...` > Settings >
Environment variables). The platform itself emits `Resource Group Name`, `Subscription ID`
and the lab user credentials.

## RBAC

The platform grants the lab users **Owner** on the resource group (control plane only). The
template adds, for every id in `AllowedEntraUserIds`:

| Principal | Scope | Roles (role id) |
|-----------|-------|-----------------|
| Lab user | Foundry account | Foundry Project Manager (`eadc314b-1a2d-4efa-be10-5d325db5065e`), Foundry User (`53ca6127-db72-4b80-b1b0-d745d6d5456d`), Cognitive Services User, Cognitive Services OpenAI User |
| Lab user | Search service | Search Service Contributor, Search Index Data Contributor |
| Lab user | Storage account | Storage Blob Data Contributor |
| Lab user | Application Insights and Log Analytics workspace | Log Analytics Reader (`73c42c96-874c-492b-b04d-ab87d138a893`), so traces show in Foundry (challenge 7) |
| Lab user | Fabric | Capacity admin (UPN via `Get-MhhLabUser`), workspace Admin |
| Search identity | Foundry account | Cognitive Services OpenAI User, Cognitive Services User |
| Search identity | Storage account | Storage Blob Data Reader |
| Each project identity | Search service | Search Index Data Reader, Search Index Data Contributor, Search Service Contributor |
| Each project identity | Foundry account | Foundry User |
| Each project identity | Application Insights | Monitoring Reader (evaluations on production traces) |
| `maria-procurement` agent identity | kolvo project | Foundry Agent Consumer (`eed3b665-ab3a-47b6-8f48-c9382fb1dad6`) |
| Work IQ emulator identity | kolvo project | Foundry User (the board's "Run 02:13" calls `maria-procurement`) |
| Work IQ emulator identity | Foundry account | Cognitive Services OpenAI User (granted by `Deploy-WorkIQEmulator`) |
| Deployment identity (if not the lab user) | Foundry account | Foundry User (to build the Kolvo agents through the data plane) |
| Deployment identity (service principal) | Fabric capacity | Capacity admin (object id), so it can put the workspace on the capacity and tune its Spark settings |

**Why no RBAC administrator role for the lab user?** Challenge 2 asks the lab user to grant
Maria's agent identity **Foundry Agent Consumer** on the strandvik customer service agent (with
`enable-a2a.py` in Cloud Shell, because the portals cannot pick agent identities yet). The built-in **Foundry Project Manager** role already allows
`roleAssignments/write` with a condition that limits it to exactly two roles: Foundry Agent
Consumer and Foundry User. That is all the challenge needs, and the platform's Owner role on
the resource group covers it too.

Role assignments live in the template with deterministic `guid()` names, so ARM keeps them
idempotent and waits for new managed identities itself. The Maria, emulator and Fabric
roles are set by the post-deploy steps, which read first and only write what is missing.

## Known waits

| What | How long | Notes |
|------|----------|-------|
| First full run | about 25 to 35 minutes | Search and the emulator build dominate |
| Public A2A endpoint of a brand-new project | several minutes after the project exists | Agent cards answer `Project not found` until then. `deploy-lab.ps1` re-runs `setup-kolvo.ps1` at the end and waits up to 15 minutes for the rivals' cards |
| Foundry Agent Consumer grant to work | about 4 minutes | Until then Maria's call fails with a vague `tool_user_error`. Teach: wait 3 to 5 minutes |
| Foundry IQ blob knowledge source | about 1 minute | 10 small markdown files, Creating to Active |
| Knowledge graph source (notebook 02) | a few minutes | Graph extraction with gpt-5.6-luna |
| Fabric table loads | 20 to 60 seconds per table | HTTP 430 when busy: the notebook waits and retries. A finished load can keep holding Spark cores: cancel it in workspace settings > Data Engineering/Science > Spark settings > Jobs |
| Monitor > Cost in Foundry | 8 to 24 hours | Use token counts in traces and the evaluation grid on the day |

## Region choice

`preferredLocation` is `swedencentral, francecentral, switzerlandnorth`. Before any deployment
the script checks each region and skips it (with a warning) when Search offers no new **Basic**
services or no **semantic ranker** there, the Search Basic quota is used up, the Fabric SKU is
not offered or the Fabric capacity quota (`CapacityQuota`, in CU) has too little left, or a
model's GlobalStandard quota cannot fit its smallest tier (see
[Capacity and scale](#capacity-and-scale)). The region fallback helper then deploys the
template in the first region that passes, trying the capacity tiers in order, and moves on to
the next region when Azure still rejects it for capacity or quota. Fabric stays in the lab
region: F4 is offered in all three preferred regions, and the pre-check catches a Fabric
quota shortage before anything is deployed. A rerun stays where the lab already lives.

## Deployment robustness

| Concern | How the script handles it |
|---------|---------------------------|
| A resource fails after its PUT was accepted | The template deployment only succeeds when every resource is `Succeeded`; the helper classifies a failure and resumes, tries the next tier or the next region |
| A capacity or quota failure in one region | The helper deletes the lab's resource group (purging soft-deleted names) and redeploys in the next tier or region. The script never deletes and re-creates a Foundry account itself, and each tier and region uses its own Foundry subdomain |
| An interrupted or failed run | The next run resumes the recorded `lab` deployment in place, with the same tier and names |
| A control-plane call in a post-deploy step fails but the cmdlet does not throw | Those calls go through `Invoke-LabArm`, which throws on non-2xx and retries 429 and 5xx |
| MCAPS policies force `publicNetworkAccess = Disabled` | The helper merges `SecurityControl = Ignore` into the resource group tags (existing tags kept) before the deployment. Storage and Search public access are then re-read and repaired; the script fails rather than hand over a broken lab |
| A new data role is not active yet | Foundry data-plane calls in `setup-kolvo.ps1` retry 401/403 for up to 10 minutes |
| Fabric workspace cannot be created | Logged as `[WARN]`; the rest of the lab works and `FabricWorkspaceId` is omitted. Without any lab user UPN the capacity is skipped too, and the Fabric outputs are omitted |
| Emulator settings | The Kolvo settings (`KOLVO_PROJECT_ENDPOINT`, `MARIA_AGENT_NAME=maria-procurement`, `WORKIQ_SEED=strandvik`, `WORKIQ_AUTO_SAM=false`) are passed to `Deploy-WorkIQEmulator` as parameters |
| Long runs outlive the platform credential | `Update-MhhToken` between phases and in poll loops |
| Reruns | See [How to re-run](#how-to-re-run). Keys come from `New-MhhStablePassword`, so a rerun keeps them |

## How to re-run

- **Whole lab:** run `deploy-lab.ps1` again with the same parameters (platform re-deploy, or
  `run-local.ps1` locally). The helper finds the succeeded `lab` deployment and returns its
  outputs without redeploying (`[fallback] SKIP 'lab' already succeeded`), so the model
  capacities and role assignments stay as they are. The post-deploy steps run again and change
  nothing that is already right: the Fabric capacity is resumed if a coach paused it, the
  workspace and the Kolvo agents are found, and the Work IQ emulator app is not updated and its
  package not re-published when nothing changed, so it keeps its in-memory story. A changed list
  of lab users is not applied by a rerun: re-provision the lab instead.
- **Kolvo only** (for example after a coach changed an agent by mistake):

  ```powershell
  ./setup-kolvo.ps1 -SubscriptionId <sub> -ResourceGroupName <rg> -AccountName iq-<hash>
  ```

  It needs an Az PowerShell context with Owner (or User Access Administrator) on the resource
  group and Foundry User on the Foundry account.
- **Reset Strandvik's side:** delete the agents in the strandvik project in the Foundry portal.
  Nothing in the automation depends on them.

## Platform admin prerequisites (once per tenant)

Set once by the lab tenant's Fabric administrator, **Fabric admin portal, Tenant settings**:

- **Users can create Fabric items** (lab users or the whole tenant).
- **Users can create ontology (preview) items** (challenge 3 has a fallback if this is off).
- **Users can create and share Data agent item types (preview)**.
- **Users can use Copilot and other features powered by Azure OpenAI**, and, if the capacity
  region differs from the Azure OpenAI region, **Data sent to Azure OpenAI can be processed
  outside your capacity's geographic region**.
- Optional, for the automatic workspace: **Service principals can use Fabric APIs** for the
  platform's deployment identity. Without it the lab user creates the workspace by hand.

Lab users need no Microsoft 365 or GitHub Copilot licence: `"groups": []` in
[`lab-defaults.json`](lab-defaults.json). Fabric assigns the free Fabric licence on first sign-in,
and every Fabric item runs on the lab's own F capacity. Work IQ is the emulator, so no Microsoft 365
Copilot licence is needed either. Participants do not need Codespaces: the hack is browser only. The hack does
not provide Codespaces billing. A participant who wants a Codespace creates it on their own fork,
using their own GitHub account's Codespaces allowance (personal GitHub accounts include free
Codespaces hours every month), or uses a local clone.

## Packing and quotas (`labsPerSubscription = 10`)

| Limit (per subscription and region, typical) | Per lab | Labs that fit |
|----------------------------------------------|---------|---------------|
| gpt-5.4-mini GlobalStandard, 2,000K TPM | 200K | 10 |
| gpt-5.6-luna GlobalStandard, 1,000K TPM | 100K | 10 |
| text-embedding-3-large GlobalStandard, 2,000K TPM | 50K | 40 |
| Fabric capacity quota, 64 to 512 CU | F4 = 4 CU | 16 to 128 |
| **Azure AI Search Basic services, 12 (some subscriptions 16)** | 1 | **12** |

Search Basic and the two chat models bind at 10 to 12 labs. The chat models were raised to 200K and 100K because 100K was rate limited during rubric generation and evaluations; if a region has less quota, a lab takes a smaller tier down to half of that, and below that the deploy moves on to the next preferred region.

## Capacity and scale

Per lab footprint:

| Scarce item | Per lab (capacity tiers) | At `labsPerSubscription = 10` |
|-------------|---------------------------|-------------------------------|
| gpt-5.4-mini GlobalStandard | 200K, 150K or 100K TPM | 2,000K TPM |
| gpt-5.6-luna GlobalStandard | 100K, 75K or 50K TPM | 1,000K TPM |
| text-embedding-3-large GlobalStandard | 50K, 40K or 25K TPM | 500K TPM |
| Fabric capacity | F4 (4 CU) | 40 CU |
| Azure AI Search Basic | 1 service | 10 services |
| Functions Flex Consumption | 1 always-ready 2 GB instance | 10 instances |
| VMs | none | none |

How the model capacity is sized: each lab tries three fixed tiers, all three models together:
the target (`ChatModelCapacity`, `GraphModelCapacity`, `EmbeddingModelCapacity`), about three
quarters of it, and half of it (the minimum the challenges work with). Before deploying in a
region, `Get-MhhFoundryModelCapacity` reads the model quota: tiers that do not fit are left
out, a region where even the smallest tier does not fit is skipped, and when the quota cannot
be read every tier is tried. Labs deploy in parallel, so fixed tiers replace the old fair share
of the live free quota, which was out of date by the time it was used. A rerun keeps the tier
the lab was deployed with.

When quota runs out:

- **Models:** the next smaller tier (down to half the target), then the next preferred region.
- **Search Basic:** the next preferred region.
- **Fabric:** the next preferred region (the whole lab moves, Fabric stays with it). Without
  any lab user UPN the lab is handed over without Fabric and a coach creates the capacity by
  hand.

Designed for 10 labs per subscription; not load-tested with 10 labs deploying in parallel.

## Cost estimate (per lab per hack day, pay as you go)

A hack day runs about 12 hours: the platform provisions the labs around 08:00 and removes them
around 20:00. Prices are Sweden Central retail prices.

| Item | USD per 12-hour day |
|------|-------------|
| Fabric F4 (4 CU × 0.19 per CU-hour; F2: about 4.6) | about 9.1 |
| Azure AI Search Basic (0.101 per hour) | about 1.2 |
| Model tokens (agents, A2A calls, evaluations with the judge model, graph extraction, embeddings) | about 3 to 6 |
| Application Insights and Log Analytics (traces) | about 0.3 |
| Storage | under 0.1 |
| Functions Flex Consumption (one always-ready 2 GB instance for the Work IQ emulator) | about 0.35 |
| **Total** | **about 15**, budgeted at **20** (`estimatedDailyCostsUsd`) for token-heavy days and labs kept past 20:00 |

Fabric is billed only while running. Coaches can **pause** it outside hack hours (Azure
portal > Fabric capacity > Pause, or `POST .../capacities/<name>/suspend?api-version=2023-11-01`).
Re-running the script resumes it.

## Local test run

```powershell
# Requires an Az PowerShell context (Connect-AzAccount) and az login to the test subscription.
./run-local.ps1 -SubscriptionId <sub> -ResourceGroupName rg-iq-v2-test -PreferredLocation swedencentral
```

`run-local.ps1` supplies stand-ins for the platform helpers (the region fallback stand-in never
deletes a resource group that has resources, and the quota check reports every model as
unknown), creates the resource group, uses your own object id as the lab user, runs
`deploy-lab.ps1` and prints the outputs (secrets masked unless `-ShowSecrets`). It needs the
Bicep CLI (`az bicep install`). Then run `bash ../create-env.sh rg-iq-v2-test` to check `.env`.

## Teardown

The platform deletes the lab resource group when the event ends. For a local test:

```powershell
az group delete -n rg-iq-v2-test --yes --no-wait
```

The Foundry account stays soft-deleted for 48 hours; purge it if you reuse the group name soon
(`az cognitiveservices account purge`). A new resource group gets a new account name, so it does
not collide. The Fabric workspace lives in the Fabric tenant, not in the resource group: delete
it in the Fabric portal (workspace settings) or with the Fabric REST API. Agent identities are
removed with their agents.
