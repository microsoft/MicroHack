# Challenge 5 - Migrate Hyper-V virtual machines to Azure

[Previous Challenge](challenge-04.md) - **[Home](../Readme.md)** - [Next Challenge](challenge-06.md)

## Goal

Use Azure Catalyst's **direct server migration** path to rehost both Hyper-V web VMs. Use native host-side replication and validate both workloads before and after the planned cutover. The proposed wave from Challenge 4 is planning evidence; committing or executing a wave is not required.

## Actions

* Configure and register the Hyper-V replication provider and Recovery Services agent on the Hyper-V host.
* Select the Windows and Ubuntu VMs and enable replication.
* Review the compute, network, disk, and target security settings for each VM. Confirm the destination VNet and workload subnet in your own lab group.
* Run, validate, and clean up test migrations for both VMs.
* Perform the final migration with a planned shutdown.
* Directly validate both migrated web workloads in Azure.
* Stop replication for each Hyper-V VM only after its migrated workload is verified and accepted.

## Success criteria

* The Windows/IIS and Ubuntu/Apache VMs are successfully replicated and test-migrated.
* Both test-migrated web workloads return HTTP success with the correct hostname, platform, and web-server details.
* Test-migration resources are cleaned up.
* Both web VMs are successfully migrated and validated directly in Azure before Hyper-V replication is stopped.

## Learning resources
* [Migrate Hyper-V VMs to Azure](https://learn.microsoft.com/en-us/azure/migrate/tutorial-migrate-hyper-v?view=migrate)
* [Direct server migration in Azure Catalyst](https://learn.microsoft.com/en-us/azure/migrate/execute-server-migrations?view=migrate)
* [Hyper-V migration support matrix](https://learn.microsoft.com/en-us/azure/migrate/migrate-support-matrix-hyper-v-migration?view=migrate)
* [Hyper-V migration architecture](https://learn.microsoft.com/en-us/azure/migrate/hyper-v-migration-architecture?view=migrate)
* [Track, test, and migrate replicating Hyper-V VMs](https://learn.microsoft.com/en-us/azure/migrate/tutorial-migrate-hyper-v?view=migrate#track-and-migrate-replicating-servers)
