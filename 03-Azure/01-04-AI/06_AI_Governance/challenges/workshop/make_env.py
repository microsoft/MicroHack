"""Write challenges/workshop/.env from your lab deployment.

Usage (after `az login` with the lab account):

    python make_env.py --resource-group <ResourceGroup from the lab credentials>

Reads the outputs of the lab deployment in that resource group with the Azure CLI, so you do
not have to copy names or the LLM_BACKEND_CONFIG JSON by hand. Existing HR_MCP_* values in
.env are kept. Uses only the Python standard library.
"""

import argparse
import json
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent

KEYS = {
    "AZURE_RESOURCE_GROUP": "RESOURCE_GROUP_NAME",
    "AZURE_LOCATION": "LOCATION",
    "SPOKE_RESOURCE_GROUP": "RESOURCE_GROUP_NAME",
    "SPOKE_KEY_VAULT_NAME": "SPOKE_KEY_VAULT_NAME",
    "SPOKE_AI_FOUNDRY_ACCOUNT_NAME": "SPOKE_FOUNDRY_ACCOUNT_NAME",
    "SPOKE_AI_FOUNDRY_PROJECT_NAME": "SPOKE_FOUNDRY_PROJECT_NAME",
    "SPOKE_ACR_NAME": "SPOKE_ACR_NAME",
    "SPOKE_ACR_LOGIN_SERVER": "SPOKE_ACR_LOGIN_SERVER",
    "A2A_FOUNDRY_ACCOUNT_NAME": "A2A_FOUNDRY_ACCOUNT_NAME",
    "APIM_NAME": "APIM_NAME",
    "LLM_BACKEND_CONFIG": "LLM_BACKEND_CONFIG",
}
KEEP = ("HR_MCP_ACCESS_TOKEN", "HR_MCP_APIM_SUBSCRIPTION_KEY")


def az(*args):
    exe = shutil.which("az") or shutil.which("az.cmd")
    if not exe:
        sys.exit("Azure CLI (az) not found. Install it and run `az login` first.")
    result = subprocess.run([exe, *args, "-o", "json"], capture_output=True, text=True)
    if result.returncode != 0:
        sys.exit(result.stderr.strip() or f"az {' '.join(args)} failed")
    return json.loads(result.stdout or "null")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--resource-group", "-g", required=True, help="ResourceGroup from your lab credentials")
    args = parser.parse_args()

    account = az("account", "show")
    print(f"Signed in as {account['user']['name']}, subscription {account['id']}")

    outputs = None
    for deployment in az("deployment", "group", "list", "-g", args.resource_group):
        raw = (deployment.get("properties") or {}).get("outputs") or {}
        normalized = {k.upper(): v.get("value") for k, v in raw.items()}
        if "LLM_BACKEND_CONFIG" in normalized:
            outputs = normalized
            break
    if outputs is None:
        sys.exit(f"No lab deployment with LLM_BACKEND_CONFIG found in '{args.resource_group}'. "
                 "Check the resource group name and that `az account show` is your lab user.")

    values = {"AZURE_SUBSCRIPTION_ID": account["id"]}
    for key, output in KEYS.items():
        value = outputs.get(output)
        if value in (None, ""):
            print(f"  warning: deployment output {output} is empty, {key} left blank")
            value = ""
        if not isinstance(value, str):
            value = json.dumps(value, separators=(",", ":"))
        values[key] = value

    backends = json.loads(values["LLM_BACKEND_CONFIG"])
    env_file = HERE / ".env"
    if env_file.exists():
        for line in env_file.read_text(encoding="utf-8").splitlines():
            key, sep, value = line.partition("=")
            if sep and key.strip() in KEEP and value.strip():
                values[key.strip()] = value.strip()

    order = ["AZURE_RESOURCE_GROUP", "AZURE_LOCATION", "AZURE_SUBSCRIPTION_ID", "LLM_BACKEND_CONFIG",
             *[k for k in KEYS if k not in ("AZURE_RESOURCE_GROUP", "AZURE_LOCATION", "LLM_BACKEND_CONFIG")], *KEEP]
    env_file.write_text("".join(f"{k}={values.get(k, '')}\n" for k in order), encoding="utf-8")

    models = len(backends[0].get("supportedModels", [])) if backends else 0
    print(f"Wrote {env_file}")
    print(f"OK - {len(backends)} backend, {models} models")


if __name__ == "__main__":
    main()
