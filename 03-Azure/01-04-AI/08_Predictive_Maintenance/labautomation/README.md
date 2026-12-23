# Lab automation

## Folder layout

```text
labautomation/
|-- data/                   # Canonical seed JSON and kb-wiki markdown; included in the lab package
|-- lab-defaults.json        # Platform-facing configuration
|-- deploy-lab.ps1           # Per-participant deployment hook + data seeding
|-- shared-deploy-lab.ps1    # Resource-provider registration (once per subscription)
|-- main.bicep               # Predictive Maintenance infrastructure
`-- get-keys.sh              # Participant-run script: resolves resource names/keys into a repo-root .env
```

The generated `.env` uses `AZURE_AI_PROJECT_ENDPOINT` for the Foundry project endpoint
across the agents and workflow.

## What `main.bicep` provisions

- Storage account with a `machine-wiki` blob container (knowledge base articles).
- Cosmos DB account (serverless) with the `FactoryOpsDB` database and its 13 containers (10 seeded with data, 3 empty for the challenge 4 agents)
  (partition keys and the 30-day TTL on `Telemetry` match the source hack's seeding script).
- Azure AI Search, Microsoft Foundry account/project with the `gpt-5.4-mini`, `gpt-5.4`, and
  `text-embedding-3-large` model deployments, and the AI Search/App Insights connections.
- API Management (`Machine API` and `Maintenance API`), including the inline XML policies that
  query Cosmos DB directly via APIM's managed identity — fully declarative, no post-deployment
  script needed for these two APIs.
- Container Registry and a Container Apps managed environment, for participants who choose the
  optional stretch goal in Challenge 5 (deploying the Aspire app as a container). No container app
  is pre-created; participants build and deploy their own image.
- Role assignments granting the participant (`userObjectId`) the data-plane access they need
  (Cosmos DB Data Contributor, Storage Blob Data Contributor, Foundry "Azure AI User") in addition
  to the subscription/resource-group Owner access the Hackbox platform already grants.

## Data seeding

Cosmos DB documents and the knowledge-base markdown files are **not** part of `main.bicep` — they
are actual data content, not infrastructure, so they can't be expressed declaratively. Instead,
`deploy-lab.ps1` seeds them automatically right after the Bicep deployment succeeds, using only
PowerShell and the `az` CLI (no bash, no Python):

- Cosmos DB documents: read from [data/](./data/) inside this folder and inserted via signed Cosmos DB
  REST calls (HMAC-SHA256 over the account's primary key — the same authentication scheme the
  Cosmos SDKs use internally, reimplemented here in plain PowerShell).
- Knowledge base articles: uploaded from [data/kb-wiki/](./data/kb-wiki/) to the `machine-wiki` blob container
  via `az storage blob upload-batch`.

Blob uploads disable CLI progress reporting because its stderr output is otherwise interpreted
as child-job errors by Hack Console. Actual errors remain visible and nonzero exit codes fail the script.

Upload the entire contents of `labautomation/`, including its `data/` subfolder, to Hack Console.
These are the only copies of the seed assets; no sibling folder or runtime download is required.
The deployment script checks that all required JSON files and the wiki folder are present before
provisioning. Missing assets, document upsert failures, and blob upload failures terminate the script
instead of reporting a successfully seeded lab.

This means participants never need to run a manual seeding step — by the time they receive their
Hackbox credentials, the data is already loaded. `walkthrough/challenge-01/solution-01.md`
documents a manual fallback re-seed command in case this automatic step needs to be repeated.

## Capacity and scale

Per lab, `main.bicep` deploys:

| Item | Per lab | At 5 labs per subscription |
|---|---|---|
| `gpt-5.4-mini` (GlobalStandard) | 50K TPM, at least 20K | 250K TPM |
| `gpt-5.4` (GlobalStandard) | 50K TPM, at least 20K | 250K TPM |
| `text-embedding-3-large` (Standard, regional) | 10K TPM | 50K TPM |
| Azure AI Search | 1 Basic service | 5 Basic services |
| API Management | 1 BasicV2 unit | 5 BasicV2 instances |
| Cosmos DB, Container Registry, Container Apps environment | Serverless / Basic / no apps | No vCPU quota used |

No VMs and no Fabric capacity are used.

`deploy-lab.ps1` makes one `Invoke-MhhDeploymentWithRegionFallback` call for all preferred
regions, with fixed capacity tiers as variations: 50K, then 30K, then 20K TPM for each GPT
model (the embedding model stays at 10K). For each region it checks the model catalog and
quota with `Get-MhhFoundryModelCapacity`, and whether new Azure AI Search Basic services
can be created there (the Search offerings API), and offers only the tiers that currently
fit; a region that cannot fit the last tier, or cannot create Search, is skipped. If a deployment fails on capacity or quota,
the helper tries the next tier, then the next region. The template takes its region from the
resource group, so a fallback really moves the lab.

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

For the complete platform contract and helper cmdlet reference, see the [upstream MicroHack template documentation](https://github.com/microsoft/MicroHack/blob/main/99-MicroHack-Template/labautomation/README.md).
