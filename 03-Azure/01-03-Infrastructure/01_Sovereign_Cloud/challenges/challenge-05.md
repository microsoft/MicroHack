# Challenge 5 - Confidential workloads on AKS

## Goal

Deploy the Azure Voting App and a runtime attestation UI to an Azure Kubernetes
Service cluster. Pin the user-facing workloads to an AMD SEV-SNP Confidential
VM node pool and verify the execution environment with a fresh MAA token.

## Actions

- Connect to the event's shared AKS cluster, where you have your own namespace.
- Validate its Ubuntu AMD SEV-SNP nodes labelled `workload=confidential`.
- Deploy the Azure Voting App to the confidential nodes.
- Deploy the runtime attestation UI to the same node pool. It is unprivileged and asks the facilitator's attestation agent on its own node for the token.
- Verify pod placement and inspect the attestation claims.
- Remove only Challenge 5 applications from your namespace, retaining the shared cluster for Challenge 7.

## Success criteria

- Voting front-end pods run on nodes labelled `workload=confidential`.
- The voting application is reachable through its LoadBalancer service.
- The attestation UI returns an MAA-signed SEV-SNP token.
- The token reports `azure-compliant-cvm` and a non-debuggable TEE.

## Learning resources

- [When Confidential VM Orchestrator is required](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-05/CVM-ORCHESTRATOR.md)
- [Use Confidential VMs in AKS](https://learn.microsoft.com/azure/aks/use-cvm)
- [Confidential VM node pools on AKS](https://learn.microsoft.com/azure/confidential-computing/confidential-node-pool-aks)
- [Microsoft Azure Attestation](https://learn.microsoft.com/azure/attestation/overview)
- [Source sample: Azure Voting App on confidential AKS nodes (checked-in snapshot)](https://github.com/microsoft/MicroHack/blob/main/03-Azure/01-03-Infrastructure/01_Sovereign_Cloud/walkthrough/challenge-05/resources/azure-voting-app/README.md)
