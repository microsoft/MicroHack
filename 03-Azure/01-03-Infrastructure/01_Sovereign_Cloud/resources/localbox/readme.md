# LocalBox post-provisioning preparation

Run [prepare-localbox.ps1](../prepare-localbox.ps1) **inside LocalBox-Client**, after Jumpstart has finished deploying the nested Azure Local cluster. Hosted Console events now [invoke it automatically](../hosted-events/readme.md#complete-localbox-preparation), with AKS and the reference VM enabled, then run infrastructure health checks. The instructions below are for manual/BYOS delivery and deliberate recovery; do not run preparation concurrently with the hosted job. The script does not deploy a new LocalBox or replace the existing Azure AKS/K3s labs.

## Preparation time

In a test run reported on **25 October 2026**, PowerShell history recorded
**4 hours 24 minutes 26 seconds** for `./prepare-localbox.ps1`, including the
default reference VM. This is the observed duration of the whole preparation
command, not an image-download or reference-VM-only measurement, and not a
guaranteed runtime.

<a href="./img/preparation-duration-test4.png"><img src="./img/preparation-duration-test4.png" alt="PowerShell history showing prepare-localbox.ps1 completed in 4:24:26.111, with the reference VM Running, Arc Connected and MDE Pending." width="800" /></a>

Budget this post-provisioning work **in addition to** the initial LocalBox and
nested Azure Local deployment. At preparation completion, the reference VM was
**Running**, **Arc Connected**, and **MDE Pending**; health checks and Defender/
Update Manager readiness still had to be verified separately. Start provisioning
at least **24 hours before the event**, complete preparation the day before, and
verify readiness rather than treating the elapsed time as a guarantee.

## Prerequisites

- Elevated PowerShell 7 on `LocalBox-Client` and an installed Azure CLI. Preparation automatically installs missing `stack-hci-vm`, `customlocation` and `aksarc` extensions, including during `-WhatIf`, verifies their versions and leaves existing versions unchanged. Internet access to the extension downloads is required; installation failure stops preparation before infrastructure changes. Record the versions printed by the script for your event.
- Extensions are installed in your persistent CLI extension directory (`AZURE_EXTENSION_DIR`, if set), not the temporary authentication profile. The script does not install or upgrade the Azure CLI itself. Health checks additionally require Pester 5.7.1 or later within major version 5; an installed Pester 6 is not a substitute for the runner's supported version.
- Healthy Azure Local nodes, storage, Arc Resource Bridge, `jumpstart` custom location and `hybridaksextension`.
- The Client VM's system-assigned managed identity and its existing LocalBox resource-group permissions. It needs `Microsoft.Authorization/roleAssignments/read` at the AKS connected-cluster scope and, if the group lacks the proxy role, `Microsoft.Authorization/roleAssignments/write` there. Contributor alone cannot create role assignments. An authorized access administrator must arrange this permission or preassign the group role before preparation; the script never elevates its own identity. It uses a temporary isolated CLI login and restores the caller's profile. No subscription-wide or Graph permissions are added.
- An existing Entra AKS admin-group object ID. Hosted events use **Lab Group ObjectId** from the Console's **Credentials** tab, published by [shared automation](../hosted-events/readme.md#console-group-dependency). Group membership is not validated through Graph by this script.
- `Microsoft.KubernetesRuntime` registered, and its tenant-specific service-principal **object ID** available for MetalLB. Updated Console setup stores this nonsecret ID in the shared resource group's `microhack-k8s-runtime-object-id` tag. Manual organizers supply `-KubernetesRuntimeObjectId`; see [MetalLB preparation](#metallb-preparation) below. The Client managed identity needs write access to cluster extensions and KubernetesRuntime load balancers at the AKS connected-cluster scope; do not grant participants those permissions for installation.
- The installed Jumpstart configuration referenced by `$env:LocalBoxConfigFile` (or `-ConfigPath`), containing `SDNDomainFQDN` and `SDNAdminPassword`. Preparation constructs the nested administrator credential locally without printing it. Supply `-NodeCredential` to override it if the nested password/account has changed. Azure managed identity cannot authenticate Windows PowerShell Direct inside nested nodes.
- `Microsoft.EdgeMarketplace` registered by the subscription owner. The Client managed identity needs read access to the cluster's Edge Marketplace offers for image-version discovery. The Marketplace image workflow also requires the Azure Connected Machine Resource Manager role for the `Microsoft.AzureStackHCI` resource-provider identity on the image resource group; ask the deployment owner to verify this prerequisite. No automatic privilege escalation is attempted.
- The standard greenfield LocalBox network configuration. For customized networks, review DHCP exclusions/static reservations for both node/VM pools **and the AKS service VIP range** before preparation.
- Sufficient backing `V:` capacity and event budget. Dynamic disks do not add physical backing capacity.

For the standard Jumpstart configuration, the nested-node administrator is `jumpstart\Administrator`. The Client VM's `arcdemo` account is not the nested-node administrator. Use the nested domain's credentials (adjust the domain if customized), not a password reset solely on the Client VM.

LocalBox administrator credentials are not published to participants. If the Client password is unknown, an authorized event lead/coach can reset the Client's `arcdemo` account through the Azure portal, connect via Bastion and open elevated PowerShell 7. A Client-only reset leaves the nested password unchanged; the installed Jumpstart configuration retains the value that preparation uses. Do not open, print, screenshot or share the configuration to obtain the password. Restricted Console retrieval remains optional future work, not a prerequisite for this local workflow; see [LocalBox credentials](../hosted-events/readme.md#localbox-credentials).

## Download and run

Download files, inspect them, then execute. Do not pipe downloaded content into `Invoke-Expression`. The main URL works after publication; use your published branch/ref while validating a change. An immutable commit is preferable for repeatable events.

```powershell
$base = 'https://raw.githubusercontent.com/microsoft/MicroHack/refs/heads/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/resources'
Invoke-WebRequest "$base/prepare-localbox.ps1" -OutFile './prepare-localbox.ps1'
./prepare-localbox.ps1 -WhatIf
./prepare-localbox.ps1
```

If the nested account was rotated, pass a current `PSCredential` through `-NodeCredential`; do not substitute the reset Client password. Missing configuration credentials produce an actionable error instead of exposing their contents or prompting unexpectedly.

The script prompts for the Entra group object ID, or accepts `-AksAdminGroupObjectId`. Subscription, resource group and configuration path default from Jumpstart's machine environment. Explicit scope values must match this Client's deployment. Run only one preparation session at a time.

The reference VM is **enabled by default**; pass `-IncludeReferenceVm:$false` to skip its preparation. Operation confirmation prompts are off under PowerShell's default confirmation preference, including storage changes and recovery of a matching Failed image. Use `-Confirm` to request confirmations, or `-Confirm:$false` if your session has a stricter preference. `-WhatIf` and all configuration/health safety checks remain active. Supply `-AksAdminGroupObjectId` to avoid the group-ID prompt; reference-VM credentials are generated without prompting.

Preparation starts with **storage -> logical networks**. By default it then provisions **AKS, proxy access and MetalLB -> VM image -> reference VM** one after the other, so AKS creation and the Windows VM image import never load the nested cluster at the same time. An overlapped import failed in a live run with a transient `moc-operator galleryimage ... connection reset by peer` error. An existing accepted or running AKS deployment is waited for before the image import starts.

A VM image import that ends as Failed is deleted and imported again within the same run, up to two more times with a growing delay (5 then 10 minutes). Other image errors still stop preparation. Use `-OverlapProvisioning` only to reproduce the earlier behaviour, where a new AKS cluster is submitted asynchronously and provisions while the image imports; `-SequentialProvisioning` is still accepted and is now the default. An image failure does not roll back earlier resources. The final manifest is written only after the requested preparation finishes.

If the Console-owned group is not available yet, `-SkipAks` prepares storage, both networks, the VM image and the reference VM (unless disabled). It does not fabricate a group or grant anyone cluster access. The manifest records this as a partial run, and full health checks fail until preparation is rerun without `-SkipAks` using a valid admin-group ID.

`-WhatIf` installs missing CLI extensions as a deliberate local-tooling exception, then performs authenticated reads and validation. It does not provision Azure resources, assign roles or change Hyper-V or storage. The RBAC step only reports the planned group/cluster assignment, without querying a cluster that may not exist yet; it does not validate role-assignment permissions. It can create and remove a temporary local CLI profile. It does not establish that later resource creation will succeed.

## Prepared resources

| Resource | Default |
| --- | --- |
| Storage | One stable-named 1 TiB dynamic VHDX per node; grow `UserStorage_1` to 1 TiB, never shrink or grow it again on every rerun |
| VM image | `2025-datacenter-azure-edition-smalldisk-01`, matching the walkthrough screenshot; Marketplace Windows Server 2025 Azure Edition smalldisk, explicitly on `UserStorage1` |
| VM network | `localbox-vm-lnet-vlan200`, VLAN 200, `192.168.200.0/24`, pool `.10-.199` for the standard LocalBox configuration |
| AKS network | `localbox-aks-lnet-vlan110`, VLAN 110, `10.10.0.0/24`, nodes `.101-.199` |
| AKS control plane / service reservation | `10.10.0.5`; `.10-.100` reserved for MetalLB service VIPs, separate from nodes `.101-.199` |
| AKS cluster | `localbox-aks`, one control-plane node and three Linux workers; `Standard_A4_v2` defaults, subject to installed-version capacity/CLI validation |
| AKS proxy access | Azure Arc Enabled Kubernetes Cluster User Role for `AksAdminGroupObjectId`, scoped to the connected-cluster resource; matching direct or inherited grants are reused |
| MetalLB | `arcnetworking` Arc extension (`microsoft.arcnetworking`), ARP pool `aks-pool`, addresses from `AKSVIPStartIP` through `AKSVIPEndIP` (standard config: `10.10.0.10-10.10.0.100`) |
| Reference VM | `sov-ref-vm`, Windows Server 2025, 2 vCPU / 4 GiB RAM, shared VM network and `UserStorage1`; enabled by default, opt out with `-IncludeReferenceVm:$false` |
| Output | `C:\LocalBox\sovereign-localbox.json`, nonsecret IDs and expected configuration for health tests |

Topology defaults come from the installed Jumpstart config, except the VM pool bounds and configurable resource names/sizes. Preparation assumes the standard greenfield LocalBox topology and requires no manual address-reservation acknowledgement. It still validates subnet boundaries, gateways, configured infrastructure addresses, and AKS node/control-plane/VIP separation. These checks do not inspect live DHCP leases/exclusions or discover additional static consumers. Review those separately for customized networks; the script does not change routers or DHCP configuration.

## Reruns and failed image imports

Rerun with the same settings after resolving a failure. Storage is checked against its **actual state**, not a completion flag: existing disks are not recreated or reattached, and a sufficiently sized virtual disk is not resized. The partition-extension step (including its confirmation and supported-size query) is skipped once the partition fills the disk, allowing for its alignment/GPT tail. If a previous run grew the virtual disk but stopped before extending the partition, the next run completes only that unfinished step.

Read-only health checks still run, and preparation still waits for active storage jobs before dependent operations. A rerun must not bypass unhealthy or busy storage simply because an earlier run completed.

If the configured Marketplace image exists in **Failed** state, preparation verifies its region, custom location, storage path and image settings, then **deletes that exact image and retries its import**. Use `-Confirm` to request confirmation first. It verifies that deletion has finished before creating the replacement. A matching deletion already in progress is awaited. `-WhatIf` previews recovery without deleting or importing anything. Healthy/in-progress images are reused or awaited; conflicting or incomplete image metadata requires organizer review and is never deleted automatically.

Before a new import or failed-image deletion, the default `-ImageVersion latest` is resolved to the newest version **advertised by this Azure Local cluster's Edge Marketplace catalog**, and that exact version is passed to the import command. An explicit `-ImageVersion` must also be listed there. Catalog lookup failures stop preparation without deleting the failed image or guessing a fallback version. Existing healthy/in-progress images are reused or awaited without a catalog lookup or automatic upgrade.

This avoids a mismatch observed on 21 October 2026: Azure Compute exposed `26100.33650.261013`, but the cluster's Edge Marketplace catalog only advertised versions through `26100.33438.260905` for the same Windows Server 2025 smalldisk SKU. Passing `latest` directly had resolved to the newer, unavailable Edge version and failed with `GenerateTokenFromEdgeMarketplaceServiceFailed` / `NotFound`. The script discovers the available version rather than hard-coding either example.

There is **one import attempt per run**, not an endless retry loop. If the new attempt also fails, its original CLI error is reported and the failed resource remains available for investigation. The SAS-token error does not by itself prove a transient outage; check catalog availability, provider prerequisites and service status before another retry. See [Microsoft's image-management guidance](https://learn.microsoft.com/azure/azure-local/manage/virtual-machine-manage-image#delete-vm-image).

## MetalLB preparation

MetalLB is installed automatically **after AKS is ready**, by this preparation
script, not by participants. The Console global event hook registers the Runtime
provider, supplies the object-ID tag, deploys/reuses LocalBox and invokes this
script inside the Client before running infrastructure health checks. Manual
organizers invoke the script themselves. No Client VM access is granted to attendees.

The script uses ARM APIs for the extension and load-balancer pool, without
adding CLI extensions or querying Microsoft Graph as the Client managed identity.
For manual setup, an authorized organizer can resolve the provider identity from
their own authenticated session after provider registration:

```powershell
az ad sp list --filter "appId eq '087fca6e-4606-4d41-b3f6-5ebdf75b8b4c'" --query '[].id' --output tsv
```

There must be exactly one result. Use that **object ID**, not the application ID
in the filter, as `-KubernetesRuntimeObjectId` when running preparation on the
Client. If the lookup is denied or empty, ask the tenant administrator; do not
grant Graph permissions to the Client identity.

The VIP reservation is checked against the AKS subnet, gateway, control-plane
address and node pool. Do not use `10.10.0.150-10.10.0.160` from older screenshots:
it overlaps the node pool. For customized networks, also review DHCP exclusions and
other static consumers of the service VIPs.

Matching extensions and pools are reused. Conflicting identities, address ranges,
advertisement modes, service selectors, additional pools or differently named
MetalLB extensions stop preparation for organizer review, rather than replacing
shared configuration. Failed operations are reported; no rollback deletes AKS or
an already installed extension. `-SkipAks` also skips MetalLB; `-WhatIf` reports
the planned extension and pool without querying a not-yet-created cluster or
changing Azure resources.

The manifest records `MetalLb` extension/pool IDs and expected configuration.
Rerun preparation to update older manifests before health validation. Control-plane
checks verify provisioned resources; Full checks additionally verify the Kubernetes
address pool/L2 advertisement and system workloads. Neither proves client access
through the load-balancer VIP.

Attendees follow [Challenge 6](../../walkthrough/challenge-06/solution-06.md) to
inspect MetalLB, deploy their own namespace, and use Entra-authenticated
`az connectedk8s proxy` plus `kubectl port-forward`. This lab path does not require
Client VM credentials or static routes. Real-world clients use the MetalLB address
through the site's configured network routing; proxy/port-forward access is not
a load-balancer connectivity test.

Reference: [MetalLB on AKS on Azure Local](https://learn.microsoft.com/azure/aks/aksarc/deploy-load-balancer-cli).

## Preparation execution details

If an older script stops at MetalLB discovery with `Invalid ARM collection response`,
the response may be valid: PowerShell background jobs deserialize JSON arrays as
`ArrayList`, which the earlier array-only check rejected. The corrected script
accepts both list representations while still rejecting malformed responses.
Use the corrected script and rerun with the same parameters after inspecting
resource status; do not delete the AKS cluster, storage, or networks to fix this
parsing error. Matching resources are reused.

Azure Local may append generated suffixes to its `UserStorage1` and `UserStorage2` resource names. The script resolves the actual storage-container ID and verifies its custom location; ambiguous names fail rather than selecting the first match.

On Windows, the script invokes Azure CLI through its bundled Python executable rather than `az.cmd`. This preserves arguments such as `ConvergedSwitch(compute_management)` that the batch wrapper otherwise interprets as command syntax. Keep the standard Azure CLI installation layout intact.

The `aksarc` extension can print a first-use privacy notice even when JSON output is requested. Preparation separates stderr from JSON stdout and checks AKS validation/creation by exit code, then verifies the cluster through ARM reads. If an older script fails with `Conversion from JSON failed` after network preparation, use the corrected script and rerun with the same parameters after inspecting resource status. Matching resources are reused; do not delete them to fix an output-parsing error.

Use `-ImageVersion` to pin a Marketplace version, `-KubernetesVersion` for a supported AKS version, and size/count overrides when required. Images can take several hours; `-TimeoutMinutes` defaults to 360 per long operation. A timed-out local command does not cancel an already submitted Azure operation. Inspect status before rerunning. Matching resources are reused; incompatible resources produce an error, never automatic replacement.

If an image was imported manually before preparation under the documented name but on another storage path, preparation stops before disk expansion. The facilitator must review its dependencies; only if the image is confirmed unused should it be removed manually so preparation can import it on `UserStorage1` under the same documented name. Otherwise, resolve placement with the Azure Local administrator before proceeding. Do not change image names or use `-RemoveUserStorage2` to work around this conflict. Automation never deletes or moves an existing image.

## Reference VM

Preparation includes one shared Windows VM for Challenge 6 by default, preferably prepared **the day before the event**. Opt out with `-IncludeReferenceVm:$false`. It uses the prepared image, VM network and storage. The fixed VM/computer name `sov-ref-vm` is 10 characters, below Windows' **15-character** limit. Allow for its additional memory, disk growth, address consumption and Defender costs.

On an **existing LocalBox**, copy the updated [prepare-localbox.ps1](../prepare-localbox.ps1) to the Client (or download it from your published branch/commit). In elevated PowerShell 7, rerun with the same settings used for the original preparation:

```powershell
./prepare-localbox.ps1 -WhatIf
./prepare-localbox.ps1
```

Supply the existing AKS group ID when prompted, or pass `-AksAdminGroupObjectId`. Preserve any original nondefault image/network/AKS settings. This is an idempotent preparation rerun, **not** a new LocalBox deployment. It still validates/reconciles the normal shared resources; do not use `-SkipAks` just to bypass those checks.

First creation automatically generates a strong random password for **`localadmin`**, separate from the nested domain administrator, and saves the credential to `C:\LocalBox\credentials\sov-ref-vm\credential.clixml` on LocalBox-Client **before** submitting the VM. The file uses Windows DPAPI encryption in a restricted directory; decryption requires the same Windows account on the same Client. A creation retry reuses this saved credential, rather than rotating it. Unreadable files or records for a different resource stop creation without replacing the saved credential.

No password input is needed. For an explicit organizer-managed credential, supply `-ReferenceVmCredential`; supplied credentials are not saved automatically. The password is passed through a restricted temporary ARM parameter file, never through CLI arguments, logs or the manifest, and that temporary file is removed after submission. Do not share the credential with participants.

The script requests guest management and **periodic update assessment** (`AutomaticByPlatform`); it does not install patches, toggle Defender or force MDE installation. Defender for Servers P2 and Endpoint protection must already be enabled, and the VM needs outbound access to Arc, Defender and its configured update source. Resources carry `SecurityControl=Ignore`, `CostControl=Ignore` and `MicroHackPurpose=LocalBoxReferenceVM`.

Matching resources are reused without password resets, resizing or redeployment. Reusing an existing VM does not create a credential file: its original password remains unchanged. WhatIf and opt-out also leave credential storage untouched. NIC validation checks the subnet and single IP configuration, without requiring the optional IP-configuration name that Azure Local can omit from responses. Rerun preparation to refresh the manifest after the older `Missing resource.properties.ipConfigurations[0].name` error; do not delete the running VM. Conflicting/partial resources cause an explicit failure for organizer inspection; they are never deleted or overwritten. Reruns with `-IncludeReferenceVm:$false` neither manage nor delete the VM, and preserve its existing manifest entry (including the original observation timestamp).

### Reference readiness and participant use

The manifest's `ReferenceVm` entry records nonsecret IDs and an observed power/Arc/MDE status. **Provisioning is not proof of completed onboarding or assessment.** Pending, disconnected or failed states must be resolved before advertising the VM as ready. Health checks reread live status rather than trusting the saved snapshot.

Before the workshop, verify:

1. `sov-ref-vm` is running with **Guest management: Enabled (Connected)**.
2. `MDE.Windows` is **Succeeded**; verify actual device reporting through the Microsoft Defender portal with an authorized organizer account.
3. Defender for Cloud has assessment evidence for this VM. Review available recommendations or a completed assessment with no findings; an empty list alone is not sufficient.
4. Azure Update Manager shows a **successful assessment and timestamp**. Periodic assessment is asynchronous; an organizer can run **Check for updates** on this VM if no result is available yet. Do not install patches just to prepare the demonstration.

Standalone `prepare-localbox.ps1` intentionally leaves Defender assessment and update-result readiness as `NotVerified`; its manifest is not a completed health report. For hosted events, the [automation wrapper](../hosted-events/readme.md#complete-localbox-preparation) additionally waits for the VM to be Running, Arc Connected and MDE Succeeded, then requests an Update Manager assessment and requires success with a timestamp before Full health checks. Use that run's status and health reports for the hosted result, not the preparation snapshot alone.

Neither path proves actual Defender device reporting or Defender for Cloud assessment visibility. Those portal checks and real participant access remain required even after the hosted gate succeeds. See the [Defender readiness checklist](manual-preparation.md#defender-for-servers-readiness-organizer).

The following examples show three separate readiness milestones on `sov-ref-vm`.

<a href="./img/reference-vm-mde-extension.png"><img src="./img/reference-vm-mde-extension.png" alt="sov-ref-vm Extensions page showing MDE.Windows with provisioning status Succeeded." width="800" /></a>

**Extension installation:** `MDE.Windows` shows **Succeeded** after automatic provisioning. Installation is asynchronous and may finish after the preparation script. This confirms successful extension installation, not ongoing Defender device reporting or completed security/update assessments.

<a href="./img/reference-vm-defender-recommendations.png"><img src="./img/reference-vm-defender-recommendations.png" alt="sov-ref-vm Security page showing Defender for Servers On, zero security alerts, and a populated recommendations table with 153 results." width="800" /></a>

**Populated security findings:** the reference VM's Security page shows **Microsoft Defender for Servers On**, **153 recommendation results** and **zero security alerts**. Recommendations identify configuration or security improvements; they are not the same as threat alerts. The count and findings are examples, not a required lab outcome, and this view does not prove that every assessment has completed or that Update Manager has assessed the VM.

The successful extension screenshot was shared on **21 October 2026**, and populated recommendations were observed the following morning, **22 October**. These are observation times, not a measured processing duration: the findings may have appeared earlier between checks. Prepare the reference VM the day before the event and verify the checklist rather than assuming a fixed wait guarantees readiness.

<a href="./img/reference-vm-update-assessment.png"><img src="./img/reference-vm-update-assessment.png" alt="sov-ref-vm Updates page showing periodic assessment enabled, five available updates comprising zero critical, two security and three other updates, and a last-assessed timestamp." width="800" /></a>

**Update assessment results:** the Updates page shows **Periodic assessment: Yes** and **5 available updates**: **0 critical**, **2 security** and **3 other**. The displayed **Last assessed: 22/10/2026, 08:03:46** provides a timestamp for the results; the screenshot does not identify its time zone. Counts and available updates vary with the image and assessment date. These are assessment results, not evidence that updates were installed or that automatic patch installation is configured. Inspect **History** to confirm the assessment status if needed; participants must not install or schedule updates on the shared reference VM.

Participants still create and assess **their own VM**. While waiting, they may inspect this reference VM's existing security and update results. **Do not modify, assess, patch, restart, remediate or delete the shared reference VM.** This is an instruction, **not an RBAC-enforced read-only boundary**: existing shared resource-group VM Contributor grants remain unchanged. Verify participant visibility before the event; do not grant access to LocalBox-Client or publish the reference administrator credential.

## Optional storage consolidation

On a new, empty environment, pass `-RemoveUserStorage2` to request removal of the unused second Azure storage path, CSV and virtual disk. This remains opt-in; use `-WhatIf` to preview or `-Confirm` to request confirmation. The script refuses consolidation when storage is unhealthy/busy, the volume is not empty, its identity is ambiguous, or existing LocalBox workload resources are found. Do this **before** image/AKS creation. Confirmation suppression does not override a failed safety check.

If existing workloads use the secondary volume, do not remove it. Use the [manual reference](manual-preparation.md) with an Azure Local administrator to assess storage and placement. Image placement is explicitly `UserStorage1`; retaining `UserStorage2` can still affect other workload placement and requires the participant VM smoke test.

## Verify readiness

For hosted events, inspect the [run-correlated automation results](../hosted-events/readme.md#complete-localbox-preparation); Console runs upstream and Full LocalBox health checks automatically. For manual delivery or deliberate diagnostics, follow [Pester health checks](../tests/readme.md). Provisioning success is not a health verdict. The preparation manifest intentionally records `FullHealthVerified = false`; a successful hosted health report is separate evidence and does not rewrite that snapshot.

For AKS runtime access, follow [Jumpstart's AKS guide](https://jumpstart.azure.com/azure_jumpstart_localbox/AKS): use a separate CLI profile/session authenticated as a group member, and keep `az connectedk8s proxy` running with the kubeconfig used for health checks (default `$HOME/.kube/config`). Do not log out the provisioning identity or give its managed identity broader permissions to run tests.

Preparation now reconciles two separate access requirements: the cluster's Entra admin-group configuration for Kubernetes administration, and **Azure Arc Enabled Kubernetes Cluster User Role** (`00493d72-78f6-4148-b6c5-d3ce8e4799dd`) for ARM's `Microsoft.Kubernetes/connectedClusters/listClusterUserCredential/action`. New role assignments target only the `Microsoft.Kubernetes/connectedClusters/localbox-aks` resource (or the configured cluster name), never the resource group or subscription. Existing unconditional assignments for the same group/role at the cluster, resource group or subscription are reused, including a manually assigned resource-group grant. Existing assignments are never deleted or broadened; conditional grants require administrator review.

Rerunning preparation repairs a missing proxy assignment on an existing cluster, using a stable assignment ID. `-SkipAks` skips this RBAC step as well as AKS preparation. Authorization failures stop preparation with the required permission and scope; they are not treated as success. After a new grant, allow Azure RBAC propagation and refresh the group member's sign-in/proxy session if access is initially denied. Role assignment does not prove group membership or successful proxy access; rerun the Full health checks using a group-member kubeconfig.

Finally, use the [participant VM exercise](manual-preparation.md#step-6-test-the-environment) to validate actual VM guest networking, guest management, Defender coverage and update assessment. These participant-created VMs are not created by the preparation script.

## Tested participant VM capacity

On **21-22 September 2026**, one LocalBox instance successfully hosted **23 additional Challenge 6 test VMs**, with all 23 ARM deployments reporting `Succeeded` and all 23 guest agents reporting `Connected` before teardown. This is an observed deployment/onboarding result, **not a supported maximum, a production sizing recommendation or a guarantee for every workshop**. The test environment has since been deleted.

| Test condition | Configuration |
| --- | --- |
| Azure host | `LocalBox-Client`, `Standard_E32s_v6`: 32 vCPUs, 256 GiB RAM |
| Nested Azure Local nodes | Two nodes, 96 GiB RAM each; both available during testing |
| Existing shared workloads | LocalBox management infrastructure, Arc Resource Bridge, and one AKS Local cluster with three Linux workers and one control-plane node (`Standard_A4_v2`) |
| Each participant VM | Windows Server 2025, 2 vCPUs, fixed 4096 MiB RAM, guest management enabled, no additional data disks |
| Image and placement | `2025-datacenter-azure-edition-smalldisk-01`, `UserStorage_1` expanded to 1 TiB, prepared VLAN 200 logical network |
| Test method | [Capacity-test script](../test-localbox-capacity.ps1); retain existing VMs while adding batches of up to five, then smaller batches near the memory guard |

The 23 participant VMs were **in addition to**, not inclusive of, the shared infrastructure and four AKS node VMs. All workloads ultimately shared the Azure host's CPU and backing storage; nested vCPU counts do not represent additional physical compute capacity.

Observed ARM deployment durations increased as the instance filled:

| VMs added | Batch size | Deployment duration per VM |
| --- | --- | --- |
| 003-007 | 5 | About 8.5-9.6 minutes |
| 008-012 | 5 | About 10.6-11.4 minutes |
| 013-017 | 5 | About 13.5-14.8 minutes |
| 018-021 | 4 | About 13.3-16.4 minutes |
| 022 and 023 | 1 at a time | About 8.2 and 9.6 minutes respectively |

Batch submissions were staggered, with Azure provisioning overlapping. These are ARM-reported durations, not the journal's first-observed readiness times, which can include delays between status checks. Smaller final batches were faster; these observations do not establish a performance curve or simultaneous classroom deployment limit.

The last headroom snapshot with 23 deployed VMs showed approximately **1,004 GiB free on the backing `V:` volume**, **523 GiB free on the primary CSV**, and **20.1 / 16.2 GiB free RAM** on the two nested nodes. Storage and node health were healthy. Under the unchanged 12-GiB-per-node reserve and conservative placement checks described below, one further VM passed the snapshot check but two together did not. The subsequent attempt to add VM 024 stopped on an authorization error before submission; neither VM 024 nor VM 025 was validated. **The test did not establish a hard limit of 23 VMs.**

For event planning, use **15-20 participants per equivalently sized LocalBox as a conservative starting point**, with one VM each, then rehearse the actual workload and deployment concurrency. This planning range leaves headroom below the observed count; it is not itself a validated service-level guarantee. The test did not validate simultaneous Update Manager assessments, Defender protection/assessment completion, sustained application load, or operation after a node failure. Guest-agent connectivity alone does not prove those outcomes. Retest after changing host/node sizing, images, shared workloads or VM specifications; do not use the two CSVs' advertised free space as a substitute for backing-volume capacity.

## Measure participant VM capacity

Use [test-localbox-capacity.ps1](../test-localbox-capacity.ps1) beside [prepare-localbox.ps1](../prepare-localbox.ps1) to test the Challenge 6 VM footprint: 2 vCPUs, fixed 4096 MiB RAM, the prepared Windows image, VLAN 200 and `UserStorage_1`, with guest management enabled. It does not install updates, alter Defender plans, change RBAC or resize shared infrastructure. Existing subscription policies and paid plans still apply to the test VMs.

The script creates a uniquely named, tagged `rg-lbcap-<run-id>` resource group. By default it provisions one VM at a time. Set `-BatchSize 5` to submit up to five deployments without waiting for each VM to finish; Azure provisioning overlaps, although ARM previews and request submission are serialized. The whole batch must reach ARM success, Running power state and Connected guest management before another batch starts. It stops at the requested total, the first failure/timeout, or a safety reserve. Failed provisioning is not automatically classified as capacity exhaustion, and submitted Azure operations can continue after a local timeout. No automatic rollback or deletion occurs.

Run in PowerShell 7 with your existing Azure CLI login. The operator needs resource-group creation/deployment permissions in the selected subscription, access to the shared image/network/storage/custom location, and VM Run Command permission on `LocalBox-Client` for remote mode. No login, logout or account selection is performed by the script. Keep other preparation/capacity sessions idle.

From your workstation, Linux/WSL or another machine, use `-RemoteClusterId`. Deployments run locally; read-only probes execute on the Client through Azure VM Run Command. You do not need to copy the scripts or retrieve the nested administrator password. The probe uses the installed configuration locally on the Client and returns only an allowlisted nonsecret manifest and capacity measurements. Run Command creates normal operational execution artifacts. Even `-WhatIf` performs these probes, but creates no VMs, resource group or journal.

```powershell
$clusterId = '/subscriptions/<subscription-id>/resourceGroups/rg-localbox-shared/providers/Microsoft.AzureStackHCI/clusters/localboxcluster'
$statePath = Join-Path $HOME '.microhack/capacity-test/run.json'
$run = @{ RemoteClusterId = $clusterId; StatePath = $statePath }

./test-localbox-capacity.ps1 @run -VmCount 5 -WhatIf
./test-localbox-capacity.ps1 @run -VmCount 5 -GenerateVmCredential
./test-localbox-capacity.ps1 @run -Mode Status

# Increase the total for the same run; existing Ready VMs are retained.
./test-localbox-capacity.ps1 @run -VmCount 10 -GenerateVmCredential

# Exercise participant-like deployment overlap in a bounded batch.
./test-localbox-capacity.ps1 @run -VmCount 15 -BatchSize 5 -GenerateVmCredential -SubmitBatch
./test-localbox-capacity.ps1 @run -Mode Status

# Review first; the second command prompts before deletion.
./test-localbox-capacity.ps1 @run -Mode Cleanup -WhatIf
./test-localbox-capacity.ps1 @run -Mode Cleanup
```

Alternatively, run elevated on `LocalBox-Client` without `-RemoteClusterId`. The local defaults use `C:\LocalBox\sovereign-localbox.json` and write the journal to `C:\LocalBox\capacity-test\run.json`. Supply `-NodeCredential` only for a rotated nested account; remote probes require the installed configuration to contain the current nested credential.

`-GenerateVmCredential` creates a random local administrator password in memory and discards it after the invocation. It is not recoverable from the report. Use `-VmCredential (Get-Credential -UserName localadmin)` instead when you need interactive guest sign-in. The password is passed via a secure ARM parameter in a temporary directory restricted to the invoking user, never as a command-line password. Temporary files are removed on normal success/failure; a forcibly killed process can leave the protected temporary directory behind. Never print or publish these files.

Default reserves are 300 GiB on the backing `V:` volume, 150 GiB on the primary CSV and 12 GiB of free memory on **each** nested node. Before submitting a batch, the script additionally budgets 40 GiB of guest disk growth per new VM multiplied by the storage copy count on `V:`, and the entire batch's memory on each node without assuming balanced placement. For five 4-GiB VMs and two storage copies, that requires at least 700 GiB free on `V:`, 350 GiB on the primary CSV and 32 GiB free on each node before submission. These conservative stop thresholds are configurable upward or within the parameter limits, not guarantees that later workloads cannot grow. The two CSV capacities are not additional physical capacity, and the script does not place test VMs on `UserStorage_2`.

Keep the JSON journal: it identifies the run, VMs, target, baseline/latest measurements and stop reason. The adjacent CSV records VM readiness, elapsed seconds and per-VM post-deployment headroom. Re-running with a larger `-VmCount` extends the same run only when its existing VMs are Ready; it never changes their size or recreates them. Use `-Mode Status` after an interrupted or timed-out invocation before retrying. A trailing `Submitting` entry can be retried only after Azure confirms no deployment, VM or NIC exists; partial resources require manual inspection. A new journal creates a separate run, so clean up old runs to avoid consuming capacity twice.

For terminals that cannot maintain a long-running monitor, add `-SubmitNext` for one VM, or `-SubmitBatch -BatchSize 5` for one batch. The command returns while Azure provisions the submitted VMs. Check `-Mode Status`, then repeat once all existing VMs are Ready. `-VmCount` remains the total limit, not the number to add; a partly filled final batch will be smaller. Submitted VMs are not counted as healthy. ARM what-if must confirm exactly the three intended new resources for each VM; harmless `Ignore`/`NoChange` entries for existing resources are allowed, but modifications and deletions are rejected.

Cleanup validates the exact journal-derived group name, subscription, cluster, group ownership tags and resource inventory. It refuses a group containing unrelated resources and never deletes the shared LocalBox group. Do not add other resources to the test group. Review the Azure Local VM list after cleanup to confirm nested workload storage was released, then rerun the Full LocalBox health checks.

A successful test establishes a **running, guest-connected VM count**, not a maximum or a workshop performance guarantee. The journal records each VM's batch ID and readiness time; post-deployment headroom measurements apply to the completed batch. CPU is sampled, not stress-tested. Batch mode exercises overlapping deployment and guest onboarding, but Defender coverage and simultaneous Update Manager assessments still need a representative rehearsal. Node-failure reserve is not certified by this script. Leave event headroom below the demonstrated count.

## References

- [Jumpstart AKS on Azure Local](https://jumpstart.azure.com/azure_jumpstart_localbox/AKS)
- [Azure Local Marketplace images](https://learn.microsoft.com/azure/azure-local/manage/virtual-machine-image-azure-marketplace)
- [Logical networks for AKS on Azure Local](https://learn.microsoft.com/azure/aks-hybrid-edge/local/hyperconverged/aks-networks)
- [Azure CLI image commands](https://learn.microsoft.com/cli/azure/stack-hci-vm/image)
- [Jumpstart configuration](https://github.com/microsoft/azure_arc/blob/main/azure_jumpstart_localbox/artifacts/PowerShell/LocalBox-Config.psd1)
- [Create Azure Local VMs with ARM templates](https://learn.microsoft.com/azure/azure-local/manage/create-arc-virtual-machines)