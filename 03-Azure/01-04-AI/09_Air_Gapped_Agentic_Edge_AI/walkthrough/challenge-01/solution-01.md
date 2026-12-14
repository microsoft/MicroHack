# Solution 01 — Provision & Verify the Sovereign Edge Kubernetes Foundation

**[Home](../../Readme.md)** - [Back to Challenge 01](../../challenges/challenge-01.md) - [Next Solution →](../challenge-02/solution-02.md)

**Duration:** 30 minutes

## Step 1: Connect to the Edge Host VM

1. Open the [Azure Portal](https://portal.azure.com) and navigate to your lab Resource Group (`ResourceGroupName` from your lab credentials).
2. Select your **Edge Host VM** (`EdgeHostVmName`, default `edgeai-host-...`).
3. Select **Connect** > **Bastion**, enter `EdgeHostAdminUsername` (`edgeadmin`) and `EdgeHostAdminPassword`, and open a browser terminal session.
   > **Where do I find `EdgeHostAdminUsername` and `EdgeHostAdminPassword`?**
   > - **Hackbox / Workshop Portal:** Copy `EdgeHostAdminUsername` (`edgeadmin`) and `EdgeHostAdminPassword` (and the direct `AzurePortalEdgeVmUrl` link) from your **Lab Credentials** tab.
   > - **Azure Portal Key Vault:** In your lab Resource Group, open the Key Vault (`edgeai-kv-...`) -> **Objects** > **Secrets**, where `EdgeHostAdminUsername` and `EdgeHostAdminPassword` are stored automatically by `main.bicep`.
   > - **No-Password Alternative:** You can also select **Operations** > **Run command** > **RunShellScript** directly on the VM blade in the Azure Portal, or reset the password anytime via **Help** > **Reset password**.
   > - **Manual / Self-Paced Deployment:** If you are running in your own subscription without pre-provisioned lab automation, deploy [`resources/infra/main.bicep`](../../resources/infra/main.bicep) with your own password:
   > ```bash
   > az deployment group create \
   >   --resource-group <your-rg> \
   >   --template-file resources/infra/main.bicep \
   >   --parameters edgeProfile=fast-k3s adminPasswordOrKey='<StrongPassword123!>'
   > ```

![Connecting to the Ubuntu 24.04 Edge Host VM via Azure Bastion](../../img/bastion-edge-host-login.png)

> [!TIP]
> **Keep your shell alive.** Bastion web sessions can drop during long `az` commands, and every reconnect starts a new shell. Start `tmux` right after you sign in. After a reconnect, run the same command again to get your running shell back:
>
> ```bash
> tmux new -A -s lab
> ```
>
> Paste into the Bastion terminal with **Ctrl+Shift+V**. Allow clipboard access when the browser asks.

---

## Step 2: Verify Kernel Limits, K3s, and CLI Tooling

Inside the Edge Host VM terminal, verify that `cloud-init` has completed:

```bash
cat /var/log/edge-bootstrap-complete.log
```

Verify the Linux kernel `inotify` and file-descriptor limits required by **Azure IoT Operations** and **Foundry Local**:

```bash
sysctl fs.inotify.max_user_instances fs.inotify.max_user_watches fs.file-max
```

Expected output:

```text
fs.inotify.max_user_instances = 8192
fs.inotify.max_user_watches = 524288
fs.file-max = 100000
```

Verify that your single-node K3s cluster is `Ready` and clone the MicroHack repository onto the Edge Host if not already present:

```bash
export KUBECONFIG=~/.kube/config
kubectl get nodes -o wide
helm version --short
az version
```

Clone only this MicroHack folder and change into it. A full clone of the repository is about 1.5 GB and takes a few minutes; a shallow, sparse clone takes seconds:

```bash
git clone --depth 1 --filter=blob:none --sparse https://github.com/microsoft/MicroHack.git ~/MicroHack
cd ~/MicroHack
git sparse-checkout set 03-Azure/01-04-AI/09_Air_Gapped_Agentic_Edge_AI
cd 03-Azure/01-04-AI/09_Air_Gapped_Agentic_Edge_AI
```

---

## Step 3: Sign In to Azure & Set Environment Variables

Sign in to Azure on the Edge Host VM. You can sign in either with your workshop user account (`az login --use-device-code`) or directly via the Edge Host VM's User-Assigned Managed Identity (which is pre-authorized with `Contributor` and `Role Based Access Control Administrator` on your lab Resource Group):

```bash
# Option A: Sign in with your workshop user account
az login --use-device-code

# Option B (Fast Unattended Alternative): Sign in with the Edge Host VM's Managed Identity
# UAMI_CLIENT_ID=$(curl -s -H Metadata:true "http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https://management.azure.com/" | jq -r .client_id)
# az login --identity --client-id "$UAMI_CLIENT_ID"
```

Next, create and source `~/edge-env.sh`. This block queries the Azure Instance Metadata Service (`169.254.169.254`) on the Edge Host VM to discover your `SUBSCRIPTION_ID`, `RESOURCE_GROUP`, and `VM_LOCATION`. It reads `ARC_LOCATION` from the `ArcControlPlaneLocation` VM tag that the lab automation sets, and builds `CLUSTER_NAME` from the VM name, which shares its suffix with `ArcClusterName`. **No manual placeholder editing is required:**

```bash
cat << 'EOF' > ~/edge-env.sh
IMDS="http://169.254.169.254/metadata/instance/compute"
export SUBSCRIPTION_ID=$(curl -s -H Metadata:true "$IMDS/subscriptionId?api-version=2021-02-01&format=text")
export RESOURCE_GROUP=$(curl -s -H Metadata:true "$IMDS/resourceGroupName?api-version=2021-02-01&format=text")
export VM_LOCATION=$(curl -s -H Metadata:true "$IMDS/location?api-version=2021-02-01&format=text")
VM_NAME=$(curl -s -H Metadata:true "$IMDS/name?api-version=2021-02-01&format=text")
ARC_LOCATION_TAG=$(curl -s -H Metadata:true "$IMDS/tagsList?api-version=2021-02-01" | jq -r '.[] | select(.name=="ArcControlPlaneLocation") | .value' 2>/dev/null)
export ARC_LOCATION="${ARC_LOCATION_TAG:-westeurope}"
export CLUSTER_NAME="${VM_NAME/-host-/-arck8s-}"
export SCHEMA_STORAGE_ACCOUNT=$(az storage account list -g "$RESOURCE_GROUP" --query "[0].name" -o tsv)
export KUBECONFIG=~/.kube/config
EOF

source ~/edge-env.sh
az account set --subscription "$SUBSCRIPTION_ID"
echo "Subscription: $SUBSCRIPTION_ID | RG: $RESOURCE_GROUP | VM Location: $VM_LOCATION | Arc/AIO Location: $ARC_LOCATION | Cluster: $CLUSTER_NAME | Storage: $SCHEMA_STORAGE_ACCOUNT"
```

Check that `Cluster` matches `ArcClusterName` and `Arc/AIO Location` matches `ArcControlPlaneLocation` on your lab dashboard. If one differs, edit `~/edge-env.sh` and set the dashboard value. Every later challenge starts with `source ~/edge-env.sh`, and the walkthroughs append new variables to the same file, so a new shell after a Bastion reconnect has everything it needs.

> **How is `ARC_LOCATION` chosen?**
> Even when your Edge Host VM runs in `swedencentral` or another lab region (chosen for VM size availability), **Azure Device Registry** and **Azure IoT Operations** need a [region that Azure IoT Operations supports](https://learn.microsoft.com/azure/iot-operations/overview-support#supported-regions) (`westeurope`, `northeurope`, `germanywestcentral`, `eastus`, `eastus2`, `westus`, `westus2`, `westus3`, `southcentralus`). The lab automation tries `westeurope`, `northeurope` and `germanywestcentral` in that order and keeps the first one your subscription accepts. Your `ConnectedCluster`, `CustomLocation`, `SchemaRegistry`, `DeviceRegistry Namespace`, and `IoTOperations` instance must all share this region.

If resource providers have not yet been registered in your subscription, run the helper script:

```bash
bash resources/infra/register-providers.sh
```

---

## Step 4: Connect the Kubernetes Cluster to Azure Arc (~4 minutes)

Connect your K3s cluster to **Azure Arc** in `$ARC_LOCATION` with **OIDC Issuer** and **Workload Identity** enabled (required by Azure IoT Operations):

```bash
az connectedk8s connect \
  --name "$CLUSTER_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --location "$ARC_LOCATION" \
  --subscription "$SUBSCRIPTION_ID" \
  --enable-oidc-issuer \
  --enable-workload-identity \
  --disable-auto-upgrade
```

Enable **Custom Locations** on the cluster using the Microsoft Entra Object ID of the `Microsoft.ExtendedLocation` service principal. The `az ad sp show` lookup needs Microsoft Graph read access, which your user account normally has. The VM's managed identity does not have it, so the lookup returns nothing when you signed in with Option B. In that case run the same `az ad sp show` command once in **Azure Cloud Shell** in the portal (it runs as your user) and paste the value here. It is the same for everyone in the tenant, so a coach can also share it:

```bash
CUSTOM_LOCATION_RP_OID=$(az ad sp show --id bc313c14-388c-4e7d-a58e-70017303ee3b --query id -o tsv 2>/dev/null)
# If the lookup is empty (managed identity), run the command in Azure Cloud Shell and paste the value:
# CUSTOM_LOCATION_RP_OID="<object id from Cloud Shell>"

if [ -n "$CUSTOM_LOCATION_RP_OID" ]; then
  az connectedk8s enable-features \
    --name "$CLUSTER_NAME" \
    --resource-group "$RESOURCE_GROUP" \
    --custom-locations-oid "$CUSTOM_LOCATION_RP_OID" \
    --features cluster-connect custom-locations
else
  echo "CUSTOM_LOCATION_RP_OID is empty. Set it as shown above, then run this block again."
fi
```

---

## Step 5: Verify Azure Arc Connectivity

Confirm that the cluster shows `Connected` in Azure and all `azure-arc` pods are `Running`:

```bash
az connectedk8s show \
  --name "$CLUSTER_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --query "{Name:name, Status:connectivityStatus, K8sVersion:kubernetesVersion, OidcEnabled:oidcIssuerProfile.enabled}" \
  --output table

kubectl get pods -n azure-arc
```

![Challenge 01 — Azure Portal Resource Group Overview](../../img/portal-resource-group-overview.png)

![Challenge 01 — Azure Portal Arc-enabled Kubernetes Cluster Connected (K3s v1.33.13+k3s2)](../../img/portal-arc-cluster-connected.png)

![Challenge 01 — CLI & Arc-enabled Kubernetes Verification](../../img/challenge-01-portal-and-arc.png)

**Common stumbles:** `Unable to fetch the Custom Location OID` warning during `az connectedk8s enable-features` (harmless when `--custom-locations-oid` is explicitly supplied) · `kubectl` permission denied (ensure `export KUBECONFIG=~/.kube/config` is set).

### Troubleshooting

| Symptom | Cause | Resolution |
| :--- | :--- | :--- |
| `az connectedk8s connect` fails with `RequestDisallowedByAzure` | The region does not accept new resources of this type for your subscription. | Set `ARC_LOCATION` in `~/edge-env.sh` to the next supported region (`northeurope`, then `germanywestcentral`), run `source ~/edge-env.sh`, and connect again. If a cluster resource was half created, remove it first with `az connectedk8s delete --name "$CLUSTER_NAME" --resource-group "$RESOURCE_GROUP" --yes`. Use the same region in Challenge 02. |
| `az ad sp show` returns nothing | You signed in with the managed identity, which cannot read Microsoft Graph. | Run `az ad sp show --id bc313c14-388c-4e7d-a58e-70017303ee3b --query id -o tsv` in Azure Cloud Shell (your user) and paste the value, or sign in with `az login --use-device-code` and run the lookup again. |
| `CLUSTER_NAME` differs from `ArcClusterName` on the dashboard | The VM was not deployed by the lab automation, or the name was edited. | Edit `~/edge-env.sh` and set `CLUSTER_NAME` to the dashboard value. |
| The Bastion terminal closed during a long command | Bastion web sessions drop after idle periods or network blips. | Reconnect, run `tmux new -A -s lab` to get your shell back, then `source ~/edge-env.sh`. |
| Paste does nothing in the Bastion terminal | The browser blocks clipboard access. | Use **Ctrl+Shift+V** and allow clipboard access for the Azure portal. |

---

## Grounding Questions — Suggested Answers

**1. Why must `fs.inotify.max_user_watches` and `fs.inotify.max_user_instances` be raised on the Linux host before deploying Azure IoT Operations and Foundry Local?**
Kubernetes operators, Istio sidecars, OpenTelemetry collectors, and Azure IoT Operations broker pods all watch ConfigMaps, Secrets, and projected SAT token files via Linux `inotify`. Default Ubuntu limits (`128` instances / `8192` watches) are quickly exhausted by multi-extension clusters, causing `too many open files` errors in kubelet and ConfigMap reloaders.

**2. What is the role of an Azure Arc Custom Location (`Microsoft.ExtendedLocation/customLocations`), and how does it allow Azure Resource Manager (ARM) to deploy resources onto an on-premises Kubernetes cluster?**
A Custom Location maps an Azure Resource Manager target scope onto a specific Kubernetes namespace and set of Arc cluster extensions. When you create an Azure resource targeting that Custom Location, the `resource-sync-agent` pod inside `azure-arc` translates the ARM resource into Kubernetes Custom Resources (CRs) on the local cluster.

**3. Why can the Edge Host VM reside in `swedencentral` (or another lab region) while the Azure Arc `connectedCluster` resource is registered in `$ARC_LOCATION` (for example `westeurope`)?**
An Azure Arc `connectedCluster` is a metadata projection of an edge Kubernetes cluster that could physically sit in any factory worldwide. Its Azure region only determines which regional Azure Arc and Azure IoT Operations control-plane endpoints manage its ARM metadata.

[Back to Challenge 01](../../challenges/challenge-01.md) | [Next Solution →](../challenge-02/solution-02.md)
