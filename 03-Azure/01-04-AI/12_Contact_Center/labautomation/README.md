# Lab automation

[Home](../README.md)

The Bicep template lives in [infra](../infra/main.bicep). This folder holds the platform files: [deploy-lab.ps1](deploy-lab.ps1), [shared-deploy-lab.ps1](shared-deploy-lab.ps1) and [lab-defaults.json](lab-defaults.json).

## What is deployed per attendee

| Resource | Purpose |
|---|---|
| Microsoft Foundry account and project `contact-center` | Agents (voice and text), traces, Content Understanding and model deployments |
| Chat model `gpt-5.4-mini` (GlobalStandard, capacity up to 200) | Used by the chat, agent-assist and supervisor agents, Foundry IQ and Content Understanding. The voice agent uses a managed realtime model, so nothing is deployed for it |
| Analysis model `gpt-5.4` (GlobalStandard, capacity up to 30) | Used by the Content Understanding **Call center** analyzer in Challenge 6, which needs a full-size chat model |
| Embedding model `text-embedding-3-large` (GlobalStandard, capacity up to 50) | Used by Foundry IQ to index the knowledge and insights containers |
| Storage account with private containers `knowledge`, `insights`, `calls`, `evaluation`, `crm-state`, `crm-package` and `cu-projects` | The industry pack, the CRM's state, the Content Understanding Studio project files and the CRM's deployment package. Shared keys and public blob access are disabled; access is by Entra ID only. Tagged `SecurityControl: Ignore` so that tenant automation in managed subscriptions does not disable public network access, which Cloud Shell and the Search indexer need |
| Azure AI Search (Basic) with a system-assigned identity | Foundry IQ knowledge bases |
| Azure Functions app on **Flex Consumption** (FC1, Python 3.12) with a system-assigned identity | The mock CRM (`CrmUrl`). Basic publishing credentials are disabled; `deploy-lab.ps1` publishes the code with an Entra token |
| Log Analytics and Application Insights, connected to the project (connection `appinsights`) | Agent traces for the **Traces** tab, and the CRM's own telemetry |

Role assignments, all scoped to the attendee's own resources:

| Who | Role | Scope |
|---|---|---|
| Attendee | Foundry User, **Foundry Project Manager** (to add knowledge and tool connections) | Project |
| Attendee | Cognitive Services OpenAI User, **Cognitive Services User** (Content Understanding, PII detection and voice sessions) | Foundry account |
| Attendee | Storage Blob Data Contributor | Storage account |
| Attendee | Log Analytics Reader (to read agent traces) | Application Insights and its Log Analytics workspace |
| Attendee | Search Service Contributor, Search Index Data Contributor | Search service |
| Search identity | Storage Blob Data Reader; Cognitive Services OpenAI User | Storage account; Foundry account |
| Project identity | Search Index Data Reader, Search Index Data Contributor, Search Service Contributor; Cognitive Services OpenAI User | Search service; Foundry account |
| Foundry account identity | Storage Blob Data Reader | Storage account (Content Understanding reads recorded calls) |
| CRM identity | Storage Blob Data Owner | Storage account (the Functions host keeps its leases there; the CRM keeps its state in `crm-state`) |

Attendees load their industry pack, and create the knowledge bases, the four agents, the guardrail and the call analyzer themselves.

## Platform contract

The default mode is `resourcegroup`. Only `subscription` mode names the resource group, with `Get-MhhStableHash -Length 24`. The script never signs in or switches subscription.

The preferred regions are `uksouth`, `swedencentral` and `westus3`, in that order. `uksouth` stays first because the hack was tested there; nothing in the scenario needs UK data residency. These three are the regions that offer everything the lab needs (checked in December 2026): Voice Live, Content Understanding, Azure AI Search Basic with the semantic ranker and agentic retrieval, Azure Functions Flex Consumption and the three models as GlobalStandard. France Central and Germany West Central lack Content Understanding, and East US 2 could not create new Search Basic services.

The script makes one `Invoke-MhhDeploymentWithRegionFallback` call for all preferred regions, with fixed model capacity tiers as variations (see [Capacity and scale](#capacity-and-scale)). For each region it skips the region, with a warning, when:

- the region is not in the documented Content Understanding and Voice Live lists (these services have no API to ask);
- Azure AI Search cannot create a new Basic service there, the semantic ranker is missing, or the subscription's Search Basic quota is used up;
- `Get-MhhFoundryModelCapacity` reports that a model or version is not offered as GlobalStandard, or that not even the smallest tier fits the quota.

Otherwise it offers the tiers that currently fit, largest first. If a deployment fails on capacity or quota, the helper tries the next tier, then the next region (it recreates the resource group there and grants the attendee Owner again); any other error stops the deployment. The template takes its region from the resource group, so a fallback really moves the lab. `EffectiveLocation` shows the region the lab landed in.

The stable deployment name `lab` makes reruns safe: a lab that deployed is returned as is, and a failed or interrupted run is retried in place first. A resource group that has resources but no `lab` deployment (for example a lab created by an older version of this script) is not touched; the run stops instead. The CRM package is published again on every run, which replaces the code in place.

After the template, the script zips the CRM (`crm/` plus each pack's `pack.json` and `crm.json`) and publishes it to the Functions app's `/api/publish` endpoint with an ARM token, then waits until `/health` reports all five packs. It calls `Update-MhhToken` before and after the deployment, for each region it checks, before each publish attempt (and takes a fresh token) and on every pass of the health poll.

Dashboard outputs (not secrets): `ResourceGroupName`, `EffectiveLocation`, `FoundryProjectEndpoint`, `FoundryAccountName`, `ModelDeploymentName`, `EmbeddingDeploymentName`, `AnalysisModelDeploymentName`, `StorageAccountName`, `SearchServiceName`, `SearchEndpoint`, `CrmUrl`, `ApplicationInsightsName`.

[`shared-deploy-lab.ps1`](shared-deploy-lab.ps1) registers these resource providers once per subscription, before the labs start, and waits for them: Microsoft.CognitiveServices, Microsoft.Storage, Microsoft.Search, Microsoft.Web, Microsoft.OperationalInsights and Microsoft.Insights. Participants own only their resource group and cannot register a provider. If a provider cannot be registered, the script prints the command for a subscription owner and lets the labs continue.

## Capacity and scale

Per lab:

| Scarce item | Per lab | At 4 labs (`labsPerSubscription`) |
|---|---|---|
| `gpt-5.4-mini` GlobalStandard | 200K TPM, at least 50K | 800K TPM |
| `text-embedding-3-large` GlobalStandard | 50K TPM, at least 10K | 200K TPM |
| `gpt-5.4` GlobalStandard | 30K TPM, at least 10K | 120K TPM |
| Azure AI Search Basic | 1 service | 4 services in the region |
| Flex Consumption | up to 40 instances of 2 GB (1 core each), 0 when idle | up to 160 of the default 250 cores per region |
| VMs, vCPU, Fabric capacity | none | none |

- **Fixed capacity tiers.** Each lab tries 200K/50K/30K TPM, then 100K/30K/20K, then 50K/10K/10K (`gpt-5.4-mini`/`text-embedding-3-large`/`gpt-5.4`). Labs deploy in parallel, so the script does not size them from the live free quota, which is out of date by the time it is used. For each region it checks the model catalog and quota with `Get-MhhFoundryModelCapacity` and offers only the tiers that currently fit; a region that cannot fit the last tier is skipped. When no region fits, the deployment stops: request quota or add a region.
- **Tested maximum.** Designed for 4 labs per subscription. Single-lab deployments were tested in `uksouth` in October 2026 (about 11 minutes); the parallel 4-lab case and the fallback regions have not been load-tested yet.

## Capacity and cost

- **Region.** Voice agents (Voice Live), Content Understanding and Azure AI Search Basic were all available in `uksouth` in October 2026, and a full deployment there took about 11 minutes. Do one test deployment in the event subscription a few days before the event. The built-in safety evaluators in Challenge 7 are not supported in `uksouth`; they are in `swedencentral`.
- **Why Flex Consumption for the CRM?** Some subscriptions have no App Service plan quota at all (every tier, including Free, at 0). Flex Consumption does not use that quota.
- **Model quota.** GlobalStandard quota is shared across the subscription. Four labs need 4 × 200K TPM of `gpt-5.4-mini` and 4 × 30K TPM of `gpt-5.4` for the first tier; with less, the labs get a smaller tier (see [Capacity and scale](#capacity-and-scale)). **Soft-deleted Foundry accounts keep their model quota** until they are purged, so purge test accounts after a dry run: `az cognitiveservices account purge -l <location> -n <account> -g <resource group>`.
- Role assignments take a few minutes to apply. Give participants their lab at least 10 minutes after deployment.
- `$6/day/lab` is a **planning estimate**, not a quote: Azure AI Search Basic is the largest fixed cost (about $2.40 a day, charged whether the lab is used or not). In a full test run through all eight challenges the lab cost about $3 to $5 a day. Voice sessions, Content Understanding on three short calls and the agent tests are small. Codespaces used in Challenge 8 are billed by GitHub separately.
- No Microsoft 365 licence is needed (`groups: []`).

## Testing the automation outside the platform

[`dev/run-local.ps1`](../dev/run-local.ps1) runs `shared-deploy-lab.ps1` and `deploy-lab.ps1` the way the platform does: it supplies `Get-MhhStableHash`, a `Get-MhhFoundryModelCapacity` that reports every model as unknown (so every tier is offered) and a simple `Invoke-MhhDeploymentWithRegionFallback` (returns a lab that already deployed, tries each region's tiers in order, never deletes a resource group that has resources), creates the resource group, passes your Entra object ID and prints the dashboard values. Sign in with both `Connect-AzAccount` and `az login` to the same subscription, then run it from the lab folder:

```powershell
./dev/run-local.ps1 -AllowedEntraUserIds (az ad signed-in-user show --query id -o tsv)
```

Add `-Location <region>` to check one region; the default is the list in `lab-defaults.json`. A re-run against the same resource group takes about a minute and republishes the CRM. Afterwards delete the resource group and purge the Foundry account.

## Lifecycle

The platform removes the lab resources when the lab expires. Do not run recursive cleanup or delete shared resources. See the [platform helper contract](https://github.com/microsoft/MicroHack/blob/main/99-MicroHack-Template/labautomation/README.md) for running outside the MicroHack platform; standalone facilitators can deploy `infra/main.bicep` directly after approval and then run the publish step from `deploy-lab.ps1`.
