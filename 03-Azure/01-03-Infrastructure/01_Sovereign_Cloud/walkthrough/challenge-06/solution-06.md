# Walkthrough Challenge 6 - Operating a Sovereign Hybrid Cloud with Azure Arc & Azure Local

**Estimated Duration:** 60-90 minutes

> 💡 **Objective:** Operate a sovereign hybrid cloud environment combining Azure Local and Azure Arc. You'll learn how to apply consistent governance, security, and management across on-premises sovereign infrastructure and Azure.

This challenge uses **Azure Arc Jumpstart LocalBox** to simulate an Azure Local on-premises environment. You will provision your own Windows Server VM and use that same VM for the Defender for Cloud and Azure Update Manager exercises.

---

## Prerequisites

Please ensure that you successfully verified the [General prerequisites](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/Readme.md#general-prerequisites) before continuing with this challenge.

Use your [Sovereign Cloud Codespace](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/Readme.md#recommended-environment-github-codespaces) for the Bash commands in Task 5 and the Azure portal for Tasks 1–4. No local Windows installation or remote desktop connection is required.

**Additional requirements for this challenge:**

- Access to a pre-deployed LocalBox environment with Arc Resource Bridge, a VM image, storage, and a logical network ready for VM creation
- **Reader** and **Azure Stack HCI VM Contributor** role permissions on the resource group containing the shared LocalBox resources
- Your assigned resource group (for example, `labuser-XX`) with permission to create and manage your VM and its extensions and assess updates. Hosted labs grant **Owner** on your own resource group
- **Security Reader** access at subscription scope to review Defender for Cloud coverage and recommendations
- Defender for Servers and Endpoint protection enabled on the lab subscription (P2 is configured by hosted Console setup; manual labs use the organizer-approved plan)
- A guest network with a valid IP address, working DNS, and outbound access to the required Azure Arc, Defender, and configured Windows update-source endpoints
- For Task 5, the shared `localbox-aks` cluster in `rg-localbox-shared`, with Microsoft Entra authentication, Kubernetes RBAC, and organizer-prepared MetalLB networking
- Membership in the cluster's configured Microsoft Entra administrator group, supplied through the workshop Console, and the **Azure Arc Enabled Kubernetes Cluster User Role** already assigned by the organizer for Cluster Connect. These are separate prerequisites; ask the facilitator to verify either if access fails

> [!IMPORTANT]
> Complete Challenge 1's [Preparing for Next Challenges](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-01/solution-01.md#preparing-for-next-challenges): your exercise policy assignments, including **Allowed locations** and any bonus initiative, must be in **DoNotEnforce**. This does not override inherited or organizer-managed policies. The organizer must also confirm that the shared LocalBox **custom location's Azure region** is permitted for resources created in your participant resource group.

> [!NOTE]
> For hosted events, [Console automation](../../resources/hosted-events/readme.md#complete-localbox-preparation) deploys and prepares shared LocalBox infrastructure, including AKS, proxy permissions, MetalLB, the VM image and a reference VM, then verifies infrastructure health. The facilitator verifies actual participant access and Defender cloud reporting. You do not log into LocalBox-Client or run preparation; you still create your own Windows VM and deploy the challenge workloads. For a personal subscription, follow [manual setup](../../resources/manual-setup/readme.md) and [LocalBox preparation](../../resources/localbox/readme.md); an authorized owner must enable Defender for Servers and review its charges. Students in hosted labs should not change subscription-level Defender plans.

> [!IMPORTANT]
> In hosted events the event opens before LocalBox is ready: the Azure Local build, preparation and health tests continue on LocalBox-Client for several hours (see [LocalBox readiness](../../resources/hosted-events/readme.md#localbox-readiness-for-challenge-6)). Start this challenge only when the Console credential **Shared LocalBox Status** is **Ready**, or when the command in **Shared LocalBox Readiness Check** prints `Succeeded`. `Running` means preparation is still in progress; `Failed` means ask the facilitator. Challenges 1 to 5 and 7 do not depend on LocalBox.

---

## Lab Environment Architecture

<a href="./images/localbox-lab-architecture.png"><img src="./images/localbox-lab-architecture.png" alt="Azure Portal and Resource Manager manage the LocalBox Azure Local environment through Arc Resource Bridge. A participant Windows Server 2025 VM uses the Azure Connected Machine agent for guest management, Defender for Cloud, and Azure Update Manager." width="800" /></a>

*VM management overview for Tasks 1–4. Click the diagram to view it full-size.*

LocalBox runs as a nested lab environment hosted in Azure. In a production sovereign private cloud, Azure Local and the workload VMs run on-premises; Azure provides the connected management plane. Arc Resource Bridge manages VM lifecycle operations, while guest management enables services inside your VM's operating system.

---

## Task 1: Explore LocalBox Resources in Azure Portal

**Familiarize yourself with the LocalBox resources in Azure Portal to understand the hybrid architecture.**

1. Sign in to the [Azure Portal](https://portal.azure.com)
2. From the Console's Credentials tab, copy **Shared LocalBox Subscription ID** and **Shared LocalBox Resource Group ID**. Navigate to that exact shared resource group (`rg-localbox-shared` in hosted events), enabling its subscription in the portal filter if needed. One LocalBox serves the whole event; it may be in a different subscription from your assigned lab. For manual delivery, use the scope supplied by the facilitator.
3. Locate the **Azure Local** instance resource
4. Review the following connected resources:
   - **Arc Resource Bridge** - Connects Azure Local to Azure
   - **Custom Location** - Represents the on-premises location for VM deployment
   - **Gallery Images** - VM images available for deployment

> [!IMPORTANT]
> Azure Local uses Arc Resource Bridge to enable Azure Arc VM management. This allows you to deploy and manage VMs on Azure Local directly from the Azure Portal.

---

## Task 2: Deploy a VM on Azure Local via Azure Portal

💡 **Use Azure Arc VM management to deploy a virtual machine on your Azure Local cluster directly from the Azure Portal.**

> [!IMPORTANT]
> Complete this deployment and verify connected guest management before starting Tasks 3 and 4. Both exercises use your own VM, not the LocalBox host, cluster nodes, Arc Resource Bridge, or another participant's VM. Ask the facilitator for access if LocalBox is not available.

### 2.1 Navigate to Azure Local VM Management

1. In the Azure portal, navigate to **Azure Arc** by using the search bar at the top, and then navigate to the **Azure Local** menu option under **Supported environments**. Click on **All systems**.
![Azure Local](./images/localbox_01.jpg)
2. Click on the **localboxcluster** Azure Local instance
3. Explore the available features and services under **Resources**
4. Select **Virtual machines** option
5. Click **+ Create VM** to start the VM creation wizard

### 2.2 Configure the Virtual Machine

💥 **Basic settings:**

1. **Subscription**: Select your assigned participant subscription (e.g. **traininglab-01**), not the shared LocalBox subscription unless they are the same
2. **Resource group**: Select your assigned resource group (e.g., `rg-labuser-0024`; use the exact name provided by the facilitator)
3. **Virtual machine name**: `labuserXX-vm-01` (replace XX with your own suffix)
4. **Security type**: Select **Standard**

> [!IMPORTANT]
> When you start the wizard from the shared LocalBox cluster, **Subscription may default to the LocalBox host subscription**. Change it to your assigned participant subscription first, then select your own resource group where you have Owner access. For example, the tested participant `labuser-0027` changed **traininglab-59** (LocalBox) to **traininglab-12**, then selected **rg-labuser-0027**. Use your own assigned values, not these example names.

![Azure Arc VM creation Basics showing the assigned resource group, VM name, Standard security, and automatic storage selection](./images/localbox_02.png)

<a href="./images/localbox-cross-subscription-basics.png"><img src="./images/localbox-cross-subscription-basics.png" alt="Azure Local VM creation from the shared cluster with traininglab-12 and rg-labuser-0027 selected, retaining the shared jumpstart custom location and Windows Server 2025 image." width="700" /></a>

*Cross-subscription example: the VM's subscription and resource group belong to the participant; the custom location remains the shared LocalBox location.*

Verify that **Custom location** points to the shared LocalBox environment and **Virtual machine kind** is **Azure Local**. Leave **Storage path** set to **Choose automatically** unless the facilitator instructs otherwise.

Your VM remains in your own resource group even when the custom location, image and network are in the event's shared subscription. Verify the shared resource IDs instead of choosing a similarly named resource in another subscription. If the wizard does not expose the assigned shared resources, ask the facilitator to check access; do not deploy into the shared resource group or create another LocalBox.

> [!NOTE]
> The selected custom location determines the Azure region used for the VM's management resources; it need not match your resource group's location or the Azure region hosting the LocalBox simulator. Fresh hosted deployments and the manual deployment default to **Australia East**, including LocalBox's staging storage account, after a hosted test encountered a West Europe eligibility rejection. This is a lab-only choice, not a European data-residency recommendation. Inspect the actual custom location in your event rather than assuming the latest default has changed an existing environment.
>
> In production, the workload runs on the Azure Local hardware, while Azure stores management data in the registration region. In this lab, that hardware is simulated inside Azure-hosted LocalBox. Registration in Australia East does **not** mean that the nested VM's compute has moved there, but the management-data location still matters for sovereignty and Azure Policy. See [Azure Local regions](https://learn.microsoft.com/azure/azure-local/concepts/system-requirements-23h2#azure-requirements) and [Azure Local data handling](https://learn.microsoft.com/azure/azure-local/faq#does-my-data-stored-on-azure-local-get-sent-to-the-cloud).

The screenshots show examples from different participants, including `labuser24-vm-01`, `labuser23-vm-01` and the cross-subscription test VM `labuser-0027`. Create and use only your own VM throughout the challenge.

5. **Image**: Select the available gallery image **2025-datacenter-azure-edition-smalldisk-01** (Windows Server 2025)
6. **Virtual processor count**: 2
7. **Memory (MB)**: 4096

![Azure Local](./images/localbox_03.jpg)

8. Under **VM extensions**, select **Enable guest management**. This installs the Azure Connected Machine agent so that Defender for Cloud and Azure Update Manager can manage the guest OS.

💥 **Administrator account:**

1. **Username**: `localadmin`
2. **Password**: Create a strong password and make a note of it

<a href="./images/localbox_04.jpg"><img src="./images/localbox_04.jpg" alt="Azure Local VM proxy configuration, administrator account, and domain join options" width="560" /></a>

Do not opt-in for domain join at this time, and select **Next**

![Azure Local](./images/localbox_05.jpg)

Click **Next** without creating any data disks.

![Azure Local](./images/localbox_05.jpg)

💥 **Networking:**

Click **+ Add network interface**

![Azure Local](./images/localbox_06.jpg)

For **Name** use the same value as for **Virtual machine name**: `labuserXX-vm-01` (replace XX with your own suffix)
For **Network** choose **localbox-vm-lnet-vlan200**
Select **Add** and then **Next**

The VM needs a valid IP address, working DNS, and outbound connectivity to the required Azure Arc and Defender endpoints and its configured Windows update source. Use the logical network prepared by the facilitator; VM provisioning alone does not prove that guest connectivity works.

![Azure Local](./images/localbox_07.jpg)

Click **Next** twice

![Azure Local](./images/localbox_08.jpg)

### 2.3 Review and Create

1. Review all settings, especially your assigned resource group, VM name, **Guest management: Enabled**, and a network interface count of **1**
2. Click **Create** to deploy the VM

![Azure Arc VM Review and create page showing two virtual processors, 4096 MB memory, guest management enabled, and one network interface](./images/localbox_09.png)

#### If validation or deployment is blocked by a location policy

Do not change the resource group, select another team's custom location, or disable policies at subscription scope to bypass the error.

1. Expand **Error details** on **Review + create**. If the deployment was submitted, open your resource group's **Deployments**, select the failed deployment, and open the failed operation's details. Also check **Activity log** if needed.
2. Record the innermost error code, rejected resource name/type and requested location, **policy assignment ID**, **policy definition ID**, and correlation ID. For an initiative, also record the policy definition reference ID if present. Share only the relevant error details with the facilitator, not deployment parameters, passwords, TAPs or tokens.
3. For `RequestDisallowedByPolicy`, open **Policy > Assignments** and locate the assignment identified by the error. Inspect its **Scope**, **Policy enforcement** and **Parameters**. Check the actual ID, not just the friendly name: an initiative or inherited assignment may enforce a second location restriction.
   - **Your own Challenge 1 exercise assignment:** restore **Do not enforce** using the [Challenge 1 instructions](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-01/solution-01.md#preparing-for-next-challenges), including your bonus initiative if applicable.
   - **Organizer-managed or inherited assignment:** stop and ask the facilitator to review the required metadata region and the approved policy configuration. A resource-group assignment cannot relax a deny inherited from subscription or management-group scope.
   - **Different error code or no policy identifiers:** retain the exact error for the facilitator. A message mentioning a region is not by itself proof that the Challenge 1 policy caused the failure.
4. After the authorized correction has propagated, retry validation in your assigned resource group. Check for partially created resources before retrying a submitted deployment; do not delete shared LocalBox resources.

The current Challenge 1 exercise allowlist retains West Europe and includes **Australia East as a lab-only exception** for LocalBox management resources; older assignments may still have only three or four regions. Keep your exercise assignments in **DoNotEnforce** mode and update only your own assignments following Challenge 1. Do not broaden organizer-managed or inherited allowlists without the policy owner's approval. The updated registration-region default applies to fresh deployments, not existing custom locations. The hosted `SecurityControl=Ignore` and `CostControl=Ignore` tags are **not** general Azure Policy exemptions.

Reference: [Resolve RequestDisallowedByPolicy errors](https://learn.microsoft.com/azure/azure-resource-manager/troubleshooting/error-policy-requestdisallowedbypolicy).

### 2.4 Validate VM Deployment and Guest Management

1. Click **Go to resource** when the deployment is finished
2. Verify the VM is running
3. Review the VM properties and available operations
4. On **Overview -> Properties -> Configuration**, verify that **Arc agent** shows **Enabled (connected)**. Depending on the portal version, this may be labeled **Guest management**
5. Record your VM name, subscription, resource group, and resource ID. Use this same VM in the following exercises

![Azure Local VM Overview showing Running status, an assigned IP address, and Arc agent Enabled (connected)](./images/localbox_10.png)

The example also lists the **MDE.Windows** extension under **Extensions**. Its presence alone does not confirm completed Defender for Endpoint onboarding; verify protection status in Task 3.

> [!IMPORTANT]
> If guest management is disabled or still connecting, resolve this before continuing. Check the guest network with the facilitator and follow [Enable guest management on an Azure Local VM](https://learn.microsoft.com/azure/azure-local/manage/manage-arc-virtual-machines#enable-guest-management). Do not separately onboard a duplicate Arc-enabled server resource for a VM whose guest management is already connected.

🔑 **Key insight:** Azure Arc VM management enables self-service VM provisioning on Azure Local using familiar Azure tools and RBAC. This allows organizations to maintain data sovereignty by keeping workloads on-premises while benefiting from Azure management capabilities.

#### **Bonus tip**

This optional Remote Desktop example requires a local computer with an RDP client; it is not part of the browser-only Codespaces workflow and can be skipped.

By appending **--rdp** to the Azure CLI command generated on the **Connect** blade for the VM, it is possible to connect to Windows machines running on Azure Local (and any Arc-enabled Windows machine) via Remote Desktop when running the command from Azure CLI on your local computer:

![Azure Local](./images/localbox_11.jpg)

![Azure Local](./images/localbox_12.jpg)

To learn more, see [SSH access to Azure Arc-enabled servers](https://learn.microsoft.com/azure/azure-arc/servers/ssh-arc-overview).

---

## Task 3: Security Monitoring with Microsoft Defender for Cloud

**Verify Defender for Servers coverage and review security recommendations for the VM you created in Task 2.**

The screenshots in Tasks 3 and 4 use `labuser23-vm-01` in resource group `rg-labuser-0023` as an example. Use your own VM, assigned resource group, and subscription throughout; names and assessment results may differ.

### 3.1 Verify Coverage for Your VM

1. Navigate to **Microsoft Defender for Cloud** in the Azure Portal
2. Open **Inventory** and filter by your subscription and assigned resource group
3. Search for `labuserXX-vm-01` (using your own suffix). Match its resource ID to the VM recorded in Task 2, rather than selecting a shared machine with a similar name
4. Open the resource details and review its Defender for Servers coverage and onboarding status. Hosted Console setup enables Servers P2 and Endpoint protection; manual labs require the organizer to enable the approved plan and integration

You can also open your VM resource and select **Settings -> Security** to see its **Microsoft Defender for Servers** status, as illustrated in Task 3.2. The **On** indicator shows the displayed plan status; it does not by itself confirm that Defender for Endpoint onboarding has completed.

For subscription-level context, open **Management -> Environment settings** in Defender for Cloud and locate your lab subscription in the hierarchy:

![Defender for Cloud Environment settings showing the subscription hierarchy and Defender coverage](./images/dfc_01.png)

Select the subscription and review **Defender plans**, including the **Servers** row under **Cloud Workload Protection (CWPP)**. This is a read-only check: do not change plan settings or select **Save**. If you cannot access this view, ask the facilitator to confirm the configured plan.

![Subscription Defender plans showing Servers Plan 2 and Full monitoring coverage](./images/dfc_03.png)

The example subscription uses **Servers Plan 2** with **Full** monitoring coverage. Your lab's approved plan may differ. Ask the facilitator to confirm **Settings & monitoring > Endpoint protection** is **On**, even if the Servers plan is enabled. These subscription-level settings are context, not evidence that your individual VM has completed onboarding.

> [!NOTE]
> Automatic MDE onboarding is asynchronous. [Microsoft documents up to one hour for new machines](https://learn.microsoft.com/azure/defender-for-cloud/enable-defender-for-endpoint#enable-defender-for-endpoint-integration-on-a-subscription) after integration is established; first-time integration in a tenant can take up to 12 hours. Keep your VM powered on with **Guest management: Enabled (Connected)**. Continue with Tasks 4 and 5 while waiting; do not toggle Defender settings or install the extension manually to hurry it along.

Open **your VM -> Extensions** and look for **MDE.Windows**, then check its provisioning
status is **Succeeded**. Record the extension/onboarding status separately from the
Servers plan status. Successful extension installation is not proof of ongoing device
reporting; ask the facilitator to verify the device in the Microsoft Defender portal
if you do not have access. If the extension is absent after the expected onboarding
window, or reports a failure, ask the facilitator to check guest connectivity and
Endpoint protection. Do not change subscription-level settings yourself.

### 3.2 Review Your VM's Security Posture

If your facilitator has prepared **`sov-ref-vm`** in the shared LocalBox resource
group, you may inspect its existing recommendations while your own VM is still
onboarding. Record the reference VM's resource ID separately. **Inspect only: do
not remediate, change extensions, restart or delete it.** Return to your own VM
for the exercise; the reference does not replace creating and assessing your VM.

1. From your VM's resource details in Defender for Cloud, open its **Recommendations**. Alternatively, open your Azure Local VM resource and select **Settings -> Security** to view its recommendations
2. Review the assessment status and any recommendations for that VM. If navigating from the subscription-wide **Recommendations** view, verify the affected resource is your VM by resource ID
3. For an available recommendation, inspect its severity, reason, and remediation guidance

![Azure Local VM Security page showing Microsoft Defender for Servers On, zero recommendations, and zero security alerts](./images/dfc_02.png)

The example VM shows **Microsoft Defender for Servers On** and **No recommendations to display**. Use **View all recommendations in Defender for Cloud** to investigate further, keeping the results scoped to your own VM.

The following screenshot shows recommendations after assessments had time to populate:

<a href="./images/defender-recommendations-populated.png"><img src="./images/defender-recommendations-populated.png" alt="Azure Arc VM win01 Security page with Defender for Servers On, populated update and Windows configuration recommendations, and zero security alerts." width="560" /></a>

In this workshop test, the view was empty shortly after MDE installation and
contained recommendations when checked the next morning, about **10 hours after
the MDE extension was created**. They may have appeared earlier between checks;
this is an observed example, not a required wait or guaranteed processing time.
Your findings and counts will differ. Continue the workshop rather than waiting
for recommendations to appear.

Depending on the enabled plan and completed assessments, recommendations may concern:

| Area | What to investigate |
|------|---------------------|
| System updates | Missing OS security updates |
| Endpoint protection | Defender for Endpoint onboarding or protection status |
| Vulnerabilities | Detected software vulnerabilities and remediation guidance |
| OS configuration | Windows security settings assessed against the configured baseline |

Only investigate or remediate your own VM. Do not apply subscription-wide fixes or change shared LocalBox infrastructure as part of this exercise.

> [!NOTE]
> **Zero recommendations is a valid observation, not proof that assessment is complete.** MDE installation, telemetry collection, security assessments, and display of recommendations happen separately. Recommendations can appear later than the extension, and different checks have different evaluation schedules; the one-hour onboarding window is not a deadline for recommendations. A machine with completed assessments can also have no applicable findings.

Use **View all recommendations in Defender for Cloud**, keep the scope on your VM,
and review any available assessment status and timestamp. Record one of these outcomes:

- Findings available: explain one recommendation and its proposed remediation.
- Assessments completed with no findings: record that outcome.
- No assessment evidence yet: record **assessment pending/not yet confirmed**, not "fully compliant."

You do not need a nonzero recommendation count to complete this exercise. Continue
with the remaining tasks and revisit later if time permits; do not weaken security
to generate findings. [Reviewing recommendations](https://learn.microsoft.com/azure/defender-for-cloud/review-security-recommendations)
provides more detail on the available views and filters.

### 3.3 Review Security Alerts (if any)

1. Navigate to **Security alerts** in Defender for Cloud
2. Filter by your subscription and inspect only alerts whose affected resource matches your VM's resource ID
3. If an alert exists, review:
   - Attack description
   - Affected resources
   - Recommended actions

![Defender for Cloud Security alerts page showing No alerts found](./images/dfs_alerts_01.png)

The screenshot shows an empty alerts list with **Subscription == All**. In your lab, narrow this filter to your subscription and use the search box to find your VM before reviewing any results.

No alerts is an expected outcome for a new lab VM; do not generate an alert or select another participant's resources to complete this step.

🔑 **Key insight:** Microsoft Defender for Cloud provides unified security management across Azure and Arc-enabled resources. This enables consistent security posture management for sovereign hybrid deployments.

---

## Task 4: Assess Your VM with Azure Update Manager

**Use Azure Update Manager to assess OS updates on the same Windows Server VM you created in Task 2.**

You may also view existing assessment results and timestamps on `sov-ref-vm`, if
provided by the facilitator. **Do not select the shared reference VM for Check
for updates, patch installation, scheduling or any configuration change.**

### 4.1 Locate Your VM

1. In the Azure Portal, search for **Azure Update Manager**
2. Select **Resources -> Machines**
3. Filter by your subscription and assigned resource group, then search for `labuserXX-vm-01` (using your own suffix)
4. Select your VM and verify its resource ID matches the VM recorded in Task 2. Azure Local guest VMs use Azure Arc guest management; do not select the shared cluster nodes, LocalBox host, or Arc Resource Bridge

![Azure Update Manager Machines view filtered to the example VM and resource group, showing No updates data before assessment](./images/aum_02.png)

Before the first assessment, your VM may show **No updates data**, as in this example. The screenshot has multiple subscriptions selected; narrow the subscription filter to your own lab subscription as well. The VM appears as an **Arc-enabled server** because Update Manager manages its guest OS through Azure Arc.

> [!IMPORTANT]
> This exercise assesses the guest operating system of your VM. It does not update the Azure Local cluster infrastructure. If your VM is not listed, recheck its running state, connected guest management, and your filters before continuing. Ask the facilitator to verify permissions and connectivity if needed.

### 4.2 Trigger an Update Assessment

1. Review the current update assessment status for your VM. A new VM may not have been assessed yet
2. In the **Machines** list, select the checkbox beside your VM to enable **Check for updates**, then click it and confirm that only your VM is selected
3. Wait for the assessment to finish, then refresh the VM's update status and verify the latest assessment time and successful result

![Azure Update Manager showing Assessment successful for the selected example VM and three pending updates](./images/aum_01.png)

The screenshot shows the result after **Check for updates** completes: **Assessment successful** for one machine and **3 pending updates** on that VM's row. The **Pending updates** summary tile counts machines with pending updates, not individual updates.

The first assessment can take additional time while the required update extension is deployed. If the assessment fails, review the error and check guest connectivity, extension provisioning, permissions, and access to the configured Windows update source with the facilitator. A pending or failed assessment is not a successful result.

### 4.3 Review Available Updates

1. Open the completed assessment results for your VM. You can also open the VM resource and select **Operations -> Updates -> Recommended updates**
2. Review the available update classifications, such as:
   - **Critical and security updates** - High priority
   - **Other updates** - Feature and quality updates
   - **Definition updates** - Antimalware definitions
3. Record the assessment time and pending update counts. A successful assessment with zero pending updates is also a valid outcome

![Azure Local VM Updates page showing the last assessment time and three available updates, including Definition and UpdateRollup classifications](./images/aum_03.png)

In this example, **Total updates** is **3**, with **0** critical updates, **0** security updates, and **3** other updates. The table provides the individual classifications, KB IDs, and reboot requirements; definition updates are included under **Other updates** in this summary. Record your own **Last assessed** time and results rather than copying the example values.

This exercise stops at assessment. Leave periodic assessment unchanged; the **Enable now** banner is not required for this manual check. Do not install updates, schedule patching, or restart shared resources.

🔑 **Key insight:** Azure Update Manager provides centralized patch management across Azure VMs and Arc-enabled servers. This is critical for maintaining security compliance in sovereign environments where you need to control when and how updates are applied.


## Task 5: Deploy a container to the AKS cluster deployed on Azure Local

The shared AKS cluster and MetalLB load balancer are already prepared for you. In this task, you will check the load balancer, deploy your team's sample application, and access it privately using Arc Proxy and port forwarding.

**Inspect shared infrastructure without changing it; deploy only in your team's namespace.** If access or health checks fail, ask the facilitator rather than changing the shared configuration.

### Task 5.1: Verify Your Cluster Access

1. In the Azure portal, open **`localbox-aks`** in **`rg-localbox-shared`**, using the Console's **Shared LocalBox Subscription ID**.
2. Open **Access control (IAM) > Check access > View my access**.
3. Under **Current role assignments**, confirm that **Azure Arc Enabled Kubernetes Cluster User Role** applies to your workshop identity on this cluster. It can be assigned directly, through a group, or inherited from a parent scope. If it is missing, ask the facilitator; do not add role assignments yourself.

<a href="./images/aks-local-cluster-user-access.png"><img src="./images/aks-local-cluster-user-access.png" alt="View my access on localbox-aks showing Azure Arc Enabled Kubernetes Cluster User Role for a workshop participant" width="560" /></a>

This role allows the Arc proxy connection; permissions inside Kubernetes are provided separately through your workshop's configured Microsoft Entra group. There is no need to find or change authentication settings on the cluster's Configuration page.

4. Open **Kubernetes resources > Workloads** to view the system workloads. Click any screenshot to view it full-size.

<a href="./images/localbox62.png"><img src="./images/localbox62.png" alt="Kubernetes workloads option in the Azure portal" width="360" /></a>

<a href="./images/localbox63.png"><img src="./images/localbox63.png" alt="Example system workload readiness in the Azure portal" width="560" /></a>

> [!IMPORTANT]
> Use your workshop Microsoft Entra identity throughout. If the portal requests a bearer token or the CLI reports `Unauthorized`/`Forbidden`, stop and ask the facilitator to verify the configured group, your membership, the existing **Azure Arc Enabled Kubernetes Cluster User Role**, and Cluster Connect readiness. After membership changes, sign in again to refresh your session. Do not create a service account token, retrieve admin credentials, or grant yourself additional roles.

### Task 5.2: Inspect Organizer-Prepared MetalLB

MetalLB assigns service virtual IP addresses (VIPs) to Kubernetes Services of type `LoadBalancer`. Before deploying:

1. Open **Settings > Extensions** and inspect **`arcnetworking`**, extension type **`microsoft.arcnetworking`**. Its provisioning state must be **Succeeded**.
2. Under **Kubernetes resources > Workloads**, inspect the MetalLB controller and speaker workloads. Check that controller replicas and speaker DaemonSet pods are ready, with no persistent pending or crashing pods. Extension provisioning success alone is not proof of healthy workloads.
3. Open **Settings > Networking** and inspect the existing **`aks-pool`**. Confirm successful provisioning, **ARP** advertisement, and the IP range reserved by the organizer for service VIPs. Record that range; it must exclude the AKS node allocation pool, control-plane IP, gateway, and any other allocated addresses.

The default LocalBox service VIP reservation is **`10.10.0.10-10.10.0.100`**, separate from the node allocation pool **`10.10.0.101-10.10.0.199`**, control-plane IP **`10.10.0.5`**, and gateway **`10.10.0.1`**. Confirm the actual range with the facilitator if your workshop uses a different configuration.

The facilitator handles detailed networking and readiness checks before the workshop. The portal review above is sufficient for this exercise. For optional background, see the [official AKS enabled by Azure Arc load-balancer documentation](https://learn.microsoft.com/azure/aks/aksarc/deploy-load-balancer-cli); do not run its installation commands in the shared lab.

If the extension, healthy workloads, or pool are missing, stop and contact the facilitator. Do not select **Install extension**, **Add**, **Delete**, or **Uninstall extension**. No participant-side MetalLB configuration is needed.

### Task 5.3: Start the Microsoft Entra Cluster Connect Proxy — Terminal 1

Open a **Bash** terminal in your Sovereign Cloud Codespace. Sign in with your workshop identity and keep your **assigned participant subscription** selected. Retrieve its tenant and subscription IDs, then enter your **assigned participant resource group**, not `rg-localbox-shared`, and the separate **Shared LocalBox Subscription ID** from Console credentials. For manual delivery, use the LocalBox subscription supplied by the facilitator. Teammates sharing an assigned resource group share one namespace; coordinate deployment and cleanup.

```bash
TENANT_ID=$(az account show --query tenantId --output tsv) || exit 1
SUBSCRIPTION_ID=$(az account show --query id --output tsv) || exit 1
read -r -p "Your assigned participant resource group: " PARTICIPANT_RG
read -r -p "Shared LocalBox Subscription ID: " LOCALBOX_SUBSCRIPTION_ID
if [[ -z "$TENANT_ID" || -z "$SUBSCRIPTION_ID" || -z "$PARTICIPANT_RG" ||
      ! "$LOCALBOX_SUBSCRIPTION_ID" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ||
      "${PARTICIPANT_RG,,}" == "rg-localbox-shared" ]]; then
  echo "Verify your participant context, assigned resource group and Shared LocalBox Subscription ID."
  exit 1
fi
printf 'Current tenant: %s\nCurrent subscription: %s\n' "$TENANT_ID" "$SUBSCRIPTION_ID"
az group show --subscription "$SUBSCRIPTION_ID" --name "$PARTICIPANT_RG" \
  --query '{name:name,id:id}' --output table || exit 1
az connectedk8s show --subscription "$LOCALBOX_SUBSCRIPTION_ID" \
  --resource-group rg-localbox-shared --name localbox-aks \
  --query '{name:name,id:id}' --output table || exit 1
```

Confirm the displayed tenant, subscription, and resource group match your workshop before continuing. The following derives a valid, bounded namespace from your resource group, adding a stable hash of the subscription and group to distinguish names that normalize alike. It saves **only nonsecret settings**, outside the repository, for the other terminals. Never commit or share your kubeconfig or authentication cache.

```bash
RG_SLUG=$(printf '%s' "${PARTICIPANT_RG,,}" |
  sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' | cut -c1-40)
RG_HASH=$(printf '%s/%s' "${SUBSCRIPTION_ID,,}" "${PARTICIPANT_RG,,}" |
  sha256sum | cut -c1-12)
TEAM_NAMESPACE="team-${RG_SLUG:-rg}-${RG_HASH}"
AKS_CONTEXT="sovereign-${TEAM_NAMESPACE}"
AKS_KUBECONFIG="$HOME/.kube/${AKS_CONTEXT}.config"
MANIFEST="$(git rev-parse --show-toplevel)/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-06/manifests/aks-local-sample-app.yaml"
umask 077
mkdir -p "$HOME/.config/microhack" "$HOME/.kube"
printf 'export %s=%q\n' \
  SUBSCRIPTION_ID "$SUBSCRIPTION_ID" PARTICIPANT_RG "$PARTICIPANT_RG" \
  LOCALBOX_SUBSCRIPTION_ID "$LOCALBOX_SUBSCRIPTION_ID" \
  TEAM_NAMESPACE "$TEAM_NAMESPACE" AKS_CONTEXT "$AKS_CONTEXT" \
  AKS_KUBECONFIG "$AKS_KUBECONFIG" MANIFEST "$MANIFEST" \
  > "$HOME/.config/microhack/challenge06.env"
source "$HOME/.config/microhack/challenge06.env"
printf 'Team namespace: %s\n' "$TEAM_NAMESPACE"
az connectedk8s proxy \
  --subscription "$LOCALBOX_SUBSCRIPTION_ID" \
  --resource-group rg-localbox-shared --name localbox-aks \
  --file "$AKS_KUBECONFIG" --kube-context "$AKS_CONTEXT" --port 47011
```

Wait for the proxy to report that it is listening and complete any Microsoft Entra sign-in prompt. **Leave Terminal 1 running** for all following steps. This command writes an isolated kubeconfig rather than replacing your normal configuration; `--kube-context` names its context. See the official [`az connectedk8s proxy` reference and examples](https://learn.microsoft.com/cli/azure/connectedk8s#az-connectedk8s-proxy).

> [!CAUTION]
> Port **47011** is the Kubernetes API proxy, not your application. Never publish or forward this port through Codespaces Ports; if it is automatically detected, stop forwarding it in that view (leave the proxy process running). Never make the API proxy public. Do not pass `--token` or use service-account/admin credentials.

### Task 5.4: Deploy in Your Team Namespace — Terminal 2

With the proxy still running in Terminal 1, open a **second Bash terminal** in the same Codespace. Load the saved settings and create your team's namespace:

```bash
source "$HOME/.config/microhack/challenge06.env"
kubectl --kubeconfig "$AKS_KUBECONFIG" --context "$AKS_CONTEXT" \
  create namespace "$TEAM_NAMESPACE"
```

If namespace creation reports `AlreadyExists`, proceed **only** if it is your team's namespace from an earlier attempt. If it fails for any other reason, stop and ask the facilitator; do not switch identities or contexts.

The supplied [`aks-local-sample-app.yaml`](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-06/manifests/aks-local-sample-app.yaml) creates a ConfigMap, Deployment, and `LoadBalancer` Service named `aks-container-1` (the ConfigMap is `aks-container-1-content`). The manifest has no hard-coded namespace; `--namespace` below keeps these resources out of `default` and other teams' namespaces.

```bash
source "$HOME/.config/microhack/challenge06.env"
kubectl --kubeconfig "$AKS_KUBECONFIG" --context "$AKS_CONTEXT" \
  --namespace "$TEAM_NAMESPACE" apply -f "$MANIFEST"
kubectl --kubeconfig "$AKS_KUBECONFIG" --context "$AKS_CONTEXT" \
  --namespace "$TEAM_NAMESPACE" rollout status deployment/aks-container-1 --timeout=180s
kubectl --kubeconfig "$AKS_KUBECONFIG" --context "$AKS_CONTEXT" \
  --namespace "$TEAM_NAMESPACE" get pods,service -l app.kubernetes.io/name=aks-container-1
kubectl --kubeconfig "$AKS_KUBECONFIG" --context "$AKS_CONTEXT" \
  --namespace "$TEAM_NAMESPACE" get service aks-container-1 --watch
```

Wait for successful rollout, ready application pods, and an **EXTERNAL-IP** from the organizer-confirmed `aks-pool` range. Record the assigned IP; do not assume the first address in the pool. Press **Ctrl+C in Terminal 2** to stop only the Service watch once the address appears. If it remains `<pending>` or is outside the reserved range, report it to the facilitator; do not create or edit pools.

You can also inspect **Workloads** and **Services and ingresses** in the portal, filtering to **your team namespace**. Open the `aks-container-1` Deployment to check that its replica is available and its pod is **Running** and **1/1** ready. The screenshots show one team's example; your namespace and assigned IP may differ.

<a href="./images/aks-local-app-workload.png"><img src="./images/aks-local-app-workload.png" alt="Sample application Deployment with one available replica and a running, ready pod in a team namespace" width="560" /></a>

In **Services and ingresses**, locate your team's `aks-container-1` Service. Its type should be **LoadBalancer** with an **External IP** from the reserved pool, such as `10.10.0.10` in this example. Leave the other services unchanged.

<a href="./images/aks-local-app-service.png"><img src="./images/aks-local-app-service.png" alt="Services view showing the team's aks-container-1 LoadBalancer Service assigned external IP 10.10.0.10" width="560" /></a>

### Task 5.5: Forward and Open the Application — Terminals 2 and 3

Keep the API proxy running in **Terminal 1**. In **Terminal 2**, start the application forward:

```bash
source "$HOME/.config/microhack/challenge06.env"
kubectl --kubeconfig "$AKS_KUBECONFIG" --context "$AKS_CONTEXT" \
  --namespace "$TEAM_NAMESPACE" port-forward \
  service/aks-container-1 8080:80 --address 127.0.0.1
```

Wait for `Forwarding from 127.0.0.1:8080` and **leave Terminal 2 running too**.

<a href="./images/aks-local-app-port-forward.png"><img src="./images/aks-local-app-port-forward.png" alt="Terminal showing the running application, assigned service IP, and active localhost port forward with a Codespaces port 8080 notification" width="560" /></a>

Use a **third Bash terminal** for the HTTP check, not either occupied terminal:

```bash
curl --fail --show-error http://127.0.0.1:8080/
```

The response should contain the sample application's HTML, including **Welcome to AKS container 1 on Azure Local**.

<a href="./images/aks-local-app-http-check.png"><img src="./images/aks-local-app-http-check.png" alt="Successful curl request to localhost port 8080 returning the sample application's HTML" width="560" /></a>

In Codespaces, open the **Ports** view, forward **8080** if it was not detected, and confirm its visibility is **Private** before selecting **Open in Browser**. Do not select **Make Public** in the notification shown above. Sign in to GitHub if prompted. Open that private application URL, not port 47011 and not the MetalLB VIP.

You should see the sample application's welcome page:

<a href="./images/aks-local-app-browser.png"><img src="./images/aks-local-app-browser.png" alt="Sample application welcome page opened through a Codespaces forwarded port 8080 URL" width="560" /></a>

If running this same workflow directly on a local workstation with Bash, Azure CLI, and `kubectl`, instead open **http://localhost:8080/** on that workstation. A Codespace's `localhost` is not your workstation's `localhost`; use its private Ports URL when working in Codespaces.

> [!IMPORTANT]
> Production clients reach a MetalLB VIP through configured network routing and the advertised service network. This lab's Arc proxy plus `kubectl port-forward` tunnels to an application pod through the Kubernetes API. Although the sample page mentions the cluster load balancer, a working page here verifies application access through that tunnel; it **does not validate the load-balancer network path**, ARP reachability, or routing to the VIP. No RDP session or static-route change is needed.

If the forward stops after a pod restart, confirm the rollout again and restart it in Terminal 2. If either terminal is closed, restart the proxy first and then the port-forward, sourcing `challenge06.env` in each replacement terminal.

### Task 5.6: Clean Up Only Your Team's Application

After recording your results and coordinating with teammates, press **Ctrl+C in Terminal 2** to stop the application forward. Keep Terminal 1's proxy running while deleting **only** the application resources in your team namespace:

```bash
source "$HOME/.config/microhack/challenge06.env"
kubectl --kubeconfig "$AKS_KUBECONFIG" --context "$AKS_CONTEXT" \
  --namespace "$TEAM_NAMESPACE" delete -f "$MANIFEST"
kubectl --kubeconfig "$AKS_KUBECONFIG" --context "$AKS_CONTEXT" \
  --namespace "$TEAM_NAMESPACE" get deployment,service,configmap,pods
```

The application Deployment, Service, ConfigMap, and pods should be gone (the namespace's automatically supplied `kube-root-ca.crt` ConfigMap can remain). Delete the namespace only if your team created it exclusively for this exercise and all teammates are finished:

```bash
source "$HOME/.config/microhack/challenge06.env"
kubectl --kubeconfig "$AKS_KUBECONFIG" --context "$AKS_CONTEXT" \
  delete namespace "$TEAM_NAMESPACE"
```

Do not delete shared resources, system namespaces, the AKS cluster, MetalLB, its IP pool, or another team's resources. Finally, stop the proxy with **Ctrl+C in Terminal 1** and remove the application forwarding entry from the Codespaces Ports view. Retain your Task 2 VM until its assessments and workshop work are complete; any VM cleanup must target only your own VM, not shared LocalBox infrastructure.


---

## Task 6: Wrap-up and Discussion

### 6.1 Review Key Learnings

After completing this challenge, you should understand:

✅ **Azure Arc as the Hybrid Bridge**
- Azure Local VMs are represented as Azure resources
- Enables unified management through Azure Resource Manager
- Supports Azure RBAC, tags, and policies for hybrid resources

✅ **Azure Local as Sovereign Private Cloud**
- Azure Local enables sovereign on-premises cloud infrastructure
- Arc Resource Bridge connects Azure Local to Azure management plane
- Self-service VM provisioning using Azure Portal (also available via CLI and Infrastructure as Code)

✅ **Security and Compliance**
- Connected guest management enables Azure services inside your VM's operating system
- Microsoft Defender for Cloud provides security coverage and recommendations for your VM
- Azure Update Manager assesses updates on that same VM without changing shared infrastructure

✅ **Deploying a container to your AKS cluster**
- Verified Microsoft Entra access prerequisites and connected through the Arc proxy
- Inspected organizer-prepared MetalLB extension health and the ARP address pool without changing them
- Deployed a containerized application from YAML in a unique team namespace
- Recorded the Kubernetes `LoadBalancer` Service's assigned external IP
- Opened the application through a private Codespaces port-forward, without RDP or route changes
- Distinguished tunneled application access from production load-balancer network-path validation
- Cleaned up only your team's application resources

### 6.2 Real-World Applications

Consider how these capabilities apply to sovereign cloud scenarios:

| Scenario | Azure Arc Capability |
|----------|---------------------|
| Data residency requirements | Keep data on-premises with Azure Local, manage from Azure |
| Regulatory compliance | Apply consistent policies across hybrid estate |
| Security monitoring | Unified threat detection with Defender for Cloud |
| Operational efficiency | Single control plane for hybrid management |
| Disaster recovery | Azure Site Recovery integration for failover |

### 6.3 Further Exploration

For additional learning, explore:

- [Azure Arc Jumpstart Scenarios](https://jumpstart.azure.com/)
- [Azure Local documentation](https://learn.microsoft.com/azure/azure-local/)
- [Microsoft Sovereign Cloud documentation](https://learn.microsoft.com/industry/sovereign-cloud/)

---

## Validation Checklist

Before completing this challenge, verify:

- [ ] You can navigate and understand the LocalBox hybrid environment in the Azure Portal
- [ ] You have deployed your own VM on Azure Local and verified that guest management is Enabled (Connected)
- [ ] You have verified Defender for Servers plan coverage, recorded MDE extension/onboarding status separately, and reviewed available recommendations or recorded that assessment is pending/not yet confirmed; a nonzero recommendation count is not required
- [ ] You have completed an Azure Update Manager assessment for your VM and reviewed its timestamp and results, including when no updates are pending
- [ ] You verified the organizer-prepared `arcnetworking` extension is Succeeded, MetalLB workloads are healthy, and `aks-pool` has the reserved ARP VIP range
- [ ] Your application rolled out successfully in your team's namespace and received an IP from that pool
- [ ] You opened the application using a Microsoft Entra Arc proxy and a private application port-forward, never exposing the API proxy
- [ ] You understand why this tunnel does not validate the production load-balancer network path and cleaned up only your team's application
- [ ] You understand how Azure Arc provides a unified control plane for sovereign hybrid scenarios

---

You successfully completed Challenge 6! 🚀🚀🚀
