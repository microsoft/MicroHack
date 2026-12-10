# Challenge 5 upstream source

The local [`resources/azure-voting-app`](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-05/resources/azure-voting-app/README.md)
directory is a byte-for-byte snapshot of the Azure Confidential Computing
Azure Voting App sample.

- Original repository: `Azure/confidential-computing`
- Source path: `aks-samples/azure-voting-app`
- Source commit: `37f033361f1ded657e26382534f42b5f95a88054`
- Source commit date: 2026-06-04

The original repository and commit URL returned HTTP 404 during the 2026-09-30 link check. Use the checked-in snapshot linked above; the provenance values are retained for reference, and the snapshot has not been changed.

Do not edit the snapshot when making MicroHack-specific changes. The
top-level `Deploy-VotingAppCC.ps1` starts from the upstream script and contains
the workshop adaptations.

> [!IMPORTANT]
> Run the top-level script from the Challenge 5 walkthrough directory. The
> script inside `resources/azure-voting-app` is the unchanged upstream
> reference and creates and deletes its own resource group.

## MicroHack adaptations

1. Read the shared cluster's subscription, resource group and name (`AKS_SUBSCRIPTION`, `AKS_RESOURCE_GROUP`, `AKS_CLUSTER`) and the participant's `LAB_NAMESPACE` from the lab dashboard, with explicit parameter overrides.
2. Use the Azure CLI sign-in; no Az PowerShell session or unused-quota preflight is required for application deployment.
3. Validate the existing shared AKS cluster and its Ubuntu AMD SEV-SNP pool (any DCas, DCads, ECas or ECads v5/v6 size); never create, scale or delete infrastructure.
4. Use a temporary kubeconfig converted with `kubelogin` (the cluster is Microsoft Entra ID only), an explicit context and the participant's own namespace for every Kubernetes command. The script never creates or relabels namespaces.
5. Add a toleration for the tainted shared confidential pool to the front end.
6. Split attestation: the upstream app reads the vTPM in a privileged pod. On the shared cluster that pod is an organizer-owned agent in `cc-system`; participants deploy the MicroHack [`attestation/app.py`](attestation/app.py) in UI mode with the unprivileged [`attestation/manifest.yaml`](attestation/manifest.yaml), which asks the agent on its own node for the token. The UI template and `config_snp.json` still come from the unchanged snapshot.
7. Delete only the named Challenge 5 deployments, services and ConfigMap during cleanup. Retain the cluster, node pools and namespaces.

When updating the sample, replace the complete snapshot from one upstream
commit, update the commit above, and review the top-level script diff against
the new upstream `Deploy-VotingAppCC.ps1`.