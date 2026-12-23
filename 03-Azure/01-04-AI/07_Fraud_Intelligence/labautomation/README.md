# Lab automation

| File | Purpose |
|---|---|
| `lab-defaults.json` | Platform-facing configuration |
| `shared-deploy-lab.ps1` | Resource-provider registration, once per subscription |
| `deploy-lab.ps1` | Per-participant deployment |
| `main.bicep` | Fraud Intelligence infrastructure |

For the platform contract and helper cmdlets, see the [MicroHack template documentation](https://github.com/microsoft/MicroHack/blob/main/99-MicroHack-Template/labautomation/README.md).

## Capacity and scale

Per lab, `main.bicep` deploys:

| Item | Per lab | At 5 labs per subscription |
|---|---|---|
| `gpt-5.6-luna` (GlobalStandard) | 150K TPM, at least 50K | 750K TPM |
| `text-embedding-3-large` (GlobalStandard) | 100K TPM, at least 30K | 500K TPM |
| Container Apps | 1 environment, 1 app with 0.5 vCPU and 1 GiB (consumption) | 5 environments, 2.5 vCPU |
| Cosmos DB | 1 serverless account | 5 serverless accounts |

No VMs and no Fabric capacity are used.

`deploy-lab.ps1` makes one `Invoke-MhhDeploymentWithRegionFallback` call for all preferred
regions, with fixed capacity tiers as variations: 150K/100K TPM, then 100K/60K, then 50K/30K
(chat/embedding). For each region it checks the model catalog and quota with
`Get-MhhFoundryModelCapacity` and offers only the tiers that currently fit; a region that
cannot fit the last tier is skipped. If a deployment fails on capacity or quota, the helper
tries the next tier, then the next region. The template takes its region from the resource
group, so a fallback really moves the lab.

The stable deployment name `lab` makes reruns safe: a lab that deployed is returned as is,
and a failed or interrupted run is retried in place first. A resource group that has
resources but no `lab` deployment (for example a lab created by an older version of this
script) is not touched; the run stops instead.

### When a region has no Container Apps capacity

The lab needs a new Container Apps environment. When a region is out of capacity for those,
every attempt there fails with `ManagedEnvironmentCapacityHeavyUsageError`, and smaller model
tiers cannot fix that: the platform helper still tries each tier in that region (deleting and
recreating the resource group each time) before it moves on, which can add an hour or more.
If the deployment log shows this error, remove that region from **Preferred Locations** for the
event and redeploy. Wait about 15 minutes before redeploying a failed lab so that its deleted
Foundry account name is released.

Sweden Central is listed last for this reason.

The lab is designed for `labsPerSubscription` = 5. It has not been load-tested beyond that.
