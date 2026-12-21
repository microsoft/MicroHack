# Walkthrough Challenge 5 - Deploy into Azure

**[Home](../../Readme.md)** - [Previous Challenge Solution](../challenge-04/solution-04.md) - [Next Challenge Solution](../challenge-06/solution-06.md)

Duration: 60 minutes

## Prerequisites

Complete [Challenge 4](../challenge-04/solution-04.md). Confirm your **Azure prerequisites**: subscription/budget, **Owner** (or Contributor plus User Access Administrator) on your resource group, a working GitHub ↔ Azure **OIDC federated credential**, and region capacity. No Azure? Use the [no-Azure path](../../challenges/challenge-05.md#no-azure-path) and aim for a green CI run plus a compiling template.

## Approach

The most operationally demanding challenge. **Get to a simple, working deploy early**, then refine — a reachable app on basic infra beats perfect templates that never ship. Auth and quota are the top time sinks.

Suggested pacing:

```
Choose IaC + author templates            ~20 min
Build the Actions pipeline               ~20 min
Configure secure auth (OIDC/secrets)     ~10 min
Deploy and verify                        ~10 min
```

### Task 1: Choose IaC and author templates

- Pick **Bicep** or **Terraform** and let Copilot scaffold the resources: compute for frontend/API, storage/database, supporting services.
- 💡 **Optional starter scaffold**: [`infra/`](../../infra/README.md) (Bicep) is bundled in this MicroHack folder; combined with the bundled [`.github/workflows/deploy.yml`](../../.github/workflows/deploy.yml) it sketches a **Container Apps + ACR + Log Analytics + OIDC** topology with two apps (`api` on port 3000, `frontend`/nginx on port 80). The design decisions (SKUs, database/storage strategy, API ingress visibility, secrets, scaling, image build/push order) are deliberately left as `TODO`. The workflow steps after `azure/login` only print `TODO` until you complete them. It's a de-risking starting point, **not** a required or "correct" answer. Extend it, replace it, or ignore it. See [`infra/README.md`](../../infra/README.md).
- 🔑 Three traps that cost teams time: (1) the API image must be built with `src` as the context (`docker build -f src/api-ts/Dockerfile src` or `az acr build ... -f src/api-ts/Dockerfile src`) because it copies `src/database`; (2) the ACR name `<namePrefix><environmentName>acr` is global, so set a unique `namePrefix`; (3) the browser calls the API directly (nginx does not proxy `/api`), so the API keeps external ingress and the frontend gets the API FQDN on 443. The Bicep already wires (3).
- First deploy ordering: the images live in the ACR that the template creates. The simplest order is to create the ACR first (`az acr create` with the same name the Bicep derives), push both images with `az acr build`, then deploy `main.bicep`. A public placeholder image also works for a first pass, but it listens on a different port, so expect an unhealthy revision until the real images are in place.

### Task 2: Build one linear pipeline

- Author a single GitHub Actions workflow that goes **build → test → provision → deploy**. Keep it linear and readable.

### Task 3: Configure secure auth

- 🔑 Use **OIDC federated credentials** (with User-Assigned Managed Identity) for Azure auth, not long-lived secrets. The **most common wall** is the federated-credential subject (`repo:<owner>/<repo>:ref:refs/heads/main` or an environment subject) or a missing role. If auth fails in the pipeline, check this first and confirm the identity has Contributor on your scope. [`setup-oidc.sh`](../../scripts/setup-oidc.sh) is bundled in `scripts/` to do this setup: in the Codespace run `az login --use-device-code`, then `bash scripts/setup-oidc.sh -g <resource-group> -l <region>`. Creating the role assignment needs Owner or User Access Administrator on the resource group.

### Task 4: Deploy and verify

- Get a simple deploy reachable first, then refine SKUs and structure. Load the app's Azure URL and exercise a real flow (e.g. browse the products, or the cart if the team built it; the starter app's cart is a `TODO` stub). Ask Copilot for **Azure Well-Architected** guidance when choosing SKUs/services.

## Common blockers

- **Azure auth fails** → almost always the OIDC/federated credential or a missing role.
- **Quota / capacity errors** → fall back to a smaller SKU or an alternate region.
- **Provisioning partially fails** → tear down the resource group and re-provision clean rather than patching half-built state.
- **Secrets committed to source** → stop and move them to GitHub secrets / OIDC.
- **Pipeline green but app unreachable** → check ingress/networking and that the deploy targeted the provisioned resources.

> No optional stretch. Fast finishers should harden the pipeline (environments, review gates) or get a head start on Challenge 6's observability.

You successfully completed challenge 5! 🚀🚀🚀
