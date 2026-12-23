# Challenge 7 - Operate the migrated workloads with Azure SRE Agent

[Previous Challenge](challenge-06.md) - **[Home](../Readme.md)** - [Next Challenge](challenge-08.md)

Duration: 115 minutes (allow extra time for first-time monitoring ingestion)

## Goal

Create and configure your own **Azure SRE Agent** in the portal. Use it to investigate Azure Monitor alerts from your migrated IIS and Apache workloads. Review a proposed restart for your IIS VM, approve it only if the action matches your lab scope, and verify that the site recovers. Restore Apache manually for comparison.

Use the [step-by-step walkthrough](../walkthrough/challenge-07/solution-07.md) for the portal settings, queries, and recovery checks.

## Observability Agent vs. SRE Agent

These are two offerings, not three separate agents: **Azure Copilot Observability Agent** has two operating models inside Azure Monitor. **Azure SRE Agent** is a separate service that can use Azure Monitor as an input.

| Offering | Setup and identity | What it does |
| --- | --- | --- |
| [Azure Copilot Observability Agent: on demand](https://learn.microsoft.com/azure/azure-monitor/aiops/observability-agent-overview) | No agent resource to deploy. You start a chat or deep investigation in Azure Monitor using your own Azure permissions. | Explores telemetry, investigates a supported alert or resource, and recommends next steps. For example, investigate why a VM alert fired. You carry out any fix. |
| [Azure Copilot Observability Agent resource (preview)](https://learn.microsoft.com/azure/azure-monitor/aiops/observability-agent-resource) | Deploy an Observability Agent resource with a managed identity, a configured scope, and optional custom instructions. The preview targets Application Insights, not new VM-only scopes. | Correlates related alerts in the background and can create Azure Monitor issues for the on-call team. It does not restart workloads or apply fixes. |
| [Azure SRE Agent](https://learn.microsoft.com/azure/sre-agent/overview) | Deploy an SRE Agent resource, grant its managed identity access, and connect your telemetry and incident sources. | Investigates incidents and can carry out permitted mitigations. For example, it can propose a VM restart and execute it after an **SRE Agent Administrator** approves it in **Review** mode. |

**The key difference is what gets automated:** Observability Agent can automate triage, not the fix. SRE Agent can automate both. Its [run mode](https://learn.microsoft.com/azure/sre-agent/run-modes) controls whether a supported infrastructure change waits for approval (**Review**) or can run without per-action approval (**Autonomous**). Neither mode grants extra Azure permissions.

**In this lab, use Azure SRE Agent in Review mode.** You won't deploy the Observability Agent resource. Azure Monitor still collects the signals and fires the alerts that SRE Agent investigates.

## What you'll configure

Use **one SRE Agent per learner**, in your assigned resource group. Connect your lab's telemetry and Azure Monitor alerts, and configure one **Review** response plan for your two alert rules. The agent's managed identity needs read access to your lab and, for the recovery exercise, permission to restart only your migrated IIS VM. You use your own training account to sign in and approve; do not share credentials or authorize actions on behalf of your Owner account.

Azure Monitor Agent (AMA) collects guest telemetry. The separate `id-mh-monitor-alerts` identity authorizes alert queries. Neither is the SRE Agent identity.

> [!IMPORTANT]
> Use the native Azure Monitor connection only in a dedicated training subscription. It uses subscription-level **Monitoring Contributor** and may show or automatically acknowledge another lab's alerts. Your response plan filters which alerts it investigates; it does not isolate the alert feed. Work only with your own alerts, agent, and resources.

## Workloads and authoritative signals

| Workload | Service | Authoritative alert signal |
| --- | --- | --- |
| Windows Server / IIS | `W3SVC` | Windows System event ID 7036 in Log Analytics |
| Ubuntu Linux / Apache | `apache2` | Absence of all matching `process.uptime` OpenTelemetry series |

The Linux alert monitors every process whose `"process.executable.name"` is `apache2`. It becomes true only when all matching Apache worker and parent process series are absent for the configured window. The Windows alert intentionally uses the Service Control Manager event instead of `w3wp.exe`; IIS application-pool idle shutdown can stop a worker process while the web service remains healthy.

The Windows rule detects a service-state transition, not continuous availability: its stopped event can age out and the alert can resolve even while IIS remains stopped. The Apache absence rule can also indicate a VM/telemetry failure. Prove service recovery using service state, local HTTP `200`, and telemetry, not alert status alone.

## Prerequisites and access assumptions

* Challenge 5 is complete and both migrated web VMs in `<YOUR-LAB-RESOURCE-GROUP>` are running.
* You can connect to both VMs through Azure Bastion and each site responds locally.
* Your learner account has **Owner on the Hack subscription**, not just subscription Reader. This allows provider registration and resource/RBAC creation; it also grants access to other learners' RGs, so work only in your assigned lab group.
* Before opening **Infrastructure monitoring**, create or reuse one user-assigned managed identity in the lab resource group for both migrated VMs. The [walkthrough](../walkthrough/challenge-07/solution-07.md#option-a-create-the-monitoring-foundation-with-code) includes creation commands and a small Bicep template.
* Grant that identity **Monitoring Reader** on the lab resource group for the migrated VMs and monitoring workspace. Do not grant the alert identity a subscription-scoped role.
* This user-assigned identity authorizes OpenTelemetry query-based and recommended alerts. It is separate from the VM's system-assigned identity used by Azure Monitor Agent; the portal doesn't automatically create the user-assigned alert identity.
* For the agent exercise, confirm access to [the SRE Agent portal](https://sre.azure.com/), `*.azuresre.ai`, and a region and model provider available in the creation wizard. Follow the instructor's [cost guidance](https://learn.microsoft.com/azure/sre-agent/pricing-billing). Sweden Central was used in the pilot. No separate Azure OpenAI resource or model deployment is needed.
* Verify **SRE Agent Administrator** on your own agent to approve actions. **SRE Agent Standard User** can chat and request actions but cannot approve. Subscription **Owner** alone is not SRE portal access. See the [walkthrough](../walkthrough/challenge-07/solution-07.md#learner-portal-access).

> [!IMPORTANT]
> SRE Agent has always-on and usage charges. Delete your lab agent when this challenge is complete. If the agent or a required approval is unavailable, use the manual investigation or recovery steps in the walkthrough.

## Monitoring models

| | OpenTelemetry metrics-based | Classic logs-based |
| --- | --- | --- |
| Store | Azure Monitor workspace | Log Analytics workspace |
| Query language | PromQL | KQL |
| Typical latency | Near real-time | 1-3 minutes |
| Cost model | Default metrics are free; added metrics can incur cost | Log ingestion and retention charges |
| Strength | Consistent Windows/Linux schema and low-latency metrics | Multi-VM views and same-workspace metric/log correlation |
| Limitation | Separate queries are required to correlate with logs; built-in multi-VM views are limited | Platform-specific counters and higher ingestion cost |

Enable metrics-based OpenTelemetry monitoring for both VMs. Collect the Windows `W3SVC` event through a separate Windows Event DCR into Log Analytics; classic performance collection is not required.

## Actions

1. **Check the baseline.** Verify that both sites return HTTP `200` and `W3SVC` starts automatically.
2. **Enable monitoring.** Use the walkthrough's Bicep or [manual portal path](../walkthrough/challenge-07/solution-07.md#option-b-create-or-reuse-the-foundation-in-the-portal) for the foundation. The portal steps list the names to enter when creating each resource. Onboard both VMs, enable Linux process metrics and Windows service-event collection, and verify the data arrives in your lab workspaces.
3. **Create your alerts.** Create the Apache PromQL absence rule and IIS KQL scheduled-query rule with the same lab-specific prefix. Use the lab email action group for both.
4. **Build your SRE Agent.** Create it in the portal, connect your lab's telemetry and Azure Monitor, and configure a **Review** response plan filtered by your alert prefix. Leave the quickstart plan off. Give the agent identity restart permission on the migrated IIS VM only.
5. **Trigger and investigate.** Stop Apache and IIS in a controlled manner, prove local HTTP failure, and look for the matching alerts and incident threads. If a matching alert doesn't start an investigation, start a chat with that alert's details and compare the agent's findings with your queries.
6. **Recover and clean up.** Use the built-in approval card for the proposed restart of your IIS VM only. If the card is unavailable or the action is blocked, start IIS manually. Restore Apache manually, verify both sites and their telemetry, and save your findings before deleting the agent.

## Success criteria

* Both VMs send default OpenTelemetry guest metrics to the explicitly selected Azure Monitor workspace in the lab resource group through their intended generated DCR associations.
* Linux `process.uptime` metrics include one or more `apache2` process series before the incident.
* Windows System event ID 7036 records for `W3SVC` are visible in the selected compatible Log Analytics workspace in the lab resource group.
* The Apache PromQL alert and IIS KQL alert are enabled, use the intended signals, and fire after the controlled failures.
* An inactive service and local HTTP failure prove user-visible impact on each VM; process or service telemetry alone isn't treated as a synthetic availability test.
* You configured your own SRE Agent and a lab-filtered Review plan, or recorded why the agent path was unavailable. Record whether each alert triggered an investigation or required starting one from chat.
* The AI-assisted or manual investigation distinguishes service failure from VM/platform failure and produces evidence-backed remediation with rollback and prevention guidance.
* Both sites return HTTP `200` and service/process telemetry returns. If the agent restarted IIS's VM, capture the approval and confirm the restart in Azure Activity Log; otherwise label the recovery manual. Record alert state separately from service recovery.
* Both recovered workloads are available for the path selection at the start of Challenge 8.

> [!NOTE]
> Azure Monitor automatically creates an `MA_<workspace-name>_<location>_managed` resource group for its workspace-managed DCR/DCE. This Azure-managed exception is not another learner-created lab group. Keep user-controlled monitoring resources in your assigned lab group; do not move or separately delete the service-managed internals.

## Learning resources

* [Metrics experience for virtual machines](https://learn.microsoft.com/azure/azure-monitor/vm/metrics-opentelemetry-guest)
* [Enable enhanced monitoring for an Azure VM](https://learn.microsoft.com/azure/azure-monitor/vm/tutorial-enable-monitoring)
* [Manage an Azure Monitor workspace](https://learn.microsoft.com/azure/azure-monitor/metrics/azure-monitor-workspace-manage)
* [Azure Monitor workspace access modes](https://learn.microsoft.com/azure/azure-monitor/metrics/azure-monitor-workspace-manage-access)
* [Enable VM monitoring with CLI, PowerShell, ARM, or Bicep](https://learn.microsoft.com/azure/azure-monitor/vm/vm-enable-monitoring)
* [Customize OpenTelemetry metrics for VMs](https://learn.microsoft.com/azure/azure-monitor/vm/metrics-opentelemetry-guest-modify)
* [OpenTelemetry guest OS metrics reference](https://learn.microsoft.com/azure/azure-monitor/vm/metrics-guest-reference)
* [PromQL for system and guest OS metrics](https://learn.microsoft.com/azure/azure-monitor/metrics/prometheus-system-metrics-best-practices)
* [Query-based metric alerts](https://learn.microsoft.com/azure/azure-monitor/alerts/alerts-query-based-metric-alerts-overview)
* [Create a user-assigned managed identity in the Azure portal](https://learn.microsoft.com/entra/identity/managed-identities-azure-resources/manage-user-assigned-managed-identities-azure-portal)
* [Assign Azure roles using the Azure portal](https://learn.microsoft.com/azure/role-based-access-control/role-assignments-portal)
* [Collect Windows events with Azure Monitor Agent](https://learn.microsoft.com/azure/azure-monitor/vm/data-collection-windows-events)
* [Create Azure Monitor log search alert rules](https://learn.microsoft.com/azure/azure-monitor/alerts/alerts-create-log-alert-rule)
* [Create and set up Azure SRE Agent](https://learn.microsoft.com/azure/sre-agent/create-and-set-up)
* [Connect Azure Monitor and configure a response plan](https://learn.microsoft.com/azure/sre-agent/automate-incidents)
* [Azure SRE Agent run modes and approval controls](https://learn.microsoft.com/azure/sre-agent/run-modes)
