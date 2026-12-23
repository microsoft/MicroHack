# Walkthrough Optional Challenge 6 - Secure on Azure

[Previous Challenge Solution](../challenge-05/solution-05.md) - **[Home](../../Readme.md)** - [Next Challenge Solution](../challenge-07/solution-07.md)

Duration: 40 minutes

## **Task 1: Verify existing Defender plans**

In [Challenge 5](../challenge-05/solution-05.md) we migrated two servers to Azure in `<YOUR-LAB-RESOURCE-GROUP>`. This challenge uses advanced services such as "Cloud Security Posture Management (CSPM)" and "Cloud Workload Protection (CWP)" (Defender for Servers), beyond the basic Defender for Cloud services.

> [!IMPORTANT]
> Learners have **Owner on the Hack subscription**, not just read-only access. Defender plan changes affect subscription-wide settings and costs for all learners. Only the instructor enables missing plans after approval. If a plan is unavailable, record which checks you couldn't perform and continue with the VM configuration and Catalyst checks in Task 4.

> [!NOTE]
> In the hosted environment, Defender plans are likely already enabled on the shared subscription through Azure Policy enforcement. Verify both required plans and their settings rather than assuming every feature is enabled. Do not disable or downgrade policy-managed plans.

Open *Defender for Cloud* > *Management* > *Environment settings* and select the assigned Hack subscription. Check the existing plan status before making any changes.

![image](./img/Def-environment-settings.jpg)

Check whether *Defender CSPM* and *Defender for Servers* are already enabled, and review their features through *Settings*. If both plans are enabled, leave the configuration unchanged and continue with the protection checks for your migrated VMs. If a required plan is missing, ask the instructor to confirm whether Azure Policy should enable it or whether manual activation is approved. Only the instructor enables missing plans after reviewing the shared subscription's requirements and costs. Screenshots illustrate the workflow; use the actual subscription and lab resource names from your dashboard.

Verify the *Defender CSPM* settings and monitoring details.

![image](./img/Def-CSPM-monitoring.png)

Verify the *Defender for Servers* settings and monitoring details.

![image](./img/Def-DefenderServerSettings.png)

> [!NOTE]
> It takes a few minutes for the new settings to be applied and for more agents to be installed on the servers.

## **Task 2: Check if Defender for Endpoint is active on the virtual machines**

In **Defender for Cloud > Inventory**, filter to your lab subscription and resource group, and verify that the two **migrated** web VMs are covered. Check the [Defender for Endpoint integration](https://learn.microsoft.com/en-us/azure/defender-for-cloud/integration-defender-for-endpoint) separately. An enabled subscription plan or a local antivirus process by itself does not establish that a VM is onboarded and reporting.

Open the migrated Windows VM in the portal and use **Operations > Run command** to run PowerShell.

![image](./img/VM-runps.png)

Run `Get-MpComputerStatus` to verify local Microsoft Defender Antivirus status. Record the local result alongside the Defender for Cloud coverage check.

![image](./img/vmatpstatus.png)

On the migrated Ubuntu VM, use **Run command** with a shell script and run `mdatp health` to check Defender for Endpoint health. If onboarding is pending or `mdatp` is not present, record it as unverified, not healthy.

![image](./img/vmlinuxatpstatus.png)


## **Task 3: Check whether a malware alert is reported in Azure**

If the migrated Windows VM is onboarded and the instructor has approved the test, check whether a simulated detection reaches Azure. On a shared subscription, confirm the alert's affected resource is your VM before recording it.

Open the portal and select *Virtual Machines*. Select a Windows Server, select *Connect*, and establish a connection to the virtual machine using *Bastion*.

![image](./img/vmconnect.png)

The European Institute for Computer Antivirus Research (EICAR) and Computer Antivirus Research Organization (CARO) provide a harmless test file for testing antimalware software. Instead of using real malware, which could cause damage, this file lets you test the software safely. Open the [EICAR anti-malware test file page](https://www.eicar.org/download-anti-malware-testfile/) in a browser on the virtual machine.

Scroll down a bit until you can see the 68-character-long EICAR string.

![image](./img/vm-eicarstring.png)

Do not download a test file from the website because the browser will block it. Instead, create a new file on the virtual machine, paste the EICAR string into it, and try to save the file.

Select the EICAR string and copy it into the clipboard. Create a new file on the desktop and paste the EICAR string into the file.

![image](./img/vmnewfile.png)

![image](./img/vmfile.png)

Try to save the file. If local protection is active, expect it to block or quarantine the file and display a warning.

![image](./img/vmthreat.png)

To verify cloud reporting, open **Defender for Cloud > Security Alerts** and filter to your lab resources. Include **Informational** severity. If the matching alert hasn't arrived, record local detection and cloud reporting separately. Don't disable protection to repeat the test.

![image](./img/DefSecAlert.png)

## **Task 4: Connect source findings to post-migration security evidence**

The challenges in this Hack were designed to be simple, with virtual machines deployed in a single subscription. For simplicity, the lab omits the secure, scalable landing zone recommended by the *Cloud Adoption Framework* ([What is an Azure landing zone? - Cloud Adoption Framework | Microsoft Learn](https://learn.microsoft.com/en-us/azure/cloud-adoption-framework/ready/landing-zone/)).

1. In your Catalyst project, open **Explore inventory > Insights (preview)**. For one source web VM, record a discovered security finding, such as pending updates or missing security software. Insights can take up to 24 hours after discovery. If no finding is available, use the security or boot-readiness evidence from [Challenge 4](../challenge-04/solution-04.md) and label Insights as unavailable or still collecting.
2. In **Defender for Cloud > Recommendations**, filter to your lab RG and inspect the corresponding **migrated** VM. Compare the source finding with the evidence in Azure and record one follow-up. For example, check a source pending-update finding against the VM's current update assessment. If there is no corresponding Defender recommendation, note what you'd verify separately. A source finding or a cloud recommendation isn't evidence that a control has been applied.
3. On each migrated VM's **Overview**, record the actual **Security type**. If it is **Trusted launch**, inspect the enabled **Secure Boot** and **vTPM** settings and compare them with your plan. Do not change security type or boot settings in this exercise. Also check the VM or NIC's **Networking** settings for an attached public IP and effective inbound rules. Bastion and NAT Gateway public IPs don't mean the web VM itself is directly exposed.
4. If **Attack path analysis** is available, review only paths affecting your lab resources. If none are shown, record that fact without treating it as proof of no exposure. Leave shared Defender settings and exemptions unchanged.

Continue to Challenge 7 and configure intelligent observability for both migrated web workloads. Keep `<YOUR-LAB-RESOURCE-GROUP>` throughout Challenges 2–8; deleting it removes both the simulated source and migrated resources.
