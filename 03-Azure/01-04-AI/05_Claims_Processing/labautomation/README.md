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

`deploy-lab.ps1` checks every region in `preferredLocation` (swedencentral,
francecentral, germanywestcentral) for the `gpt-5.4` and `mistral-document-ai-2512`
models as GlobalStandard, their free quota and the Azure AI Search Basic quota. It
skips a region that fails with a warning, then deploys through
`Invoke-MhhDeploymentWithRegionFallback`, one region at a time, until one succeeds.
The `DeploymentLocation` credential shows the region the lab landed in.

## Capacity and scale

| Resource | Per lab | Per subscription at `labsPerSubscription` = 4 |
| --- | --- | --- |
| `gpt-5.4` GlobalStandard | up to 200K TPM (minimum 50K) | up to 800K TPM |
| `mistral-document-ai-2512` GlobalStandard | up to 8 capacity units (minimum 2) | up to 32 units |
| Azure AI Search Basic | 1 service | 4 services (default limit is 12 per region) |
| Storage account (Standard LRS) | 1 | 4 |
| VMs, Fabric | none | none |

Each model gets `min(target, floor(free quota / labs left))` in the chosen region.
"Labs left" is this lab plus the labs of the subscription that have not deployed that
model in the region yet, so early labs do not take every free unit. A rerun adds its
own deployments back and never shrinks them. When a region has less than the minimum
for either model, or no free Search Basic quota, the script skips it with a warning
and tries the next preferred region. When no region fits, it stops with a clear
error: lower `labsPerSubscription` or request more quota.

Designed for 4 labs per subscription; not load-tested beyond that.