# Walkthrough Challenge 7 - Adaptive Apps Across Sovereign Environments

Duration: 60 minutes

## Prerequisites

Please ensure that you successfully verified the [General prerequisites](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/Readme.md#general-prerequisites) before continuing.

Use a **Bash terminal in your [Sovereign Cloud Codespace](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/Readme.md#recommended-environment-github-codespaces)**. It already includes the tools below. If using a local workstation instead, install them first:

* Azure CLI
* `kubectl` and `kubelogin` (`az aks install-cli` installs both)
* `jq`
* [Radius CLI (`rad`)](https://docs.radapp.io/getting-started/install/)

### Your two sites

The event runs one shared AKS cluster. On it, each participant gets two
**virtual clusters** ([vCluster](https://www.vcluster.com/docs/)), each in its
own namespace of the shared cluster:

| Site | Represents | Your access |
| --- | --- | --- |
| `site-azure` | The Azure site | Cluster administrator of its own Kubernetes API, reached through a local tunnel on port 16443 |
| `site-edge` | A sovereign private-cloud or edge site | Cluster administrator of its own Kubernetes API, reached through a local tunnel on port 17443 |

Each virtual cluster has its own API server and datastore, so each site runs
its own independent Radius control plane, exactly as two physical sites would.
Their pods run on the shared cluster's nodes inside your namespaces, where Pod
Security baseline, a quota and a network policy still apply. No API is exposed
to the internet: you reach each one through `kubectl port-forward` with your
Microsoft Entra ID sign-in.

> [!NOTE]
> In production the edge site would be self-managed Kubernetes on premises,
> such as K3s or AKS enabled by Azure Arc, often reached through a private path
> like Azure Bastion. Your facilitator may demonstrate that path; the Radius
> model you build here is the same.

Set the values shown on your lab dashboard:

```bash
SHARED_RG_ID="<Shared AKS Resource Group ID>"
export AKS_SUBSCRIPTION="$(cut -d/ -f3 <<<"$SHARED_RG_ID")"
export AKS_RESOURCE_GROUP="$(cut -d/ -f5 <<<"$SHARED_RG_ID")"
export AKS_CLUSTER="<Shared AKS Cluster>"
export AZURE_SITE_NAMESPACE="<Challenge 7 Azure Site Namespace>"
export EDGE_SITE_NAMESPACE="<Challenge 7 Edge Site Namespace>"
export SHARED_KUBECONFIG="$HOME/.kube/shared-aks.yaml"
```

## Task 1: Connect to and validate both sites (10 minutes)

💡 **Start with explicit target discipline. A Kubernetes context and a Radius workspace are independent selectors.**

### Connect to the shared cluster

```bash
mkdir -p "$HOME/.kube" && chmod 0700 "$HOME/.kube"
az aks get-credentials \
  --subscription "$AKS_SUBSCRIPTION" \
  --resource-group "$AKS_RESOURCE_GROUP" \
  --name "$AKS_CLUSTER" \
  --file "$SHARED_KUBECONFIG" \
  --overwrite-existing
kubelogin convert-kubeconfig --login azurecli --kubeconfig "$SHARED_KUBECONFIG"

kubectl --kubeconfig "$SHARED_KUBECONFIG" -n "$AZURE_SITE_NAMESPACE" get pods
kubectl --kubeconfig "$SHARED_KUBECONFIG" -n "$EDGE_SITE_NAMESPACE" get pods
```

Each namespace shows a running virtual cluster pod (`azure-0` or `edge-0`).
Confirm the sovereign-ready features of the Azure platform underneath:

```bash
az aks show \
  --subscription "$AKS_SUBSCRIPTION" \
  --resource-group "$AKS_RESOURCE_GROUP" \
  --name "$AKS_CLUSTER" \
  --query '{oidc:oidcIssuerProfile.enabled,workloadIdentity:securityProfile.workloadIdentity.enabled,entraOnly:disableLocalAccounts,serviceMesh:serviceMeshProfile.mode}' \
  --output table
```

### Retrieve each site's kubeconfig

Each virtual cluster publishes its administrator kubeconfig as a secret in your
namespace. Its context is already named `site-azure` or `site-edge`, and its server
address points at the local tunnel port. Radius
resolves installation contexts from the default kubeconfig, so merge both
contexts there:

```bash
for site in azure edge; do
  ns_var="$(tr '[:lower:]' '[:upper:]' <<<"$site")_SITE_NAMESPACE"
  file="$HOME/.kube/site-$site.yaml"
  kubectl --kubeconfig "$SHARED_KUBECONFIG" -n "${!ns_var}" get secret "vc-$site" \
    -o jsonpath='{.data.config}' | base64 -d >"$file"
  chmod 0600 "$file"
done

touch "$HOME/.kube/config"
MERGED_KUBECONFIG="$(mktemp)"
KUBECONFIG="$HOME/.kube/config:$HOME/.kube/site-azure.yaml:$HOME/.kube/site-edge.yaml" \
  kubectl config view --flatten >"$MERGED_KUBECONFIG"
install -m 0600 "$MERGED_KUBECONFIG" "$HOME/.kube/config"
rm -f "$MERGED_KUBECONFIG"
```

### Open the tunnels

In Codespaces, select **Terminal > New Terminal** (or **+** in the terminal panel) to open a second **Bash** terminal. Run the **variable setup block from Prerequisites again in that terminal**; terminals share files and networking, but not shell variables. Then start both tunnels and leave them running. Each tunnel reconnects automatically if its connection to the shared cluster drops:

```bash
tunnel() {
  echo "$BASHPID" >"/tmp/tunnel-$2.pid"
  while true; do
    kubectl --kubeconfig "$SHARED_KUBECONFIG" -n "$1" port-forward "svc/$2" "$3:443"
    echo "Tunnel to $2 closed; reconnecting..." >&2
    sleep 2
  done
}
tunnel "$AZURE_SITE_NAMESPACE" azure 16443 &
tunnel "$EDGE_SITE_NAMESPACE" edge 17443
```

Keep both terminals open in the same Codespace. No Codespaces port forwarding is needed: `kubectl` connects to `127.0.0.1` inside the Codespace. If the Codespace stops, reinitialize variables and restart the tunnels before continuing.

Return to the first terminal and validate both sites:

```bash
for ctx in site-azure site-edge; do
  kubectl --context "$ctx" get --raw='/readyz'; echo " $ctx"
  kubectl --context "$ctx" get namespaces
done
```

✅ Both readiness endpoints return `ok`, and each site lists only its own namespaces. Neither site can see the other, nor any other participant.

## Task 2: Install federated Radius control planes (20 minutes)

🔑 **A federated control plane keeps each site operationally independent. Shared source control can promote the same application model without introducing a runtime dependency between sites.**

### Install Radius on the edge site

```bash
kubectl config use-context site-edge

rad install kubernetes --kubecontext site-edge
rad workspace create kubernetes ws-local-prod \
  --context site-edge \
  --force
rad workspace switch ws-local-prod
rad group show rg-trading >/dev/null 2>&1 || rad group create rg-trading
rad group switch rg-trading
rad env show env-local-prod >/dev/null 2>&1 || rad env create env-local-prod \
  --group rg-trading \
  --kubernetes-namespace env-local-prod
rad env switch env-local-prod

kubectl wait --for=condition=Available deployments --all \
  --namespace radius-system \
  --timeout=10m
```

### Install Radius on the Azure site

```bash
kubectl config use-context site-azure

rad install kubernetes --kubecontext site-azure
rad workspace create kubernetes ws-azure-prod \
  --context site-azure \
  --force
rad workspace switch ws-azure-prod
rad group show rg-trading >/dev/null 2>&1 || rad group create rg-trading
rad group switch rg-trading
rad env show env-azure-prod >/dev/null 2>&1 || rad env create env-azure-prod \
  --group rg-trading \
  --kubernetes-namespace env-azure-prod
rad env switch env-azure-prod

kubectl wait --for=condition=Available deployments --all \
  --namespace radius-system \
  --timeout=10m
```

> [!TIP]
> If `kubectl wait` times out or `rad install` was interrupted (for example by a dropped tunnel), `rad` reports `Found existing Radius installation` on the next attempt and skips the incomplete parts. Check that both tunnels answer, then run `rad install kubernetes --kubecontext <site> --reinstall` for that site.

#### Troubleshooting Radius on a site

| Symptom | Cause | Fix |
| --- | --- | --- |
| `rad install` ends with the Helm release `radius` in status `failed`, and no `contour` pods exist in `radius-system` | The Radius control plane (`ucp`) became ready later than the installer waited, which happens on the shared platform's virtual clusters. | Check both tunnels, then `rad install kubernetes --kubecontext <site> --reinstall`. |
| `rad group create` fails with `'' is not a valid resource id` | Same incomplete install: the CLI cannot reach the `ucp` API. | Fix the install first (row above); then rerun the `rad group create` line. |
| `--reinstall` does not help; `kubectl --context <site> get apiservice v1alpha3.api.ucp.dev` shows `MissingEndpoints` although the `ucp` pod is `Running` | The `ucp` Service has no endpoints because the virtual cluster's pod sync conflicted (`object has been modified` in its logs). | `kubectl --context <site> -n radius-system rollout restart deployment/ucp`, wait for it with `kubectl --context <site> -n radius-system rollout status deployment/ucp`, then `rad install kubernetes --kubecontext <site> --reinstall`. If it persists, ask the facilitator. |

💡 **This challenge does not register an Azure provider with Radius. The portable application uses Kubernetes compute only. Later Adaptive Apps challenges can add workload identity and recipes for Azure-managed capabilities without changing the application boundary.**
## Task 3: Create one portable application model (10 minutes)

💥 **Create a Radius Bicep file that contains no AKS cluster name, VM address, namespace, or cloud-specific resource.**

First configure the `radius` extension in `bicepconfig.json` **in the directory where you will create `sovereign-web.bicep`**. The extension declaration needs this mapping; installing Radius on the clusters does not configure the local Bicep compiler.

```bash
if [[ -e bicepconfig.json ]]; then
  printf '%s\n' 'Keep the existing configuration; merge the radius extension mapping shown below into its extensions object.'
else
  cat >bicepconfig.json <<'JSON'
{
  "extensions": {
    "radius": "br:biceptypes.azurecr.io/radius:latest"
  }
}
JSON
fi
```

If the file already exists, add or update `extensions.radius` with the value above without removing other settings. The first build downloads the extension types from the registry, so registry access is required. Keep this configuration beside the application for both deployments.

```bash
cat >sovereign-web.bicep <<'BICEP'
extension radius

@description('The Radius environment ID injected by the Radius CLI.')
param environment string

resource app 'Applications.Core/applications@2023-10-01-preview' = {
  name: 'sovereign-web'
  properties: {
    environment: environment
  }
}

resource web 'Applications.Core/containers@2023-10-01-preview' = {
  name: 'web'
  properties: {
    application: app.id
    container: {
      image: 'nginx:1.27-alpine'
      ports: {
        http: {
          containerPort: 80
        }
      }
    }
  }
}
BICEP
```

Compile with the same Radius-managed Bicep binary used by `rad deploy` before contacting either control plane:

```bash
"$HOME/.rad/bin/bicep" build --stdout sovereign-web.bicep >/dev/null
```

> [!IMPORTANT]
> Continue only if compilation succeeds. `BCP204: Extension "radius" is not recognized` means the extension mapping is missing from the effective Bicep configuration. Check the configuration beside the Bicep file, not just the terminal's current directory. The later `Application "sovereign-web" does not exist` message is expected after a failed build: no application was deployed. Fix compilation and rerun `rad deploy` before running the graph or resource-list commands; do not reinstall either cluster to resolve this local compiler error.

Review the file and identify the portability boundary:

* The application team owns the application, image, and requested port.
* The selected Radius environment owns the Kubernetes namespace and target control plane.
* A platform team can later attach recipes to portable capability resources without adding platform details to this application model.

## Task 4: Deploy the unchanged model twice (15 minutes)

### Deploy to the edge site

```bash
kubectl config use-context site-edge
rad workspace switch ws-local-prod
rad group switch rg-trading
rad env switch env-local-prod

test "$(kubectl config current-context)" = 'site-edge'
rad deploy sovereign-web.bicep \
  --workspace ws-local-prod \
  --group rg-trading \
  --environment env-local-prod

rad app graph --application sovereign-web
rad resource list --application sovereign-web
```

Expose the application with the command below. In **Codespaces**, open the **Ports** tab, add port **8080** if it is not automatically forwarded, keep its visibility **Private**, and select **Open in Browser**. A literal `localhost` URL in your laptop's browser does not target the Codespace. For a local workstation, browse to <http://localhost:8080> instead. After viewing the application, stop the foreground process with <kbd>Ctrl</kbd>+<kbd>C</kbd>:

```bash
rad resource expose Applications.Core/containers web \
  --application sovereign-web \
  --port 8080 \
  --remote-port 80
```

### Deploy the same file to the Azure site

```bash
kubectl config use-context site-azure
rad workspace switch ws-azure-prod
rad group switch rg-trading
rad env switch env-azure-prod

test "$(kubectl config current-context)" = 'site-azure'
rad deploy sovereign-web.bicep \
  --workspace ws-azure-prod \
  --group rg-trading \
  --environment env-azure-prod

rad app graph --application sovereign-web
rad resource list --application sovereign-web
```

Expose the Azure site application, then open forwarded port **8080** from the Codespaces **Ports** tab as above (or <http://localhost:8080> on a local workstation):

```bash
rad resource expose Applications.Core/containers web \
  --application sovereign-web \
  --port 8080 \
  --remote-port 80
```

> [!IMPORTANT]
> Do not edit `sovereign-web.bicep` between deployments. Changing the target selectors is the point of the exercise.

## Task 5: Validate site independence (5 minutes)

Stop the Azure site exposure, switch back to the edge site, and inspect its application without selecting or contacting the Azure site's Radius control plane:

```bash
kubectl config use-context site-edge
rad workspace switch ws-local-prod
rad app graph --application sovereign-web
kubectl get pods --all-namespaces --selector radapp.io/application=sovereign-web
```

Now cut the Azure site off by stopping only its tunnel, then repeat the commands above:

```bash
kill "$(cat /tmp/tunnel-azure.pid)"; pkill -f 'port-forward svc/azure 16443:443'
kubectl --context site-azure get --raw='/readyz' --request-timeout=5s || echo 'Azure site unreachable'
```

 The edge site still answers, and its application keeps running: nothing on the edge depends on the Azure control plane. To reconnect the Azure site afterwards, run `tunnel "$AZURE_SITE_NAMESPACE" azure 16443 &` in the second terminal.

🔑 **The two applications have the same name and model but independent state. A loss of the Azure site or of connectivity to Azure does not remove the edge control plane or its running application. Data synchronization, configuration promotion, and disconnected software distribution remain separate architecture decisions.**

## Validation

You have completed the challenge when:

* Both site APIs are healthy through their local tunnels, and neither site can see the other.
* Both `radius-system` installations are healthy.
* The workspace target matches the Kubernetes context before every deployment.
* `sovereign-web.bicep` remains unchanged.
* Both Radius control planes show an independent `sovereign-web` graph.
* Each deployment displays the NGINX page through local port forwarding.
* The edge site keeps answering while the Azure site's tunnel is stopped.
* You can explain why federated control planes improve site autonomy and where Radius recipes fit when managed and local capability implementations differ.

> [!NOTE]
> Your two virtual clusters run on the shared event cluster and are removed with it after the event. Nothing in your own resource group accrues charges for this challenge.