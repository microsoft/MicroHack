# Walkthrough Challenge 4 - Assess VMs for the migration

[Previous Challenge Solution](../challenge-03/solution-03.md) - **[Home](../../Readme.md)** - [Next Challenge Solution](../challenge-05/solution-05.md)

Duration: 40 minutes

### **Task 1: Assess the web VMs for rehosting**

1. Reuse an assessment from Decision Insights only if its Azure VM path covers both web VMs with the correct target region and sizing assumptions. Otherwise, in **Infrastructure** or **Explore inventory > All inventory**, select **MHBox-Win2K22** and **MHBox-Ubuntu-01**, then select **Create assessment**. No separate machine group is needed.
2. Name the assessment and confirm its scope. In **General**, choose the destination VNet's region, confirm the pricing assumptions, and set the sizing criteria. Use **As-is on-premises** for a fresh lab without enough telemetry. Use performance-based sizing only if discovery covers the selected performance history; note the history used and any gaps.
3. In **Advanced > Edit defaults**, review the server VM series, disk types, and security options. Save any changes, then select **Review + create assessment** and **Create assessment**. Find the result in **Plan > Assessments > Workloads**. If the wrong servers were selected, create a new assessment; settings changes can't change its scope.

### **Task 2: Review readiness, sizing, and target security**

Open the assessment and review the **Lift and shift to Azure VM** details. For each web VM, record readiness and any blockers, the recommended compute and disk sizes, the monthly compute and storage estimate, and whether the sizing is as-is or based on observed performance. Compare the recommendation with the source configuration.

![Example Azure VM assessment showing readiness, estimated monthly costs, and recommended target VM sizes](./img/Assess13.png)

*Find **Readiness**, **Target VM**, and **Total monthly cost** in the assessment. Use your own VM names, recommendations, and estimates, not the values shown here.*

Review [Trusted Launch compatibility](https://learn.microsoft.com/en-us/azure/migrate/migrate-to-trusted-launch-virtual-machines-with-azure-migrate?view=migrate) for each guest. The supplied Windows and Ubuntu VMs are Generation 2; the source configuration enables Secure Boot on Windows and leaves it off on Ubuntu. Check guest OS and boot support, target SKU, Secure Boot, and vTPM eligibility separately. Source Secure Boot settings are not inherited. Record the intended target security settings and any unresolved compatibility concerns rather than making Trusted Launch a migration requirement. Catalyst also supports migration to eligible Confidential VMs, but the lab doesn't require a Confidential VM SKU or confidential disk encryption.

### **Task 3: Review agentless dependency evidence**

1. In **All inventory** or **Infrastructure**, check the **Dependencies** column for both web VMs. In the enhanced view, agentless collection starts after prerequisites pass. If the map isn't available, check [dependency analysis prerequisites and upgrade steps](https://learn.microsoft.com/en-us/azure/migrate/how-to-create-group-machine-dependencies-agentless?view=migrate), including whether `Microsoft.DependencyMap` is registered for the assigned subscription. Check with the instructor if shared settings need changes. For missing credentials or failed validation, correct the guest credentials or permissions in the discovery appliance.
2. If **View dependencies** is available and has data, inspect TCP connections for each server. Record an observed connection's direction and destination and explain whether it's required for the website or just management traffic. Check specifically whether there is evidence that either website needs the other VM or the SQL VM. No guest monitoring agents are needed for this exercise.
3. Expect data uploads about every six hours and allow at least 24 hours for a representative view. If the map is empty or data is still collecting, label dependencies **unverified**. Use an instructor sample or the example below to practice interpreting the map, then use the known service layout and independent HTTP checks from Challenge 1 as lab evidence. Those checks do not prove an absence of dependencies.

![Example dependency map showing an outgoing connection from the web server to the SQL server](./img/learn-server-dependency-map.png)

*Read the arrow from source to destination. This connection is from a sample estate, not evidence that either lab VM depends on SQL. Source: [Microsoft Learn individual server dependency view](https://learn.microsoft.com/en-us/azure/migrate/how-to-create-group-machine-dependencies-agentless?view=migrate#visualize-individual-server-dependencies).*

### **Task 4: Propose a wave and cutover sequence**

In **Plan > Wave plan**, select the assessment and the Azure VM migration path. Review or generate a proposed plan, then check its workload assignments, sequencing, and dependency risks. If wave planning is unavailable or the assessment can't generate a plan, write down the same decisions:

- **Move:** Windows/IIS and Ubuntu/Apache. **Keep at source:** the Hyper-V host, discovery appliance, and SQL VM.
- **Sequence:** Test both workloads first. Propose a cutover order and explain how you would change it if a dependency is confirmed. Do not treat missing data as a reason to ignore a suspected dependency.
- **Go/no-go:** Require healthy replication, a recent sync, successful test boot and HTTP checks for each VM, and test-resource cleanup. Agree on when to stop the cutover and restore service at the source if validation fails.

Leave the wave proposed. Challenge 5 uses direct server migration to carry out the reviewed sequence without committing or executing a wave.

![Wave plan page showing the assessment and path selectors, proposed waves, sequence, and risks](./img/learn-proposed-wave-plan.png)

*Use the selectors to find your assessment and the **Azure VM** path, not the PaaS path shown in the example. Review the sequence and risks, but don't select **Review and commit waves**. Source: [Microsoft Learn wave planning guide](https://learn.microsoft.com/en-us/azure/migrate/how-to-configure-wave-plan?view=migrate#generate-or-open-a-wave-plan).*

The Microsoft Learn screenshots are reproduced unchanged from the [Microsoft Azure documentation](https://github.com/MicrosoftDocs/azure-docs) under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Used with permission from Microsoft.
