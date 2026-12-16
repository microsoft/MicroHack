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

Before deploying, `deploy-lab.ps1` reads the model quota of each preferred region
(the CognitiveServices `usages` API). It sizes each model as
`min(desired, floor(free / labs still to deploy))`. If a region cannot give a model its
minimum, the script skips that region and tries the next one. Capacity, quota and
unsupported-region errors during the deployment also move to the next region. A rerun keeps
the capacity a lab already has.

The lab is designed for `labsPerSubscription` = 5. It has not been load-tested beyond that.
