# Before you arrive: setup checklist (~15 min)

**[🏠 Home](../README.md)**  ·  [Challenge 1 →](../challenges/challenge-01.md)

At the last event, most of the time lost went to environment setup in the first labs. Do these four steps
**before the event** and you can start building agents straight away.

## 1 · Install the tools

| Tool | Version | Needed for | Install |
|------|---------|------------|---------|
| **Python** | 3.11 or newer | everything | [python.org/downloads](https://www.python.org/downloads/) |
| **Azure CLI** (`az`) | **2.87.0 or newer**, because 2.86.0 breaks the Challenge 4 deploy | everything | [Install the Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) |
| **VS Code** + the **Python** extension | recent | editing and terminals | [code.visualstudio.com](https://code.visualstudio.com/) |
| **Git** | any recent | only if you **clone** the repo (step 2, option A) | [git-scm.com/downloads](https://git-scm.com/downloads) |
| **Azure Developer CLI** (`azd`) | any recent | only if you **self-host** with `azd up`; not needed when your lab is pre-provisioned | [Install azd](https://learn.microsoft.com/azure/developer/azure-developer-cli/install-azd) |

You do **not** need Node.js or Docker (the MCP server image is built in the cloud).

<details>
<summary><strong>Windows: install everything with <code>winget</code></strong></summary>

```powershell
winget install Python.Python.3.12
winget install Microsoft.AzureCLI
winget install Microsoft.VisualStudioCode
winget install Git.Git                # only if you clone the repo
winget install Microsoft.Azd          # only if you self-host with azd up
```

Close and reopen your terminal afterwards so the new tools are on your `PATH`.

</details>

## 2 · Get the lab files (pick one; both are fine)

| | **Option A: clone the repo** | **Option B: student ZIP** |
|---|---|---|
| **Needs** | **Git** and a free **GitHub account** | Nothing extra (no Git, no GitHub account) |
| **How** | `git clone <repo-url>` (copy the URL from the green **Code** button on the repo page) | Download the **student ZIP** from your coach / the MicroHack platform and **extract** it |
| **Updating later** | `git pull` | Download the latest ZIP again and copy your `.env` into it |

Then open the folder that contains `README.md` in **VS Code**.

## 3 · Check your setup

In a terminal, from that folder:

```bash
az login                          # add --use-device-code on a headless or remote machine
python src/scripts/preflight.py
```

You get one line per tool: ✅ good, ⚠️ optional, ❌ fix before the event. Re-run until there's no ❌. The script
uses only Python's standard library, so it works before you've installed any packages.

## 4 · Accounts and access

- **Azure subscription:** at a MicroHack event your lab is provisioned for you; its endpoints appear on your
  lab dashboard (you copy them into `.env` in [Challenge 1](../challenges/challenge-01.md)).
- **Challenge 5 (Teams):** a Microsoft 365 tenant where you can sideload a custom Teams app, or a
  coach-provided one.
- **GitHub account:** only for option A above, or the optional Challenge 6 CI bonus (which needs your own fork).

## Quick fixes

| Symptom | Fix |
|---------|-----|
| The preflight says a tool is missing, but you just installed it | Close and reopen the terminal (and VS Code) so the new `PATH` is picked up. |
| `python` isn't found | On macOS and Linux the command is usually `python3`; use it wherever the docs say `python`. On Windows, install from python.org or `winget` and reopen the terminal. |
| ❌ Azure CLI is too old | Run `az upgrade`, reopen the terminal, and re-run the preflight. |
