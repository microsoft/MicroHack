# Lab Automation — Air-Gapped Agentic AI: Orchestrating Local SLMs and IoT on Edge Kubernetes

This folder integrates the MicroHack with the automated lab provisioning platform.

## Files

- [`lab-defaults.json`](lab-defaults.json): Declares `resourcegroup-with-subscriptionowner` scope (required so participants can onboard Azure Arc connected clusters and create custom locations/role assignments), packing 4 labs per subscription (64 vCPUs total, see [Capacity and scale](#capacity-and-scale)). `preferredLocation` is `swedencentral, uksouth, germanywestcentral, westeurope`: every region offers all five edge host sizes, Azure Bastion, NAT Gateway, Key Vault and HNS storage.
- [`shared-deploy-lab.ps1`](shared-deploy-lab.ps1): Runs once per subscription prior to participant fan-out to register `Microsoft.Kubernetes`, `Microsoft.IoTOperations`, `Microsoft.ExtendedLocation`, `Microsoft.DeviceRegistry`, and related resource providers. Participants resolve the `Microsoft.ExtendedLocation` service principal object ID themselves with `az ad sp show` as their user in Challenge 01, because lab automation has no Microsoft Graph access.
- [`deploy-lab.ps1`](deploy-lab.ps1): Runs once per participant to deploy [`../resources/infra/main.bicep`](../resources/infra/main.bicep) with region and VM size fallback (16 vCPU Ubuntu 24.04 VM with K3s, Helm, `kubectl`, `tmux`, and Azure CLI extensions pre-installed via `cloud-init-k3s.yaml`). It also picks the Arc and Azure IoT Operations control-plane region, see [Arc control-plane region](#arc-control-plane-region).

## Arc control-plane region

The participant creates the Arc connected cluster, Device Registry and Azure IoT Operations resources in one region, which must be a [region that Azure IoT Operations supports](https://learn.microsoft.com/azure/iot-operations/overview-support#supported-regions). Some subscriptions are refused new resources in a region with `RequestDisallowedByAzure`. This happened for `westeurope` in a live run in December 2026, and `northeurope` worked.

`deploy-lab.ps1` checks `westeurope`, `northeurope` and `germanywestcentral` in that order:

1. It skips a region that `Microsoft.Kubernetes/connectedClusters` or `Microsoft.IoTOperations/instances` does not list.
2. It runs a read-only preflight validation (`Test-AzResourceGroupDeployment`) of a connected cluster in the lab resource group. Nothing is created. A region that fails with `RequestDisallowedByAzure`, `RequestDisallowedByPolicy` or `LocationNotAvailableForResourceType` is skipped. Other validation messages do not block a region, and if the check cannot run, the region is used anyway.
3. On a rerun, the region of a connected cluster that already exists in the resource group is kept. Without one, the region recorded by the `lab` deployment is kept.

The chosen region goes to the `ArcControlPlaneLocation` credential and to the `ArcControlPlaneLocation` tag on the edge host VM, where `~/edge-env.sh` reads it from the Instance Metadata Service. The VM also carries an `ArcClusterName` tag. If the region is still refused when the participant connects, Challenge 01 explains how to switch to the next region.

## Capacity and scale

**Per lab footprint**

| Item | Amount |
|---|---|
| Edge host VM | 1 VM, 16 vCPUs and 64 GiB RAM, in one of these sizes: `Standard_D16s_v5` (DSv5 family), `Standard_D16as_v5` (DASv5), `Standard_D16ds_v5` (DDSv5), `Standard_D16s_v4` (DSv4), `Standard_D16as_v4` (DASv4). The size with the most free quota is tried first. |
| Disks | 3 Premium SSD disks of 256 GiB (OS, model cache, IoT data) |
| Networking | 1 Azure Bastion (Standard), 1 NAT Gateway, 2 Standard public IPs |
| Other | 1 Storage account (HNS), 1 Key Vault, 1 user-assigned managed identity |
| AI models | None in Azure. The SLMs run on the VM CPU with Foundry Local, so there is no model TPM quota. |

The participant creates the Azure Arc, Device Registry and Azure IoT Operations resources in the region of the `ArcControlPlaneLocation` credential (usually `westeurope`). They are control-plane metadata and use no VM quota.

**Per subscription** at `labsPerSubscription: 4`: 64 vCPUs in one region (16 per lab, in whichever family each lab got), 12 Premium SSD disks, 4 Bastions, 4 NAT Gateways and 8 public IPs. The default regional quota of 100 vCPUs fits this.

**Tested maximum:** designed for 4 labs per subscription. The full lab was validated live with one lab; it is not load-tested beyond that. The size selection and the stable `lab` deployment name were tested live with MicrohackJobRunner 1.25.0 in December 2026: the first region offered no usable size and was skipped, the lab deployed in `swedencentral` as `Standard_D16s_v5` in 12 minutes, and a rerun returned at once without changing the VM.

**When quota or capacity runs out**

1. `deploy-lab.ps1` makes one `Invoke-MhhDeploymentWithRegionFallback` call with the deployment name `lab`. For each preferred region, `Get-MhhVmSizes` returns the edge host sizes that the region offers to the subscription without restrictions and that fit the free vCPU quota (size family and regional total), most headroom first. A region with no usable size is skipped with a warning.
2. The helper deploys the first size, tries the next size in the same region on capacity or quota errors, and then moves to the next region. The template takes its region from the resource group.
3. A rerun of a lab that deployed returns the saved outputs and changes nothing (`[fallback] SKIP 'lab' already succeeded`). A failed or interrupted run is retried in place first, with the size it recorded.
4. The resource group must hold only this lab. A group that has resources but no `lab` deployment, for example a lab deployed by an older version of this script, stops the run with `DeploymentStateUnknown`; delete the group and run again.
