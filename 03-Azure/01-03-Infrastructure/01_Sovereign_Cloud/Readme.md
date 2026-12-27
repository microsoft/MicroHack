# **Microsoft Sovereign Cloud Hackathon**

- [**Hackathon introduction**](#hackathon-introduction)
- [**Hackathon context**](#hackathon-context)
- [**Objectives**](#objectives)
- [**Recommended environment: GitHub Codespaces**](#recommended-environment-github-codespaces)
- [**Hackathon Challenges**](#hackathon-challenges)
- [**Contributors**](#contributors)

# Hackathon introduction

This Microsoft Sovereign Cloud Hackathon introduces engineers and architects to the core concepts, technical controls, and hands-on deployment models of Microsoft Sovereign Cloud offerings — across both Microsoft Sovereign Public Cloud and Microsoft Sovereign Private Cloud environments.

![image](./img/Microsoft_Sovereign_Cloud.png)

Participants will explore how to design and operate cloud workloads that meet sovereignty, regulatory, and compliance requirements, leveraging Azure native capabilities such as Policy, RBAC, encryption, confidential compute, and hybrid enablement through Azure Arc and Azure Local.

## Hackathon context

This Hackathon scenario walks through the use of Microsoft Sovereign Cloud technologies with a focus on the best practices and the design principles and some interesting challenges for real world scenarios. Specifically, this builds up to include working with different solutions around the Microsoft Sovereign Public Cloud and the Microsoft Sovereign Private Cloud,

- [Microsoft Sovereign Cloud](https://www.microsoft.com/ai/sovereign-cloud?msockid=35d465bce58561e42620737ce487605e)
- [Cloud Adoption Framework - Digital sovereignty adoption](https://learn.microsoft.com/en-us/azure/cloud-adoption-framework/sovereignty/executive-strategy?tabs=overview)
- [Microsoft Sovereign Cloud documentation](https://learn.microsoft.com/industry/sovereign-cloud/)
- [What is Sovereign Public Cloud?](https://learn.microsoft.com/azure/azure-sovereign-clouds/public/overview-sovereign-public-cloud)
- [Sovereign Private Cloud](https://learn.microsoft.com/industry/sovereign-cloud/sovereign-private-cloud/overview-sovereign-private-cloud)
- [Digital sovereignty](https://learn.microsoft.com/industry/sovereign-cloud/overview/digital-sovereignty)
- [Sovereign Landing Zone (SLZ)](https://learn.microsoft.com/industry/sovereign-cloud/sovereign-public-cloud/sovereign-landing-zone/overview-slz?tabs=hubspoke)
- [Azure Policy](https://learn.microsoft.com/azure/governance/policy/overview)
- [Azure encryption overview](https://learn.microsoft.com/azure/security/fundamentals/encryption-overview)
- [Azure Confidential Computing Overview](https://learn.microsoft.com/azure/confidential-computing/overview)
- [Azure Local](https://learn.microsoft.com/azure/azure-local/)
- [Azure Arc](https://learn.microsoft.com/azure/azure-arc/)
- [Designing for cloud sovereignty with Radius and Dapr](https://techcommunity.microsoft.com/blog/linuxandopensourceblog/designing-for-cloud-sovereignty-with-radius-and-dapr/4535067)

## Objectives

After completing this Hackathon you will:

- Enforce sovereign cloud controls in Azure using native platform capabilities (Policy, RBAC, region restrictions).
- Protect data through encryption at rest, in transit, and in use (CMK, TLS, ACC).
- Operate a sovereign hybrid cloud environment by connecting local infrastructure using Azure Arc and Azure Local.
- Deploy one adaptive application model across Azure-managed and self-managed Kubernetes environments using federated Radius control planes.

## Recommended environment: GitHub Codespaces

Use **GitHub Codespaces with the Azure / Infra / Sovereign Cloud devcontainer** throughout all seven challenges. It provides VS Code in your browser with Azure CLI, PowerShell, Docker, `kubectl`, Radius CLI and the other lab tools, without requiring Windows or local installations. Continue to use the Azure portal for portal-based tasks.

### Set up codespaces (recommended)

1. Sign in with a **personal GitHub account**. Optionally set **Settings > Codespaces > Default idle timeout** at [github.com/settings/codespaces](https://github.com/settings/codespaces) **before creating the Codespace**. The default is 30 minutes; you can choose 5-240 minutes, subject to organization policy. The setting applies to new Codespaces.
2. Open the **repository home page**, [microsoft/MicroHack](https://github.com/microsoft/MicroHack), while signed in to GitHub:

   - Above the file list, select the green **Code** button, then the **Codespaces** tab. This is the repository's Code menu, not a menu inside VS Code.

     <a href="https://docs.github.com/assets/images/help/codespaces/who-will-pay.png"><img src="https://docs.github.com/assets/images/help/codespaces/who-will-pay.png" alt="GitHub documentation example of the Code menu with the Codespaces tab selected" width="420"></a>

   - In the **top-right corner of the Codespaces tab**, select **...**, then **New with options**. Do not use the quick-create button: this repository has multiple devcontainers, and you need to choose the Sovereign Cloud one.

     <a href="https://docs.github.com/assets/images/help/codespaces/default-machine-type.png"><img src="https://docs.github.com/assets/images/help/codespaces/default-machine-type.png" alt="GitHub documentation example showing the Codespaces three-dot menu and New with options" width="420"></a>

   These two navigation screenshots are examples from [GitHub's Codespaces documentation](https://docs.github.com/en/codespaces/developing-in-a-codespace/creating-a-codespace-for-a-repository#creating-a-codespace-for-a-repository); repository names and existing Codespaces may differ. If the **Codespaces** tab is missing, check that you are signed in. Alternatively, open [Create a codespace](https://github.com/codespaces/new), select **microsoft/MicroHack**, and continue with the options below.

3. Select **Azure / Infra / Sovereign Cloud** and **2-core**, then **Create codespace**. Wait for setup to finish before using the terminal.

   ![Codespace creation options showing the Sovereign Cloud devcontainer and a 2-core machine](./img/codespaces-create.png)

4. In **Terminal > New Terminal**, sign in to Azure with your workshop account and select the subscription shown in the Hackathon Console. You do not need to enter a tenant ID; the workshop account belongs to a single tenant.

   ```bash
   az login --use-device-code
   az account set --subscription "<Subscription ID>"
   az account show --query "{Account:user.name,Subscription:name,Tenant:tenantId}" --output table
   ```

   Open the device-login URL printed by Azure CLI and enter its **device code**. Sign in with your **hacker account**, using the **Temporary Access Pass (TAP)** from the Console when prompted. The TAP and device code are different; never put either in files or commands. Use a private browser window if necessary to avoid signing in with your normal work account. Confirm that the displayed account and subscription match your workshop details before continuing. For bring-your-own-subscription labs, use your own Azure identity instead.
5. Use this same Codespace for all challenges. The Explorer opens at the Sovereign Cloud folder, with the repository already cloned. Use **Bash** for Challenges 1-3 and 7; for Challenges 4-5, open a terminal and run `pwsh` to enter **PowerShell 7**. Challenge 6 is primarily portal-based.

### Terminals, breaks and saved work

- **Multiple terminals:** use **Terminal > New Terminal** or the terminal panel's **+** button. In Challenge 7, leave the two site tunnels running in one Bash terminal and work in another. They share files and networking, **not shell variables**; initialize the required variables in each terminal as directed.
- **After a restart:** saved files persist when a Codespace stops, but running processes, tunnels and shell variables do not. Save non-secret variable assignments in a file (for example `~/challenge-07-env.sh`), then reload them with `source ~/challenge-07-env.sh` in each new Bash terminal. For PowerShell, use a `.ps1` file and dot-source it. Recheck Azure sign-in and restart tunnels. Do not save TAPs, tokens or passwords in these files or commit credentials.
- **Finish for the day:** use the Command Palette's **Codespaces: Stop Codespace**, or stop it at [github.com/codespaces](https://github.com/codespaces). Closing the browser tab alone does not stop it immediately. When the event is over, download any work you want to keep and delete the Codespace; stopped Codespaces still consume storage and are subject to automatic deletion after their retention period.

**Included usage:** GitHub Free personal accounts include **120 core-hours per month**, equivalent to **60 hours (3,600 minutes) on a 2-core machine**, plus **15 GB-months of storage**. Larger machines consume compute allowance faster. Check your remaining allowance before the event: custom container images and Docker data also consume storage, and a longer idle timeout uses more compute. Azure resource costs are separate; stopping the Codespace does not stop Azure resources.

Sources: [Codespaces timeout](https://docs.github.com/en/codespaces/setting-your-user-preferences/setting-your-timeout-period-for-github-codespaces) · [Included usage and billing](https://docs.github.com/en/billing/concepts/product-billing/github-codespaces) · [Devcontainer configuration](https://github.com/microsoft/MicroHack/blob/main/.devcontainer/03-azure-01-03-infrastructure-01-sovereign-cloud/devcontainer.json).

**Alternatives:** a local workstation with the required tools remains supported. Azure Cloud Shell (Bash) can be used for individual CLI tasks, but is not the recommended end-to-end environment: [idle sessions end after 20 minutes](https://learn.microsoft.com/azure/cloud-shell/faq-troubleshooting), losing shell variables and running tunnels, and [no Docker daemon is available](https://learn.microsoft.com/azure/container-registry/container-registry-authentication#use-az-acr-login-without-docker-daemon) for Challenge 4's policy generation.

## Hackathon challenges

| Challenge | Topic    | Challenge | Solution | Duration  | Maker     |
|:---------:|----------|-----------|----------|-----------|-----------|
| 1         | Using Azure native platform controls (e.g. Policy, RBAC etc) to enforce sovereign controls in the public cloud | [Challenge](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/challenges/challenge-01.md) | [Solution](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-01/solution-01.md) | 45 min | Jan Egil Ring |
| 2         | Encryption at rest with Customer Managed Keys in Azure Key Vault | [Challenge](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/challenges/challenge-02.md) | [Solution](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-02/solution-02.md) | 30 min | Ye Zhang |
| 3         | Encryption in transit - enforcing TLS | [Challenge](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/challenges/challenge-03.md) | [Solution](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-03/solution-03.md) | 30 min | Ye Zhang |
| 4         | Runtime attestation with Confidential and Standard ACI | [Challenge](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/challenges/challenge-04.md) | [Solution](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-04/solution-04.md) | 30-45 min | Murali Rao Yelamanchili / Ye Zhang |
| 5         | Encryption in use with Confidential VMs/Node Pools in Azure Kubernetes Service (AKS) | [Challenge](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/challenges/challenge-05.md) | [Solution](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-05/solution-05.md) | 30 min | Murali Rao Yelamanchili / Ye Zhang |
| 6         | Operating Sovereign in a hybrid environment with Azure Local and Azure Arc | [Challenge](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/challenges/challenge-06.md) | [Solution](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-06/solution-06.md) | 60-90 min | Jan Egil Ring / Thomas Maurer |
| 7         | Adaptive Apps across sovereign Azure and private-cloud environments with Radius | [Challenge](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/challenges/challenge-07.md) | [Solution](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-07/solution-07.md) | 60 min | Dylan de Jong / Jan Egil Ring / Wesley Backelant |

### General prerequisites

This Hackathon has a few but important prerequisites

In order to use the Hackathon time most effectively, the following tasks should be completed prior to starting the session.

> [!NOTE]
> For eligible Microsoft-hosted events, use the [Hacks Console runbook](resources/hosted-events/readme.md). Console automatically deploys/reuses LocalBox and the shared Challenge 5/7 cluster. The event can start as soon as the LocalBox host VM is deployed: Challenges 1 to 5 and 7 are available immediately, while the Azure Local build, LocalBox preparation and infrastructure health tests continue on LocalBox-Client. Challenge 6 is available once **Shared LocalBox Status** reports ready, typically 10 to 12 hours after the global deployment starts (up to about 20 hours when the VM image download is slow; see [LocalBox readiness](resources/hosted-events/readme.md#localbox-readiness-for-challenge-6)). No routine Client login or manual preparation is required. Event leads still verify participant access and Defender cloud reporting. Outside those events, use [manual infrastructure setup](resources/manual-setup/readme.md), then run preparation and health checks explicitly.

1. For hosted events, the hacker account and assigned Azure subscription/resource group from the Hackathon Console; otherwise, your own Azure subscription with Owner RBAC rights at the subscription level
2. The resource, policy and role-assignment permissions specified by each challenge in your assigned scope
3. Access to the prepared Azure Arc Jumpstart LocalBox environment if completing Challenge 6; the organizer must complete the [participant-access, guest-management and Defender readiness checks](resources/localbox/manual-preparation.md#step-6-test-the-environment). Participants still create their own Windows VM and challenge workloads.
4. The [recommended Codespaces environment](#recommended-environment-github-codespaces), or a local workstation with [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) and the tools listed in each walkthrough
5. Challenges 5 and 7: `kubectl`, `kubelogin`, `jq` and the [Radius CLI](https://docs.radapp.io/getting-started/install/) (included in the Sovereign Cloud devcontainer)

### Compute for Challenges 5 and 7: one shared cluster

Challenges 5 and 7 run on **one AKS cluster for the whole event**, not one cluster per participant. Participant labs deploy **no virtual machines**, so they need no VM quota and finish in about a minute. The event-wide hook (`global-event-deploy.ps1`, or [`deploy-shared-platform.ps1`](resources/manual-setup/shared-platform/deploy-shared-platform.ps1) for self-hosted events) deploys the cluster once and then prepares it for every participant:

| Per participant | Purpose | Guardrails |
| --- | --- | --- |
| `lab-<id>` namespace | Challenge 5 workloads on the shared confidential pool | Azure RBAC Writer for that participant only, Pod Security **baseline**, quota (2 LoadBalancers), network policy that blocks other labs |
| `lab-<id>-azure` and `lab-<id>-edge` namespaces | One [vCluster](https://www.vcluster.com/docs/) each: the participant's Challenge 7 "Azure" and "edge" sites, each with its own API server | Same guardrails; the participant is cluster administrator only inside the virtual clusters |

The cluster uses Microsoft Entra ID only (local accounts disabled), Azure RBAC for Kubernetes and the Azure Policy pod security baseline. Reading a node's vTPM for Challenge 5 needs a privileged pod, so the organizer runs one **attestation agent per confidential node** in `cc-system`; participant pods stay unprivileged and ask the agent on their own node for a fresh MAA token.

**Sizing** (from [`shared-platform.ps1`](labautomation/shared-platform.ps1)): about 1 general-purpose vCPU and 0.25 confidential vCPU per participant, plus two system nodes. For 50 participants that is two 4-vCPU system nodes, an autoscaling general pool of 4 to 7 eight-vCPU nodes and two eight-vCPU AMD SEV-SNP nodes: roughly **60 to 80 vCPUs for the event instead of 800**.

**Compute preflight.** Every pool tries the sizes in [`compute-candidates.json`](labautomation/compute-candidates.json) in order: any AMD SEV-SNP family for the confidential pool (DCas, DCads, ECas, ECads, v5 or v6) and several general families. Regions are the Console's preferred locations first, then EU/EEA and UK fallbacks. Before deploying, the hook prints one row per candidate with the reason it was skipped, so organizers can tell the three common failures apart:

| Status | Meaning | What helps |
| --- | --- | --- |
| `not offered` | The size is not listed for the subscription in that region. | Another candidate or region (automatic). |
| `restricted` | Listed but `NotAvailableForSubscription` for this subscription. | A subscription access request; quota does not help. |
| `quota short` | Offered, but the family has too little quota. | A quota request; the hook requests it once when no region fits. |
| `region rejected` | ARM refuses AKS in that region for this subscription (for example "not accepting new customers"). | Another region (automatic). |

The selected cluster is never relocated: reruns keep its region and sizes and only add nodes or participants. A shared-platform failure does not stop the event; the hook still deploys LocalBox, participants see **Shared AKS Status: Not ready** and can start Challenges 1 to 4, and a rerun converges the platform.

Challenge 4 independently deploys ACI/ACR in **North Europe**, the walkthrough's validated Confidential ACI region. It uses no VM-family quota. Confirm Confidential ACI quota/capacity separately; it is the remaining per-subscription limit, which is why `labsPerSubscription` stays at 2 until larger Confidential ACI quotas are approved. Shared automation registers `Microsoft.ContainerInstance` and `Microsoft.ContainerRegistry`.

Regional fallback stays within the EU/EEA and the UK. The Azure Local/custom-location registration defaults to **Australia East**, independently of the LocalBox host and the shared cluster's region. Keep Challenge 1 exercise assignments in **DoNotEnforce** except for the explicitly scoped enforcement test. See the [regional policy and retry guidance](resources/hosted-events/readme.md#participant-regions-and-exercise-policies) before changing an event's locations.
### Cost estimates

The main cost driver for this Hackathon is virtual machines:

- **LocalBox** cost is approximately 100-110 USD per instance per day. Hosted events now share **one instance across all event subscriptions**: Console's global-deployment estimate is **USD 110/day per event**, not per subscription, separate from participant costs. Re-import the updated content pack to enable the global hook. For hosted events, schedule provisioning at least 24 hours ahead and budget for preparation time; avoid leaving it running for a week by default. Validate that the single instance has capacity for the whole event. Follow the [hosted-event budget guidance](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/resources/hosted-events/readme.md).
- **Challenges 5 and 7** share **one cluster per event**. For 50 participants, Linux PAYG compute is roughly two D4s v5 system nodes, four to seven D8s v5 general nodes (autoscaling) and two DC8as v6 confidential nodes: about **USD 70-110 per day** for the whole event, before LoadBalancers, public IPs and disks. Smaller events scale the pools down automatically. The Console's global estimate is **USD 200/day per event**: LocalBox plus the shared cluster.
- **Per participant**, only Challenge 4's two 1-vCPU/2-GiB ACI groups, a Basic ACR and the Key Vault and storage from Challenges 2 and 3 remain: the Console estimate is **USD 5/day**. ACI duration, confidential pricing, builds and egress can change it; validate a regional Pricing Calculator estimate before approval.
For a 50-participant event this is roughly USD 450-550 per day in total (about USD 250 for participants, USD 90 for the shared cluster and USD 110 for LocalBox), compared with USD 1,750-2,250 per day when every participant had a dedicated cluster. This is a cost illustration, not evidence that one LocalBox supports 50 concurrent participant VMs; verify capacity before delivery.
There will also be smaller costs for services such as Key Vault, storage, and monitoring. Hosted Console setup automatically enables **Defender for Servers P2 and Endpoint protection on every event subscription**. Budget separately for P2 charges on covered servers during preparation and delivery; the infrastructure estimates above do not include them. Manual/BYOS organizers enable their approved plan separately. Removing lab resource groups does not reset subscription-level Defender settings.
An Azure Pricing Calculator estimate is available [here](https://azure.com/e/1a7aec76a3e049cba57cda6742025373).
This estimate can be adjusted for fewer/more students, running the VMs shorter/longer and adding additional services if desired.

If you plan to run this Hackathon in your own subscription on a limited budget, skip the optional Challenge 6 environment and remove the participant resource group immediately after finishing the event.

### Existing event migration

Events provisioned before the shared platform have one AKS cluster, K3s VM and Bastion per participant in each participant resource group. The new hooks do not delete them. Use a fresh event, or finish running events on their existing labs and remove those resource groups afterwards; the shared platform does not reuse them. Participant credentials from the old design (`Sovereign Lab AKS Cluster`, `Sovereign Lab K3s VM`, `Sovereign Lab Bastion`) are not produced any more.
## Contributors

- Thomas Maurer [GitHub](https://github.com/thomasmaurer); [LinkedIn](https://www.linkedin.com/in/thomasmaurer2/)
- Jan Egil Ring [GitHub](https://github.com/janegilring); [LinkedIn](https://www.linkedin.com/in/janegilring/)
- Murali Rao Yelamanchili [GitHub](https://github.com/yelamanchili-murali); [LinkedIn](https://www.linkedin.com/in/muraliyelamanchili/)
- Ye Zhang [GitHub](https://github.com/zhangyems); [LinkedIn](https://www.linkedin.com/in/ye-zhang-497b96a7/)
