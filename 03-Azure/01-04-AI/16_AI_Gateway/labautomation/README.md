# labautomation: Caldova, seven days to launch with Azure AI Gateway

[`deploy-lab.ps1`](deploy-lab.ps1) gives each participant the backends that their own AI Gateway will front. The
participant creates the **gateway itself** in challenge 1: that is part of the learning. No GitHub Copilot seat or
Microsoft 365 licence is needed, so `lab-defaults.json` sets `groups: []`.

## What gets provisioned per participant

| Resource | Purpose |
|---|---|
| Foundry account `aif-<hash>` (`AIServices`, S0), keyless (`disableLocalAuth`), project `caldova` | The models the gateway imports with its managed identity |
| Deployments, GlobalStandard, at most: `gpt-5-mini` (100K TPM), `gpt-5.4-mini` (50K), `gpt-6.1-sol` (50K), `mistral-medium-3-5` (50K), `text-embedding-3-small` (50K) and `gpt-5-mini-tiny` (1K, deliberately tiny for the failover in challenge 3) | Challenges 1 to 7. All are sold directly by Azure: no Marketplace purchase |
| Optional `claude-haiku-5-5` and `claude-sonnet-5-5` | Only where the subscription can buy Azure Marketplace offers. Internal and sandbox subscriptions can't, so the step is skipped with a warning, and the hack uses Mistral as the second provider |
| Container Apps environment and app `caldova-<hash>` (0.5 vCPU, 1 GiB, one replica) | **Caldova Ops**: the MCP server (`/mcp`) and REST API with OpenAPI (`/openapi.json`) for challenges 5 and 6. The stock image `mcr.microsoft.com/azurelinux/base/python:3.12` downloads [`src/services`](../src/services) from GitHub at start, so nothing is built |
| Log Analytics `log-<hash>` and Application Insights `appi-<hash>` with OTLP ingestion | Container logs, and the gateway's telemetry in challenge 7 |
| RBAC: **Foundry User** on the Foundry account, **Owner** on the Application Insights Data Collection Rule | Call the models directly if needed; let the portal's telemetry wizard grant the gateway its role (the rule sits in a managed resource group outside the lab resource group) |

[`shared-deploy-lab.ps1`](shared-deploy-lab.ps1) registers the resource providers once per subscription:
`Microsoft.CognitiveServices`, `Microsoft.App`, `Microsoft.OperationalInsights`, `Microsoft.ApiManagement`
(AI Gateway), `Microsoft.Insights`, `Microsoft.Monitor` and `Microsoft.AlertsManagement`.

## What the participant sees on the dashboard

| Credential | Used in |
|---|---|
| Region | Challenge 1: create the gateway here |
| AI Gateway name | Challenge 1: a suggested unique name (`aigw-<hash>`) |
| Foundry account, Foundry endpoint, Foundry project endpoint | Challenge 1 (import) and the stretch tasks |
| Claude models | Whether Claude was deployed |
| Caldova Ops API, Caldova Ops MCP server | Challenges 5 and 6 |
| Application Insights | Challenge 7 |

## Regions

`preferredLocation` is Sweden Central, then France Central, then West Europe: all three offer AI Gateway and every model
the hack deploys as GlobalStandard (checked in December 2026; East US, East US 2 and UK South do too). The participant
creates the gateway in the region the dashboard shows.

## Capacity and scale

Quota is per subscription and region. Per lab, at the first capacity tier, with the default GlobalStandard quotas in
Sweden Central:

| Model | Default quota (K TPM) | Per lab: tiers | 8 labs at the first tier |
|---|---:|---:|---:|
| gpt-5-mini (plus the 1K tiny deployment) | 2,000 | 100, 50, 20 | 808 |
| gpt-5.4-mini | 2,000 | 50, 30, 10 | 400 |
| gpt-6.1-sol | 1,000 | 50, 30, 10 | 400 |
| mistral-medium-3-5 | 1,000 | 50, 30, 10 | 400 |
| text-embedding-3-small | 2,000 | 50, 30, 10 | 400 |
| Optional Claude: claude-haiku-5-5, claude-sonnet-5-5 | 315, 500 (Sweden Central only) | 30, 20, 10 and 50, 30, 10 | 240, 400 |

Other scarce items per lab: one Container App with 0.5 vCPU (Container Apps cores quota, 4 vCPU for 8 labs), no
virtual machines and no Fabric capacity. The gateway the participant creates in challenge 1 is their own resource.

How quota is checked: `deploy-lab.ps1` makes one `Invoke-MhhDeploymentWithRegionFallback` call for all preferred
regions, with fixed capacity tiers as variations: every model at its first tier, then all at the second, then all at the
third. Labs deploy in parallel, so the script does not size them from the live free quota, which is out of date by the
time it is used. For each region it checks the model catalog and quota with `Get-MhhFoundryModelCapacity` and offers
only the tiers that currently fit; a region that does not offer every model, or cannot fit the last tier, is skipped.
If a deployment fails on capacity or quota, the helper tries the next tier, then the next region. The template takes
its region from the resource group, so a fallback really moves the lab. If no region fits, the deployment stops:
request quota or add a region.

Claude is deployed after the lab, in the lab's region, at the largest tier that `Get-MhhFoundryModelCapacity` says
fits. It is skipped with a warning when it is not offered there, its quota is too small, or the subscription cannot
buy it (internal subscriptions fail with `UnsupportedForInternalSubscription`); the lab never fails because of Claude.

The stable deployment name `lab` makes reruns safe: a lab that deployed is returned as is, and a failed or interrupted
run is retried in place first. A Claude deployment that already succeeded is kept as it is. A resource group that has
resources but no `lab` deployment (for example a lab created by an older version of this script) is not touched; the
run stops instead.

Scale: designed for 8 labs per subscription (`labsPerSubscription`), which uses about 40% of the default quota of
each required model at the first tier; not load-tested beyond a single lab per subscription. The 1K TPM tiny deployment
never grows, because challenge 3 needs it to throttle.

## Cost

`estimatedDailyCostsUsd` is **3**, mostly fixed:

| Item | Estimate per lab per day |
|---|---|
| Container App, 0.5 vCPU and 1 GiB, always on | about $1.30 (less with the monthly free grant) |
| Log Analytics and Application Insights ingestion | under $0.20 |
| Model tokens for all seven challenges | under $1: our full test run used well under 200,000 tokens, mostly gpt-5-mini |
| AI Gateway requests | The retail price list shows the meter `10k AI Gateway Requests` at $0 in Sweden Central at the time of writing. Check [AI Gateway pricing](https://ai.gateway.azure.com/docs) before an event |

## Deployment notes

| Concern | How the scripts handle it |
|---|---|
| Unique global names | `suffix` is a stable hash of the **subscription and** the participant, so a lab user who gets labs in two subscriptions never collides |
| Foundry deployments in parallel | One at a time (`@batchSize(1)`) |
| Model quota | Fixed capacity tiers, checked per region before deploying; see [Capacity and scale](#capacity-and-scale) |
| Claude needs Marketplace | A separate deployment that is allowed to fail, after the main one |
| Policies that turn off public network access (MCAPS) | Resources are tagged `SecurityControl: Ignore` |
| The Caldova Ops code source | `MH_AIGW_SOURCE_BASE_URL` points the container at a fork branch while testing. The default is `microsoft/MicroHack` `main` |
| Telemetry role on the managed Data Collection Rule | `deploy-lab.ps1` waits for the rule (up to 5 minutes) and grants the participant Owner on it |
| Re-runs | A lab that deployed is returned as is (deployment name `lab`): same names, same role assignments, same credentials |

## Run it yourself

[`../dev/run-local.ps1`](../dev/run-local.ps1) stands in for the platform: it defines simplified versions of the
platform helpers, runs the shared hook, pre-creates the resource group and passes your object ID.

```powershell
# Requires PowerShell 7, Az PowerShell (Connect-AzAccount to the subscription) and Bicep on PATH.
cd 03-Azure/01-04-AI/16_AI_Gateway
./dev/run-local.ps1 -ResourceGroupName rg-aigw-test -PreferredLocation swedencentral
```

Deployment takes about 10 minutes. Delete the resource group when you are done. The Application Insights managed
resource group (`ai_appi-..._managed`) is removed with it.

### When a region has no Container Apps capacity

The lab needs a new Container Apps environment. When a region is out of capacity for those,
every attempt there fails with `ManagedEnvironmentCapacityHeavyUsageError`, and smaller model
tiers cannot fix that: the platform helper still tries each tier in that region (deleting and
recreating the resource group each time) before it moves on, which can add an hour or more.
If the deployment log shows this error, remove that region from **Preferred Locations** for the
event and redeploy. Wait about 15 minutes before redeploying a failed lab so that its deleted
Foundry account name is released.

Sweden Central stays first because it is the only region that offers the optional Claude models.
