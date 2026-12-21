# Challenge 5 - Deploy into Azure

**[Home](../Readme.md)** - [Previous Challenge](challenge-04.md) - [Next Challenge](challenge-06.md)

## Goal

Deploy the full Octocat Supply application to **Microsoft Azure** using **Infrastructure as Code (IaC)** and a **GitHub Actions** CI/CD pipeline. The deployment should be automated, repeatable, defined as code, and driven from GitHub Actions.

## Before you start

You need all of these for the Azure path:

* An **Azure subscription** you can deploy to, and a **resource group** for your team. On the MicroHack platform this is ready for you: the lab credentials show **ResourceGroupName** and **AzureRegion**, and you are Owner on that resource group. Sign in with the lab account (`az login --use-device-code`).
* **Owner** on that resource group, or **Contributor** plus **User Access Administrator**. Contributor alone can deploy, but it cannot create the role assignment the pipeline identity needs.
* A GitHub to Azure **OIDC federated credential**, so the workflow can sign in without a stored secret. [`scripts/setup-oidc.sh`](../scripts/setup-oidc.sh) creates a user-assigned managed identity, grants it Contributor on the resource group, adds the federated credential for your repo, and sets the `AZURE_*` secrets and variables. In the Codespace run `az login --use-device-code`, then `bash scripts/setup-oidc.sh -g <resource-group> -l <region>`. If it cannot write the GitHub secrets, it prints the values so you can add them under **Settings** > **Secrets and variables** > **Actions**.
* `scripts/setup-fork.sh` from [Challenge 1](challenge-01.md) has run, so `deploy.yml` sits in the root `.github/workflows/` folder of your fork (GitHub Actions only runs workflows from there) and Actions is turned on. Edit the workflow at the repository root, not the copy in this hack folder. Its `run` steps already start in the hack folder (`defaults.run.working-directory`).

> **No Azure subscription?** Do the [no-Azure path](#no-azure-path) below instead. You still practise the agentic part: authoring IaC and a pipeline with Copilot.

## Actions

* **Choose your IaC**: Define the Azure infrastructure using an IaC approach (e.g. **Bicep** or **Terraform**) for the resources the app needs: compute for frontend/API, storage/database, and supporting services.
* **Author the templates**: Use Copilot to help generate and refine the IaC, following Azure best practices.
* **Build the pipeline**: Create a GitHub Actions workflow that builds, tests, provisions infrastructure, and deploys the frontend and API.
* **Configure securely**: Use GitHub secrets / **OIDC federated credentials** for Azure authentication; avoid hard-coded credentials.
* **Deploy and verify**: Run the pipeline and confirm the application is reachable in Azure.

> **Starter scaffold (included in this folder).** [`infra/`](../infra/README.md) (Bicep) and [`.github/workflows/deploy.yml`](../.github/workflows/deploy.yml) sketch a **Container Apps + ACR + OIDC** topology so you don't start from a blank page. The Bicep compiles and validates as is. `deploy.yml` is a **scaffold you complete**: it only runs on manual dispatch, and its build, provision, and deploy steps are `TODO` placeholders that only print a message. The meaningful design choices (SKUs, database/storage strategy, API ingress visibility, secrets, scaling, image build order) are intentionally left as `TODO`s. Use it, extend it, or replace it. See [`infra/README.md`](../infra/README.md).
>
> Three facts that save time: build the API image with `src` as the build context (`docker build -f src/api-ts/Dockerfile src`), because it needs the shared `src/database` files. Set `namePrefix` to something unique, because the ACR name must be globally unique. The browser calls the API directly, so the API needs external ingress (the Bicep already wires this).

## Success criteria

* Azure infrastructure is defined as code and provisions cleanly (no manual portal clicking to create resources).
* A single GitHub Actions workflow builds, tests, provisions, and deploys the application.
* Authentication to Azure uses secrets/OIDC — no credentials in source.
* The deployed application is reachable and functional in Azure (exercise a real flow, e.g. browse the products, or the cart if your team built it).

## No-Azure path

Use this when your team has only GitHub Copilot licenses and no Azure subscription.

* With Copilot, complete `deploy.yml` (or your own workflow) so it has a **build and test job** that runs `make install`, `make build`, and `make test-ts` (or your API track) on every push, plus the Azure provision and deploy steps. The `Makefile` is in `src`, so give that job `working-directory: 03-Azure/01-04-AI/01_Agentic_SDLC/src`.
* Guard the Azure steps so they only run when Azure is configured, for example `if: ${{ vars.AZURE_RESOURCE_GROUP != '' }}`.
* Push and confirm the build and test job runs green in the **Actions** tab.
* Confirm the IaC compiles: `az bicep build --file infra/main.bicep` (works offline in the Codespace).
* Ask Copilot to review the IaC and workflow against the [Azure Well-Architected Framework](https://learn.microsoft.com/en-us/azure/well-architected/) and fix one finding.

Success for the no-Azure path: a green CI run, a compiling template, and a workflow that would deploy once the `AZURE_*` secrets and variables exist.

## Learning resources

* [Deploy to Azure from GitHub Actions](https://learn.microsoft.com/en-us/azure/developer/github/github-actions)
* [Authenticate to Azure from GitHub Actions using OIDC](https://learn.microsoft.com/en-us/azure/developer/github/connect-from-azure-openid-connect)
* [Bicep documentation](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/)
* [Azure Container Apps](https://learn.microsoft.com/en-us/azure/container-apps/)
* [Azure Well-Architected Framework](https://learn.microsoft.com/en-us/azure/well-architected/)