# Lab Automation — Air-Gapped Agentic AI: Orchestrating Local SLMs and IoT on Edge Kubernetes

This folder integrates the MicroHack with the automated lab provisioning platform.

## Files

- [`lab-defaults.json`](lab-defaults.json): Declares `resourcegroup-with-subscriptionowner` scope (required so participants can onboard Azure Arc connected clusters and create custom locations/role assignments), packing 4 labs per subscription (64 vCPUs total, see [Capacity and scale](#capacity-and-scale)). `preferredLocation` is `swedencentral, uksouth, germanywestcentral, westeurope`: every region offers all five edge host sizes, Azure Bastion, NAT Gateway, Key Vault and HNS storage.
- [`shared-deploy-lab.ps1`](shared-deploy-lab.ps1): Runs once per subscription prior to participant fan-out to register `Microsoft.Kubernetes`, `Microsoft.IoTOperations`, `Microsoft.Foundry`, `Microsoft.CertManagement`, and related resource providers.
- [`deploy-lab.ps1`](deploy-lab.ps1): Runs once per participant to pick an edge host size per region and deploy [`../resources/infra/main.bicep`](../resources/infra/main.bicep) with region fallback (16 vCPU Ubuntu 24.04 VM with K3s, Helm, `kubectl`, and Azure CLI extensions pre-installed via `cloud-init-k3s.yaml`).

## Capacity and scale

**Per lab footprint**

| Item | Amount |
|---|---|
| Edge host VM | 1 VM, 16 vCPUs and 64 GiB RAM. The first size that is available is used, in this order: `Standard_D16s_v5` (DSv5 family), `Standard_D16as_v5` (DASv5), `Standard_D16ds_v5` (DDSv5), `Standard_D16s_v4` (DSv4), `Standard_D16as_v4` (DASv4). |
| Disks | 3 Premium SSD disks of 256 GiB (OS, model cache, IoT data) |
| Networking | 1 Azure Bastion (Standard), 1 NAT Gateway, 2 Standard public IPs |
| Other | 1 Storage account (HNS), 1 Key Vault, 1 user-assigned managed identity |
| AI models | None in Azure. The SLMs run on the VM CPU with Foundry Local, so there is no model TPM quota. |

The participant creates the Azure Arc, Device Registry and Azure IoT Operations resources in `westeurope` (the `ArcControlPlaneLocation` credential). They are control-plane metadata and use no VM quota.

**Per subscription** at `labsPerSubscription: 4`: 64 vCPUs in one region (16 per lab, in whichever family each lab got), 12 Premium SSD disks, 4 Bastions, 4 NAT Gateways and 8 public IPs. The default regional quota of 100 vCPUs fits this.

**Tested maximum:** designed for 4 labs per subscription. The full lab was validated live with one lab; it is not load-tested beyond that.

**When quota or capacity runs out**

1. Before deploying, `deploy-lab.ps1` reads `Get-AzComputeResourceSku` and `Get-AzVMUsage` for every preferred region. A size is skipped when the region does not offer it, when it is restricted for the subscription, or when its vCPU family or the regional total has fewer than 16 free vCPUs. A region with no usable size is skipped with a warning.
2. `Invoke-MhhDeploymentWithRegionFallback` deploys with the first usable size of each region and moves to the next region on capacity, quota or unsupported errors.
3. If every region fails, the script tries again with the next usable size of each region, until no sizes are left.
4. A rerun keeps the size of an edge host that already exists.
