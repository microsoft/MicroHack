# Walkthrough Challenge 3 - Create a business case

[Previous Challenge Solution](../challenge-02/solution-02.md) - **[Home](../../Readme.md)** - [Next Challenge Solution](../challenge-04/solution-04.md)

Duration: 40 minutes

### **Task 1: Define the applications and build a business case**

1. Open your Azure Catalyst project and confirm both web VMs are in the inventory. In **Explore applications > Applications**, review any existing application records. If needed, use **Add applications > Create new application** to create `IIS lab site` with **MHBox-Win2K22** and `Apache lab site` with **MHBox-Ubuntu-01**. Don't include the appliance or SQL VM just because they're on the same host. See [Add applications](https://learn.microsoft.com/en-us/azure/migrate/define-manage-applications?view=migrate#add-applications).
2. If **Decision Insights** is available on the project overview, use it to generate or review the business case, application-aware assessments, and proposed waves. Verify that the business case includes the two application records and their web workloads, and that the region is the lab's destination region. Treat generated recommendations as a starting point, not an approved plan.
3. If Decision Insights is unavailable or its output doesn't match your lab scope, go to **Decide > Business case > Create business case**. Choose **Define configuration** and then **Select workloads or applications**. Select the two application records and verify that both web servers are represented. In **General**, set the target region to the destination VNet's region. Start with pay-as-you-go and no savings commitment. Set the migration preference to **Migrate to Azure VMs**; this marks that path as recommended but doesn't prevent comparison with **PaaS preferred**. Save the settings and select **Create business case**.

![Business case Basics tab showing Entire data center and Select workloads or applications](./img/learn-business-case-scope.png)

*The example shows the default scope. For this lab, choose **Select workloads or applications**, not **Entire data center**. Source: [Microsoft Learn business case setup](https://learn.microsoft.com/en-us/azure/migrate/how-to-build-a-business-case?view=migrate#build-a-business-case).*

> [!NOTE]
> Microsoft recommends at least a day of discovery before building a business case. For a same-day lab, check **Action center**, submit a case once the inventory is present, and label fresh-data estimates as provisional. If the result isn't ready during the exercise, compare the instructor's prepared example or the [Microsoft Learn overview and cost reports](https://learn.microsoft.com/en-us/azure/migrate/how-to-view-a-business-case?view=migrate). Record which results came from an example and continue to Challenge 4.

### **Task 2: Compare strategies and test an assumption**

1. Open the business case **Overview** and compare **Lift and shift to Azure** with **PaaS preferred**. Under **View details > Current on-premises vs. future**, review total cost of ownership and year-over-year cost or cash flow. Record one difference, the assumptions behind it, and whether both paths recommend the same target for a workload. PaaS preferred can fall back to Azure VMs; it doesn't certify the lab's static IIS site for native App Service migration.
2. Select **Edit assumptions** to open [Cost assumptions](https://learn.microsoft.com/en-us/azure/migrate/concepts-business-case-calculation?view=migrate#cost-assumptions). Change one modeled pricing input that applies to your case, such as the on-premises electricity rate if power costs are included. Note the baseline, the new value, and the effect on estimated savings. If you're using an example instead of an editable report, explain the expected direction of the change and mark it as hypothetical.
3. Review **Azure value uplift** for the selected path. Choose one productivity, resiliency, or business agility assumption and say how you'd validate it. For example, compare downtime hours before and after the move. If the report says Value Uplift is not calculated, check whether applications were included and use the example to discuss the metric without inventing a lab result.
4. Explain the lab decision: rehost both working VM environments through the supported Hyper-V path, verify them independently in Azure, then replatform one site separately. Carry forward any sizing, dependency, or support questions to Challenge 4.

![Business case overview comparing PaaS preferred and Lift and shift to Azure, with Azure Value Uplift and the Edit assumptions button](./img/learn-business-case-comparison.png)

*Use this example to locate **Edit assumptions** and compare cost and Azure Value Uplift while your report is pending. The figures and recommended path are for the example estate, not the lab. Source: [Microsoft Learn business case overview](https://learn.microsoft.com/en-us/azure/migrate/how-to-view-a-business-case?view=migrate#overview-report).*

The Microsoft Learn screenshots are reproduced unchanged from the [Microsoft Azure documentation](https://github.com/MicrosoftDocs/azure-docs) under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Used with permission from Microsoft.

