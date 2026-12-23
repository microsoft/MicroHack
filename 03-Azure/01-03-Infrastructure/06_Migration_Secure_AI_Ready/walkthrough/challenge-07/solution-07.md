# Walkthrough Challenge 7 - Operate the migrated workloads with Azure SRE Agent

[Previous Challenge Solution](../challenge-06/solution-06.md) - [**Home**](../../Readme.md) - [Next Challenge Solution](../challenge-08/solution-08.md)

Duration: 115 minutes (allow extra time for first-time monitoring ingestion)

You'll set up monitoring and build your own SRE Agent in the portal, then run two controlled incidents. To spend more time on the agent, use the [Bicep path](#option-a-create-the-monitoring-foundation-with-code) for the monitoring foundation. If your VMs already have the required monitoring and both lab-specific alert rules, verify the baseline and go straight to [Task 4](#task-4-create-and-configure-your-sre-agent-25-minutes). You configure the agent yourself either way.

For the difference between the two offerings, see [Observability Agent vs. SRE Agent](../../challenges/challenge-07.md#observability-agent-vs-sre-agent). You don't need an Observability Agent resource for this walkthrough.

## Task 1: Validate both workloads and complete preflight (10 minutes)

Record your subscription ID, both migrated VM names, their region, and their Azure resource IDs (**VM > Properties > Resource ID**). Use the actual lab group from the platform dashboard throughout. For names containing `<lab-suffix>`, use your learner number (for example `0013` from `rg-labuser-0013`) or an instructor-provided unique suffix. Set your alert prefix to `mh7-<your-lab-resource-group>-`, for example `mh7-rg-labuser-0013-`. You'll use the same prefix for both alert names and the agent's response-plan filter. Connect to each VM with Azure Bastion. Monitoring was not preconfigured in Challenge 1.

### Windows/IIS baseline

Run in Windows PowerShell as administrator:

```powershell
$service = Get-Service -Name W3SVC
$response = Invoke-WebRequest -Uri 'http://localhost/' -UseBasicParsing -TimeoutSec 10

$service | Select-Object Name, Status, StartType
$response | Select-Object StatusCode

if ($service.Status -ne 'Running' -or $response.StatusCode -ne 200) {
    throw 'The IIS baseline is not healthy.'
}
```

Check that `StartType` is `Automatic` before the incident. If needed, run `Set-Service -Name W3SVC -StartupType Automatic` and verify the setting again. Record the current boot time with `(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().ToString('o')`.

### Linux/Apache baseline

Run in Bash:

```bash
set -euo pipefail

sudo systemctl is-active apache2
http_status=$(curl --fail --silent --show-error --max-time 10 --output /dev/null \
  --write-out '%{http_code}' http://localhost/)
printf 'HTTP %s\n' "$http_status"
if [[ "$http_status" != 200 ]]; then
  echo "Expected HTTP 200 from the local Apache site." >&2
  exit 1
fi
pgrep -a -x apache2
```

Opening each page before the incident both proves the baseline and warms IIS/Apache. Keep both Bastion sessions available for the recovery task.

### Learner portal access

- Sign in with the training account that has **Owner on the Hack subscription**. That role lets you create the agent and assign Azure roles, but does not grant SRE chat or approval access. Confirm that your browser can reach [sre.azure.com](https://sre.azure.com/) and `*.azuresre.ai`.
- The creator normally receives **SRE Agent Administrator** on the new agent. For this exercise, use that role to configure the agent and approve its actions. **SRE Agent Standard User** can chat and request actions but cannot approve; **SRE Agent Reader** can only view. Assign these roles to the **learner account**, not the agent identity, and only on the individual agent. See [SRE Agent user roles](https://learn.microsoft.com/azure/sre-agent/user-roles).
- Use an instructor-approved region/model provider and [budget](https://learn.microsoft.com/azure/sre-agent/pricing-billing). Sweden Central worked in the pilot. Agent charges can continue while you're not using it; delete it in Task 6. No separate Azure OpenAI deployment is required. If the agent can't be deployed, continue with the manual investigation and recovery in Tasks 5 and 6.

## Task 2: Enable modern infrastructure monitoring (25 minutes)

Azure Monitor provides two different guest-monitoring models:

| | OpenTelemetry metrics-based | Classic logs-based |
| --- | --- | --- |
| Data store | Azure Monitor workspace | Log Analytics workspace |
| Query | PromQL | KQL |
| Latency | Near real-time | Typically 1-3 minutes |
| Cost | Default metric set is free; additional metrics can incur cost | Standard log ingestion and retention charges |
| Best fit | New deployments and consistent Windows/Linux metrics | Multi-VM views and single-query metric/log correlation |
| Current limitation | Metrics and logs require separate queries; built-in multi-VM views are limited | Platform-specific counters and higher ingestion cost |

Use the recommended OpenTelemetry experience for both VMs. Windows also needs Log Analytics for the authoritative service-control event; this challenge doesn't query classic performance tables.

### What you are creating

| Resource | Purpose |
| --- | --- |
| Azure Monitor workspace `amw-mh-<lab-suffix>` | Stores OpenTelemetry metrics for PromQL; enable resource-context access. |
| Log Analytics workspace `law-mh-monitoring` | Stores Windows events in the `Event` table for KQL. |
| User-assigned identity `id-mh-monitor-alerts` | Lets alert rules read monitoring data independently of your user account. |
| Monitoring Reader assignment on the lab RG | Covers the identity's access to both VMs and the workspaces; never assign Owner to this identity. |
| Action group `ag-mh-operators` | Sends notifications to an inbox you can actually read. A training-account UPN might not receive mail. |
| DCR `dcr-iis-service-events` and its Windows VM association | Collect System event 7036 into Log Analytics. |

Choose **one** foundation setup path below. Both paths still require VM onboarding and service-specific alert creation later. Neither changes Defender plans, grants subscription roles to identities, or creates another learner RG.

Azure Monitor automatically creates an `MA_<workspace-name>_<location>_managed` resource group containing its workspace-managed DCR and DCE. The code uses a stable per-RG workspace suffix to avoid managed-group name collisions between learners in a shared subscription; in the portal, use a unique name such as `amw-mh-0013`. This **Azure-managed** exception is not an extra learner-created lab group. Do not move those internals or delete their group separately.

Logs, additional process metrics, and alert rules can incur charges. Use the instructor-approved budget and keep user-controlled VM collection DCRs in the lab group.

### Option A: Create the monitoring foundation with code

Use **Azure Cloud Shell in PowerShell mode** or PowerShell 7 with Azure CLI. Cloud Shell is already authenticated; locally, run `az login` with the learner account first. Download [monitoring.bicep](monitoring.bicep) from the same Hack version and upload it using Cloud Shell's **Manage files > Upload**, or use the file from your checkout. Run from the folder containing that file. No extra Azure CLI extension or PowerShell module is needed; Azure CLI needs Bicep support.

First select the exact subscription, existing lab RG, and **migrated Azure web VMs**, not the Hyper-V host or the source nested guests:

```powershell
$ErrorActionPreference = 'Stop'
function Invoke-LabAz {
    $result = & az @args
    if ($LASTEXITCODE -ne 0) { throw 'Azure CLI failed; inspect the error above before continuing.' }
    $result
}
$subscriptionId = Read-Host 'Hack subscription ID'
$labRg = Read-Host 'Existing lab resource group'
$windowsVmName = Read-Host 'Migrated Windows web VM name'
$linuxVmName = Read-Host 'Migrated Ubuntu web VM name'
foreach ($value in @($subscriptionId, $labRg, $windowsVmName, $linuxVmName)) {
    if ([string]::IsNullOrWhiteSpace($value) -or $value -match '[<>]') {
        throw 'Use the actual dashboard subscription/RG and migrated Azure VM names.'
    }
}
Invoke-LabAz account set --subscription $subscriptionId
$account = Invoke-LabAz account show --output json | ConvertFrom-Json
if ($account.id -ine $subscriptionId -or $account.user.type -ne 'user') {
    throw 'Sign in with the intended learner account and exact subscription ID.'
}
$groupId = Invoke-LabAz group show --name $labRg --query id --output tsv
$windowsVm = Invoke-LabAz vm show --resource-group $labRg --name $windowsVmName --output json | ConvertFrom-Json
$linuxVm = Invoke-LabAz vm show --resource-group $labRg --name $linuxVmName --output json | ConvertFrom-Json
if ($windowsVm.storageProfile.osDisk.osType -ne 'Windows' -or
    $linuxVm.storageProfile.osDisk.osType -ne 'Linux' -or
    $windowsVm.location -ne $linuxVm.location) {
    throw 'Select the Windows and Linux web VMs in the same migration target region.'
}
$location = $windowsVm.location
$windowsVmId = $windowsVm.id
$linuxVmId = $linuxVm.id
[pscustomobject]@{
    User = $account.user.name; Subscription = $account.id; ResourceGroup = $labRg
    Location = $location; WindowsVM = $windowsVmId; LinuxVM = $linuxVmId
} | Format-List
```

Review the printed scope. The next block registers missing monitoring providers subscription-wide, previews the deployment, and creates the dedicated resources only after confirmation. It refuses to adopt same-named portal-created/shared resources; use Option B for an existing portal setup. Rerunning this template's own setup reuses its resource names and deterministic role assignment. Do not mix the two creation paths for the same resources.

```powershell
$templateFile = (Resolve-Path '.\monitoring.bicep').ProviderPath
$notificationEmail = Read-Host 'Notification email address you can read'
if ($notificationEmail -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$') {
    throw 'Supply a usable email address, not an unverified training-account UPN.'
}
$plannedNames = @('law-mh-monitoring', 'id-mh-monitor-alerts',
    'ag-mh-operators', 'dcr-iis-service-events')
$conflicts = @(Invoke-LabAz resource list --resource-group $labRg --output json |
    ConvertFrom-Json | Where-Object {
        ($_.name -in $plannedNames -or
            ($_.type -eq 'Microsoft.Monitor/accounts' -and $_.name -like 'amw-mh-*')) -and
            $_.tags.microhackChallenge -ne '07'
    })
if ($conflicts.Count -gt 0) {
    throw 'A planned resource name already exists outside this template. Use the portal reuse path.'
}
foreach ($provider in @('Microsoft.Monitor', 'Microsoft.OperationalInsights',
    'Microsoft.Insights', 'Microsoft.ManagedIdentity')) {
    $state = Invoke-LabAz provider show --namespace $provider --query registrationState --output tsv
    if ($state -ne 'Registered') {
        Invoke-LabAz provider register --namespace $provider --wait --output none
    }
}
$parameters = @("location=$location", "windowsVmName=$windowsVmName",
    "notificationEmail=$notificationEmail")
Invoke-LabAz deployment group what-if --resource-group $labRg --template-file $templateFile --parameters @parameters
if ((Read-Host 'Review the proposed resources, region and RG; type DEPLOY to continue') -cne 'DEPLOY') {
    throw 'Deployment not confirmed; no template was submitted.'
}
$monitoring = Invoke-LabAz deployment group create --name challenge07-monitoring `
    --resource-group $labRg --mode Incremental --template-file $templateFile `
    --parameters @parameters --query properties.outputs --output json | ConvertFrom-Json
$monitoring | Format-List
```

Record the output resource IDs. The template creates the event DCR and association, **not** the Azure Monitor Agent extension, OpenTelemetry DCRs, recommended alerts, or the two service alerts. Continue with VM onboarding below. Do not interpret ARM success as proof of telemetry ingestion. If region availability, Azure Policy, or private-network requirements block deployment, involve the instructor rather than changing shared policy or disabling network controls.

### Option B: Create or reuse the foundation in the portal

1. In the portal, open **Azure Monitor workspaces**. Reuse a suitable workspace in `<YOUR-LAB-RESOURCE-GROUP>` or select **Create**. Use the Hack subscription, your lab group, and a supported region for the migrated VMs. Enter **Name** `amw-mh-<lab-suffix>` (for example, `amw-mh-0013`). This workspace stores OpenTelemetry metrics. See [Manage an Azure Monitor workspace](https://learn.microsoft.com/azure/azure-monitor/metrics/azure-monitor-workspace-manage).
2. Open **Log Analytics workspaces**. Reuse a suitable workspace in the **same lab resource group** or select **Create** and enter **Name** `law-mh-monitoring`. Use a region supported by the Windows Infrastructure monitoring flow, normally the Windows VM's region. This workspace stores the Windows service events, not the OpenTelemetry metrics.
3. Record the actual names and resource IDs of both workspaces, especially if you reused existing ones. During onboarding, select those workspaces rather than accepting a default in another resource group. Keep all user-controlled DCRs, alert rules, action groups, and identities in the lab group too.
4. Open the Azure Monitor workspace's **Settings > Properties**, turn on **Enable access using resource permissions**, and apply. This is **Use resource or workspace permissions** access mode; old workspaces can require workspace permissions instead.

> [!IMPORTANT]
> Review every resource-group selection before enabling monitoring. If this preview's wizard cannot select the lab workspaces or keep user-controlled generated resources in the lab group, stop and ask the instructor for a compatible portal configuration. Your subscription Owner access is not a reason to accept an unrelated default group or create another learner group.

### Create the alert-query identity before onboarding

Create the identity before opening **Infrastructure monitoring** on either VM:

If you used Option A, the identity and RG-scoped assignment already exist; verify them instead of creating duplicates.

1. In the Azure portal, search for **Managed Identities**, select **Create**, and enter **Name** `id-mh-monitor-alerts`. Use `<YOUR-LAB-RESOURCE-GROUP>` and the same region as the migrated VMs.
2. Open the lab resource group, select **Access control (IAM)** > **Add role assignment**, choose **Monitoring Reader**, and assign it to the new user-assigned managed identity. This lab-scoped assignment covers both migrated VMs and the monitoring workspaces in the group.
3. Confirm the identity's inherited **Monitoring Reader** access on both VMs and the Azure Monitor workspace. No subscription-level role assignment is needed for the alert identity.
4. Reuse this identity for both migrated VMs. The [query-based metric alert identity requirements](https://learn.microsoft.com/azure/azure-monitor/alerts/alerts-query-based-metric-alerts-overview#managed-identities-for-query-based-alerts) require read access to the alert scope.

This user-assigned identity authorizes OpenTelemetry alert queries. It is different from the VM's system-assigned identity that Azure Monitor Agent can use. The Infrastructure monitoring wizard doesn't create the user-assigned alert identity, so create and authorize it before selecting it in the wizard.

RBAC propagation can take a few minutes. If the wizard cannot validate the identity immediately, recheck its **principal ID**, assignment scope, and workspace access mode; do not work around the delay by granting it subscription Owner.

### Continue here after either foundation path

The workspace IDs, alert identity, and its Monitoring Reader assignment must be ready before onboarding. Use the VM resource IDs recorded above for all query/alert filters; for Option B, copy them from each migrated VM's **Properties > Resource ID**.

### Onboard the Windows VM

1. Open the Windows VM and select **Monitor**. If enhanced monitoring isn't enabled, select **Configure**.
2. Select **Customize infrastructure monitoring**.
3. Keep **OpenTelemetry metrics** selected.
4. Optionally select the OpenTelemetry detailed or per-process option to explore the cross-platform schema. The Windows alert doesn't use process metrics, and enabling them can incur ingestion cost.
5. Leave **Classic Log-based metrics** off for this guided path. The separate Windows Event DCR sends service events to Log Analytics without collecting classic performance data. Optionally enable the classic experience for comparison, select the lab Log Analytics workspace explicitly, and accept its additional performance-ingestion cost.
6. Select the Azure Monitor workspace chosen above and confirm the generated user-controlled DCR is placed in `<YOUR-LAB-RESOURCE-GROUP>`. Do not accept a regional default workspace or collection rule in another user-controlled group.
7. Keep **Recommended alerts** selected when offered. Recommended alerts cover infrastructure health; they don't replace the service-specific alerts created in Task 3. Built-in **Dashboards with Grafana** are available without provisioning a separate Azure Managed Grafana resource.
8. In **Identity**, select the pre-created `id-mh-monitor-alerts` user-assigned identity. Confirm its lab-RG **Monitoring Reader** assignment covers the VM and Azure Monitor workspace.
9. Review all user-controlled DCR, alert, and action-group resource-group selections, keep them in the lab group, and enable monitoring.

Before continuing, confirm that the review page names the selected Azure Monitor workspace and generated VM collection DCR **in the lab group**. A Log Analytics selector is expected only if you chose the optional classic experience; its absence does not prevent the separate Windows Event DCR from collecting events. Do not silently accept an out-of-scope default.

The final configuration should show **OpenTelemetry metrics**, your selected Azure Monitor workspace, recommended alerts, and the pre-created user-assigned identity. The Windows Event DCR targets your Log Analytics workspace separately. Portal labels can change; the resource IDs and lab RG are the authoritative checks.

> [!NOTE]
> As part of Azure Monitor Agent installation, Azure can enable a system-assigned identity on the VM. That VM identity is separate from the pre-created user-assigned identity selected for alert queries; the wizard doesn't create the user-assigned alert identity.

### Onboard the Linux VM

Repeat the Infrastructure monitoring flow for the Linux VM:

1. Keep **OpenTelemetry metrics** and its detailed/per-process option selected.
2. Leave **Classic Log-based metrics** off; Apache uses an OpenTelemetry process signal and doesn't require a Log Analytics workspace.
3. Explicitly select the same Azure Monitor workspace in the lab resource group.
4. Keep the generated VM collection DCR and recommended alert/action-group resources in the lab resource group. Use the built-in Grafana dashboard after onboarding.
5. Select the same pre-created user-assigned alert identity and enable monitoring.

The portal installs `AzureMonitorWindowsAgent` or `AzureMonitorLinuxAgent`. Provisioning, DCR association, and the first metric samples take several minutes. An existing agent can collect from multiple DCRs; do not remove policy-managed agents or unrelated DCR associations to make this exercise work.

### Verify and customize the generated OpenTelemetry DCR

1. Open **Monitor** > **Data Collection Rules** > **Resources**.
2. Locate each VM and open its associated DCR whose name follows `MSVMOtel-<region>-<name>`. Confirm that this user-controlled VM collection DCR is in the lab group and targets the selected Azure Monitor workspace; it is not the Azure-managed workspace-internal DCR.
3. For the Linux DCR, open **Data sources** > **OpenTelemetry Performance Counters**.
4. Select **Custom** and confirm that `process.uptime` is included. Add it if it isn't present.
5. Optionally include `process.cpu.utilization` and `process.memory.usage` for richer investigation evidence.
6. Keep the default 60-second sampling interval and save.

Default OpenTelemetry metrics such as `system.uptime`, `system.cpu.time`, and `system.memory.usage` are free. `process.uptime` and other metrics beyond the default set can incur ingestion cost. Remove unneeded additional metrics after the Hack.

### Verify metrics on both VMs

**Virtual Machine Host** is the platform metrics namespace, not the OpenTelemetry guest metrics store. If **Add with editor** is disabled on the VM's **Metrics** page, or **View AMW metrics in editor** isn't listed under **Metric Namespace**, use the workspace path below. The missing option alone doesn't prove that collection failed.

If the VM shortcut is available, open it and confirm that **Scope** is exactly one migrated VM before running these queries. Resource-context access must be enabled on the workspace for this lab.

Run on each VM:

```promql
{"system.uptime"}
```

On the Linux VM, also run:

```promql
count({"process.uptime", "process.executable.name"="apache2"})
```

The first query must return recent data for each VM. The Linux query must return a value greater than zero. `process.executable.name` is an enabled per-process resource attribute, and `process.uptime` is a gauge measured in seconds.

#### If the VM PromQL editor is unavailable

1. In Azure portal, open **Azure Monitor workspaces** and select your lab's metrics workspace (for example `amw-mh-0013`, not `law-mh-monitoring`). Open **Metrics** and select **Add metric > Add with editor**. If the existing chart is in builder mode, select **New chart** first. Confirm the scope is that workspace and set a recent time range.
2. Run `{"system.uptime"}` once to discover the series for both VMs. In the results, copy each VM's exact `Microsoft.resourceid` label value. Use the spelling and casing shown there. Then run the following for each VM, replacing `<vm-resource-id>`:

   ```promql
   {"system.uptime", "Microsoft.resourceid"="<vm-resource-id>"}
   ```

3. Use the Linux VM's label value for the Apache check. A healthy baseline returns a count greater than zero:

   ```promql
   count({"process.uptime", "process.executable.name"="apache2", "Microsoft.resourceid"="<linux-vm-resource-id>"})
   ```

If the workspace doesn't return recent data for a VM, check that `AzureMonitorWindowsAgent` or `AzureMonitorLinuxAgent` has provisioned successfully under **VM > Extensions + applications**. Then verify **Monitor > Data Collection Rules > Resources** shows that VM associated with an OpenTelemetry `MSVMOtel-...` rule targeting this workspace. The Windows event DCR alone doesn't collect metrics. Allow a few minutes for initial samples. If uptime is present but the Linux process query is empty, confirm `apache2` is running and `process.uptime` is enabled in the Linux DCR before creating the absence alert.

See [Metrics explorer with PromQL](https://learn.microsoft.com/azure/azure-monitor/metrics/metrics-explorer) and [Verify OpenTelemetry data collection](https://learn.microsoft.com/azure/azure-monitor/vm/metrics-opentelemetry-guest-modify#verify-data-collection).

> [!NOTE]
> Azure Monitor PromQL uses Prometheus 3 UTF-8 syntax. Metric and label names containing dots are quoted inside braces, for example `{"process.uptime", "process.executable.name"="apache2"}`.

## Task 3: Create service-specific alert paths (20 minutes)

If you used Option A, `ag-mh-operators` already exists. Otherwise, open **Monitor > Alerts > Action groups > Create** and choose the Hack subscription and lab RG. Enter **Action group name** `ag-mh-operators` and **Display name** `MHOperators`. Add an **Email** notification named `LabOperator` using an inbox you can read. Enable the common alert schema when offered. Select **Review + create**, then use **Test action group** to confirm delivery. Do not rely on an automatically selected training-account email address unless it receives mail.

Save both service-specific alert rules below in the lab group and select this action group on their **Actions** tab. An action-group test checks notification delivery, not VM telemetry or the alert condition.

### Windows/IIS: collect the authoritative service event

Option A already created `dcr-iis-service-events` and associated it with the Windows VM. Verify it rather than creating a second copy. For Option B, create a focused DCR:

1. Open **Monitor** > **Data Collection Rules** and select **Create**.
2. Name it `dcr-iis-service-events`, use `<YOUR-LAB-RESOURCE-GROUP>`, the VM's region, and platform type **Windows**.
3. On **Resources**, add the Windows VM. Leave **Enable Data Collection Endpoints** off unless your network design requires a DCE.
4. Add a **Windows Event Logs** data source.
5. Select **Custom** and enter:

   ```text
   System!*[System[(EventID=7036)]]
   ```

6. Set the destination to **Azure Monitor Logs** and select `law-mh-monitoring` (or the Log Analytics workspace you reused in Task 2), not the Azure Monitor metrics workspace.
7. Create the DCR and verify its VM association.

Confirm that the DCR's **Resources** page shows the Windows VM. You can use the Log Analytics workspace's **Logs** page to inspect any service-control records collected after the association:

```kusto
Event
| where TimeGenerated >= ago(30m)
| where EventLog == "System" and EventID == 7036
| where _ResourceId =~ "<windows-vm-resource-id>"
| project TimeGenerated, Computer, RenderedDescription, _ResourceId
| order by TimeGenerated desc
```

Zero rows are valid when `Event` exists but no matching event has arrived. If `Event` doesn't exist, check the AMA extension, DCR association, and destination. For a fresh workspace, run `Restart-Service -Name W3SVC` in elevated Windows PowerShell to generate the first events, then repeat the HTTP `200` baseline check immediately. While ingestion catches up, configure the Apache rule and start Task 4. Before creating the IIS rule, run its query below and confirm that the priming stop event is outside the ten-minute window (the query succeeds and returns zero rows). Don't leave IIS stopped while waiting for telemetry.

Create a **Custom log search** scheduled-query alert from the workspace:

```kusto
Event
| where TimeGenerated >= ago(10m)
| where EventLog == "System" and EventID == 7036
| where RenderedDescription has "World Wide Web Publishing Service"
    or RenderedDescription has "W3SVC"
    or ParameterXml has "W3SVC"
| where RenderedDescription has "stopped" or ParameterXml has "stopped"
| where _ResourceId =~ "<windows-vm-resource-id>"
| project TimeGenerated, Computer, RenderedDescription, _ResourceId
```

Configure:

| Setting | Value |
| --- | --- |
| Alert name | `<alert-prefix>iis-w3svc-stopped` (for example `mh7-rg-labuser-0013-iis-w3svc-stopped`) |
| Measure | Table rows |
| Aggregation | Count over 10 minutes |
| Azure Resource ID column | `_ResourceId`, so the fired alert targets the Windows VM rather than just the workspace |
| Condition | Greater than `0` |
| Evaluation frequency | 5 minutes |
| Severity | 2 - Warning |
| Action group | `ag-mh-operators` |
| Enable | Selected |

Enable automatic resolution when offered. If the **Identity** section is shown, select `id-mh-monitor-alerts`; its lab-RG Monitoring Reader assignment includes the Log Analytics workspace. Run the KQL with the actual Windows VM resource ID, select **Continue editing alert**, configure the table above, and check the resource group on **Details** before creating the rule. These service-name/state filters assume the supplied English Windows image; adapt them to the actual SCM event if using a localized image. Do not alert on `w3wp.exe` absence: application-pool idle timeout can remove the worker process while `W3SVC` and the site remain healthy.

This is a **transition alert**: the stopped event eventually leaves the ten-minute window, even if IIS stays stopped. Its automatic resolution is not proof of recovery. The running event, service check, and HTTP `200` in Task 6 provide that proof. A production persistent-outage alert needs a suitable continuous service-state signal or synthetic availability check.

### Linux/Apache: alert only when every Apache process disappears

Open the **Linux VM > Alerts > Create > Alert rule**. Confirm that **Scope** is the Linux VM resource ID. On **Condition**, choose the query-based/PromQL metric condition, not a classic platform-metric condition, and use:

```promql
absent_over_time({"process.uptime", "process.executable.name"="apache2"}[5m]) > 0
```

Configure:

| Setting | Value |
| --- | --- |
| Alert name | `<alert-prefix>apache-processes-absent` (for example `mh7-rg-labuser-0013-apache-processes-absent`) |
| Condition | The PromQL expression returns a series; `> 0` is already part of the expression |
| Evaluation frequency | 1 minute |
| Failing period | 1 minute |
| Auto resolution | Enabled |
| Severity | 2 - Warning |
| Managed identity | Pre-created user-assigned identity with **Monitoring Reader** on the lab resource group, covering the Linux VM and Azure Monitor workspace |
| Action group | `ag-mh-operators` |

`apache2` normally has a parent and multiple workers, each with its own `process.uptime` series. `absent_over_time` returns no result while any matching series exists and returns `1` only after all matching series have been absent for the full five-minute window. Allow up to 10 minutes after the stop command for the final sample, absence window, collection, and alert evaluation before treating a missing alert as a configuration problem.

On **Identity**, select `id-mh-monitor-alerts`; on **Actions**, select `ag-mh-operators`; on **Details**, use the lab RG and a query-alert-supported region. Verify the VM scope again on **Review + create**. An AMW-scoped absence query without a VM filter could stay healthy because another VM still runs Apache.

An absence alert also fires when the VM or telemetry pipeline stops reporting; it does not by itself prove a service-only outage. Require the healthy preflight sample, local HTTP failure, and continuing host metrics before making that diagnosis.

## Task 4: Create and configure your SRE Agent (25 minutes)

### Create the agent and connect telemetry

1. In [the SRE Agent portal](https://sre.azure.com/), select **Create agent**. Choose your Hack subscription, your existing lab group, and an instructor-approved region and model provider. Enter **Agent name** `sre-mh-<lab-suffix>` (for example, `sre-mh-0013`). Use **Create new** for the agent's own Application Insights unless the instructor provided a dedicated instance. Keep the generated resources in your lab group. Skip optional Entra Agent ID, code, and other integrations.
2. Select **Create**, wait for **Succeeded**, and select **Set up your agent**. Record the names of the agent's generated identity and any Application Insights or Log Analytics resources listed in the deployment details so you can identify them during cleanup. If provisioning reports a missing resource provider, check **Subscriptions > your Hack subscription > Resource providers** in Azure portal. Register the named provider there (for example, `Microsoft.App`) only in the approved training subscription, then retry after it shows **Registered**.
3. Under **Quickstart > Logs**, select **+ > Log Analytics Workspace**, choose `law-mh-monitoring` (or the **workload** workspace you reused in Task 2), and select **Add connector**. Don't select the agent's own workspace. If prompted for a connector name, enter `lab-workload-logs`; if prompted for authentication, select the agent's **user-assigned managed identity** (UAMI). If you already finished the wizard, use [Build + setup > Extensions > Connectors](https://learn.microsoft.com/azure/sre-agent/setup-log-analytics-connector).
4. Under **Azure resources > Add resources**, choose **Resource group**, select only your lab group, choose **Reader**, and review the assignments. This gives the agent read access to lab resources, metrics, and logs. Skip the **Incidents** quickstart option; you'll set up your own plan below. Select **Done and go to agent**.
5. In Azure portal, open the agent resource's **Access control (IAM) > Role assignments** and confirm your training account has **SRE Agent Administrator** on that resource. If missing, use **Add > Add role assignment** on the agent. If the SRE portal shows **Access Required**, check the account and directory, wait for the assignment to propagate, then refresh.

**Checkpoint:** In SRE Agent chat, ask `List only the two migrated web VMs in <your lab RG> and query my lab Log Analytics workspace for the most recent System event 7036 on <Windows VM resource ID>. Do not make any changes.` Replace the placeholders first. Verify the resources and workspace it used. Check [managed resource access](https://learn.microsoft.com/azure/sre-agent/manage-permissions) or the connector if the agent can't read them. Don't grant it your Owner access.

### Connect alerts and configure the Review plan

1. In the agent, open **Settings > Basics** and verify the default mode is **Review** for work outside the response plan, including a manual chat. Under **Incidents > Triggers & response plans**, turn off any quickstart/default plan before enabling your own.
2. Select **Connect an incident platform > Azure Monitor**. Select the Hack subscription and use the agent's managed identity. Save and check for **Azure Monitor connected**. If it doesn't connect or alerts don't flow, check **Access control (IAM)** on that subscription: the agent UAMI needs **Monitoring Contributor** there. Add only that role if missing, with the instructor's approval, and allow time for propagation.
3. In **Build + setup > Workflows > Agent Canvas**, select **Create > Custom Agent** to create `lab-web-triage`. Use `Investigate IIS and Apache alerts from my lab only` as the handoff description. Enable the built-in Azure CLI and Log Analytics/Kusto query tools if the editor asks you to choose tools. Paste the instructions below, replacing all placeholders with the values from Task 1, then save.

   ```text
   Investigate only alerts with prefix <alert-prefix> in <lab resource group>.
   Use alert details, Windows System event 7036 for W3SVC, and available host metrics,
   Resource Health and Activity Log. For Apache use the process-absence alert and
   continuing host telemetry; report missing evidence rather than guessing.
   Report the impact, evidence, and likely cause with timestamps. Do not change
   resources during triage. For Apache, recommend manual recovery only.
   If the operator requests IIS recovery after triage, propose one Azure VM restart
   for <full migrated Windows VM resource ID> using the agent's managed identity.
   Submit the restart through the built-in Review gate, not a text confirmation.
   Do not use the operator's credentials, guest Run Command, or any other write
   action. If blocked, stop.
   ```

4. Return to **Incidents > Triggers & response plans > Create a response plan**. Enter `mh7-web-review`, select **Sev2**, set **Title contains** to your exact alert prefix (including the trailing `-`), select `lab-web-triage`, and explicitly set **Agent autonomy level** to **Review**. On **Incidents preview**, confirm that any matches are yours. An empty preview is normal before the first alert fires. Select **Create**.

> [!IMPORTANT]
> The native Azure Monitor connection may show or automatically acknowledge alerts from other labs in this dedicated training subscription. The filter routes investigations; it's not an access boundary. Don't open, approve actions for, or change another lab's alerts. Don't grant the agent subscription-wide workload access.

**Checkpoint:** Your plan is **On**, shows **Review**, and uses your lab prefix. No default or quickstart plan is on.

### Allow one kind of recovery on one VM

1. In SRE Agent **Settings > General**, open the **Managed identity** link. Record the UAMI name and **Object (principal) ID**. This isn't `id-mh-monitor-alerts` or a VM identity.
2. In Azure portal, open **your lab resource group > Access control (IAM) > Add > Add custom role**. Enter **Custom role name** `MH7 Restart <lab resource group>` (for example, `MH7 Restart rg-labuser-0013`; use an instructor-provided unique suffix if needed). Select **Start from scratch**, and under **Permissions > Add permissions > Microsoft Compute**, select only `Microsoft.Compute/virtualMachines/restart/action`. Under **Assignable scopes**, keep only your lab RG. Check the **JSON** tab for exactly that action, then select **Review + create > Create**. See [Create a custom role in Azure portal](https://learn.microsoft.com/azure/role-based-access-control/custom-roles-portal).
3. Open **your migrated Windows web VM > Access control (IAM) > Add role assignment**. Select the custom role, choose **Managed identity**, select the agent's UAMI, and save. Assign the role at **this VM** only, not at the RG. Check **Role assignments** on that VM for the right role and identity. The custom role's assignable scope makes the role available in the lab; it does not grant anyone permission by itself.

**Checkpoint:** Both alert rules are enabled, both websites are healthy, IIS starts automatically, and the restart assignment names the agent UAMI on the one migrated Windows VM. Don't grant **Virtual Machine Contributor**, guest **Run Command**, or consent to on-behalf-of access as a workaround. If you can't confirm the assignment, do the investigation and use manual recovery.

## Task 5: Trigger and investigate the incidents (20 minutes)

Warm both pages again. Stop Apache first so its five-minute absence window can elapse while you verify IIS. After each stop, allow up to 10 minutes for the alert to fire. If it doesn't, check the telemetry you have and recover the service rather than leaving it down; see Task 6. Begin recovery no later than 15 minutes after each stop.

Record each stop command and its UTC time (`(Get-Date).ToUniversalTime().ToString('o')` on Windows; `date -u +%FT%TZ` on Linux). Azure Activity Log records Azure control-plane operations, not guest `Stop-Service` or `systemctl` commands. Service events/process metrics prove the state change, not which person or command caused it; use your controlled-incident record as ground truth.

### Stop Apache and prove impact

Run in Bash:

```bash
set -euo pipefail

sudo systemctl stop apache2

if systemctl is-active --quiet apache2 || pgrep -x apache2 >/dev/null; then
  echo "Apache unexpectedly remained active." >&2
  exit 1
fi

if curl --fail --silent --show-error --max-time 10 http://localhost/ >/dev/null; then
  echo "The local Apache site unexpectedly remained available." >&2
  exit 1
else
  echo "Expected local Apache HTTP failure confirmed."
fi
```

In the Linux VM's resource-scoped PromQL editor, compare:

```promql
count({"process.uptime", "process.executable.name"="apache2"})
```

```promql
absent_over_time({"process.uptime", "process.executable.name"="apache2"}[5m])
```

If you use the [workspace editor](#if-the-vm-promql-editor-is-unavailable), add `"Microsoft.resourceid"="<linux-vm-resource-id>"` inside the braces of **both** queries. Otherwise another VM's Apache processes can mask the outage. Keep the actual alert rule scoped to the Linux VM.

The count disappears after the final process series stops reporting. The absence query becomes `1` only after the complete five-minute gap. Look for `<alert-prefix>apache-processes-absent` in **Monitor > Alerts**.

### Stop IIS and prove impact

Run in elevated Windows PowerShell:

```powershell
$incidentStart = Get-Date
(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().ToString('o')
Stop-Service -Name W3SVC -Force
$service = Get-Service -Name W3SVC

$siteFailed = $false
try {
    Invoke-WebRequest -Uri 'http://localhost/' -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop | Out-Null
}
catch {
    $siteFailed = $true
    Write-Host "Expected local IIS failure: $($_.Exception.Message)"
}

if ($service.Status -ne 'Stopped' -or -not $siteFailed) {
    throw "The controlled IIS incident wasn't proven."
}

Get-WinEvent -FilterHashtable @{
    LogName   = 'System'
    Id        = 7036
    StartTime = $incidentStart
} | Where-Object {
    $_.Message -match 'World Wide Web Publishing Service|W3SVC'
} | Select-Object TimeCreated, Id, Message
```

Verify that the stopped event appears in the Task 3 KQL query. Look for your `<alert-prefix>iis-w3svc-stopped` instance under **Monitor > Alerts**.

> [!NOTE]
> If either alert doesn't fire, keep the services stopped only long enough to verify DCR association, identity authorization, query scope, ingestion, and alert evaluation. Task 6 contains independent recovery commands and can be run at any time.

### Open your investigations

In the SRE portal, open **Incidents** and look for the two alert names with your lab prefix. For each, check the target VM and fired time before using its investigation thread. **Acknowledged** in Azure Monitor does not prove that *your* plan ran. If the alert fired but no matching thread appears within a few minutes, use **New chat** (select `/agent` and `lab-web-triage` if available). Supply your alert name, fired time in UTC, target VM resource ID, and the key query results. Record whether each investigation started automatically or from chat.

Use the corresponding prompt if you need more evidence. If the agent has no tool for a signal, check it in Azure Monitor and bring back the result.

**IIS**

```text
Investigate this IIS availability incident on the Windows VM. Build an evidence-backed
timeline from the alert, Windows System event ID 7036 for W3SVC, OpenTelemetry host
metrics, Resource Health, Activity Log, and related alerts. State the user impact and
blast radius. Determine the most likely root cause, list plausible hypotheses that the
evidence rules out, and cite the resource and timestamps used. Recommend the safest
remediation, rollback, validation steps, and alert-tuning or prevention
improvements. Do not change resources or restart services.
```

**Apache**

```text
Investigate this Apache availability incident on the Ubuntu VM. Confirm that all
process.uptime series with process.executable.name=apache2 disappeared for the alert
window, then correlate that signal with OpenTelemetry host metrics, Resource Health,
Activity Log, and related alerts. State the user impact and blast radius. Determine the
most likely root cause, list hypotheses ruled out by the evidence, and cite resources
and timestamps. Recommend the safest human-executed remediation, rollback, validation,
and alert-tuning or prevention improvements. Do not change resources or start services.
```

Before recovery, compare each finding with your own query and HTTP evidence. Record the timeline, impact, likely cause, and which plausible alternatives the data ruled out. Save the findings, not just a thread link: you'll delete the lab agent after recovery.

### Concise manual fallback

If agent output is unavailable, retain the same evidence standard:

1. Use the IIS stopped-event KQL query from Task 3.
2. Use the Linux `count` and `absent_over_time` PromQL queries from Task 5.
3. At each VM's incident time, inspect the default guest metrics below. In the [workspace editor](#if-the-vm-promql-editor-is-unavailable), add the target VM's `"Microsoft.resourceid"` matcher as above.

   ```promql
   {"system.uptime"}
   ```

   ```promql
   sum by (state) (rate({"system.cpu.time"}[5m]))
   ```

   ```promql
   sum by (state) ({"system.memory.usage"})
   ```

4. Review each VM's **Resource Health**, **Activity log**, and Grafana dashboard for the same window.

Continuing system uptime and normal host signals, combined with a stopped service signal and local HTTP failure, support a service-level diagnosis. Record evidence that rules out VM restart, resource exhaustion, Azure platform impact, or an unrelated configuration change before choosing remediation.

## Task 6: Review the IIS recovery, verify both sites, and clean up (15 minutes)

Restore Apache as soon as you've captured its evidence, even if you're still working on IIS. Restarting a whole VM is deliberately wider than necessary for an IIS-only fault; the lab uses it to demonstrate a narrowly scoped Azure action. In a real incident you'd normally start the stopped service instead.

### IIS: approve one restart, then prove it worked

1. In your IIS investigation thread, verify that `W3SVC` is still stopped and scheduled to start automatically (`StartType` is `Automatic`). Check that the thread's response plan is in **Review**, or that the agent's default is **Review** if you started in chat. Ask:

   ```text
   Propose one `az vm restart --ids <full migrated Windows VM resource ID>` using
   the SRE Agent's user-assigned managed identity. Submit the action through the
   built-in Review approval card. Do not ask me to type approval or authorize use
   of my account. Do not run any other write action. If blocked, stop and tell me why.
   ```

2. Inspect the built-in **Approve/Deny** card. Verify that the command restarts only your migrated Windows VM, in the correct subscription and lab group, and doesn't use your credentials. Approve once. Deny a different action, wrong target, or on-behalf-of request. A chat message asking you to type `approve` is **not** the built-in approval. If there is no card before the recovery deadline, or the action is denied or fails, use manual recovery below.
3. After approval, open the Windows VM's **Activity log** in Azure portal. Find the successful **Restart Virtual Machine** operation for the approval time and confirm the caller is the agent UAMI. If the caller isn't obvious, open the event's **JSON** and compare the caller claims (`oid`, when available) with the recorded UAMI principal ID. Reconnect through Bastion after the reboot, repeat the Task 1 IIS baseline, and confirm the boot time advanced. Preserve the approval, audit event time/caller, new boot time, and HTTP `200` in your notes. If execution status is unclear, check Activity Log and VM state rather than approving again.

Record alert pickup and built-in approval separately. A restart in Activity Log verifies execution, not how the action was approved.

### IIS: manual recovery if approval or execution is blocked

Deny any still-pending restart. If a restart is already in progress, let the VM finish rebooting; don't submit another restart. In the Windows VM, run in elevated PowerShell:

```powershell
Start-Service -Name W3SVC
```

Repeat the IIS baseline check from Task 1 and record the recovery as manual if you started the service yourself. If the agent restarted the VM but IIS still needed manual repair, record both.

### Verify the IIS running event

Use the lab workspace to find a `running` event for your VM **after** the recorded stop time:

```kusto
Event
| where TimeGenerated >= ago(30m)
| where EventLog == "System" and EventID == 7036
| where RenderedDescription has "World Wide Web Publishing Service"
    or RenderedDescription has "W3SVC"
    or ParameterXml has "W3SVC"
| where RenderedDescription has "running" or ParameterXml has "running"
| where _ResourceId =~ "<windows-vm-resource-id>"
| project TimeGenerated, Computer, RenderedDescription, ParameterXml, _ResourceId
| order by TimeGenerated desc
```

### Restore Apache

Run in Bash:

```bash
set -euo pipefail

sudo systemctl enable --now apache2
systemctl is-active --quiet apache2
pgrep -a -x apache2
http_status=$(curl --fail --silent --show-error --max-time 10 --output /dev/null \
  --write-out '%{http_code}' http://localhost/)
printf 'HTTP %s\n' "$http_status"
if [[ "$http_status" != 200 ]]; then
  echo "Expected HTTP 200 after Apache recovery." >&2
  exit 1
fi
```

Verify that process telemetry returns. If you're using the [workspace editor](#if-the-vm-promql-editor-is-unavailable), reuse the Linux resource ID filter from the baseline.

```promql
count({"process.uptime", "process.executable.name"="apache2"})
```

The value must again be greater than zero. Use Bastion to validate both web pages and confirm their hostname, platform, and web-server details remain correct.

The Apache alert can resolve after process samples return. The IIS transition alert can auto-resolve after the stopped event leaves its query window, regardless of actual service recovery. Require the running event and HTTP `200` before calling IIS recovered. Review both alert timelines rather than forcing closure.

Save a short post-incident summary before deleting the agent. If you ask the agent to help, supply the evidence for both VMs and say which recovery path ran:

```text
Create a concise post-incident summary for both service failures. Include impact,
timeline, authoritative evidence, root cause, remediation and validation, rollback,
alert behavior, remaining telemetry gaps, and three prioritized runbook or alert-tuning
improvements. Clearly state that local HTTP validation isn't continuous synthetic
availability monitoring.
```

### Cleanup and handoff

1. In SRE Agent, turn off `mh7-web-review`, deny any pending actions, and disconnect the Azure Monitor incident platform. Save any remaining evidence you need.
2. In Azure portal, remove the restart role assignment from the Windows VM and delete the lab's custom role from the lab RG's **IAM > Roles**. Open the **agent resource** and delete it. Confirm the agent is gone so its always-on charges stop.
3. Check IAM on the subscription and lab RG for leftover assignments for **that agent's UAMI**, including **Monitoring Contributor**, and remove those assignments. Delete only the agent-specific UAMI and any Application Insights/Log Analytics resources created solely for the agent, after verifying they aren't used elsewhere. Do not remove the two VM workloads, their monitoring, or `id-mh-monitor-alerts`.

Keep monitoring and both migrated VMs while completing Challenge 8. After the Hack:

* Remove the two lab service alerts, their action-group links, and the Windows service-event DCR if they aren't shared.
* Remove additional per-process metrics if they were enabled only for this lab and their ongoing cost isn't justified.
* Don't delete portal-created Azure Monitor or Log Analytics workspaces, generated DCRs, dashboards, or action groups until you confirm no other resources use them.
* Don't delete the shared user-assigned alert identity until you confirm no other alert rules use it; remove its lab-specific RG role assignment when it is no longer needed.

Continue to Challenge 8, where you select either recovered workload for the guided replatforming exercise.

You successfully completed Challenge 7.
