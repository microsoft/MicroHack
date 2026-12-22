
![image](./Images/SQLMicroHack_SmartModernization.jpeg)

# MicroHack - Smart Modernization : SQL + AI in Action

- [**MicroHack introduction**](#MicroHack-introduction)
- [**MicroHack context**](#microhack-context)
- [**Objectives**](#objectives)
- [**MicroHack Challenges**](#microhack-challenges)
  - [HackConsole deployment capacity](#hackconsole-deployment-capacity)
- [**Contributors**](#contributors)

# MicroHack introduction

This MicroHack scenario walks through the use of database migration with a focus on the best practices and the design principles. Specifically, this builds up to include working with an existing infrastructure. It also includes the usage of Github Copilot to make your work with databases smarter.

This MicroHack will enhance your understanding of SQL modernization and migration paths, including how to assess and migrate SQL Server databases to Azure SQL, administer and monitor Azure SQL Managed Instance, and ensure the security of Azure SQL Managed Instance services. Specifically, to bring Azure SQL family closer to the participants, making the value of platform services more concrete and understandable through hands-on labs and presentations. Finally leveraging the new capabilities of AI for your database environment on-premises, hybrid and in the cloud.


# MicroHack context
This MicroHack scenario walks through modernizing SQL Server workloads to Azure, with a focus on hands-on practice and understanding the benefits of migrating to Azure, such as cost optimization, increased flexibility and scalability, improved security and compliance, and simplified management and monitoring.

# Objectives

After completing this MicroHack you will be able to:

* Implement a proof-of-concept (PoC) for migrating an on-premises SQL Server 2017 database into Azure SQL Database Managed Instance  (SQL MI)  
* Perform assessments to reveal any feature parity and compatibility issues between the on-premises SQL Server database and the managed database offerings in Azure   
* Migrate the on-premises databases into Azure, using Azure migration services  
* Enable some of the advanced SQL features available in SQL MI to improve security and performance in your customer's application  
* Understand how to to implement a cloud migration solution for business-critical applications and databases  
* Learn how to leverage Github Copilot to work smarter and get easier insights

# MicroHack challenges

## General prerequisites

This MicroHack has a few but important prerequisites

* Basic Azure knowledge [(Azure fundamentals)](https://learn.microsoft.com/en-us/training/paths/azure-fundamentals-describe-azure-architecture-services/)  
* Basic database knowledge  
* Microsoft Teams Desktop Sharing should be allowed to collaborate with other participants (only for remote deliveries)  

## HackConsole deployment capacity

The HackConsole deployment is planned for up to 40 labs per Azure subscription. This value is `labsPerSubscription` in [lab-defaults.json](labautomation/lab-defaults.json). It has no technical meaning: it is not an Azure limit and is not enforced or evaluated by the deployment scripts. The HackConsole only uses it to decide how many participants are packed into one subscription (labs divided by 40, rounded up, gives the number of subscriptions) and to forecast the costs. If the quota of a subscription is not sufficient for 40 labs, reduce the value so that the labs are spread across more subscriptions. Each lab deploys a team VM; the shared resources, including the SQL Managed Instance, are deployed once per subscription. Before assigning labs, verify regional quota and availability for the selected VM sizes, SQL Managed Instance vCores, and networking resources. Split the deployment across subscriptions or request quota increases if needed.

The ModernSQL VM (shared deployment) and the TeamVM (per lab) try `Standard_D2s_v5`, `Standard_D2s_v4` and `Standard_D2as_v5` in this order. Before each regional deployment, a `PreDeployHook` of `Invoke-MhhDeploymentWithRegionFallback` selects the first size that has no SKU restriction in the region and enough vCPU quota. If none fits, the deployment fails and the helper tries the next region. Preferred regions are South Africa North, Poland Central, then Sweden Central. TeamVMs are pinned to the region of the shared VNet. Poland Central is not in the list of regions for Azure Arc-enabled SQL Server; participants choose a supported region for the Arc resource when they onboard the ModernSQL VM.

## Challenges

* [Challenge 1 - Assessment and migration with SQL Server Management Studio](challenges/challenge-01.md)  **<- Start here**
* [Challenge 2 - Monitoring and Performance on Azure SQL Managed Instance](challenges/challenge-02.md)
* [Challenge 3 - Security on Azure SQL Managed Instance](challenges/challenge-03.md)


## Solutions - Spoilerwarning

* [Solution 1 - Assessment and migration with SQL Server Management Studio](./walkthrough/challenge-01/solution-01.md)
* [Solution 2 - Monitoring and Performance on Azure SQL Managed Instance](./walkthrough/challenge-02/solution-02.md)
* [Solution 3 - Security on Azure SQL Managed Instance](./walkthrough/challenge-03/solution-03.md)



## Contributors
* Cornel Sukalla [LinkedIn](https://www.linkedin.com/in/cornelsukalla/)
* Oliver Hahn [LinkedIn](https://www.linkedin.com/in/oliver-hahn-ms/)
* Sean Cowburn [LinkedIn](https://www.linkedin.com/in/sean-cowburn/)
