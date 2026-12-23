![image](img/1920x300_EventBanner_MicroHack_Migrate_wText.jpg)

# Migrate and Secure to be ready for AI Ops

*From secure migration to agent-assisted cloud operations.*

- [**Hack introduction**](#hack-introduction)
- [**Hack context**](#hack-context)
- [**Objectives**](#objectives)
- [**Hack challenges**](#hack-challenges)
- [**Contributors**](#contributors)

<a id="hack-introduction"></a>

# Hack introduction

This Hack follows an end-to-end datacenter modernization journey. It combines **Azure Catalyst (formerly Azure Migrate)**, security controls, Azure Monitor, intelligent operations, and a deliberate PaaS replatform. Catalyst's guided project overview uses **Discover, Decide, Plan, and Execute**. Existing Azure Migrate projects and the native Hyper-V replication workflow still work; reuse your assigned project rather than creating a second one for the new experience.

This lab is not a complete migration-factory or application-modernization program. Use the following articles as foundational reading:

* [Azure Migrate security baseline](https://learn.microsoft.com/en-us/security/benchmark/azure/baselines/azure-migrate-security-baseline)
* [What's new in Azure Catalyst](https://learn.microsoft.com/en-us/azure/migrate/whats-new?view=migrate)
* [Plan migration waves](https://learn.microsoft.com/en-us/azure/migrate/how-to-configure-wave-plan?view=migrate)
* [Azure VM assessment overview](https://learn.microsoft.com/en-us/azure/migrate/concepts-assessment-calculation)
* [Azure Catalyst web-app migration support matrix](https://learn.microsoft.com/en-us/azure/migrate/concepts-migration-webapps?view=migrate)
* [Azure Arc-enabled Extended Security Updates](https://learn.microsoft.com/en-us/windows-server/get-started/extended-security-updates-deploy)

Optional follow-up reading:

* [Support matrix for Hyper-V migration](https://learn.microsoft.com/en-us/azure/migrate/migrate-support-matrix-hyper-v-migration)
* [Hyper-V migration architecture](https://learn.microsoft.com/en-us/azure/migrate/hyper-v-migration-architecture)
* [Azure Catalyst agent for migration planning](https://learn.microsoft.com/en-us/azure/migrate/azure-copilot-migration-agent?view=migrate)
* [Trusted Launch and Confidential VM migration](https://learn.microsoft.com/en-us/azure/migrate/migrate-to-trusted-launch-virtual-machines-with-azure-migrate?view=migrate)
* [Azure Catalyst troubleshooting guide](https://learn.microsoft.com/en-us/azure/migrate/troubleshoot-general)
* [Create and set up Azure SRE Agent](https://learn.microsoft.com/azure/sre-agent/create-and-set-up)
* [Deploy files to Azure App Service](https://learn.microsoft.com/en-us/azure/app-service/deploy-zip)

<a id="hack-context"></a>

# Hack context

The Hack follows a coherent modernization storyline:

1. **Discover** the Hyper-V-hosted servers, software inventory, and application boundaries.
2. **Decide** by comparing cost, readiness, and business value across migration strategies.
3. **Plan** the target VM sizes, dependencies, and cutover sequence.
4. **Execute** a direct Hyper-V server migration to Azure IaaS, with test migrations before cutover.
5. **Secure** the migrated environment.
6. **Operate** with Azure Monitor and a learner-configured Azure SRE Agent that investigates alerts and proposes recovery for review.
7. **Replatform** the selected static IIS or Apache workload to Azure App Service and evaluate the optimal production hosting target.

Each learner receives one pre-created resource group, shown as `<YOUR-LAB-RESOURCE-GROUP>` in these instructions. It contains both the simulated on-premises environment and the migration destination: the source VNet (`10.1.0.0/16`) hosts a Hyper-V server with four nested VMs, while the destination VNet (`10.2.0.0/16`) receives the migrated web VMs. Both networks retain NAT Gateway outbound connectivity and Azure Bastion access. Fresh Console labs use the learner number from the RG name: for example, `rg-labuser-0013` receives the host `mh-0013-hv`. Existing Console labs and nonstandard Console RG names retain their deterministic hash-based names; retries never rename resources. For either deployment option, use the actual resource names supplied for your lab.

Instructors predeploy only the Challenge 1 infrastructure, using either Hackbox Console or the [manual Azure deployment](resources/README.md#option-2-manual-deployment), and verify all four nested VMs and both web dashboards before handoff. Completed Console deployment reruns reuse that baseline without restarting source guests that migration may have stopped. Discovery, assessment, migration, monitoring, and App Service remain learner exercises. In the final challenges, each team operates and manually replatforms either the migrated Windows/IIS workload or the migrated Ubuntu/Apache workload, keeping all user-controlled resources in the same lab resource group.

> [!NOTE]
> Screenshots throughout the Hack are illustrative. Older images and installers may still say **Azure Migrate** or show legacy navigation. Use the written steps and linked Microsoft Learn pages for current navigation, and the lab dashboard for the assigned subscription, resource group, host name, and credentials. For manual deployments, use the equivalent details provided securely by your instructor. Do not create separate source and destination resource groups or delete the lab resource group during Challenges 2–8.

The Hyper-V discovery and migration design is described here:

* [Hyper-V server discovery support](https://learn.microsoft.com/en-us/azure/migrate/migrate-support-matrix-hyper-v)
* [Migrate Hyper-V VMs](https://learn.microsoft.com/en-us/azure/migrate/tutorial-migrate-hyper-v)

# Objectives

After completing this Hack, you will be able to:

* Compare rehosting with a PaaS-preferred strategy using a Catalyst business case, including cost assumptions and Azure Value Uplift.
* Use readiness, sizing, and dependency evidence to plan and execute a direct Hyper-V VM migration to Azure.
* Apply security practices to migrated workloads.
* Enable OpenTelemetry VM metrics, DCR-based Windows event collection, and service-specific alerting.
* Create an Azure SRE Agent in the portal, connect lab telemetry and Azure Monitor, and configure a Review response plan for IIS and Apache incidents.
* Review an agent-proposed IIS VM restart, compare it with manual Apache recovery, and verify both services with evidence from the VMs and Azure Monitor.
* Select an IIS or Apache workload and manually replatform its static content to the appropriate Windows or Linux App Service target with ZIP deployment.
* Explain why Azure Storage static website hosting or Azure Static Web Apps can be a better production target for a static workload.

<a id="hack-challenges"></a>

# Hack challenges

## General prerequisites

Complete these prerequisites before the session:

* A Microsoft Entra ID tenant.
* At least one Azure subscription.
* A Microsoft Entra learner account with **Owner on the Hack subscription**, assigned by Hackbox Console or the manual organizer, so additional resource providers can be registered during the exercises. RG Owner with subscription Reader is not sufficient when providers are not preregistered. The instructor must also arrange the [Microsoft Entra prerequisites for appliance registration](https://learn.microsoft.com/en-us/azure/migrate/prepare-azure-accounts?view=migrate), regional quota, and approval for optional Defender plans.
* A client network and browser that support the Azure portal, Azure Bastion, and Azure Cloud Shell.
* A ready lab deployment and connection details from Hackbox Console or the instructor. Instructors should follow the [deployment instructions](resources/README.md) before the session; fresh predeployment can take 35–90+ minutes.

> [!WARNING]
> Subscription Owner also permits modifying other learners' resource groups and shared subscription settings. Work only in your assigned lab RG and follow the instructor's approval and cost guidance; separate RGs do not provide security isolation with this role.

Challenge 7 uses a dedicated training subscription, an instructor-approved Azure SRE Agent region and budget, and browser access to [the SRE Agent portal](https://sre.azure.com/) and `*.azuresre.ai`. Learners need **SRE Agent Administrator** on their own agents to configure the exercise and approve actions. The walkthrough includes manual investigation and recovery if the agent or approval gate is unavailable. No separate Azure OpenAI deployment is required.

## Challenges

* [Challenge 1 - Prerequisites and landing zone preparation](challenges/challenge-01.md) **<- Start here**
* [Challenge 2 - Discover Hyper-V virtual machines for migration](challenges/challenge-02.md)
* [Challenge 3 - Create a business case](challenges/challenge-03.md)
* [Challenge 4 - Assess VMs for the migration](challenges/challenge-04.md)
* [Challenge 5 - Migrate Hyper-V virtual machines to Azure](challenges/challenge-05.md)
* [Optional Challenge 6 - Secure on Azure](challenges/challenge-06.md)
* [Challenge 7 - Operate the migrated workloads with Azure SRE Agent](challenges/challenge-07.md)
* [Challenge 8 - Replatform a migrated web workload to Azure App Service](challenges/challenge-08.md)

## Solutions - Spoiler warning

* [Solution 1 - Prerequisites and landing zone preparation](./walkthrough/challenge-01/solution-01.md)
* [Solution 2 - Discover Hyper-V virtual machines for migration](./walkthrough/challenge-02/solution-02.md)
* [Solution 3 - Create a business case](./walkthrough/challenge-03/solution-03.md)
* [Solution 4 - Assess VMs for the migration](./walkthrough/challenge-04/solution-04.md)
* [Solution 5 - Migrate Hyper-V virtual machines to Azure](./walkthrough/challenge-05/solution-05.md)
* [Optional Solution 6 - Secure on Azure](./walkthrough/challenge-06/solution-06.md)
* [Solution 7 - Operate the migrated workloads with Azure SRE Agent](./walkthrough/challenge-07/solution-07.md)
* [Solution 8 - Replatform a migrated web workload to Azure App Service](./walkthrough/challenge-08/solution-08.md)

## Contributors

* Nils Bankert [GitHub](https://github.com/nilsbankert); [LinkedIn](https://www.linkedin.com/in/nilsbankert/)
* Andreas Schwarz [LinkedIn](https://www.linkedin.com/in/andreas-schwarz-7518a818b/)
* Christian Thönes [GitHub](https://github.com/cthoenes); [LinkedIn](https://www.linkedin.com/in/christian-t-510b7522/)
* Stefan Geisler [GitHub](https://github.com/StefanGeislerMS); [LinkedIn](https://www.linkedin.com/in/stefan-geisler-7b7363139/)
