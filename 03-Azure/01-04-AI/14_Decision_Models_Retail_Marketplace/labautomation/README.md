# labautomation — Decision Models for a Retail Marketplace

[`deploy-lab.ps1`](deploy-lab.ps1) gives each attendee one Foundry resource with two model
deployments, and the **Launch Day console** as a web app. Every Azure resource is in
[`../infra/main.bicep`](../infra/main.bicep), deployed with one
`Invoke-MhhDeploymentWithRegionFallback` call; the script then publishes the console and tests the lab. Attendees only need a browser: no
GitHub account, no Codespace, nothing to install. (Developers on the optional Build track use
Azure Cloud Shell, or GitHub Codespaces with their **own** GitHub account — the lab doesn't
provide GitHub access.) There is no facilitator pre-setup and no
database: the listings, photos and recorded reference runs ship in `src/data/`.

## What gets provisioned per attendee

| Resource | Purpose |
|----------|---------|
| Foundry resource (`AIServices`, S0, `dm-<hash>`) | Hosts the deployments. **Keyless**: `disableLocalAuth = true` |
| Deployment `decision`: **Microsoft-Decision-1.1**, DataZoneStandard x500 (or a smaller tier, see [Capacity and scale](#capacity-and-scale)) | The gate's decision model (`/providers/microsoft/v1/systemone`), and the judge in Foundry evaluations (Challenge 6) |
| Deployment `gpt-6-luna`: **gpt-6-luna**, DataZoneStandard x40 (or a smaller tier) | Azure OpenAI **Decisions API** (`/openai/v1/decisions`) and the generative baseline (Responses API) |
| Foundry project `marketplace-gate` | Lets attendees open the deployments and evaluations in the Foundry portal |
| App Service plan **B1 Linux** + web app `dmgate-<hash>` | The Launch Day console, built from [`../src`](../src) with `requirements.txt`. Signs in to the Foundry resource with its **system-assigned managed identity** |
| RBAC: **Cognitive Services User** + **Foundry User** for every attendee **and** the web app's identity | Call the models; run evaluations with a decision-model judge |
| Storage account `dmcs<hash>` (Standard_LRS) with file share `cloudshell` (6 GiB) + **Storage Account Contributor** for every attendee | Build track: **Azure Cloud Shell** keeps `$HOME` (the clone, `.venv` and `.env`) when a session times out after 20 idle minutes (lunch, breaks) |

## What the attendee receives on their dashboard

| Credential | Used for |
|------------|----------|
| `ConsoleUrl`, `AccessCode` | **Everyone:** open the console in a browser and enter the code |
| `DecisionEndpoint`, `OpenAIEndpoint` | Build track (Cloud Shell, a codespace or a local dev container): `src/.env` |
| `DecisionCapacity`, `LunaCapacity` | Build track: `src/.env` (the client paces itself to these). The capacity tier the lab got |
| `FoundryProjectEndpoint` | Optional `PROJECT_ENDPOINT`, to log evaluations to the project |
| `ResourceGroupName` | Find the resources in the portal |
| `CloudShellStorage` | Build track: the storage account to pick in Cloud Shell's **Mount storage account → Select existing storage account** (file share `cloudshell`). Not emitted if a tenant policy disables shared-key access, which Cloud Shell needs to mount the share |

`lab-defaults.json` sets `groups: []`: the hack needs no GitHub Copilot seat or Microsoft 365
licence. Developers who want to run the code use **Azure Cloud Shell** with their lab account.

## Sizing, quota and cost

One capacity unit is **1 request/min + 1,000 tokens/min** for both models. Data Zone quota is
shared by every lab in the subscription:

| Model | DataZoneStandard quota (default) | Per lab | 8 labs |
|-------|-------------------|---------|--------|
| gpt-6-luna | 333 | 40 | 320 |
| Microsoft-Decision-1.1 | 4,500 | 500 | 4,000 |

`gpt-6-luna` is the binding constraint, which is why `labsPerSubscription` is 8 and the
challenges run live on a 24-listing starter set and use **recorded runs** for the full
1,310-listing statistics. A room of 40 needs 5 subscriptions.

> [!IMPORTANT]
> Azure's rate limiter counts the **size of the request**, not the tokens you are billed for.
> A photo sent as base64 counts in full: the gate's 384 px JPEGs cost about 3,500 tokens of
> rate limit each, although usage reports a few hundred.

`estimatedDailyCostsUsd` is about **$1.5**: the B1 plan is roughly $0.45 a day, the Cloud Shell
file share a few cents a month, and the models are
pay-per-token (a full live run of the starter set on all three models costs well under one US
cent; Microsoft-Decision-1.1 is $0.042–0.050 per million input tokens and charges no output).

> [!NOTE]
> Microsoft-Decision-1 (preview) is marked **Deprecating** in the model catalog and retires on
> **4 February 2027**. This lab doesn't deploy it: Microsoft-Decision-1.1 works as the judge for
> Foundry evaluators with `azure-ai-evaluation` 1.18.11 or later (tested with 1.18.12), as the
> [Microsoft-Decision-1.1 announcement](https://techcommunity.microsoft.com/blog/azure-ai-foundry-blog/introducing-microsoft-decision-1-1-build-faster-more-efficient-ai-applications-w/4573877)
> says. The [judge article on Learn](https://learn.microsoft.com/azure/foundry/observability/how-to/decision-model-judge)
> still names Decision-1 only; re-check before an event.

## Deployment robustness

| Concern | How the script handles it |
|---------|---------------------------|
| A region without one of the models, or without quota left | One `Invoke-MhhDeploymentWithRegionFallback` call for all preferred regions. For each region, `Get-MhhFoundryModelCapacity` checks the model catalog (`DataZoneStandard`, exact version) and quota, and the script offers only the capacity tiers that currently fit. A region where a model is not offered, or not even the smallest tier fits, is skipped with a warning. If a deployment still fails on capacity or quota, the helper tries the next tier, then the next region (it recreates the resource group there and grants the attendee Owner again); any other error stops the deployment. |
| Everything ARM can do is in one template | [`../infra/main.bicep`](../infra/main.bicep): the Foundry resource, project, both model deployments (one after the other, as an account accepts one change at a time), storage and file share, App Service plan and web app with its settings, and every role assignment. Its region is the resource group's, so a fallback really moves the lab. |
| "Provisioned" isn't "working" | After the deployment the script calls every API the challenges use (Decision-1.1 with text **and an image**, the Decisions API and the Responses API) and checks for a typed answer. It then publishes the console, waits for the build and then for `/api/health`, which calls Decision-1.1 **with the web app's own identity**. Credentials are emitted **only after all of that passes**. |
| Role assignments take time to propagate | Probes retry for up to 12 minutes; the console health check for up to 15. |
| Publishing without basic auth | The console is published to Kudu's `/api/publish` with an **Entra token**; no publishing credentials are enabled. |
| MCAPS policies disabling public network access | The template tags the resource group and resources `SecurityControl = Ignore` (other resource group tags are kept) and the script verifies `publicNetworkAccess = Enabled`. Local auth stays disabled. |
| Re-runs after a partial failure | The deployment is named `lab`: a lab that deployed returns its outputs without redeploying, and a failed run retries in place first. Publishing and the tests run again and converge. The access code is kept: an existing console keeps its code, a new one gets a code derived from `New-MhhStablePassword`. |
| Long runs outlive the platform credential | `Update-MhhToken` (through a wrapper that is a no-op in local runs) between phases and in every wait loop. |

## Capacity and scale

Per lab footprint (one region, the first preferred region that fits):

| Scarce item | Per lab | At `labsPerSubscription = 8` |
|-------------|---------|------------------------------|
| Microsoft-Decision-1.1, DataZoneStandard | 500 units (500K TPM) at the first tier | 4,000 of the default 4,500 |
| gpt-6-luna, DataZoneStandard | 40 units (40K TPM) at the first tier | 320 of the default 333 |
| App Service plan B1 Linux | 1 plan, 1 core (Basic) | 8 plans, 8 Basic cores |
| Storage account (Standard_LRS) | 1 | 8 |

No VMs and no Fabric capacity. gpt-6-luna quota is the limit.

- **Fixed capacity tiers.** Each lab tries 500/40 units, then 300/30, then 200/20
  (Microsoft-Decision-1.1/gpt-6-luna). Labs deploy in parallel, so the script does not size them
  from the live free quota, which is out of date by the time it is used. Attendees get the tier
  as `DecisionCapacity` and `LunaCapacity`, and the client paces itself to it, so a smaller tier
  makes live runs slower, not broken.
- **Designed for** 8 labs per subscription; not load-tested with 8 labs deploying in parallel.
- **When quota runs out:** Data Zone quota is shared by every region in the data zone, so another
  European region doesn't add quota. When not even the smallest tier fits in any preferred region,
  the deployment stops: lower `labsPerSubscription` or request more quota. **Soft-deleted Foundry
  resources keep their quota** until they are purged:
  `az cognitiveservices account purge -l <location> -n <account> -g <resource group>`.

> [!IMPORTANT]
> The script packages the console from `../src` and deploys `../infra/main.bicep` (relative to
> the script). It must run from a full checkout of the hack folder, as the platform does for
> scripts that reference files next to them. It fails with a clear message if `src/` is missing.

## Local dry run

The platform injects its helpers and pre-creates the resource group, so `deploy-lab.ps1` can't
run directly outside the platform. Use [`walkthrough/run-local.ps1`](../walkthrough/run-local.ps1).
It supplies `Get-MhhStableHash`, `New-MhhStablePassword`, a `Get-MhhFoundryModelCapacity` that
reports every model as unknown (so every tier is offered) and a simple
`Invoke-MhhDeploymentWithRegionFallback` (returns a lab that already deployed, tries each region's
tiers in order, never deletes a resource group that has resources). It also creates the resource
group and passes your own object ID:

```powershell
# Requires: Connect-AzAccount to the test subscription, Az.Accounts, Az.Resources and the Bicep CLI.
../walkthrough/run-local.ps1 -ResourceGroupName rg-decision-hack-test -Location swedencentral
```
## References

- [Deploy and use Microsoft-Decision-1.1](https://learn.microsoft.com/azure/foundry/foundry-models/how-to/use-foundry-models-microsoft-decision)
- [Azure OpenAI Decisions API](https://learn.microsoft.com/azure/foundry/openai/how-to/decisions)
- [Use a decision model as an evaluation judge](https://learn.microsoft.com/azure/foundry/observability/how-to/decision-model-judge)
- [Configure a Python app on Azure App Service](https://learn.microsoft.com/azure/app-service/configure-language-python)
