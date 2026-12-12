# Walkthrough Challenge 5 - Azure Voting App on confidential AKS nodes

**Estimated duration:** 30-45 minutes

## Objective

Deploy and validate the Azure Voting App and runtime attestation UI on the
event's **shared AKS cluster**. The facilitator provisions one cluster for the
whole event with a pool of Ubuntu AMD SEV-SNP nodes labelled
`workload=confidential`. You work in **your own namespace** on it, with Azure
RBAC Writer rights there only. The script deploys only applications and never
creates, scales or deletes the cluster or its pools.

How attestation works on a shared cluster: reading a node's vTPM needs a
privileged pod. Participants never run one (your namespace enforces Pod
Security **baseline**). Instead, the facilitator runs one attestation agent per
confidential node in `cc-system`. Your unprivileged attestation UI asks the
agent **on its own node** for a fresh token; the agent's Service uses
`internalTrafficPolicy: Local`, so the token always describes the node your pod
runs on.

> [!IMPORTANT]
> **Execution environment.** Use your [Sovereign Cloud Codespace](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/Readme.md#recommended-environment-github-codespaces), as in Challenge 4. Open a new terminal and run `pwsh` to enter **PowerShell 7**. Azure CLI and `kubectl` are already installed. A local PowerShell 7+ session with the same tools is an alternative.

## Prerequisites

- The [general MicroHack prerequisites](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/Readme.md#general-prerequisites).
- PowerShell 7 or later (included in the Sovereign Cloud Codespace).
- Azure CLI signed in with your lab account.
- The **Shared AKS Cluster**, **Shared AKS Resource Group ID** and **Challenge 5 Namespace** values from your lab dashboard. The shared confidential pool (`cvmnodepool`) is already running; application deployment needs no VM quota.
- `kubectl` and `kubelogin` on PATH (both included in the Codespace). The shared cluster accepts Microsoft Entra ID sign-in only.

The current confidential AKS capability is GA. The old `aks-preview` extension
and `AzureLinuxCVMPreview` feature registration are not used.

### Sign in and verify

```powershell
# Only if your Azure CLI session has expired or uses the wrong account:
az login --use-device-code --tenant '<your-tenant-id>'
az account set --subscription '<your-subscription-id>'
az account show --query "{sub:name, id:id, tenant:tenantId}" --output table
kubectl version --client
kubelogin --version
```

> [!NOTE]
> Only the Azure CLI sign-in is needed. Console handles SKU/quota checks and
> infrastructure provisioning; the application script does not call Az PowerShell.

### Check for a conflicting `aks-preview` extension

If the `aks-preview` Azure CLI extension is installed - for example from an
earlier AKS lab - it intercepts every `az aks` command. A version that predates
your current Azure CLI fails to load and stops the deployment. This challenge
does not use `aks-preview`.

```powershell
az extension list --output table

# Remove it if listed
az extension remove --name aks-preview

# Confirm 'az aks' works again (an empty list is a valid result)
az aks list --output table
```

> [!NOTE]
> Challenge 5 does not use the Confidential VM Orchestrator enterprise
> application. That identity is required by the customer-managed confidential
> OS disk path demonstrated in Challenge 5.5. See
> [when Confidential VM Orchestrator is required](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-05/CVM-ORCHESTRATOR.md).

> [!IMPORTANT]
> The cluster is shared by every participant and by Challenge 7. You can only
> change your own namespace. Cleanup removes only Challenge 5's named
> applications.

## Task 1: Configure the MicroHack environment

In Codespaces, the repository is already cloned. In your PowerShell terminal, run:

```powershell
Set-Location /workspaces/microhack/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-05
```

**Continuing from Challenge 4 locally:** if your terminal is still in `walkthrough/challenge-04`, switch to the sibling directory:

```powershell
Set-Location ../challenge-05
```

Otherwise, navigate to `03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-05` within your local checkout. Stay in this directory for the commands below.

Set the values from your lab dashboard. The **Shared AKS Resource Group ID**
looks like `/subscriptions/<id>/resourceGroups/rg-sovereign-shared`; it can be in
a different subscription from your own resource group. For manual delivery, use
the values the facilitator printed with `deploy-shared-platform.ps1`.

```powershell
$sharedRg = "<Shared AKS Resource Group ID>"
$env:AKS_SUBSCRIPTION = ($sharedRg -split '/')[2]
$env:AKS_RESOURCE_GROUP = ($sharedRg -split '/')[4]
$env:AKS_CLUSTER = "<Shared AKS Cluster>"
$env:LAB_NAMESPACE = "<Challenge 5 Namespace>"   # lab-xxxxxxxx
az aks show --subscription $env:AKS_SUBSCRIPTION --resource-group $env:AKS_RESOURCE_GROUP --name $env:AKS_CLUSTER --query '{name:name,location:location,state:provisioningState}' --output table
```

> [!NOTE]
> These are PowerShell environment variables (`$env:` prefix). Alternatively,
> pass `-Subscription`, `-ResourceGroup`, `-ClusterName` and `-Namespace`.
> `-ConfidentialNodePool` defaults to `cvmnodepool`. The cluster's actual
> region is used; Challenge 4's ACI `LOCATION=northeurope` does not change it.

## Task 2: Run the automated deployment

From the `walkthrough/challenge-05` directory containing [Deploy-VotingAppCC.ps1](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-05/Deploy-VotingAppCC.ps1), run:

```powershell
./Deploy-VotingAppCC.ps1 -Deploy
```

The script automatically:

1. Validates the shared cluster and its Ubuntu AMD SEV-SNP confidential pool.
2. Retrieves credentials into a temporary kubeconfig with an explicit context, converts it to Microsoft Entra ID sign-in with `kubelogin`, and leaves your default context unchanged.
3. Checks that you can deploy into your namespace.
4. Deploys the voting applications and the unprivileged attestation ConfigMap/UI there. The confidential pool is tainted, so the front end and the UI carry a matching toleration.
5. Waits for rollouts and LoadBalancer IP addresses, then removes the temporary kubeconfig.

> [!NOTE]
> **Expect several minutes for application startup.** The cluster already
> exists, but image downloads, package installation and LoadBalancer allocation
> take time. The script retries the
> front-end smoke test up to 30 times, so early "not responding yet" messages
> are expected rather than a failure.

A successful run prints both public URLs. Your namespace allows two
LoadBalancer services, exactly the two this challenge creates.

## Task 3: Verify workload placement

```powershell
$context = "challenge-05-$env:AKS_CLUSTER"
az aks get-credentials --subscription $env:AKS_SUBSCRIPTION --resource-group $env:AKS_RESOURCE_GROUP --name $env:AKS_CLUSTER --context $context --overwrite-existing
kubelogin convert-kubeconfig --login azurecli
kubectl --context $context get nodes -l workload=confidential --show-labels
kubectl --context $context -n $env:LAB_NAMESPACE get pods --output wide
kubectl --context $context -n $env:LAB_NAMESPACE get deployment azure-vote-front --output jsonpath='{.spec.template.spec.nodeSelector}'
```

Confirm that `azure-vote-front` and `cc-attest` run on nodes with the
`workload=confidential` label. The Redis back end runs on the general pool.
You can read node labels but no other participant's namespace:

```powershell
kubectl --context $context auth can-i list pods --all-namespaces   # no
kubectl --context $context -n $env:LAB_NAMESPACE auth can-i create deployments   # yes
```

## Task 4: Exercise the applications

The script prints both public URLs.

> [!TIP]
> If your browser refuses the plain-HTTP public IPs (managed Edge or Chrome
> can show `ERR_BLOCKED_BY_CLIENT` or an HTTPS-only warning), forward the
> services through the Codespace instead. Run each command in its own terminal
> and leave it running:
>
> ```powershell
> kubectl --context $context -n $env:LAB_NAMESPACE port-forward service/azure-vote-front 8080:80
> kubectl --context $context -n $env:LAB_NAMESPACE port-forward service/cc-attest 8081:80
> ```
>
> Then open the **Ports** tab and use the forwarded HTTPS address for 8080
> (voting app) and 8081 (attestation UI). The attestation result is the same:
> the request still runs on your pod on the confidential node.

1. Open the Azure Voting App and submit several votes.
2. Open the attestation UI and select **Attest**.
3. Confirm the MAA token reports `sevsnpvm` and `azure-compliant-cvm`.
4. Confirm `x-ms-sevsnpvm-is-debuggable` is `false`.
5. Review the launch measurement and policy hash as cryptographic evidence.

The attestation UI names the pod and the confidential node it runs on, then
displays the verified token:

![Runtime attestation UI in a browser showing the pod and node names, the MAA endpoint and nonce, an outer envelope of azurevm with inner TEE sevsnpvm, an azure-compliant-cvm verdict, and the start of the x-ms-isolation-tee claims table](./images/03-aks-attestation-result.png)

> [!NOTE]
> The token has two layers. The **outer** `azurevm` envelope is issued by the
> Azure HCL and carries VM-level claims such as the vTPM PCR quote and Secure
> Boot state. The **inner** `x-ms-isolation-tee` sub-token carries the SEV-SNP
> hardware evidence that MAA verified. Seeing `azurevm` as the outer type is
> expected on AKS confidential nodes - check the inner block for `sevsnpvm`.

Your attestation UI forwards each request to the agent on its own node. The
agent reads that node's vTPM through `/dev/tpmrm0`, calls MAA, and returns the
signed token; the UI checks that the agent's node matches its own before
rendering the claims. In production, a relying application should validate the
token signature, issuer, nonce, and required claims before releasing data.

## Troubleshooting

| Message | Cause | Fix |
| --- | --- | --- |
| Expected a ready Ubuntu AMD SEV-SNP user pool | Provisioning is incomplete. | Ask the facilitator. Do not create another cluster. |
| `You cannot deploy into namespace ...` | `LAB_NAMESPACE` is not your Challenge 5 namespace, or the facilitator has not finished the shared platform. | Copy the value from the dashboard again; otherwise ask the facilitator to rerun the setup. |
| `kubelogin is required` / `exec: "kubelogin": executable file not found` | Running outside the Codespace, or the Codespace setup was still running when the terminal opened. | In the Codespace, wait for the creation log to show `Installed tool versions`, then open a new terminal. Elsewhere, `az aks install-cli`, then reopen the terminal. |
| Browser shows `ERR_BLOCKED_BY_CLIENT` or refuses the `http://` public IP | Managed browser policy blocks plain HTTP to IP addresses. | Use the `kubectl port-forward` tip in Task 4 and the Codespace's forwarded HTTPS address. |
| `Attestation agent returned HTTP ...` in the UI | The node's agent is restarting or not ready. | Wait a minute and select **Attest** again; if it persists, ask the facilitator to check `cc-system`. |
| `ModuleNotFoundError: No module named 'msrestazure'` in a Python traceback during `az aks create` | A stale `aks-preview` CLI extension is intercepting `az aks` commands. This challenge does not need it. | `az extension remove --name aks-preview`, verify with `az aks list -o table`, then re-run. |
| `Azure CLI is not signed in. Run az login.` | No Azure CLI session. | `az login`, then `az account set --subscription <sub-id>`. |
| `<VARIABLE> is not set. Define the MicroHack environment variables...` | Task 1 variables missing, or set with Bash syntax instead of `$env:`. | Re-run the Task 1 block in the current PowerShell session. |
| `Cannot read the shared AKS cluster` | The subscription or resource group from the Shared AKS Resource Group ID is wrong. | Re-run the Task 1 block with the exact dashboard value. |
| `az aks get-credentials failed` / `kubectl get nodes failed` | Cluster not reachable or `kubectl` missing. | `az aks install-cli`, then re-run the Task 1 block. |
| Rollout or LoadBalancer timeout | Image pull, scheduling, or public IP allocation is slow. | Inspect with the commands below, then re-run `-Deploy`; the script is idempotent for existing resources. |

Check rollout and bootstrap logs:

```powershell
kubectl --context $context -n $env:LAB_NAMESPACE get pods --output wide
kubectl --context $context -n $env:LAB_NAMESPACE describe deployment azure-vote-front
kubectl --context $context -n $env:LAB_NAMESPACE logs deployment/cc-attest --tail=100
```

Region, SKU and quota selection belong to facilitator provisioning. Rerunning
the workload script does not request or consume quota for another cluster.

## Task 5: Clean up

```powershell
./Deploy-VotingAppCC.ps1 -Cleanup
```

Cleanup removes only the three Challenge 5 deployments, three services and
attestation ConfigMap from your namespace. It retains the shared cluster, its
node pools, your namespaces and all Challenge 7 resources.

> [!IMPORTANT]
> Clean up the applications after Challenge 5 to release their public services.
> The shared cluster keeps running for everyone; Console or the organizer
> removes it after the whole event.

## Source alignment

The complete Azure Voting App confidential AKS source is retained as an
unchanged local snapshot under
[`resources/azure-voting-app`](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-05/resources/azure-voting-app/README.md). The
top-level deployment script is derived from that source with only the
MicroHack-specific changes listed in [https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-05/UPSTREAM-SOURCE.md](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-05/UPSTREAM-SOURCE.md).
Use the top-level script for this walkthrough; the script inside `resources`
is retained only as the unchanged upstream reference.
