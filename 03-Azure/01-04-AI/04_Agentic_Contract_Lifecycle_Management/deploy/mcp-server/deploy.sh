#!/usr/bin/env bash
# =============================================================================
# Challenge 4 · Deploy the CLM MCP server to Azure Container Apps (remote MCP)
# -----------------------------------------------------------------------------
# Builds the image in the cloud (no local Docker needed) and prints the /mcp URL
# a Foundry agent connects to. Run this from the REPO ROOT; the Docker build
# context is the src/ folder (Dockerfile + requirements.txt + app code).
#
# ZERO-CONFIG by default: it reads your repo-root `.env` (the same file the
# agents use) for AZURE_AI_PROJECT_ENDPOINT + MODEL_*, then auto-discovers the
# resource group, Foundry account id and region from that endpoint. So usually:
#
#     bash deploy/mcp-server/deploy.sh          # from the repo root, no args
#
# Everything is still overridable via env vars (RESOURCE_GROUP, LOCATION,
# FOUNDRY_ACCOUNT_ID, AZURE_AI_PROJECT_ENDPOINT, APP_NAME, MODEL_*).
#
# Prereqs: az CLI logged in (`az login`) on your lab subscription, and a filled
# `.env` (Challenge 1's deploy script autofills it).
# =============================================================================
set -euo pipefail

# ---- Load repo-root .env (only fills vars you haven't already set) ----------
# Zero-config: default to the repo-root .env, but fall back to src/.env - many
# participants copy src/.env.example in place and keep their .env there. An
# explicit ENV_FILE always wins.
if [[ -z "${ENV_FILE:-}" ]]; then
  if   [[ -f ".env" ]];     then ENV_FILE=".env"
  elif [[ -f "src/.env" ]]; then ENV_FILE="src/.env"
  else ENV_FILE=".env"; fi
fi
if [[ -f "$ENV_FILE" ]]; then
  echo "==> Reading $ENV_FILE"
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"                       # strip CRLF (Windows-edited .env)
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    [[ "$line" != *=* ]] && continue
    key="${line%%=*}"; val="${line#*=}"
    key="$(echo "$key" | xargs)"               # trim whitespace around the name
    [[ -z "$key" ]] && continue
    [[ -z "${!key:-}" ]] && export "$key=$val" # don't clobber an explicit override
  done < "$ENV_FILE"
fi

# ---- Inputs (all overridable via env) ---------------------------------------
APP_NAME="${APP_NAME:-clm-mcp}"
PROJECT_ENDPOINT="${AZURE_AI_PROJECT_ENDPOINT:?set AZURE_AI_PROJECT_ENDPOINT in your .env (repo-root .env or src/.env), via ENV_FILE=<path>, or export it. See Challenge 1, Step 3}"
MODEL_ORCHESTRATOR="${MODEL_ORCHESTRATOR:-gpt-5.4}"
MODEL_DRAFTING="${MODEL_DRAFTING:-gpt-5.4}"
MODEL_CLAUSE_RISK="${MODEL_CLAUSE_RISK:-gpt-5.6-sol}"
RESOURCE_GROUP="${RESOURCE_GROUP:-}"
LOCATION="${LOCATION:-}"
FOUNDRY_ACCOUNT_ID="${FOUNDRY_ACCOUNT_ID:-}"

# ---- Auto-discover RG / Foundry account / region from the project endpoint --
# Endpoint looks like https://<account>.services.ai.azure.com/api/projects/<proj>
# so the first host label is the Foundry (Azure AI Services) account name.
if [[ -z "$FOUNDRY_ACCOUNT_ID" || -z "$RESOURCE_GROUP" || -z "$LOCATION" ]]; then
  host="${PROJECT_ENDPOINT#*://}"; host="${host%%/*}"
  account="${host%%.*}"
  echo "==> Discovering the Foundry account '$account' in your subscription"
  read -r d_id d_rg d_loc < <(az cognitiveservices account list \
      --query "[?name=='$account'].[id,resourceGroup,location] | [0]" -o tsv 2>/dev/null || true)
  if [[ -z "${d_id:-}" ]]; then   # name didn't match (e.g. custom domain) → first account
    read -r d_id d_rg d_loc < <(az cognitiveservices account list \
        --query "[0].[id,resourceGroup,location]" -o tsv 2>/dev/null || true)
    [[ -n "${d_id:-}" ]] && echo "    (no exact name match — using the first AI account found)"
  fi
  FOUNDRY_ACCOUNT_ID="${FOUNDRY_ACCOUNT_ID:-${d_id:-}}"
  RESOURCE_GROUP="${RESOURCE_GROUP:-${d_rg:-}}"
  LOCATION="${LOCATION:-${d_loc:-}}"
fi
# Last-resort fallbacks
[[ -z "$RESOURCE_GROUP" && -n "$FOUNDRY_ACCOUNT_ID" ]] && \
  RESOURCE_GROUP="$(sed -E 's#.*/resourceGroups/([^/]+)/.*#\1#' <<<"$FOUNDRY_ACCOUNT_ID")"
LOCATION="${LOCATION:-swedencentral}"
: "${RESOURCE_GROUP:?could not determine RESOURCE_GROUP — set it explicitly (az login done?)}"

echo "==> Using:"
echo "    resource group   = $RESOURCE_GROUP"
echo "    region           = $LOCATION"
echo "    Foundry account  = ${FOUNDRY_ACCOUNT_ID:-<none found — role grant will be skipped>}"
echo "    project endpoint = $PROJECT_ENDPOINT"

echo "==> Ensuring the containerapp CLI extension + providers are ready"
az extension add --name containerapp --upgrade --only-show-errors >/dev/null || true
# Provider registration is a SUBSCRIPTION-scope action. In a resource-group lab you
# only own the RG, so re-registering fails with AuthorizationFailed — but the platform
# already registered these when it provisioned the lab. Check first; only try to register
# if actually needed, and never let it abort the deploy.
for ns in Microsoft.App Microsoft.OperationalInsights; do
  state=$(az provider show --namespace "$ns" --query registrationState -o tsv 2>/dev/null || true)
  if [ "$state" = "Registered" ]; then
    echo "    $ns already registered"
  else
    echo "    registering $ns (needs subscription rights; skipping if not allowed)"
    az provider register --namespace "$ns" --only-show-errors >/dev/null 2>&1 || true
  fi
done

echo "==> Building + deploying '$APP_NAME' to Azure Container Apps (image builds in the cloud)"
# Self-heal: az containerapp up auto-names the env '<app>-env' and REUSES it by name.
# A prior crashed/aborted run can leave that env stuck in a non-Succeeded state, which
# then fails every re-run with 'ManagedEnvironmentNotProvisioned'. Delete a bad one first.
ENV_NAME="${APP_NAME}-env"
env_state="$(az containerapp env show -n "$ENV_NAME" -g "$RESOURCE_GROUP" --query "properties.provisioningState" -o tsv 2>/dev/null || true)"
if [[ -n "$env_state" && "$env_state" != "Succeeded" ]]; then
  echo "!! Container Apps environment '$ENV_NAME' is '$env_state' (a prior failed run) - deleting it so it can be recreated cleanly" >&2
  az containerapp env delete -n "$ENV_NAME" -g "$RESOURCE_GROUP" --yes >/dev/null 2>&1 || true
fi
set +e   # handle a cloud-build failure with a clear message instead of a bare abort
az containerapp up \
  --name "$APP_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --location "$LOCATION" \
  --source src \
  --ingress external \
  --target-port 8000 \
  --env-vars \
      "AZURE_AI_PROJECT_ENDPOINT=$PROJECT_ENDPOINT" \
      "MODEL_ORCHESTRATOR=$MODEL_ORCHESTRATOR" \
      "MODEL_DRAFTING=$MODEL_DRAFTING" \
      "MODEL_CLAUSE_RISK=$MODEL_CLAUSE_RISK" \
      "MCP_TRANSPORT=streamable-http" \
      "MCP_PORT=8000"
up_rc=$?
set -e
if [ "$up_rc" -ne 0 ]; then
  echo "" >&2
  echo "!! 'az containerapp up' failed (exit $up_rc) - stopping before the identity/role steps." >&2
  echo "   Read the FIRST error above; the common ones are:" >&2
  echo "   - \"'NoneType' object has no attribute 'linux'\" (in queue_acr_build): Azure CLI 2.86.0 bug" >&2
  echo "     (Azure/azure-cli#33369). Fix: 'az upgrade' (need >= 2.87.0), reopen the shell, re-run." >&2
  echo "   - 'ManagedEnvironmentNotProvisioned': the env '$ENV_NAME' is stuck from a prior run." >&2
  echo "     Fix: az containerapp env delete -n $ENV_NAME -g $RESOURCE_GROUP --yes , then re-run." >&2
  ALT_LOCATION="germanywestcentral"; [[ "$LOCATION" == "germanywestcentral" ]] && ALT_LOCATION="westeurope"
  echo "   - Region capacity (the error mentions capacity / 'under heavy load', seen in Sweden Central): the app" >&2
  echo "     doesn't need to sit next to your models - redeploy it in another region, e.g.:" >&2
  echo "       LOCATION=$ALT_LOCATION bash deploy/mcp-server/deploy.sh" >&2
  echo "     (if the retry still lands in '$LOCATION', delete the leftovers first:" >&2
  echo "      az containerapp delete -n $APP_NAME -g $RESOURCE_GROUP --yes ; az containerapp env delete -n $ENV_NAME -g $RESOURCE_GROUP --yes)" >&2
  echo "   Re-running is safe - the ACR image + a healthy env are reused." >&2
  exit 1
fi

echo "==> Enabling the app's system-assigned managed identity"
az containerapp identity assign \
  --name "$APP_NAME" --resource-group "$RESOURCE_GROUP" --system-assigned >/dev/null
PRINCIPAL_ID="$(az containerapp show -n "$APP_NAME" -g "$RESOURCE_GROUP" \
  --query identity.principalId -o tsv)"
echo "    principalId = $PRINCIPAL_ID"
if [[ -z "$PRINCIPAL_ID" ]]; then
  echo "!! Could not read the app's managed-identity principalId - the app may not have been created." >&2
  echo "   Skipping the role assignment. Re-run the deploy once the app exists." >&2
  exit 1
fi

if [[ -n "$FOUNDRY_ACCOUNT_ID" ]]; then
  echo "==> Granting the identity access to your Foundry models"
  # 53ca6127... is the built-in role "Azure AI User" (recently RENAMED to "Foundry User").
  # Assign by GUID because the display name "Azure AI User" no longer resolves. Fall back to
  # the older inference roles by name. Wrapped in set +e so a failed try can't abort the run.
  set +e
  role_ok=0
  for role in "53ca6127-db72-4b80-b1b0-d745d6d5456d" "Cognitive Services User" "Cognitive Services OpenAI User"; do
    out="$(az role assignment create --assignee-object-id "$PRINCIPAL_ID" \
        --assignee-principal-type ServicePrincipal \
        --role "$role" --scope "$FOUNDRY_ACCOUNT_ID" 2>&1)"
    rc=$?
    if [[ "$rc" -eq 0 || "$out" == *"already exists"* ]]; then role_ok=1; break; fi
  done
  set -e
  if [[ "$role_ok" -eq 1 ]]; then
    echo "    role assigned (identity propagation can take ~1 minute)"
  else
    echo "!! role assignment failed - grant 'Azure AI User' (role id 53ca6127-db72-4b80-b1b0-d745d6d5456d) on $FOUNDRY_ACCOUNT_ID to $PRINCIPAL_ID yourself" >&2
  fi
else
  echo "!! FOUNDRY_ACCOUNT_ID not set — grant a data-plane role to the identity yourself:"
  echo "     az role assignment create --assignee-object-id $PRINCIPAL_ID \\"
  echo "       --assignee-principal-type ServicePrincipal \\"
  echo "       --role 53ca6127-db72-4b80-b1b0-d745d6d5456d --scope <your Foundry account resource id>"
fi

FQDN="$(az containerapp show -n "$APP_NAME" -g "$RESOURCE_GROUP" \
  --query properties.configuration.ingress.fqdn -o tsv)"
echo ""
echo "============================================================"
echo " clm-mcp is live. Use this MCP endpoint in Foundry / CLM_MCP_URL:"
echo "     https://$FQDN/mcp"
echo "============================================================"
