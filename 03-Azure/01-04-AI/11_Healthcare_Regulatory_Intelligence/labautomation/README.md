# Lab automation

[Home](../README.md)

This folder follows the [scaffolding prompt](../.github/prompts/scaffold-lab-automation.prompt.md) and [platform instructions](../.github/instructions/labautomation.instructions.md). The Bicep template lives in [infra](../infra/main.bicep), so this folder holds only the three platform files.

## What is deployed per attendee

| Resource | Purpose |
|---|---|
| Microsoft Foundry account and project `regulatory-intelligence` | Agents, traces and model deployments |
| Chat model `gpt-5.4-mini` (version 2026-03-17, GlobalStandard, capacity up to 200) | Used by all four agents |
| Embedding model `text-embedding-3-small` (GlobalStandard, capacity up to 30) | Used by Foundry IQ to index the lake |
| Storage account with private containers `lake-raw` and `regulatory-knowledge` | The regulatory lake. Shared keys and public blob access are disabled; access is by Entra ID only. Tagged `SecurityControl: Ignore` (parameter `storageTags`) so that tenant automation in managed subscriptions does not disable public network access, which Cloud Shell and the Search indexer need |
| Azure AI Search (Basic, semantic ranker free plan) with a system-assigned identity | Foundry IQ knowledge base |
| Log Analytics and Application Insights, connected to the project (connection `appinsights`) | Agent traces for the **Traces** tab, including the runs from the Challenge 6 agent chain |

Role assignments, all scoped to the attendee's own resources:

| Who | Role | Scope |
|---|---|---|
| Attendee | Foundry User, **Foundry Project Manager** (to add the knowledge connection) | Project |
| Attendee | Cognitive Services OpenAI User | Foundry account |
| Attendee | Storage Blob Data Contributor | Storage account |
| Attendee | Log Analytics Reader (to read agent traces) | Application Insights and its Log Analytics workspace |
| Attendee | Search Service Contributor, Search Index Data Contributor | Search service |
| Search identity | Storage Blob Data Reader; Cognitive Services OpenAI User | Storage account; Foundry account |
| Project identity | Search Index Data Reader, Search Index Data Contributor, Search Service Contributor; Cognitive Services OpenAI User | Search service (Foundry IQ connects with the project managed identity because Search API keys are disabled); Foundry account |

Attendees create the knowledge base, the four agents and all data themselves during the hack.

## Platform contract

The default mode is `resourcegroup`. Only `subscription` mode names the resource group, with `Get-MhhStableHash -Length 24`. The script never signs in or switches subscription.

The preferred regions are `uksouth`, `swedencentral`, `francecentral` and `switzerlandnorth`, in that order. `uksouth` stays first because the hack was tested there; nothing in the scenario needs UK data residency. Every listed region offers both models as GlobalStandard, Azure AI Search Basic with the semantic ranker and agentic retrieval (Foundry IQ), Storage and Application Insights (checked in December 2026).

The script makes one `Invoke-MhhDeploymentWithRegionFallback` call for all preferred regions, with fixed model capacity tiers as variations (see [Capacity and scale](#capacity-and-scale)). For each region it skips the region, with a warning, when:

- Azure AI Search cannot create a new Basic service there (the regional offerings API), the semantic ranker is missing, or the subscription's Search Basic quota is used up;
- `Get-MhhFoundryModelCapacity` reports that a model or version is not offered as GlobalStandard, or that not even the smallest tier fits the quota.

Otherwise it offers the tiers that currently fit, largest first. If a deployment fails on capacity or quota, the helper tries the next tier, then the next region (it recreates the resource group there and grants the attendee Owner again); any other error stops the deployment. The template takes its region from the resource group, so a fallback really moves the lab. `EffectiveLocation` shows the region the lab landed in.

The stable deployment name `lab` makes reruns safe: a lab that deployed is returned as is, and a failed or interrupted run is retried in place first. A resource group that has resources but no `lab` deployment (for example a lab created by an older version of this script) is not touched; the run stops instead.

Dashboard outputs (not secrets): `ResourceGroupName`, `EffectiveLocation`, `FoundryProjectEndpoint`, `FoundryAccountName`, `ModelDeploymentName`, `EmbeddingDeploymentName`, `StorageAccountName`, `SearchServiceName`, `SearchEndpoint`, `ApplicationInsightsName`.

[`shared-deploy-lab.ps1`](shared-deploy-lab.ps1) registers these resource providers once per subscription, before the labs start, and waits for them: Microsoft.CognitiveServices, Microsoft.Storage, Microsoft.Search, Microsoft.OperationalInsights and Microsoft.Insights. Participants own only their resource group and cannot register a provider. If a provider cannot be registered, the script prints the command for a subscription owner and lets the labs continue.

## Capacity and scale

Per lab:

| Scarce item | Per lab | At 4 labs (`labsPerSubscription`) |
|---|---|---|
| `gpt-5.4-mini` GlobalStandard | 200K TPM, at least 50K | 800K TPM |
| `text-embedding-3-small` GlobalStandard | 30K TPM, at least 10K | 120K TPM |
| Azure AI Search Basic | 1 service | 4 services in the region |
| VMs, vCPU, Fabric capacity | none | none |

- **Fixed capacity tiers.** Each lab tries 200K/30K TPM, then 100K/20K, then 50K/10K (chat/embedding). Labs deploy in parallel, so the script does not size them from the live free quota, which is out of date by the time it is used. For each region it checks the model catalog and quota with `Get-MhhFoundryModelCapacity` and offers only the tiers that currently fit; a region that cannot fit the last tier is skipped. When no region fits, the deployment stops: request quota or add a region.
- **Soft-deleted Foundry accounts keep their model quota** until they are purged, so purge test accounts after a dry run: `az cognitiveservices account purge -l <location> -n <account> -g <resource group>`.
- **Tested maximum.** Designed for 4 labs per subscription. Single-lab deployments were tested in `uksouth` in October 2026; the parallel 4-lab case and the fallback regions have not been load-tested yet.

## Capacity and cost

- `gpt-5.4-mini`, `text-embedding-3-small` and Foundry IQ (agentic retrieval) were checked in every preferred region in December 2026, and the script checks model availability and quota again at deployment time. Model processing with GlobalStandard is not a data-residency guarantee.
- **Azure AI Search capacity varies by region.** In October 2026 test deployments, `uksouth` worked; `swedencentral` failed with `InsufficientResourcesAvailable` for the search service only, and `westeurope` refused new Storage and Search services. The script now skips a region whose Search offerings say Basic is unavailable, and moves on to the next region when the deployment still fails for capacity. Do one test deployment in the event subscription a few days before the event.
- Role assignments take a few minutes to apply. Give participants their lab at least 10 minutes after deployment, or the first monitor run may report a storage permission error.
- `$8/day/lab` is a **planning estimate**, not a quote: Azure AI Search Basic is the largest fixed cost; token usage across about 60 agent calls is small. Codespaces used in Challenge 6 are billed by GitHub separately.
- Four labs per subscription need 4 × 200K TPM of `gpt-5.4-mini` for the first tier; with less quota the labs get a smaller tier (see [Capacity and scale](#capacity-and-scale)).
- No Microsoft 365 licence is needed (`groups: []`).

## Testing the automation outside the platform

[`dev/run-local.ps1`](../dev/run-local.ps1) runs `shared-deploy-lab.ps1` and `deploy-lab.ps1` the way the platform does: it supplies `Get-MhhStableHash`, a `Get-MhhFoundryModelCapacity` that reports every model as unknown (so every tier is offered) and a simple `Invoke-MhhDeploymentWithRegionFallback` (returns a lab that already deployed, tries each region's tiers in order, never deletes a resource group that has resources), creates the resource group, passes your Entra object ID and prints the dashboard values. Sign in with both `Connect-AzAccount` and `az login` to the same subscription, then run `./dev/run-local.ps1` from the lab folder (add `-Location <region>` to check one region; the default is the list in `lab-defaults.json`). It needs the Bicep CLI; if only the Azure CLI's copy is installed, the wrapper uses it. Delete the resource group afterwards.

## Lifecycle

The platform removes the lab resources when the lab expires. Do not run recursive cleanup or delete shared resources. See the [platform helper contract](https://github.com/microsoft/MicroHack/blob/main/99-MicroHack-Template/labautomation/README.md) for running outside the MicroHack platform; standalone facilitators can deploy `infra/main.bicep` directly after approval.
