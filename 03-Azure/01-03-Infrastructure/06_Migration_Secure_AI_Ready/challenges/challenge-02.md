# Challenge 2 - Discover Hyper-V virtual machines for migration

[Previous Challenge](challenge-01.md) - **[Home](../Readme.md)** - [Next Challenge](challenge-03.md)

## Goal

* Set up an Azure Catalyst project for continuous Hyper-V discovery.
* Register the discovery appliance, verify the VM inventory, and identify the workloads to carry forward.

## Actions

* Create or reuse an Azure Catalyst project in your assigned resource group. Use your instructor's approved **project geography** for storing discovery metadata; this does not set the assessment or migration target region.
* Install and register the discovery appliance on **MHBox-AzMigSrv**. Connect it to the Hyper-V host and add the supplied Windows and Ubuntu guest credentials for software inventory and agentless dependency analysis.
* Start discovery. In **All inventory** or **Infrastructure**, verify the Windows/IIS and Ubuntu/Apache servers and check for discovery issues. Leave the appliance running so performance and dependency data can accumulate.

## Success criteria

* One project exists in your lab resource group. Its appliance is registered and continuously discovering the assigned Hyper-V host.
* The Windows and Ubuntu web VMs are visible in inventory. Record any guest discovery or dependency checks still pending rather than treating missing data as a clean result.

## Learning resources
* [Create an Azure Catalyst project](https://learn.microsoft.com/en-us/azure/migrate/quickstart-create-project?view=migrate)
* [Azure Catalyst project geographies](https://learn.microsoft.com/en-us/azure/migrate/supported-geographies?view=migrate)
* [Discover Hyper-V VMs with Azure Catalyst](https://learn.microsoft.com/en-us/azure/migrate/tutorial-discover-hyper-v?view=migrate)
* [Hyper-V discovery support matrix](https://learn.microsoft.com/en-us/azure/migrate/migrate-support-matrix-hyper-v?view=migrate)
