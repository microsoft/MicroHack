# Lab automation

[Home](../README.md)

The Bicep template lives in [infra](../infra/main.bicep). This folder holds the platform files: [deploy-lab.ps1](deploy-lab.ps1), [shared-deploy-lab.ps1](shared-deploy-lab.ps1) and [lab-defaults.json](lab-defaults.json).

## What is deployed per attendee

| Resource | Purpose |
|---|---|
| Microsoft Foundry account and project `frontier-operations` | Harness agents, skills, toolboxes, guardrails and traces |
| Chat model `gpt-5.4-mini` (GlobalStandard, capacity up to 200) | The default model for every agent |
| Comparison model `gpt-5.4` (GlobalStandard, capacity up to 150) | Challenge 7 compares it with `gpt-5.4-mini` on one partner |
| Connection `appinsights` to Log Analytics and Application Insights | Agent traces for the **Traces** tab, and the back office's own telemetry |
| Connection `erp` (category *Custom keys*, header `x-api-key`) | The ERP's API key. The OpenAPI tool uses it; participants never see the key |
| Playwright workspace `pw-frontier-<suffix>` in `browserLocation` (the lab region when it offers Playwright Workspaces, otherwise the first preferred region that does: `switzerlandnorth` for a lab in Europe) and connection `browser` (*Project managed identity*) | The managed browser for Browser Automation (Challenge 5). Local authentication is disabled |
| Storage account with private containers `packs`, `ops-state` and `app-package` | The industry pack, the state of the ERP notes and the partner portal, and the app's deployment package. Shared keys and public blob access are disabled; access is by Entra ID only. Tagged `SecurityControl: Ignore` so that tenant automation in managed subscriptions does not disable public network access, which Cloud Shell needs |
| Azure Functions app on **Flex Consumption** (FC1, Python 3.12) with a system-assigned identity | The back office (`BackOfficeUrl`): the ERP API (needs the key), the partner portal (HTML only, no API) and the activity page. Basic publishing credentials are disabled; `deploy-lab.ps1` publishes the code with an Entra token |

Role assignments, all scoped to the attendee's own resources:

| Who | Role | Scope |
|---|---|---|
| Attendee | Foundry User, **Foundry Project Manager** (to add connections, toolboxes and guardrails) | Project |
| Attendee | Cognitive Services OpenAI User | Foundry account |
| Attendee | **Role Based Access Control Administrator, with a condition**: may assign or remove only the Foundry User role | Project |
| Attendee | Storage Blob Data Contributor | Storage account |
| Attendee | Log Analytics Reader (to read agent traces) | Application Insights and its Log Analytics workspace |
| Attendee | Playwright Workspace Contributor (to watch browser sessions) | Playwright workspace |
| Project identity | Playwright Workspace Contributor | Playwright workspace (Browser Automation signs in as the project) |
| App identity | Storage Blob Data Owner | Storage account (the Functions host keeps its leases there; the app keeps its state in `ops-state`) |

**Why the conditional RBAC role?** A harness agent returns files and calls toolboxes with its **own** identity, which needs Foundry User on the project. That identity exists only after the participant creates the agent, so the role can't be assigned in advance. The condition lets participants assign exactly that role, on their own project, with `python3 -m frontierops grant-agent`, and nothing else.

Attendees load their industry pack, and create the agents, skills, toolboxes and guardrails themselves.

## Platform contract

The default mode is `resourcegroup`. Only `subscription` mode names the resource group, with `Get-MhhStableHash -Length 24`. The script never signs in or switches subscription.

The preferred regions are `uksouth`, `swedencentral`, `francecentral`, `switzerlandnorth` and `westus3`, in that order. `uksouth` stays first because the hack was tested there; nothing in the scenario needs UK data residency. The lab itself (Foundry, models, storage and the back office) can run in `uksouth`, `swedencentral`, `francecentral` or `westus3`: each offers the Copilot harness, Browser Automation, both models as GlobalStandard and Flex Consumption (checked in December 2026). `switzerlandnorth` is listed only for the Playwright workspace: Playwright Workspaces are offered in few regions (East US, West US 3, West Europe, East Asia, Japan East, Australia East and Switzerland North), and the Copilot harness is not offered in Switzerland North, so the script never puts the lab there.

The script makes one `Invoke-MhhDeploymentWithRegionFallback` call for all preferred regions, with fixed model capacity tiers as variations (see [Capacity and scale](#capacity-and-scale)). For each region it skips the region, with a warning, when:

- the region is not in the documented Copilot harness list (the harness has no API to ask);
- no preferred region offers Playwright Workspaces (read from the resource provider);
- `Get-MhhFoundryModelCapacity` reports that a model or version is not offered as GlobalStandard, or that not even the smallest tier fits the quota.

Otherwise it offers the tiers that currently fit, largest first. Each tier also carries `browserLocation`: the lab region when it offers Playwright Workspaces, otherwise the first preferred region that does. If a deployment fails on capacity or quota, the helper tries the next tier, then the next region (it recreates the resource group there and grants the attendee Owner again); any other error stops the deployment. The template takes its region from the resource group, so a fallback really moves the lab. `EffectiveLocation` shows the region of the lab; the browser workspace's region is in its resource.

The stable deployment name `lab` makes reruns safe: a lab that deployed is returned as is, and a failed or interrupted run is retried in place first, with the same capacities and browser region. A resource group that has resources but no `lab` deployment (for example a lab created by an older version of this script) is not touched; the run stops instead. The back office is published again on every run, which replaces the code in place.

The ERP key comes from `New-MhhStablePassword -Purpose 'erp-api-key'`: the platform keys it with a secret per lab, so it cannot be worked out from the subscription, resource group or attendee IDs, and a re-run keeps the same key. It is passed to the template as a secure common parameter, never as part of a variation, and never written to the outputs.

After the template, the script zips the back office (`app/` plus each pack's `pack.json` and `ledger.csv`) and publishes it to the Functions app's `/api/publish` endpoint with an ARM token, then waits until `/health` reports all five packs. It calls `Update-MhhToken` before and after the deployment, for each region it checks, before each publish attempt (and takes a fresh token) and on every pass of the health poll.

Dashboard outputs (not secrets): `ResourceGroupName`, `EffectiveLocation`, `FoundryAccountName`, `FoundryProjectEndpoint`, `FoundryProjectResourceId`, `ModelDeploymentName`, `CompareModelDeploymentName`, `StorageAccountName`, `BackOfficeAppName`, `BackOfficeUrl`, `PlaywrightWorkspaceName`, `BrowserConnectionName`, `ErpConnectionName`, `ApplicationInsightsName`.

[`shared-deploy-lab.ps1`](shared-deploy-lab.ps1) registers these resource providers once per subscription, before the labs start, and waits for them: Microsoft.CognitiveServices, Microsoft.Storage, Microsoft.Web, Microsoft.OperationalInsights, Microsoft.Insights and **Microsoft.LoadTestService** (Playwright Workspaces). Participants own only their resource group and cannot register a provider. If a provider cannot be registered, the script prints the command for a subscription owner and lets the labs continue.

## Capacity and scale

Per lab:

| Scarce item | Per lab | At 4 labs (`labsPerSubscription`) |
|---|---|---|
| `gpt-5.4-mini` GlobalStandard | 200K TPM, at least 100K | 800K TPM |
| `gpt-5.4` GlobalStandard | 150K TPM, at least 100K | 600K TPM |
| Playwright workspace | 1, billed per browser minute | 4 |
| Flex Consumption | up to 40 instances of 2 GB (1 core each), 0 when idle | up to 160 of the default 250 cores per region |
| VMs, vCPU, Fabric capacity | none | none |

- **Fixed capacity tiers.** Each lab tries 200K/150K TPM, then 150K/120K, then 100K/100K (`gpt-5.4-mini`/`gpt-5.4`). Labs deploy in parallel, so the script does not size them from the live free quota, which is out of date by the time it is used. For each region it checks the model catalog and quota with `Get-MhhFoundryModelCapacity` and offers only the tiers that currently fit; a region that cannot fit the last tier is skipped. When no region fits, the deployment stops: request quota or add a region. The `gpt-5.4` minimum is high on purpose: at 50K, Challenge 7 hit the rate limit on one partner.
- **Tested maximum.** Designed for 4 labs per subscription. Single-lab deployments were tested in `uksouth` (browser in `switzerlandnorth`) in October and November 2026; the parallel 4-lab case and the fallback regions have not been load-tested yet.

## Capacity and cost

- **Region.** The Copilot harness was available in `uksouth` in October 2026. Playwright Workspaces are in fewer regions and West Europe was closed to new customers, so the browser workspace has its own parameter, `browserLocation`, which `deploy-lab.ps1` sets from the preferred regions (see [Platform contract](#platform-contract)). Do one test deployment in the event subscription a few days before the event.
- **Why Flex Consumption for the back office?** Some subscriptions have no App Service plan quota at all. Flex Consumption doesn't use that quota.
- **Model quota.** GlobalStandard quota is shared across the subscription. Four labs need 4 × 200K TPM of `gpt-5.4-mini` and 4 × 150K TPM of `gpt-5.4` for the first tier, and at least 4 × 100K of each; check the subscription's `gpt-5.4` limit (it was 250K in our test subscription, so ask for an increase before the event). A five-partner run with subagents reads about a million tokens (mostly cached) in under four minutes, and even one partner reads about 200K tokens in a minute: at 50K TPM, `gpt-5.4` failed in the portal with *Model deployment rate limit exceeded*. That's why Challenge 7 compares one partner, on 150K TPM. **Soft-deleted Foundry accounts keep their model quota** until they are purged: `az cognitiveservices account purge -l <location> -n <account> -g <resource group>`.
- Role assignments take a few minutes to apply. Give participants their lab at least 10 minutes after deployment.
- `$8/day/lab` is a **planning estimate**, not a quote. An idle lab costs very little: there is no fixed-price service (Flex Consumption, Playwright Workspaces and the models are billed by use). The cost is the day's agent runs: model tokens, browser minutes in Challenge 5, and, from 1 December 2026, the Copilot harness's compute (billed per vCPU-hour and GiB-hour while sessions run; free during the preview until then). **Browser sessions stay open and billed until the agent closes them or they time out**: in our test lab, runs of one or two minutes were billed 15 to 31 minutes each. Challenge 5 has participants add *close the browser when you've finished* to the agent's instructions.
- No Microsoft 365 licence is needed (`groups: []`).

## Testing the automation outside the platform

[`dev/run-local.ps1`](../dev/run-local.ps1) runs `shared-deploy-lab.ps1` and `deploy-lab.ps1` the way the platform does: it supplies `Get-MhhStableHash`, `New-MhhStablePassword`, a `Get-MhhFoundryModelCapacity` that reports every model as unknown (so every tier is offered) and a simple `Invoke-MhhDeploymentWithRegionFallback` (returns a lab that already deployed, tries each region's tiers in order, never deletes a resource group that has resources), creates the resource group, passes your Entra object ID and prints the dashboard values. Sign in with both `Connect-AzAccount` and `az login` to the same subscription, then run it from the lab folder:

```powershell
./dev/run-local.ps1 -AllowedEntraUserIds (az ad signed-in-user show --query id -o tsv)
```

Add `-Location <region>` to check one region; the default is the list in `lab-defaults.json`. A re-run against the same resource group republishes the back office. Afterwards delete the resource group and purge the Foundry account.

## Lifecycle

The platform removes the lab resources when the lab expires. Do not run recursive cleanup or delete shared resources. Agents created during the day are removed with the Foundry account. See the [platform helper contract](https://github.com/microsoft/MicroHack/blob/main/99-MicroHack-Template/labautomation/README.md) for running outside the MicroHack platform; standalone facilitators can deploy `infra/main.bicep` directly after approval and then run the publish step from `deploy-lab.ps1`.
