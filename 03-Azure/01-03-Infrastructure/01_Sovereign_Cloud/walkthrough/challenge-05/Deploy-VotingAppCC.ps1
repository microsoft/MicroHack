<#
.SYNOPSIS
  Deploys the upstream Azure Voting App sample to confidential AKS nodes.

.DESCRIPTION
  Adapts the upstream Azure Voting App confidential-computing sample to the
  event's shared AKS cluster. Everything runs in your own Challenge 5 namespace
  (Azure RBAC Writer); only Challenge 5 workloads are deployed or removed.
  The attestation UI is unprivileged: it asks the organizer-owned attestation
  agent on its own confidential node for a fresh MAA token.

.EXAMPLE
  ./Deploy-VotingAppCC.ps1 -Deploy
  ./Deploy-VotingAppCC.ps1 -Cleanup
#>
#
# Simon Gallagher, ACC Product Group
# Use at your own risk, no warranties implied, test in a non-production environment first
#
# References:
#   - https://learn.microsoft.com/azure/aks/use-cvm                      (CVM node pools on AKS)
#   - https://learn.microsoft.com/azure/aks/confidential-computing-overview
#   - https://learn.microsoft.com/azure/aks/auto-upgrade-cluster         (auto-upgrade channel)
#   - https://learn.microsoft.com/azure/aks/auto-upgrade-node-image      (node OS auto-upgrade)
#   - https://github.com/Azure-Samples/azure-voting-app-redis            (the demo app)
#
# Usage:
#   ./Deploy-VotingAppCC.ps1 -Deploy
#   ./Deploy-VotingAppCC.ps1 -Cleanup
#
# Requirements:
#   - Azure CLI signed in to the subscription containing the shared AKS cluster
#   - kubectl and kubelogin installed on PATH (included in the Sovereign Cloud Codespace)
#   - AKS_SUBSCRIPTION, AKS_RESOURCE_GROUP, AKS_CLUSTER and LAB_NAMESPACE from your lab dashboard

[CmdletBinding(DefaultParameterSetName='Help')]
param (
  [Parameter(ParameterSetName='Deploy')][switch]$Deploy,
  [Parameter(ParameterSetName='Cleanup')][switch]$Cleanup,
  [string]$Subscription = $env:AKS_SUBSCRIPTION,
  [string]$ResourceGroup = $env:AKS_RESOURCE_GROUP,
  [string]$ClusterName = $env:AKS_CLUSTER,
  [string]$Namespace = $env:LAB_NAMESPACE,
  [string]$ConfidentialNodePool = 'cvmnodepool'
)

if ($PSCmdlet.ParameterSetName -eq 'Help') {
  Get-Help $PSCommandPath -Detailed
  return
}

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

foreach ($requiredValue in @{
  AKS_RESOURCE_GROUP = $ResourceGroup
  AKS_CLUSTER = $ClusterName
  LAB_NAMESPACE = $Namespace
  }.GetEnumerator()) {
  if ([string]::IsNullOrWhiteSpace($requiredValue.Value)) {
    throw "$($requiredValue.Key) is not set. Define the MicroHack environment variables before running this script."
  }
}
if ($Namespace -notmatch '^lab-[a-z0-9]{8}$') {
  throw "LAB_NAMESPACE must be your Challenge 5 namespace from the lab dashboard (lab-xxxxxxxx), not '$Namespace'."
}

$subsID = $Subscription
if (-not $subsID) {
  $subsID = (az account show --query id --output tsv 2>$null)
  if ($LASTEXITCODE -ne 0 -or -not $subsID) { throw 'Azure CLI is not signed in. Run az login.' }
}
$sampleDirectory = Join-Path $PSScriptRoot 'resources/azure-voting-app'
$startTime = Get-Date
$resgrp = $ResourceGroup
$aksName = $ClusterName
$ccPoolName = $ConfidentialNodePool
$namespace = $Namespace
$contextName = "challenge-05-$aksName"
$basename = [guid]::NewGuid().ToString('N')
$kubeconfigPath = Join-Path ([IO.Path]::GetTempPath()) "challenge-05-$basename.kubeconfig"
$manifestFile = $null
$cmFile = $null
$kubectlScope = @('--kubeconfig', $kubeconfigPath, '--context', $contextName, '--namespace', $namespace)
$clusterJson = az aks show --subscription $subsID --resource-group $resgrp --name $aksName --output json --only-show-errors
if ($LASTEXITCODE -ne 0) { throw 'Cannot read the shared AKS cluster. Verify the dashboard values for subscription, resource group and cluster.' }
$cluster = ($clusterJson -join "`n") | ConvertFrom-Json
if ($cluster.provisioningState -ne 'Succeeded') { throw 'The shared AKS cluster is not ready. Ask the facilitator to finish provisioning.' }
if ($Deploy) {
  $poolJson = az aks nodepool show --subscription $subsID --resource-group $resgrp --cluster-name $aksName --name $ccPoolName --output json --only-show-errors
  if ($LASTEXITCODE -ne 0) { throw 'The confidential node pool is missing. This script does not create node pools.' }
  $pool = ($poolJson -join "`n") | ConvertFrom-Json
  if ($pool.provisioningState -ne 'Succeeded' -or $pool.count -lt 1 -or $pool.osSKU -ne 'Ubuntu' -or
    $pool.vmSize -notmatch '^Standard_[DE]C\d+a(d)?s_v[56]$' -or $pool.mode -ne 'User' -or
    $pool.nodeLabels.workload -ne 'confidential') {
    throw 'Expected a ready Ubuntu AMD SEV-SNP (DCas/DCads/ECas/ECads v5/v6) user pool labelled workload=confidential. Ask the facilitator; no infrastructure was changed.'
  }
  $ccVmSize = $pool.vmSize
  $ccNodeCount = $pool.count
}
Write-Host "Using shared AKS cluster '$aksName' in '$($cluster.location)' (subscription $subsID), namespace $namespace."
foreach ($tool in @('kubectl', 'kubelogin')) {
  if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
    # The Codespace installs tools into ~/.local/bin; a shell started before setup finished may not have it on PATH yet.
    $localBin = Join-Path $HOME '.local/bin'
    if (Test-Path (Join-Path $localBin $tool)) {
      $env:PATH = "$localBin$([IO.Path]::PathSeparator)$env:PATH"
    } else {
      throw "$tool is required. In the Codespace, setup may still be running: wait until the creation log shows 'Installed tool versions', then open a new terminal. Elsewhere, run 'az aks install-cli'."
    }
  }
}
try {
az aks get-credentials --subscription $subsID --resource-group $resgrp --name $aksName --file $kubeconfigPath --context $contextName --overwrite-existing --only-show-errors | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'az aks get-credentials failed.' }
# The shared cluster uses Microsoft Entra ID only; reuse the Azure CLI sign-in for kubectl.
kubelogin convert-kubeconfig --login azurecli --kubeconfig $kubeconfigPath | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'kubelogin convert-kubeconfig failed.' }
$canDeploy = kubectl @kubectlScope auth can-i create deployments 2>$null
if ($LASTEXITCODE -ne 0 -or "$canDeploy".Trim() -ne 'yes') {
  throw "You cannot deploy into namespace $namespace. Check LAB_NAMESPACE against your lab dashboard, or ask the facilitator to rerun the shared platform setup."
}
if ($Cleanup) {
  kubectl @kubectlScope delete deployment/azure-vote-back deployment/azure-vote-front deployment/cc-attest service/azure-vote-back service/azure-vote-front service/cc-attest configmap/cc-attest-app --ignore-not-found --timeout=5m
  if ($LASTEXITCODE -ne 0) { throw 'Challenge 5 application cleanup failed.' }
  Write-Host 'Challenge 5 applications removed. The shared cluster, node pools, your namespaces and Challenge 7 resources were retained.'
  return
}
kubectl @kubectlScope get nodes -l workload=confidential -o wide
if ($LASTEXITCODE -ne 0) { write-host "kubectl get nodes failed - cluster not reachable" -ForegroundColor Red; exit 1 }

# ---------- Deploy public Azure Voting App (multi-container) --------------------------------------
# Source: https://github.com/Azure-Samples/azure-voting-app-redis - public images on mcr.microsoft.com
# We pin the front-end to the CC node pool via nodeSelector so the app actually runs inside SEV-SNP.
$votingManifest = @'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: azure-vote-back
  labels:
    app: azure-vote-back
spec:
  replicas: 1
  selector:
    matchLabels:
      app: azure-vote-back
  template:
    metadata:
      labels:
        app: azure-vote-back
    spec:
      nodeSelector:
        kubernetes.io/os: linux
      containers:
      - name: azure-vote-back
        image: mcr.microsoft.com/oss/bitnami/redis:6.0.8
        env:
        - name: ALLOW_EMPTY_PASSWORD
          value: "yes"
        resources:
          requests:
            cpu: 100m
            memory: 128Mi
          limits:
            cpu: 250m
            memory: 256Mi
        ports:
        - containerPort: 6379
          name: redis
---
apiVersion: v1
kind: Service
metadata:
  name: azure-vote-back
spec:
  ports:
  - port: 6379
  selector:
    app: azure-vote-back
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: azure-vote-front
  labels:
    app: azure-vote-front
spec:
  replicas: 2
  selector:
    matchLabels:
      app: azure-vote-front
  template:
    metadata:
      labels:
        app: azure-vote-front
    spec:
      nodeSelector:
        kubernetes.io/os: linux
        workload: confidential
      # The shared confidential pool is tainted so only Challenge 5 workloads use it.
      tolerations:
      - { key: workload, operator: Equal, value: confidential, effect: NoSchedule }
      containers:
      - name: azure-vote-front
        # The previously-published mcr.microsoft.com/azuredocs/azure-vote-front:v1 image was
        # removed from MCR. We bootstrap the same Flask app at runtime from the public source
        # repo so the sample works first-time without requiring an attached ACR.
        image: docker.io/library/python:3.9-slim
        command: ["bash","-c"]
        args:
        - |
          set -e
          apt-get update -qq && apt-get install -y -qq --no-install-recommends git ca-certificates >/dev/null
          rm -rf /src
          git clone --depth 1 https://github.com/Azure-Samples/azure-voting-app-redis /src
          rm -rf /app && mkdir -p /app
          cp -r /src/azure-vote/azure-vote/. /app/
          cd /app
          pip install --no-cache-dir flask redis >/dev/null
          exec python -c "import sys; sys.path.insert(0,'.'); from main import app; app.run(host='0.0.0.0', port=80)"
        resources:
          requests:
            cpu: 100m
            memory: 128Mi
          limits:
            cpu: 500m
            memory: 512Mi
        ports:
        - containerPort: 80
        env:
        - name: REDIS
          value: "azure-vote-back"
        startupProbe:
          httpGet: { path: /, port: 80 }
          initialDelaySeconds: 10
          periodSeconds: 10
          failureThreshold: 60
        readinessProbe:
          httpGet: { path: /, port: 80 }
          periodSeconds: 10
          failureThreshold: 6
---
apiVersion: v1
kind: Service
metadata:
  name: azure-vote-front
spec:
  type: LoadBalancer
  ports:
  - port: 80
    targetPort: 80
  selector:
    app: azure-vote-front
'@

$manifestFile = Join-Path ([IO.Path]::GetTempPath()) "azure-vote-$basename.yaml"
$votingManifest | Out-File -FilePath $manifestFile -Encoding utf8 -Force
write-host "Applying voting-app manifest from $manifestFile..." -ForegroundColor Cyan
kubectl @kubectlScope apply -f $manifestFile
if ($LASTEXITCODE -ne 0) { write-host "kubectl apply failed" -ForegroundColor Red; exit 1 }

# ---------- Wait for rollouts ---------------------------------------------------------------------
write-host "Waiting for deployments to become available..." -ForegroundColor Cyan
kubectl @kubectlScope rollout status deployment/azure-vote-back  --timeout=5m
if ($LASTEXITCODE -ne 0) { write-host "azure-vote-back rollout failed" -ForegroundColor Red; kubectl @kubectlScope describe deployment azure-vote-back; exit 1 }
kubectl @kubectlScope rollout status deployment/azure-vote-front --timeout=10m
if ($LASTEXITCODE -ne 0) { write-host "azure-vote-front rollout failed" -ForegroundColor Red; kubectl @kubectlScope describe deployment azure-vote-front; kubectl @kubectlScope get pods -l app=azure-vote-front -o wide; exit 1 }

# ---------- Wait for LoadBalancer external IP -----------------------------------------------------
write-host "Waiting for LoadBalancer to allocate a public IP (up to 5 minutes)..." -ForegroundColor Cyan
$externalIP = $null
for ($i = 1; $i -le 30; $i++) {
    $externalIP = kubectl @kubectlScope get service azure-vote-front -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>$null
    if ($externalIP) { break }
    Start-Sleep -Seconds 10
    write-host "  ...still waiting for external IP (attempt $i/30)"
}
if (-not $externalIP) {
    write-host "Timed out waiting for external IP" -ForegroundColor Red
    kubectl @kubectlScope describe service azure-vote-front
    exit 1
}
write-host "Voting app external IP: $externalIP" -ForegroundColor Green

# ---------- Smoke test the front-end --------------------------------------------------------------
write-host "Smoke testing http://$externalIP/ ..." -ForegroundColor Cyan
$ok = $false
for ($i = 1; $i -le 30; $i++) {
    try {
        $resp = Invoke-WebRequest -Uri "http://$externalIP/" -UseBasicParsing -TimeoutSec 10
        if ($resp.StatusCode -eq 200 -and $resp.Content -match 'Cats|Dogs|Azure Voting App') {
            $ok = $true; break
        }
    } catch { }
    Start-Sleep -Seconds 10
    write-host "  ...front-end not responding yet (attempt $i/30)"
}
if (-not $ok) {
    write-host "Front-end did not respond with expected content within 5 minutes" -ForegroundColor Red
    kubectl @kubectlScope get pods -o wide
    kubectl @kubectlScope logs -l app=azure-vote-front --tail=50
    exit 1
}

write-host "----------------------------------------------------------------------------------------------------------------"
write-host "SUCCESS: Azure Voting App is live at  http://$externalIP/" -ForegroundColor Green
write-host "Cluster        : $aksName"
write-host "Resource group : $resgrp"
write-host "CC node pool   : $ccPoolName  (${ccNodeCount}x $ccVmSize - AMD SEV-SNP)"
write-host "Namespace      : $namespace"
write-host "----------------------------------------------------------------------------------------------------------------"

# ---------- Deploy the runtime-attestation web UI -------------------------------------------------
# An unprivileged UI that asks the organizer-owned attestation agent on its own confidential node
# (cc-system/cc-attest-agent, internalTrafficPolicy: Local) for a fresh MAA-signed SEV-SNP token,
# with every claim explained. Your namespace enforces Pod Security baseline, so no participant pod
# can be privileged or read host devices; the agent does that once per node for everyone.
write-host "Deploying CC runtime-attestation web UI..." -ForegroundColor Cyan
# MicroHack versions (agent split) live beside this script; the UI template comes from the unchanged
# upstream snapshot in resources/azure-voting-app.
$attestDir = Join-Path $PSScriptRoot 'attestation'
$attestAppPath = Join-Path $attestDir 'app.py'
$attestManifestPath = Join-Path $attestDir 'manifest.yaml'
$attestTemplatePath = Join-Path $sampleDirectory 'attestation/templates/index.html'
foreach ($assetPath in @($attestAppPath, $attestManifestPath, $attestTemplatePath)) {
    if (-not (Test-Path -LiteralPath $assetPath)) {
        throw "Missing attestation asset $assetPath. Use a complete repository checkout."
    }
}
$cmYaml = kubectl @kubectlScope create configmap cc-attest-app `
    "--from-file=app.py=$attestAppPath" `
    "--from-file=index.html=$attestTemplatePath" `
    --dry-run=client -o yaml
if ($LASTEXITCODE -ne 0) { write-host "Failed to build attestation ConfigMap" -ForegroundColor Red; exit 1 }
$cmFile = Join-Path ([IO.Path]::GetTempPath()) "cc-attest-cm-$basename.yaml"
$cmYaml | Out-File -FilePath $cmFile -Encoding utf8 -Force
kubectl @kubectlScope apply -f $cmFile | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot apply the attestation ConfigMap.' }

kubectl @kubectlScope apply -f $attestManifestPath
if ($LASTEXITCODE -ne 0) { write-host "kubectl apply failed for attestation manifest" -ForegroundColor Red; exit 1 }

# Restart deployment so any ConfigMap changes from re-runs are picked up.
kubectl @kubectlScope rollout restart deployment/cc-attest | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot restart the attestation deployment.' }
write-host "Waiting for cc-attest rollout..." -ForegroundColor Cyan
kubectl @kubectlScope rollout status deployment/cc-attest --timeout=10m
if ($LASTEXITCODE -ne 0) {
    write-host "cc-attest rollout failed" -ForegroundColor Red
    kubectl @kubectlScope describe deployment cc-attest
    kubectl @kubectlScope logs -l app=cc-attest --tail=80
    throw 'Attestation rollout failed.'
}
$attestIP = $null
for ($i = 1; $i -le 30; $i++) {
    $attestIP = kubectl @kubectlScope get service cc-attest -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>$null
    if ($attestIP) { break }
    Start-Sleep -Seconds 10
    write-host "  ...still waiting for cc-attest external IP (attempt $i/30)"
}
if (-not $attestIP) { throw 'Attestation LoadBalancer did not get an external IP in time.' }
write-host "----------------------------------------------------------------------------------------------------------------"
write-host "CC Attestation UI live at        http://$attestIP/" -ForegroundColor Green
write-host "  Click 'Attest' to fetch a fresh MAA-signed SEV-SNP token with every claim explained."
write-host "----------------------------------------------------------------------------------------------------------------"

# ---------- MicroHack cleanup guidance ------------------------------------------------------------
write-host ""
write-host "Resources created in namespace $namespace on $aksName"
write-host "To clean up:  ./Deploy-VotingAppCC.ps1 -Cleanup"

$myTimeSpan = New-TimeSpan -Start $startTime -End (Get-Date)
Write-Output ("Execution time was {0} minutes and {1} seconds." -f $myTimeSpan.Minutes, $myTimeSpan.Seconds)
}
finally {
  foreach ($temporaryFile in @($kubeconfigPath, $manifestFile, $cmFile)) {
    if ($temporaryFile -and (Test-Path -LiteralPath $temporaryFile)) {
      Remove-Item -LiteralPath $temporaryFile -Force
    }
  }
}
