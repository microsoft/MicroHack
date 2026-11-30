# Lab automation: Agentic SDLC

Used by the MicroHack platform.

- `lab-defaults.json`: every lab user gets a **GitHub Copilot seat** (`GHCPUsers`). The platform creates a GitHub organization for the event with Entra managed user accounts.
- `shared-deploy-lab.ps1`: registers the resource providers for Challenges 5 and 6 once per subscription.
- `deploy-lab.ps1`: creates an **empty resource group** per lab and makes the lab user **Owner**, because the Challenge 5 OIDC setup and the Challenge 6 Azure SRE Agent create role assignments. It returns `ResourceGroupName` and `AzureRegion` as lab credentials.

Nothing is deployed up front. Costs come from what teams deploy in Challenges 5 and 6 (Container Apps, Basic Container Registry, Log Analytics, SRE Agent). The preferred regions are regions where Azure SRE Agent is offered.
