---
title: Lab Automation
description: Deployment entry points for the ClaimSight Claims MicroHack
---

## Files

* `deploy-lab.ps1` provisions the lab resources and returns Hackbox credentials.
* `get-keys.sh` creates a participant's repository-root `.env` from the deployed lab.
* `lab-defaults.json` declares the MicroHack deployment defaults.
* `azuredeploy.json` defines the Azure resources provisioned for each lab.

## Infrastructure

The ARM template is stored in [`azuredeploy.json`](./azuredeploy.json) alongside the
other platform-controlled deployment assets.

## Region fallback

`deploy-lab.ps1` makes one `Invoke-MhhDeploymentWithRegionFallback` call for every region
in `preferredLocation` (swedencentral, francecentral, germanywestcentral). A region that
cannot host the `gpt-5.4` and `mistral-document-ai-2512` models as GlobalStandard, or a
new Azure AI Search Basic service, is skipped with a warning. The template takes its region
from the resource group, so a fallback really moves the lab. The `DeploymentLocation`
credential shows the region the lab landed in.

## Capacity and scale

| Resource | Per lab | Per subscription at `labsPerSubscription` = 4 |
| --- | --- | --- |
| `gpt-5.4` GlobalStandard | 200K TPM, at least 50K | 800K TPM |
| `mistral-document-ai-2512` GlobalStandard | 8 capacity units, at least 2 | 32 units |
| Azure AI Search Basic | 1 service | 4 services (default limit is 12 per region) |
| Storage account (Standard LRS) | 1 | 4 |
| VMs, Fabric | none | none |

The helper gets fixed capacity tiers as variations: 200K TPM and 8 units, then 100K and 4,
then 50K and 2 (`gpt-5.4` and `mistral-document-ai-2512`). For each region it checks the
model catalog and quota with `Get-MhhFoundryModelCapacity`, whether new Azure AI Search
Basic services can be created there (the Search offerings API) and the Search Basic quota,
and offers only the tiers that currently fit; a region that cannot fit the last tier, or
cannot create Search, is skipped. If a deployment fails on capacity or quota, the helper
tries the next tier, then the next region.

The stable deployment name `lab` makes reruns safe: a lab that deployed is returned as is,
and a failed or interrupted run is retried in place first. A resource group that has
resources but no `lab` deployment (for example a lab created by an older version of this
script) is not touched; the run stops instead.

Designed for 4 labs per subscription; not load-tested beyond that.