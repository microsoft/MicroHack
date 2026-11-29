# `infra/` — Challenge 5 starter scaffold (optional)

> **Optional starting point, not a required or "correct" answer.** This is a
> deliberately incomplete **skeleton** for [Challenge 5 — Deploy into Azure](../challenges/challenge-05.md).
> It removes blank-page boilerplate (structure, parameters, module wiring, OIDC
> plumbing) so your 60 minutes go into the interesting agentic work — authoring
> and refining the deploy with Copilot, deploying, and debugging — **not**
> scaffolding. The meaningful engineering decisions are left as clearly-marked
> `// TODO`s on purpose. Extend it, replace it, or ignore it.

## Intended topology

Azure **Container Apps** as the compute target:

```
        Azure Container Registry (ACR)
                 │  (holds api + frontend images)
                 ▼
   ┌──────────── Container Apps Environment ────────────┐
   │                                                    │
   │   frontend (nginx)            api (Node/Express)   │
   │   external ingress :80        external ingress     │
   │   serves static files         :443 -> :3000        │
   │                                                    │
   └────────────────────┬───────────────────────────────┘
                        │ logs
                        ▼
             Log Analytics workspace

   Browser ──loads app──► frontend
   Browser ──calls /api/*──► api public FQDN (https)
```

- **ACR** — stores the two images the apps pull.
- **Log Analytics workspace** — a hard dependency of the Container Apps
  environment; provisioned first.
- **Container Apps Environment** — the shared boundary both apps run in. Apps in
  the same environment can address each other by app name (service discovery).
- **`api` Container App**: target port **3000** (matches `src/api-ts/Dockerfile`,
  which `EXPOSE`s 3000 and runs `npm start`). It needs external ingress because
  the browser calls it directly.
- **`frontend` Container App**: external ingress on port **80** (matches
  `src/frontend/Dockerfile`, nginx). nginx only serves the static app. It does
  not proxy `/api`. At start, `src/frontend/entrypoint.sh` writes
  `runtime-config.js` with `API_URL = API_PROTOCOL://API_HOST[:API_PORT]`, and
  the browser calls that URL. The Bicep sets `API_HOST` to the api's public FQDN,
  `API_PORT` to `443`, and `API_PROTOCOL` to `https`. The api already allows CORS
  from `*.azurecontainerapps.io`.

## How the Bicep maps to the two Dockerfiles

| Dockerfile | Build context | Port | Container App | Notes |
| --- | --- | --- | --- | --- |
| `src/api-ts/Dockerfile` | `src` | `EXPOSE 3000` | `<prefix>-<env>-api` | `targetPort: 3000`, external. The context is `src` (not `src/api-ts`) because the image also needs the shared SQL files in `src/database`. |
| `src/frontend/Dockerfile` | `src/frontend` | `EXPOSE 80` | `<prefix>-<env>-frontend` | `targetPort: 80`, external. Gets `API_HOST` = the api FQDN, `API_PORT` = `443`, `API_PROTOCOL` = `https`. |

Build commands, run from the folder that contains `src/` and `infra/`:

```bash
docker build -f src/api-ts/Dockerfile -t api src
docker build -f src/frontend/Dockerfile -t frontend src/frontend
# or build in Azure without a local Docker daemon:
az acr build -r <acr-name> -t api:<tag> -f src/api-ts/Dockerfile src
az acr build -r <acr-name> -t frontend:<tag> -f src/frontend/Dockerfile src/frontend
```

The workflow pushes both images to ACR, and the Bicep then references those image tags.

## Files

| File | Purpose |
| --- | --- |
| `main.bicep` | `targetScope = 'resourceGroup'`. Wires ACR, Log Analytics, the environment, and the two apps by calling the modules. Declares parameters + outputs. |
| `modules/registry.bicep` | ACR (stub — SKU/admin/network are TODO). |
| `modules/loganalytics.bicep` | Log Analytics workspace (stub — retention/SKU TODO). |
| `modules/containerapp-env.bicep` | Container Apps managed environment. |
| `modules/containerapp.bicep` | Generic app module, reused for **both** api and frontend. |
| `main.parameters.json` | Placeholder parameter values. Replace `<acr>` in the image references, and change `namePrefix` to something unique (see the note below). |

> **Unique names.** The ACR name is derived as `<namePrefix><environmentName>acr`
> and must be globally unique across Azure. With the defaults every team gets
> `octocatdevacr` and only the first deploy wins. Set `namePrefix` to something
> personal, for example your GitHub handle (lowercase letters and digits, up to
> 12 characters).

## What's provided vs. deliberately left as `TODO`

**Provided (so you don't start from a blank page):**

- Module structure and the wiring between them.
- Sensible parameters (`location`, `namePrefix`, `environmentName`, image
  references, `minReplicas` / `maxReplicas`) and outputs (ACR login server,
  frontend URL, api FQDN).
- The port mapping (api `3000`, frontend `80`) and the `API_HOST` / `API_PORT` /
  `API_PROTOCOL` wiring that tells the browser where the api lives.
- OIDC-based CI/CD plumbing in the workflow (no long-lived secrets).

**Left as `TODO` (the decisions that make this a real deploy — do these):**

- **SKUs** — ACR tier, Log Analytics retention, container CPU/memory.
- **api ingress visibility**: public today, because the browser calls the api
  directly. Internal-only is possible, but then you must add a `/api` reverse
  proxy to `src/frontend/nginx.conf` and point the frontend at its own origin.
- **Database / storage strategy** — the api ships with an in-container
  **SQLite** DB. In Container Apps that is **ephemeral** (it resets on every
  revision/scale event). Choose one: keep it ephemeral for a demo, mount an
  **Azure Files** volume to persist it, or move to a **managed DB**
  (Azure SQL / PostgreSQL) and inject a connection string. *Not decided for you.*
- **Registry auth** — the scaffold defaults to ACR **admin credentials** for a
  fast first deploy; the preferred approach is a **user-assigned managed
  identity** with the `AcrPull` role (no secrets). Swap it in.
- **Env vars / secrets** — real app configuration and how it's referenced.
- **Scaling rules** — replica counts are set, but add real scale triggers
  (HTTP concurrency, CPU, ...).
- **Service discovery**: confirm the frontend to api wiring works. Open the
  frontend URL, open the browser dev tools, and check that `/api/products` calls
  go to the api FQDN and return 200.

## Deploy it manually

```bash
# 1. Sanity-check the template compiles
az bicep build --file infra/main.bicep        # or: bicep build infra/main.bicep

# 2. Create a resource group
az group create --name <rg-name> --location <region>

# 3. Deploy (fill in the image references and a unique namePrefix)
az deployment group create \
  --resource-group <rg-name> \
  --template-file infra/main.bicep \
  --parameters infra/main.parameters.json \
  --parameters \
      namePrefix="<unique-prefix>" \
      apiImage="<acr>.azurecr.io/api:<tag>" \
      frontendImage="<acr>.azurecr.io/frontend:<tag>"

# 4. Read the outputs (e.g. the public frontend URL)
az deployment group show -g <rg-name> -n main \
  --query properties.outputs.frontendUrl.value -o tsv
```

> **Chicken-and-egg note:** the images live in the ACR this template creates, so
> on a first run either point `apiImage` / `frontendImage` at a temporary public
> placeholder image, deploy once to create the ACR, then build/push and redeploy
> — **or** split provisioning: create the ACR first, push images, then deploy the
> apps. The workflow leaves this ordering as a TODO for you to decide.

## Deploy it via the workflow

[`.github/workflows/deploy.yml`](../.github/workflows/deploy.yml) is an
OIDC-wired scaffold with `# TODO` steps (checkout → `azure/login` → build/push →
`az group create` → `az deployment group create` → update apps). It is **inert
by default**: the `push` trigger is commented out and it needs the OIDC secrets
below. Set those up, finish the TODO steps with Copilot, then run it from the
**Actions** tab (`workflow_dispatch`).

> GitHub Actions only reads workflows from `.github/workflows/` at the **root of
> the repository**. `scripts/setup-fork.sh` (run in [Challenge 1](../challenges/challenge-01.md))
> copies this file to the root of your MicroHack fork, so edit and run that copy. Its
> `run` steps start in the hack folder (`defaults.run.working-directory`).

Required GitHub **secrets**: `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`,
`AZURE_SUBSCRIPTION_ID`. Required **variables**: `AZURE_RESOURCE_GROUP`,
`AZURE_LOCATION`. See the header comment in the workflow for the federated-
credential subject (`repo:<owner>/<repo>:ref:refs/heads/main`). No client secret
is stored — auth is OIDC only. **Setting up the OIDC federated credential is the
single most common stumbling block — do it first and verify with a trivial login.**

## Tooling note

The repo's `.vscode/mcp.json` preconfigures an **Azure MCP Server**
(`@azure/mcp`). You can use it during the challenge to explore/verify Azure
resources — it's handy but not required by this scaffold.
