# Deploy the migration lab

Instructors prepare Challenge 1 before the session. Both deployment options use the same [Bicep template](../labautomation/bicep/main.bicep) and Bootstrap scripts: one learner resource group contains source and destination networks, Bastion, NAT Gateways, Key Vault, and a Hyper-V host with four nested VMs. Discovery, migration, monitoring, and App Service remain learner exercises.

| Option | Use when |
| --- | --- |
| [Hackbox Console](#option-1-hackbox-console) | The Console provisions learner scopes, runs automation, verifies readiness, and delivers connection details. |
| [Manual deployment](#option-2-manual-deployment) | An instructor deploys directly into Azure without the Console or its helper commands. |

## Before either deployment

- Require **Owner on the Hack subscription** for the deployment account and learner accounts. This allows learners to register additional resource providers during the exercises; RG Owner with subscription Reader is not sufficient when those providers are not preregistered. Manual organizers assign subscription Owner themselves.
- Arrange the [Microsoft Entra permissions for Azure Catalyst appliance registration](https://learn.microsoft.com/en-us/azure/migrate/prepare-azure-accounts?view=migrate) before handoff; subscription Owner does not grant directory roles. Agree on a [project geography](https://learn.microsoft.com/en-us/azure/migrate/supported-geographies?view=migrate) for discovered metadata separately from the workload's target region.
- Allow at least 24 hours of collection after Challenge 2 where the schedule permits. For same-day labs, have an instructor business-case example and dependency map ready for discussion, or use the linked Microsoft Learn examples. Learners can submit their own business case and use as-is VM sizing while performance and dependency data are still collecting. Do not present example data as results from a learner's lab.
- Check regional capacity and quota. New labs use a **Standard_D16s_v7** host and a **PremiumV2_LRS** data disk without a fixed availability zone. Confirm the host SKU, [nonzonal Premium SSD v2](https://learn.microsoft.com/azure/virtual-machines/disks-deploy-premium-v2#nonzonal-disks), and Azure Bastion are available in the chosen region. Budget per learner for 30 regional vCPUs, including 16 DSv7 and 10 BS-family vCPUs, and five Standard public IPs across the Hack. Quota and SKU availability don't guarantee allocation. See [quota requests](https://learn.microsoft.com/azure/quotas/quickstart-increase-quota-portal).
- Resolve subscription policy restrictions and any required feature registrations with the organizer. Optional Defender plans must be separately approved and enabled; deployment does not change subscription-wide Defender plans.
- Allow **35-90+ minutes** for initial setup. The USD 80 daily baseline estimate in [lab-defaults.json](../labautomation/lab-defaults.json) is a conservative planning value, not a quote; later exercises add costs.

New deployments use **two paid Basic SKU Bastion hosts**, one per VNet, each with a Standard static public IP and a dedicated `/26` `AzureBastionSubnet`. Basic supports the lab's portal-based RDP/SSH connections and concurrent sessions; native-client tunneling and IP-based connections require Standard or higher. Review [Bastion pricing](https://azure.microsoft.com/pricing/details/azure-bastion/), since Basic is billed hourly even when not connected.

Once source networking and Key Vault are ready, the Hyper-V host starts deploying without waiting for Bastion. Each Bastion host provisions independently after its network prerequisites complete, overlapping host and guest preparation. This does not speed up Bastion itself: wait for the entire ARM deployment and host/guest readiness checks before handing over the lab.

Updating the package does not change Bastion in an already verified Console lab: completed reruns reuse the existing baseline. Upgrade existing Developer hosts separately using the [supported SKU upgrade procedure](https://learn.microsoft.com/azure/bastion/upgrade-sku); do not clear readiness records or redeploy the whole lab just to change Bastion.

> [!WARNING]
> Subscription Owner grants control of all resource groups, resources, role assignments, and subscription settings, including other learners' labs in a shared subscription. Learner RGs are not security-isolated. Use trusted training accounts, work only in the assigned lab RG, and obtain instructor approval before changing shared settings. Remove temporary subscription Owner assignments after the Hack.

The Console deployer applies the approved training RG tags `SecurityControl=Ignore` and `CostControl=Ignore`. Direct Bicep deployment does **not** apply these exemptions. If required for a manual lab, obtain governance approval and apply the approved tags explicitly. Tags affect only controls that honor them; they are not universal policy exemptions and do not stop billing.

## Option 1: Hackbox Console

1. Import this Hack's complete `labautomation` folder, including its `bicep` subtree and both JSON files. Review [deployment-settings.json](../labautomation/deployment-settings.json) before importing; the configured source must contain the matching Bootstrap and guest artifacts.
2. Keep the default **resourcegroup-with-subscriptionowner** deployment. This keeps one lab RG per learner while granting both RG Owner and subscription Owner; plain `resourcegroup` grants only subscription Reader and does not meet this Hack's access requirement. The defaults are five labs per subscription and this region order: `swedencentral`, `westeurope`, `eastus2`. For new labs, preflight selects the first eligible region before submitting to Azure. Adjust the event settings for your quota and location requirements.
3. Run predeployment. [shared-deploy-lab.ps1](../labautomation/shared-deploy-lab.ps1) registers baseline providers once per subscription; [deploy-lab.ps1](../labautomation/deploy-lab.ps1) deploys and verifies each lab. Learners can register additional providers as required by later exercises.
4. Confirm each learner has subscription Owner, then hand out the Console's connection and credential fields only after verification succeeds. Learners then follow [Solution 1](../walkthrough/challenge-01/solution-01.md).

Content import explicitly uses no variants, file removals, renames, ZIP exclusions, or injected banners. The platform still creates its standard student/coach copies and download ZIPs; `contentPreparation` does not provide a switch to disable that pipeline. Re-import the Hack content to apply these settings to published pages.

The dashboard includes **Migration Windows Guest** username and initial-password fields for `MHBox-AzMigSrv`, `MHBox-SQL`, and `MHBox-Win2K22`, plus **Migration Ubuntu Guest** fields for `MHBox-Ubuntu-01`. These are the supplied guest images' lab-only defaults, separate from the generated host login; they are not changed by deployment reruns. If a learner changes a guest password, the dashboard's initial password no longer applies. To add these fields to an already verified Console lab, re-import the updated automation package and rerun its deployment; the completed baseline is reused without restarting guests or resetting learner progress.

Fresh `rg-labuser-0013` labs use `mh-0013-hv` and matching network prefixes. Leading zeros are preserved; learner numbers can contain one to nine digits. Existing labs and nonstandard RG names retain hash-based names. Keep the RG's `LabId`, `LabNameSuffix`, and `LabRegion` records intact: completed reruns preserve learner progress, and incomplete retries retain the original names, region, host SKU, and zone placement.

## Option 2: Manual deployment

Use **PowerShell 7**, Azure CLI with Bicep support, and an interactive user login. Azure Cloud Shell's **PowerShell** environment also works after checking out the repository. Run the blocks below in order, starting at the repository root. Do not run the Console's `deploy-lab.ps1` in an ordinary shell: it requires platform helpers.

### Sign in and prepare the subscription

Sign in with a subscription Owner account. The provider list matches the shared preparation script and covers baseline deployment, not every provider used by later exercises. An organizer runs registration once; it is skipped for providers already registered. Learners register additional providers when needed using their subscription Owner access. In Cloud Shell, omit `Invoke-Az login` because the session is already authenticated.

```powershell
Set-Location '.\03-Azure\01-03-Infrastructure\06_Migration_Secure_AI_Ready'
$ErrorActionPreference = 'Stop'
function Invoke-Az {
    $result = & az @args
    if ($LASTEXITCODE -ne 0) { throw 'Azure CLI failed; inspect the error above before continuing.' }
    $result
}
Invoke-Az login --output none
$subscriptionId = Read-Host 'Subscription ID'
Invoke-Az account set --subscription $subscriptionId
$participantIds = @((Invoke-Az ad signed-in-user show --query id --output tsv))

$providers = @(
    'Microsoft.Compute', 'Microsoft.Network', 'Microsoft.KeyVault', 'Microsoft.Storage',
    'Microsoft.DevTestLab', 'Microsoft.ManagedIdentity', 'Microsoft.Migrate', 'Microsoft.OffAzure',
    'Microsoft.RecoveryServices', 'Microsoft.Insights', 'Microsoft.OperationalInsights',
    'Microsoft.Monitor', 'Microsoft.AlertsManagement', 'Microsoft.Web', 'Microsoft.Security'
)
foreach ($provider in $providers) {
    $state = Invoke-Az provider show --namespace $provider --query registrationState --output tsv
    if ($state -ne 'Registered') {
        Invoke-Az provider register --namespace $provider --wait --output none
    }
}
```

By default, the signed-in user receives Key Vault secret access. To deploy for other learners, replace `$participantIds` with their Entra **object IDs** and separately assign them **Owner on the Hack subscription**; the template does not assign this role.

### Create a fresh lab and deploy

Choose a new RG, not an existing or Console-managed lab. Keep the number as a quoted string to preserve leading zeros. The example reads the same deployment-source settings as Console deployment.

Azure CLI will prompt securely for the omitted `windowsAdminPassword`. Use a unique 12-123 character password meeting Windows complexity requirements and retain it securely for recovery. It is not placed in the temporary parameters file or command history.

```powershell
$resourceGroup = 'rg-migration-0013'
$number = '0013'
$location = 'swedencentral'
if ((Invoke-Az group exists --name $resourceGroup --output tsv) -ne 'false') {
    throw 'The RG already exists. Inspect it or choose a fresh name; do not delete it to retry.'
}
$source = Get-Content '.\labautomation\deployment-settings.json' -Raw | ConvertFrom-Json
$templateFile = (Resolve-Path '.\labautomation\bicep\main.bicep').ProviderPath
$scope = "$subscriptionId/$resourceGroup".ToLowerInvariant()
$labId = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
    [Text.Encoding]::UTF8.GetBytes($scope))).Substring(0, 8).ToLowerInvariant()
$parameters = @{
    labSuffix = @{ value = $labId }
    resourceNameSuffix = @{ value = $number }
    participantObjectIds = @{ value = $participantIds }
    location = @{ value = $location }
    githubAccount = @{ value = $source.githubAccount }
    githubBranch = @{ value = $source.githubBranch }
}
Invoke-Az group create --name $resourceGroup --location $location --output none
$parameterFile = [IO.Path]::GetTempFileName()
try {
    $parameters | ConvertTo-Json -Depth 5 | Set-Content $parameterFile -Encoding utf8NoBOM
    $outputs = Invoke-Az deployment group create --name migration-manual `
        --resource-group $resourceGroup --mode Incremental `
        --template-file $templateFile `
        --parameters "@$parameterFile" --query properties.outputs --output json |
        ConvertFrom-Json
} finally {
    Remove-Item -LiteralPath $parameterFile
}
$outputs | Format-List
```

Record the output host name, username, Key Vault, and network names. Connect to the host through Azure Bastion using the password entered above. Key Vault also stores `windowsAdminUserName` and `windowsAdminPassword`; do not copy secret values into shared notes or transcripts.

Manual deployment does not run the Console's capacity preflight, automatic resume, or completed-baseline safeguards. If the command is interrupted, inspect the existing ARM deployment rather than rerunning the creation block:

```powershell
Invoke-Az deployment group show --resource-group $resourceGroup --name migration-manual `
    --query properties.provisioningState --output tsv
```

An incomplete deployment retry must retain its RG, names, region, source version, original password, host SKU, and zone placement. Do not apply the new defaults to a lab created with an older template. Do not resubmit a healthy baseline, switch deployment methods in the same RG, or delete resources as a retry shortcut.

## Verify readiness and hand off

**ARM success alone is not lab readiness.** The host reboots after Bootstrap, then logon provisioning prepares the nested guests. Inspect `C:\MHBox\Logs` if setup fails.

Provisioning uses an exclusive local file lock to prevent overlapping attempts. Bootstrap refuses to modify a host with a readiness marker; the logon stages validate the marker and skip completed configuration without restarting guests. If only completion tagging failed, rerunning the guest task repairs tags and task cleanup from the verified marker without replaying guest setup.

Bootstrap downloads into temporary files with bounded transient-error retries before replacing artifacts, and installs SHA256-checked PowerShell 7.6.9. PSResourceGet, required Az modules, and DSC modules use explicit versions; matching installed modules are reused instead of installing the entire Az collection. PSResourceGet is imported through its exact stable-version manifest path before Azure authentication, avoiding conflicts with the PowerShell-bundled copy. Missing modules are fetched explicitly from PSGallery so a 404 from another registered repository cannot block the lookup. Tasks use the verified PowerShell executable without profiles.

Bootstrap initializes only the single data disk at Azure LUN 0. For a [remote NVMe disk on Windows](https://learn.microsoft.com/azure/virtual-machines/enable-nvme-remote-faqs#how-can-i-identify-nvme-disks-on-a-windows-vm), that is Windows LUN 1, not 0. The lab's Premium SSD v2 reports `Virtual_Disk NVMe Ultra`. If an earlier v7 deployment failed this check, publish the matching Bootstrap artifact and re-import the updated Console package before retrying the same lab. The updated v7 extension rerun tag lets Azure fetch the fix; do not delete the disk or format it manually.

Guest provisioning avoids unnecessary VM restarts. Automatic start/stop policies are changed only when needed, with the VM gracefully shut down and verified off before applying and checking the settings; running guests with matching policies are left running. Windows computer renames use graceful shutdown and verify heartbeat, PowerShell Direct, and the effective computer name after startup. All four WinGet configuration calls share startup-only retries (at most twice), with separate verbose diagnostic logs; other configuration failures stop provisioning. Guest commands wait for remoting readiness, then execute once with a deadline rather than replaying mutations after an uncertain result.

Nested Windows guests must reach the [Azure public-cloud KMS endpoint](https://learn.microsoft.com/en-us/troubleshoot/azure/virtual-machines/windows/troubleshoot-activation-problems), `azkms.core.windows.net`, on TCP 1688 through the host NAT path. Provisioning checks connectivity before changing activation settings and retries only activation error `0xC004F074` up to twice; it does not skip failed activation. Errors include the guest name, endpoint and activation response. If connectivity fails, check DNS and outbound TCP 1688 from inside the affected guest rather than redeploying the lab.

Console reruns preserve completed, verified baselines, but do not automatically restart a failed guest-provisioning task or refresh scripts already downloaded by a successful Bootstrap extension. For an incomplete host, preserve its logs and disks, ensure the previous task has stopped, and have the instructor refresh both `C:\MHBox\WinGet.ps1` and `C:\MHBox\MHServersLogonScript.ps1` from the same deployment revision before starting the retained failed-stage task under the logged-in host administrator. Hosts created before the dependency pins also need PSResourceGet 1.3.1 installed before retrying the WinGet stage. Then rerun Console verification. Never clear readiness tags or delete the marker to force a retry on a completed learner lab.

For either option, complete [Solution 1's initial-handoff checks](../walkthrough/challenge-01/solution-01.md): host tags `DeploymentProgress=Deployment Completed` and `LabReady=single-rg-v1`, a valid schema-version-1 `C:\MHBox\lab-ready.json`, all four nested VMs running, and both live dashboards returning HTTP success with correct metadata. Console labs additionally have RG tag `LabVerified=single-rg-v1`; manual instructors perform the verification themselves, without that Console tag.

For manual labs, securely provide the subscription, RG, region, host, Key Vault, network names, and login instructions to learners. References to the "dashboard" in later challenges mean these instructor-provided details when no Console is used.

Keep the RG through Challenges 2-8: it contains both source and migrated resources. Azure Monitor may create an Azure-managed `MA_*_managed` group for workspace internals; do not delete it separately. At the end, obtain approval, complete supported migration/replication and backup cleanup, then remove the lab RG. Deletion removes the entire lab, not just the source environment.

## Prepare for Challenge 7

Learners create and configure their own Azure SRE Agent in [Challenge 7](../challenges/challenge-07.md); don't predeploy it in Challenge 1. Before class, confirm the creation wizard offers an approved region and model provider, the browser can reach `sre.azure.com` and `*.azuresre.ai`, and the budget covers [one agent per learner](https://learn.microsoft.com/azure/sre-agent/pricing-billing). The learner who creates the agent normally gets **SRE Agent Administrator** on it; subscription Owner alone won't grant portal chat or approval access.

Use the native Azure Monitor integration only in a dedicated training subscription: each agent's **Monitoring Contributor** grant is subscription-scoped, so alert visibility and acknowledgment can cross lab groups. Each learner filters investigations by their own alert prefix. If matching alerts don't start a thread, use the walkthrough's chat path rather than waiting with a service down. Have learners delete their agents and temporary grants at the end of the challenge, leaving both recovered workloads for Challenge 8.

Before teaching the approval exercise, run it once in the training tenant. The pilot confirmed a managed-identity VM restart and IIS recovery after chat confirmation, but did not confirm the end-to-end alert pickup and built-in approval card in one run.

## Deployment source

[deployment-settings.json](../labautomation/deployment-settings.json) selects the official `microsoft/MicroHack` repository and `main` branch for both deployment options. Import the complete `labautomation` folder from upstream `main` so the Bicep package and downloaded artifacts match. Re-import the Console package after upstream updates; already verified labs continue to reuse their existing baseline.
