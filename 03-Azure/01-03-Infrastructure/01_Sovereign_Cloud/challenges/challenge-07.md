# Challenge 7 - Adaptive Apps Across Sovereign Environments

## Goal

Deploy one unchanged application model to two sovereign execution environments: an Azure site and a private edge site representing an on-premises or edge location. Use independent [Radius](https://radapp.io/) control planes so either site can continue operating when the other site or its network connection is unavailable.

## Scenario

A trading organization operates workloads in Azure and at intermittently connected sovereign sites. Rebuilding deployment definitions for every site creates drift and makes governance difficult. The platform team wants application developers to declare the application once, while each environment retains control of its runtime, configuration, and future capability implementations.

The lab platform has already provisioned, for you alone, two virtual Kubernetes clusters on the event's shared AKS cluster (Entra ID only, OIDC issuer, workload identity, managed Istio):

| Site | Platform | Access model |
| --- | --- | --- |
| Azure | Virtual cluster `site-azure` with its own API server and datastore | You are its cluster administrator; its API is reached through a localhost tunnel |
| Local/edge | Virtual cluster `site-edge` with its own API server and datastore | You are its cluster administrator; its API is reached through a localhost tunnel |

> [!IMPORTANT]
> Both sites run on Azure for workshop convenience. Each has an independent control plane, so it behaves like a separate site for Radius. In production the edge site would be self-managed Kubernetes on premises, such as K3s or AKS enabled by Azure Arc. Neither API is exposed to the internet, and no application port is opened to it.

## Actions

* Validate both sites through their private localhost tunnels
* Compare centralized and federated Radius control-plane models
* Install one independent Radius control plane on each Kubernetes platform
* Create a separate Radius workspace, group, and environment for each site
* Deploy the same unchanged container application model to both environments
* Inspect each independent application graph and runtime resources
* Demonstrate that the edge site remains manageable without a dependency on the Azure site's Radius control plane

## Success criteria

* Both site APIs return `ok` through their localhost tunnels, and neither site can see the other
* Radius deployments in `radius-system` are healthy on both sites
* `ws-azure-prod` targets `site-azure` and contains `env-azure-prod`
* `ws-local-prod` targets `site-edge` and contains `env-local-prod`
* The same application Bicep file is deployed without modification to both environments
* Both control planes show an independent `sovereign-web` application graph
* The application is reachable through local port forwarding on each site, one at a time, and the edge site keeps answering while the Azure site is cut off
* You can explain how federated control planes support disconnected operations and how Radius recipes can later provide different implementations behind one capability contract

## Learning resources

* [What is Radius?](https://docs.radapp.io/concepts/)
* [Radius application model](https://docs.radapp.io/concepts/applications/)
* [Radius environments](https://docs.radapp.io/concepts/environments/)
* [Radius recipes reference](https://docs.radapp.io/reference/recipes/)

The current Radius documentation includes newer preview resource types. Use these links for background; follow the walkthrough's commands and resource types with the lab's pinned CLI, without enabling preview mode.
* [Azure Kubernetes Service documentation](https://learn.microsoft.com/azure/aks/)
* [Microsoft Entra Workload ID on AKS](https://learn.microsoft.com/azure/aks/workload-identity-overview)
* [vCluster: virtual Kubernetes clusters](https://www.vcluster.com/docs/)
* [Azure Arc-enabled Kubernetes overview](https://learn.microsoft.com/azure/azure-arc/kubernetes/overview)
* [Full Adaptive Apps MicroHack source](https://github.com/djong1/MicroHack/tree/djong1-adaptive-apps-microhack/03-Azure/01-01-App%20Innovation/04-adaptive-apps)