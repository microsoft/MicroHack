# Walkthrough Challenge 2 - Discover Hyper-V virtual machines for migration

[Previous Challenge Solution](../challenge-01/solution-01.md) - **[Home](../../Readme.md)** - [Next Challenge Solution](../challenge-03/solution-03.md)

Duration: 60 minutes

### **Task 1: Create or open your Azure Catalyst project**

1. Sign in to the [Azure portal](https://portal.azure.com) with your assigned learner account. Search for **Catalyst** and open the service. In **All projects**, open your existing lab project or select **Create project** if you don't have one. Use the assigned subscription and `<YOUR-LAB-RESOURCE-GROUP>`.
2. Name the project and select the instructor-approved **Geography**. This controls where discovery metadata is stored, not the target region for assessment or migration. Keep the default **Artifact store** in your lab RG and default public endpoint connectivity. Select **Create**, wait for deployment, then open the project.
3. If you're reusing a project, verify that it belongs to your lab and keep its existing appliance registration if discovery is already working. See the [project quickstart](https://learn.microsoft.com/en-us/azure/migrate/quickstart-create-project?view=migrate) for portal steps and artifact storage details.

### **Task 2: Install the Hyper-V discovery appliance**

1. Check the [Hyper-V discovery prerequisites](https://learn.microsoft.com/en-us/azure/migrate/tutorial-discover-hyper-v?view=migrate#prerequisites). In the project, start appliance-based discovery from the **Discover** stage on **Overview**. In the discovery wizard, choose **Hyper-V** as the source, supply an alphanumeric appliance name of 14 characters or fewer, and generate the project key. Keep the key private.
2. Connect to the lab's Hyper-V host with Bastion and the supplied host login (or select **Password from Azure Key Vault**). Open Hyper-V Manager, connect to the existing **MHBox-AzMigSrv** guest, and use the **Migration Windows Guest** credentials from [Challenge 1](../challenge-01/solution-01.md#task-2-verify-the-deployed-vm-resources).
3. On **MHBox-AzMigSrv**, download the PowerShell installer ZIP from the discovery wizard or the [Microsoft Learn script setup guide](https://learn.microsoft.com/en-us/azure/migrate/deploy-appliance-script?view=migrate#set-up-the-appliance-for-hyper-v). Follow the guide's verification steps and extract the ZIP. Do not import a new appliance VHD or run the appliance installer on the Hyper-V host.
4. In elevated PowerShell on **MHBox-AzMigSrv**, change to the extracted folder and run `.\AzureMigrateInstaller.ps1`. Choose **Hyper-V**, **Azure public cloud**, and the default **public endpoint** by label, not menu number. Follow any restart prompt, then open **Appliance Configuration Manager**.

### **Task 3: Register the appliance and start discovery**

1. Accept the license terms and verify the project key in Configuration Manager. Let the connectivity and update checks finish. Use the displayed device code with your assigned learner account to register the appliance. If sign-in succeeds but registration is denied, check the [Microsoft Entra prerequisites](https://learn.microsoft.com/en-us/azure/migrate/prepare-azure-accounts?view=migrate) with the instructor separately from Azure RBAC.
2. Under **Manage credentials and discovery sources**, add the Hyper-V **host** credentials from your lab Key Vault. Add the assigned host's private IP address or resolvable host name (for example, `mh-0013-hv`) as the discovery source, select the host credentials, and confirm validation succeeds.
3. Add the separate **Windows guest** and **Ubuntu guest** credentials from [Challenge 1](../challenge-01/solution-01.md#task-2-verify-the-deployed-vm-resources) for software inventory and agentless dependency analysis. Don't reuse the host login. Select **Start discovery**.

### **Task 4: Verify inventory**

Open **Explore inventory > All inventory** or **Infrastructure**, and refresh until both **MHBox-Win2K22** (IIS) and **MHBox-Ubuntu-01** (Apache) appear. Verify the OS and source, and check **Action center** for discovery issues. If a VM is missing, verify that the source guest is running and check the appliance's host validation before you continue.

Leave the appliance running. A VM can appear in inventory before guest software, performance history, or dependency data is ready. Record what is still pending for Challenges 3 and 4. Discovery does not replicate the guests; the native Hyper-V provider handles that in Challenge 5.
