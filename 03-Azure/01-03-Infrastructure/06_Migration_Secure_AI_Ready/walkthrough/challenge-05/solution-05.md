# Walkthrough Challenge 5 - Migrate Hyper-V virtual machines to Azure

[Previous Challenge Solution](../challenge-04/solution-04.md) - **[Home](../../Readme.md)** - [Next Challenge Solution](../challenge-06/solution-06.md)

Duration: 90 minutes

## Prerequisites

Complete [Challenge 4](../challenge-04/solution-04.md) before continuing. Use the reviewed cutover sequence, but do not commit or execute a wave. This walkthrough uses [direct Hyper-V server migration](https://learn.microsoft.com/en-us/azure/migrate/tutorial-migrate-hyper-v?view=migrate#execute-direct-migrations-for-hyper-v-servers).

Use the existing `<YOUR-LAB-RESOURCE-GROUP>` for the Azure Catalyst project, replication resources, and migrated VMs. The source and destination VNets are separate networks in this **same** group. Use your dashboard's actual host name and destination VNet region.

> [!IMPORTANT]
> Native Hyper-V migration uses the Azure Site Recovery provider and Recovery Services agent on the Hyper-V host. No replication agent is installed on the guest VMs. The Catalyst discovery appliance supplies inventory and assessment data to select workloads; it doesn't replicate them.

### **Task 1: Configure and register the Hyper-V replication providers**

1. Connect to the assigned Hyper-V host through Azure Bastion using your host credentials. From the host, sign in to the [Azure portal](https://portal.azure.com) and open your Catalyst project.
2. Select **Manage > Server replication > Start replication**. On **Specify intent**, select **Servers or virtual machines (VMs)** and **Azure VM**. Under **How will you select workloads**, select **From replication provider (Hyper-V)** and open the provider setup link.
3. Check the actual region of the destination VNet (`10.2.0.0/16`), not the resource group metadata location or Catalyst project geography. Confirm that region before selecting **Create resources**. This creates a Recovery Services vault and locks the migration target region for the project.
4. Download the provider and registration key file to the Hyper-V host. Run `AzureSiteRecoveryProvider.exe` on the **host**, not on `MHBox-AzMigSrv`. In the installer, select **Install**, then **Register**, browse to the registration key file, and connect directly to Azure Site Recovery without a proxy as described in the [Hyper-V provider setup guide](https://learn.microsoft.com/en-us/azure/migrate/tutorial-migrate-hyper-v?view=migrate#install-and-register-the-provider).
5. In the Azure portal, return to provider setup and select **Finalize registration**. Refresh if needed; allow up to 15 minutes for discovered VMs to appear.

![Hyper-V provider setup with separate downloads for the installer and registration key file](./img/learn-hyper-v-provider-setup.png)

*This example shows the two downloads. Use your lab's destination VNet region and follow the written portal navigation rather than the older breadcrumb shown here. Source: [Microsoft Learn Hyper-V provider setup](https://learn.microsoft.com/en-us/azure/migrate/tutorial-migrate-hyper-v?view=migrate#download-the-provider).*

### **Task 2: Enable replication**

1. Return to **Manage > Server replication > Start replication** and select the same workload and destination types. This time, select **From all inventory** to pick the servers directly or **From an assessment** to use the assessment from Challenge 4. In **Discovery method**, select the existing Hyper-V discovery appliance.
2. Select **MHBox-Win2K22** and **MHBox-Ubuntu-01** only. If either is missing, verify provider registration and inventory, and check the [Hyper-V support matrix](https://learn.microsoft.com/en-us/azure/migrate/migrate-support-matrix-hyper-v-migration?view=migrate). Review the target security type and **Secure boot** setting against the compatibility checks in Challenge 4. Use a supported configuration for each guest; configure the VMs separately if they need different settings.
3. In **Target settings**, keep the default project cache storage account and select your lab RG, destination VNet (`10.2.0.0/16`), and workload subnet (`10.2.1.0/24`). Don't select the source network or the dedicated Bastion subnet. In **Compute** and **Disks**, confirm the Azure VM names, sizes, OS disks, and disk types. Use the assessed sizes only if available and suitable for the lab.
4. In **Review and start execution**, select **Execute migration**. Here this starts **initial replication**, not the final cutover. Under **Manage > Server replication > Other**, check both servers' health and wait for **Delta sync** before testing.

### **Task 3: Perform a test migration**

1. Under **Manage > Server replication > Other**, open each server's menu and select **Test migration**. Use the lab's nonproduction destination VNet and workload subnet. In a production migration, use a test network isolated from production. Leave OS upgrade out of this lab.
2. Wait for successful test jobs and find the test VMs (normally named with a `-test` suffix) in your lab RG. Confirm that the source VMs are still running and replicating. Connect to each test VM using the destination Bastion; no public VM IP is needed.
3. On the Windows test VM, open `http://localhost`. Confirm that the dashboard shows the expected guest hostname, `Windows Server 2022`, and `IIS`. On the Ubuntu test VM, run:

```bash
curl --fail --silent --show-error --head http://localhost
curl --fail --silent --show-error http://localhost | grep -E 'mhbox-ubuntu-01|Ubuntu Linux|Apache'
```

The first command must return HTTP success. The second command must show the Ubuntu hostname, `Ubuntu Linux`, and `Apache`.

When both workloads pass, use **Clean up test migration** from each server's menu. Confirm that the test VMs and associated test resources are gone, while both source VMs and their replication remain. Fix any failed tests before cutting over; do not delete the lab resource group.

![Server replication row menu with Test migration and Clean up test migration highlighted, and Stop replication listed below](./img/learn-hyper-v-test-migration.png)

*Open the server's three-dot menu to start the test or clean it up after validation. Leave **Stop replication** until after final cutover and validation. Source: [Microsoft Learn Hyper-V replication and migration guide](https://learn.microsoft.com/en-us/azure/migrate/tutorial-migrate-hyper-v?view=migrate#track-and-migrate-replicating-servers).*

### **Task 4: Perform the final migration**

1. Check the **Migration status** is **Ready to migrate**, replication is healthy, and the last sync is recent. On **Server replication**, select **Migrate** and choose the servers in your reviewed cutover order. Choose **Yes** to shut down the source VMs for the final synchronization, then select **Migrate**.
2. Check the migration status and completion time, then verify the source web VMs are off. In **Virtual machines**, filter to your lab RG and confirm that both migrated Azure VMs are attached to the destination network.
3. Connect to each migrated VM through Bastion and repeat the Windows and Ubuntu HTTP checks from Task 3. Record HTTP success and the expected hostname, OS, and web server on each VM. If either VM or site fails validation, don't stop replication. Follow the recovery decision from Challenge 4 with the instructor, and avoid serving traffic from both copies of a workload.

### **Task 5: Stop Hyper-V replication**

After both migrated workloads are verified and accepted, open **Manage > Server replication > Other** and select **Stop replication** from each migrated server's menu (shown in [Task 3](#task-3-perform-a-test-migration)). Check that replication has stopped for both and leave the migrated VMs and remaining lab resources in place. **Complete migration** is a VMware agentless action, not the cleanup step for native Hyper-V replication.

Continue to Challenge 6 to secure the migrated environment. Do not delete `<YOUR-LAB-RESOURCE-GROUP>` during Challenges 2–8: it contains **both** the simulated source and the migrated workloads, and later also monitoring and App Service resources.

The Microsoft Learn screenshots are reproduced unchanged from the [Microsoft Azure documentation](https://github.com/MicrosoftDocs/azure-docs) under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Used with permission from Microsoft.
