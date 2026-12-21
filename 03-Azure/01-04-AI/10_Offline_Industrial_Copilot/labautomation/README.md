# Lab automation

Deploys the per-participant resources for the **Offline Industrial Copilot** MicroHack.

## What it deploys

| Resource | Why |
|----------|-----|
| Azure Machine Learning workspace (with storage account, key vault, Log Analytics and Application Insights) | Challenge 5, full path: train the fault classifier in the cloud |
| Windows 11 Pro VM with Python 3.12, a public IP and RDP (optional) | For participants who do not bring a laptop that can run Foundry Local |

Foundry Local itself is **not** installed by the automation. Installing it is part of challenge 1.

## Files

| File | Purpose |
|------|---------|
| `deploy-lab.ps1` | Platform entry point, one run per participant |
| `shared-deploy-lab.ps1` | Registers resource providers and the public IP feature once per subscription |
| `main.bicep` | The resources above |
| `lab-defaults.json` | Platform configuration |

## Decisions

- **`deploymentType: resourcegroup`**: the platform creates the resource group and the participant is its owner. Nothing in the lab needs subscription-level rights.
- **`preferredLocation: swedencentral, westeurope, norwayeast`**: regions with Azure Machine Learning and all five VM sizes listed under [Capacity and scale](#capacity-and-scale). `deploy-lab.ps1` skips a region without a usable size, and falls back to the next size and then the next region if a deployment fails.
- **`labsPerSubscription: 4`**: each lab uses one 8-vCPU VM, so four labs use 32 vCPUs (DSv5 family by default).
- **`estimatedDailyCostsUsd: 8`**: about 6 USD for the VM (8 hours), plus the disk, the public IP and a small Azure Machine Learning compute for challenge 5. The workspace itself costs nothing while idle.
- **VM is Windows, not Linux**: the Foundry Local command-line tool is supported on Windows and macOS. The VM runs the models on its CPU, so answers are slower than on a laptop with a GPU or NPU. For faster answers, put GPU sizes in `$vmSizeCandidates` in `deploy-lab.ps1`.
- **The extension installs the Visual C++ runtime** next to Python. Foundry Local cannot start without it on a fresh Windows image.
- **Set `$deployVm = $false`** in `deploy-lab.ps1` if every participant brings a suitable laptop.
- **`shared-deploy-lab.ps1` registers `Microsoft.Network/AllowBringYourOwnPublicIpAddress`**, like other labs on the platform that give a VM a public IP. Without it some subscriptions refuse every public IP with `SubscriptionNotRegisteredForFeature`, and the platform stops the lab without trying another region. The `SecurityControl: Ignore` tag does not help here: this is a subscription feature, not a policy. The script also registers `Microsoft.Network` again, because the feature only takes effect after that.
- **The VM password comes from `New-MhhStablePassword -Purpose 'vm-admin'`**: the same value on every run. A redeploy keeps the first password on an existing VM, so a new random password would put a password on the dashboard that does not work.

## Capacity and scale

**Per lab footprint**

| Item | Amount |
|---|---|
| Windows 11 VM (optional, `$deployVm`) | 1 VM, 8 vCPUs and 32 GiB RAM, in one of these sizes: `Standard_D8s_v5` (DSv5 family), `Standard_D8as_v5` (DASv5), `Standard_D8ds_v5` (DDSv5), `Standard_D8s_v4` (DSv4), `Standard_D8as_v4` (DASv4). The size with the most free quota is tried first. One 128 GiB Premium SSD and one Standard public IP. |
| Azure Machine Learning | 1 workspace with a storage account, key vault, Log Analytics and Application Insights. In challenge 5 the participant creates one `Standard_DS3_v2` compute instance (4 vCPUs, DSv2 family). |
| AI models | None in Azure. The models run on the CPU with Foundry Local, so there is no model TPM quota. |

**Per subscription** at `labsPerSubscription: 4`: 32 VM vCPUs in one region (8 per lab, in whichever family each lab got), plus 16 DSv2 vCPUs while the challenge 5 compute instances run, 4 public IPs and 4 Azure Machine Learning workspaces. The default regional quota of 100 vCPUs fits this.

**Tested maximum:** designed for 4 labs per subscription. Tested with one lab (see below); not load-tested beyond that.

**When quota or capacity runs out**

1. `deploy-lab.ps1` makes one `Invoke-MhhDeploymentWithRegionFallback` call with the deployment name `lab`. With a VM, `Get-MhhVmSizes` returns for each preferred region the sizes that the region offers to the subscription without restrictions and that fit the free vCPU quota (size family and regional total), most headroom first. A region with no usable size is skipped with a warning. Without a VM there is no size check.
2. The helper deploys the first size, tries the next size in the same region on capacity or quota errors, and then moves to the next region. The template takes its region from the resource group.
3. A rerun of a lab that deployed returns the saved outputs and changes nothing (`[fallback] SKIP 'lab' already succeeded`). A failed or interrupted run is retried in place first, with the VM size it recorded.
4. The resource group must hold only this lab. A group that has resources but no `lab` deployment, for example a lab deployed by an older version of this script, stops the run with `DeploymentStateUnknown`; delete the group and run again. Changing `$deployVm` does not change a lab that already deployed.
5. If the challenge 5 compute instance cannot start for lack of DSv2 quota, the participant can pick another small CPU size in the studio, or use the shortcut ONNX file.

## Credentials returned to the participant

Resource group, Azure Machine Learning workspace, region, and (with a VM) the VM address, user name and password. The password stays the same on every run of the script.

## Assumptions and checks

- `Invoke-MhhDeploymentWithRegionFallback`, `Get-MhhStableHash` and `New-MhhStablePassword` are platform helpers. Both scripts were tested **unchanged** with the helper module from the platform's local-testing image (`ghcr.io/qxsch/adminpwsh`): `shared-deploy-lab.ps1` registered the public IP feature on a subscription that refused public IPs (1.4 minutes), then `deploy-lab.ps1` provisioned the lab in `swedencentral` on the first attempt in 6.3 minutes, with the VM address, user and password on the dashboard. After provisioning the VM had Python 3.12.8 and the Visual C++ runtime.
- On that VM, signed in as `labadmin`, Foundry Local 0.12.1, the models and the lab code for challenges 1 to 6 were run, including the offline run with the internet blocked (see the coach notes in the walkthrough), and so was the Azure Machine Learning workspace (a compute instance and the challenge 5 notebook, accuracy 0.94).
- **Azure Machine Learning workspaces are soft-deleted** when their resource group is deleted, and the workspace name is the same for a participant on every run. If the platform wipes and recreates the resource group (a retry or a region fallback), the new deployment can meet the soft-deleted name. The platform purges it and treats this as a same-region retry; the older helper in the testing image treats it as fatal. When you test locally with that image, use a new participant ID or wait for the purge.
- Not verified: a participant signing in over Remote Desktop, and the platform's current helper (only the version in the testing image). The VM size selection with `Get-MhhVmSizes` and the stable `lab` deployment name were tested live with MicrohackJobRunner 1.25.0 in December 2026: the first region offered no usable size and was skipped, the lab deployed in `swedencentral` as `Standard_D8s_v5` in 7 minutes, and a rerun returned at once without changing the VM.
- The VM is open for Remote Desktop from the internet and carries the `SecurityControl: Ignore` tag, like other labs on the platform. Do not use it for anything except this lab.
