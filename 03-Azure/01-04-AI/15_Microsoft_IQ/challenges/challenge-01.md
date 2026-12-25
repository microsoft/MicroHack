# Challenge 1: Set up the lab and read the story

**[Home](../README.md)** - [Next Challenge](challenge-02.md)

**Clock: 02:10** · **Time:** 45 minutes · **Products:** your lab, Azure portal, Foundry portal, Fabric portal

## Objective

Open your lab, get to know the Strandvik world, and put its data where the agents will need it: the seven documents in Blob Storage and the fourteen business tables in a Fabric lakehouse. Between you, the team reads the seven documents, so everyone knows what the companies do and which rules the night turns on. Then you draw a paper map of who owns what. Every later challenge builds on this data and this map.

## What you will learn in this hack

Today you build a team of agents for a fictional company. These are the ideas you meet along the way:

| Concept | What it means | Where you use it (challenge) |
|---|---|---|
| **Agent** (in Foundry) | A model with instructions, tools and knowledge, saved with versions in a Foundry project. Each agent has its own identity and an owner. | 2 to 7 |
| **Fabric IQ** | Business data and its meaning: lakehouse tables, an ontology of how the business fits together, and a data agent that answers from them. | 1, 3 |
| **Foundry IQ** | Knowledge bases over documents: policies and contracts that an agent searches and cites. | 1, 4 |
| **Work IQ** | What people wrote: mail, chats, meetings and files in Microsoft 365, reached through MCP. This lab uses an emulator with the same contract. | 5, 6 |
| **Web IQ** | The outside world: web search for routes, weather and public holidays. | 6 |
| **A2A** (agent to agent) | One agent calls another over an open protocol, also across companies. Agent identities and Azure roles decide who may call whom. | 2, 6, 7 |
| **MCP** (Model Context Protocol) | A standard way to give an agent tools. Here the Work IQ tools `retrieve`, `fetch` and `create_entity`. | 5, 6 |
| **Human in the loop** | Approvals on tool calls, and a simple rule: agents prepare, only people commit. | 5, 6, 7 |
| **Evaluations and traces** | Check the agent on a test set against a yes/no safety gate, and follow every call and token of one run. | 7 |

## Context

> It's ten past two. At Kolvo's cab plant on Hisingen, the drive unit on press line 2 starts shaking, and the vibration sensors go red. The night shift cuts the press to half speed. That buys time until Thursday 06:00. Then the press stops, and the cab line with it.
>
> Alex is asleep. Alex works at Strandvik Drives, which builds and services the drive units that keep heavy machines running. Customers pay Strandvik for uptime.
>
> In three minutes, Maria's agent will knock on Strandvik's door. Before anyone can answer it, someone has to switch the lights on: know what Strandvik owns, where it is, and **who owns what**. That someone is your team.

![Who is who tonight. Kolvo AB, the truck maker: Maria, the production manager who approves every order, and Maria's agent, which asks three suppliers at 02:13 and never orders. Strandvik Drives AB, your company: Alex, the key account manager for Kolvo who decides at 07:30; Sam, the key account manager for Poliden in Singapore who owns reservation RSV-2291; Noor, the field service coordinator; Jonas, the technician free on Wednesday night; and the agents you build: customer service, Alex's agent, and the Parts, Service and Logistics agents. Poliden AB: the maintenance planner who confirms a stop date change in writing around 10:00. The rival suppliers Nordic Drive Parts and Hallberg Repair Services. The facts the night turns on: two candidate units, a note is not a release, and the deadline of Thursday 06:00](../images/readme-cast.png)

> [!IMPORTANT]
> Use your **lab user** everywhere. Your own corporate account will not see the lab. Build in the **strandvik** project only. The **kolvo** project belongs to Kolvo: look, don't touch.

## Tasks

### Part A: Open your lab and get the hack files (5 min)

Everything in this hack runs in the browser: the Azure portal, the Foundry portal, the Fabric portal, the Work IQ viewer and Kolvo's board. One step in challenges 2, 6 and 7 runs a short script in **Azure Cloud Shell**, also in the browser. You install nothing.

1. Open your **lab dashboard** (the lab page your coach gives you). Keep it open all day. It shows your lab user and its sign-in secret (on the MicroHack platform this is a **Temporary Access Pass**, TAP, not a password), the resource group (you need its name in the Azure portal; the Cloud Shell script in challenges 2, 6 and 7 finds it by itself), and the values you need later:

   | Value | Used for |
   |---|---|
   | `StrandvikProjectUrl`, `KolvoProjectUrl` | The two Foundry projects (Part B) |
   | `FabricPortalUrl` | Your Fabric workspace (Part B) |
   | `StorageAccountName` | The `documents` container (Part C) |
   | `WorkIQBoardUrl`, `WorkIQViewerUrl` | Kolvo's procurement board (challenge 2) and the Work IQ viewer (challenge 5) |
   | `WorkIQEmulatorEndpoint`, `WorkIQKey`, `WorkIQKeySam` | Alex's Work IQ tool and the viewer sign-in for Alex and Sam (challenge 5) |

2. Open a **private (InPrivate or Incognito) browser window** and sign in to the [Azure portal](https://portal.azure.com) with the **lab user**. A private window keeps your corporate account out of the way. If the account picker offers your work accounts, select **Use another account**. When asked for a password, paste the TAP from the dashboard.
3. Download the hack data: Parts C and D upload the documents and the CSV files from your computer, and Part D imports one notebook. Select the three links; each click downloads one file:

   | Download | What is in it | Used in |
   |---|---|---|
   | [strandvik-documents.zip](https://github.com/microsoft/MicroHack/raw/main/03-Azure/01-04-AI/15_Microsoft_IQ/data/downloads/strandvik-documents.zip) | The 7 Strandvik documents (`.md`) | Part C: Blob Storage |
   | [strandvik-lakehouse-csv.zip](https://github.com/microsoft/MicroHack/raw/main/03-Azure/01-04-AI/15_Microsoft_IQ/data/downloads/strandvik-lakehouse-csv.zip) | The 14 business tables (`.csv`) | Part D: the lakehouse |
   | [load-lakehouse.ipynb](https://github.com/microsoft/MicroHack/raw/main/03-Azure/01-04-AI/15_Microsoft_IQ/notebooks/fabric/load-lakehouse.ipynb) | A Fabric notebook that loads the CSVs as tables | Part D: the lakehouse |

   **Unzip the two zips** (on Windows: right-click > **Extract All** > **Extract**). The portals upload single files, not zips. That is the only thing you do on your own computer. You do not need to download or clone the whole repository.

> [!NOTE]
> Your lab page on the MicroHack platform may show its own download box, for example **download-Student.zip**. You do not need it for this hack: ignore it and use the three links above.

> [!TIP]
> One set of files per team is enough: whoever uploads in Parts C and D needs them. Everyone else can start reading the documents for Part E.

> [!NOTE]
> Developers who want to run the optional notebooks can use a Codespace or a local clone. See [If you run in GitHub Codespaces (optional)](#if-you-run-in-github-codespaces-optional) at the end of the tasks. It is optional: every challenge works in the browser without it.

### Part B: Open the three portals and Cloud Shell (5 min)

1. **Foundry portal**: open `StrandvikProjectUrl` from the lab dashboard (or [ai.azure.com](https://ai.azure.com), switch **New Foundry** on at the top, and pick the project **strandvik** of the `iq-<hash>` resource in the project picker at the top left). Check that **Build** > **Agents** is empty. Open the **kolvo** project the same way (`KolvoProjectUrl`) and check that `maria-procurement`, `nordic-drive-parts` and `hallberg-repair` are listed.
2. **Azure portal**: open **Resource groups** > your lab resource group (its name is on the lab dashboard). You see the Foundry resource `iq-<hash>` with its projects, the Search service `iq-srch-<hash>`, the storage account `iqst<hash>`, the Fabric capacity `iqcap<hash>`, Application Insights `iq-appi-<hash>` and the emulator `iq-wiq-<hash>`, plus a few helpers (Log Analytics, and the emulator's plan and storage account).
3. **Fabric portal**: open `FabricPortalUrl` (or [app.fabric.microsoft.com](https://app.fabric.microsoft.com)) with the lab user and go to **Workspaces** > `strandvik-<hash>`. Check that it runs on your capacity: **Workspace settings** > **Workspace type** shows **Fabric** with `iqcap<hash>`. If it shows **Power BI Pro**, select **Edit** > **Fabric** > pick `iqcap<hash>` > **Select**. Without this, you cannot create the lakehouse in Part D.
4. **Azure Cloud Shell**: in the Azure portal top bar select the **Cloud Shell** icon (`>_`) and choose **Bash**. If asked about storage, choose **No storage account required** (an ephemeral session is fine) and your lab subscription. When the prompt appears, close it again. You use it in challenge 2; if it does not open, tell your coach now.

> [!NOTE]
> **No Fabric workspace?** Fabric portal > **Workspaces** > **+ New workspace**. **Name**: `strandvik-<your initials>`. Expand **Advanced** > **Workspace type**: **Fabric** > pick `iqcap<hash>`. Select **Apply**.

### Part C: Upload the documents to Blob Storage (5 min)

1. Find the 7 files in the unzipped `strandvik-documents` folder from Part A (you can read them in the repo at [`data/documents/`](../data/documents/)).
2. Azure portal > the lab resource group > the storage account `iqst<hash>` > **Storage browser** > **Blob containers** > `documents`.
3. If you see "You do not have permissions" or a key error, switch **Authentication method** to **Microsoft Entra user account**. Shared key access is off; the lab user has Storage Blob Data Contributor.
4. Select **Upload** > drag the 7 files > **Upload**.

<!-- SHOT: c01-storage-browser-upload | Azure portal, storage account iqst<hash> > Storage browser > Blob containers > documents | Container after upload, listing the 7 .md files | Highlight the Authentication method set to Microsoft Entra user account and the 7 files -->
![Documents uploaded to the documents container](../images/c01-storage-browser-upload.png)

Expected files (do not rename them; later challenges and the evaluation set expect these names):

| File | Document |
|---|---|
| `external-agent-access-policy-eap-01.md` | EAP-01 |
| `reservation-policy-res-02.md` | RES-02 |
| `service-contract-kolvo-sc-kol-2024.md` | SC-KOL-2024 |
| `service-contract-poliden-sc-pol-2025.md` | SC-POL-2025 |
| `logistics-rules-log-03.md` | LOG-03 |
| `sd-900-product-sheet.md` | PS-SD900 |
| `technician-scheduling-fs-04.md` | FS-04 |

### Part D: Load the lakehouse in Fabric (15 min)

You load one table by hand, so you see how **Load to Tables** works. A notebook loads the other thirteen in one run.

1. Fabric portal > your workspace > **+ New item** > **Lakehouse**. **Name**: `strandvik_lakehouse`. **Untick Lakehouse schemas** (it is ticked by default). Select **Create**.

<!-- SHOT: c01-fabric-new-lakehouse | Fabric portal, workspace strandvik-<hash> > + New item > Lakehouse dialog | The "New lakehouse" dialog with the name strandvik_lakehouse and schemas unchecked | Highlight the name field and the schemas checkbox -->
![New lakehouse](../images/c01-fabric-new-lakehouse.png)

2. In the lakehouse explorer, next to **Files** select **...** > **Upload** > **Upload files**. Select all 14 CSV files at once from the unzipped `strandvik-lakehouse-csv` folder from Part A (click the first, then **Ctrl+A** or **Shift**+click the last; you can read them in the repo at [`data/lakehouse/`](../data/lakehouse/)) and select **Upload**.
3. **One table by hand.** Open **Files**. On `account_owners.csv` select **...** > **Load to Tables** > **New table**. Keep the table name `account_owners` (the file name without `.csv`), **Column header** on, **Separator** `,`. Select **Load**. After about a minute `account_owners` appears under **Tables**. Behind the button runs a short Spark job; doing this 13 more times takes a quarter of an hour, so let a notebook do the rest.

<!-- SHOT: c01-fabric-load-to-table | Fabric portal, strandvik_lakehouse > Files > account_owners.csv > ... menu | The "Load to Tables" > "New table" dialog for account_owners.csv | Highlight "Load to Tables", the table name and the header option -->
![Load to Tables](../images/c01-fabric-load-to-table.png)

4. **The other tables with a notebook.** Go back to the workspace and select **Import** > **Notebook** > **From this computer** > **Upload**, and pick `load-lakehouse.ipynb` from Part A (read it in the repo at [`notebooks/fabric/load-lakehouse.ipynb`](../notebooks/fabric/load-lakehouse.ipynb)). If your workspace shows no **Import** button, use **+ New item** > **Notebook**, then **...** in the notebook ribbon > **Import notebook**, or ask your coach.

<!-- SHOT: c01-fabric-import-notebook | Fabric portal, workspace strandvik-<hash> > Import > Notebook > From this computer | The Import menu open with Notebook > From this computer, and the upload pane with load-lakehouse.ipynb | Highlight Import, From this computer and the file name -->
![Import the notebook](../images/c01-fabric-import-notebook.png)

5. Open the notebook `load-lakehouse`. The first time, Fabric may show a tour dialog: select **Skip for now**. In the **Explorer** on the left, under **Data items**, select **Add data items** > **From OneLake catalog**. Tick the `strandvik_lakehouse` row of type **Lakehouse** (the catalog also lists a **SQL analytics endpoint** with the same name; do not pick that one) > **Add**. The lakehouse now shows in the Explorer as the notebook's default lakehouse. Select **Run all** in the ribbon.

<!-- SHOT: c01-fabric-notebook-run | Fabric portal, notebook load-lakehouse | strandvik_lakehouse attached in the Explorer, Run all selected, the cell output listing "loaded drive_units: 22 rows" and "14 tables" | Highlight the attached lakehouse, Run all and the "14 tables" line -->
![The notebook loads the tables](../images/c01-fabric-notebook-run.png)

6. Wait. The first cell starts a Spark session, which takes a few seconds to 3 minutes on the lab's small capacity (12 seconds in a test run); the loads then take about 2 to 3 minutes. The notebook loads every CSV in **Files** as a table (it loads `account_owners` again, which is fine), refreshes the SQL analytics endpoint, and ends with a list of 14 tables and the reservations. Start reading for Part E while it runs. When it is done, select **Stop session** in the ribbon, so the Spark cores are free for the next steps.
7. Check: back in the lakehouse, refresh **Tables** (the **...** next to it > **Refresh**). It shows 14 tables. Select `reservations` and confirm the preview shows `RSV-2291`, `SD9-R-0733`, `P-SAM`.
8. Back in the workspace list, the lakehouse has a child item of type **SQL analytics endpoint** (same name). Open it once and expand **Schemas** > **dbo** > **Tables**: you should see the 14 tables. If one is missing, select **Sync metadata from the Lakehouse** (the first icon in the ribbon) and wait a minute. The data agent in challenge 3 reads the schema from this endpoint.

   > [!TIP]
   > Each load is a Spark job on your small Fabric capacity. If the notebook or a **Load to Tables** fails with HTTP 430 or "capacity busy", or hangs, a finished job may still hold the Spark cores. Open **Workspace settings** > **Data Engineering/Science** > **Spark settings** > **Jobs** > **View job submission details**, cancel the jobs that still show as running, then **Run all** again (it overwrites, so a second run is safe). You do not need a bigger capacity. Developers with the optional Codespace can let [`notebooks/00-load-the-world.ipynb`](../notebooks/00-load-the-world.ipynb) do all 14 loads instead.

<!-- SHOT: c01-lakehouse-tables | Fabric portal, strandvik_lakehouse (Lakehouse view) | Tables folder expanded with 14 tables, reservations preview open | Highlight the table count and the RSV-2291 row -->
![14 tables in the lakehouse](../images/c01-lakehouse-tables.png)

> [!TIP]
> **Running the optional Codespace?** [`notebooks/00-load-the-world.ipynb`](../notebooks/00-load-the-world.ipynb) does Parts C and D in one go. See [If you run in GitHub Codespaces (optional)](#if-you-run-in-github-codespaces-optional). All paths end in the same place.

### Part E: Read the Strandvik world (7 min)

Strandvik Drives, Kolvo and Poliden are fictional, but their rules are written down like a real company's. The seven documents are short (about 2,000 words together). **Split them across the team** (for example two people: one takes EAP-01, RES-02 and SC-POL-2025, the other the other four), then tell each other in one sentence what each one says.

**Working alone?** Read the two **must-read** documents in full and skim the rest: read the first lines and the numbered rule each later challenge points to. You come back to each one when a challenge needs it.

| Document | What it is | Read |
|---|---|---|
| [EAP-01: External agent access policy](../data/documents/external-agent-access-policy-eap-01.md) | Who outside Strandvik may ask its agents what, and what an agent may never do for them. | **Must-read** (challenge 2) |
| [RES-02: Reservation policy](../data/documents/reservation-policy-res-02.md) | When a reserved unit may be used for someone else, and who must agree. | **Must-read** (challenges 4 and 6) |
| [SC-KOL-2024: Kolvo service contract](../data/documents/service-contract-kolvo-sc-kol-2024.md) | What Strandvik promised Kolvo: the replacement target for the press lines, installation, uptime credits. | Skim: find the replacement target (challenge 4) |
| [SC-POL-2025: Poliden service contract](../data/documents/service-contract-poliden-sc-pol-2025.md) | Poliden's planned swaps, and how a change of date must be confirmed. | Skim: how a date change is confirmed (challenge 4) |
| [LOG-03: Logistics rules](../data/documents/logistics-rules-log-03.md) | Routes, typical transit times, costs, flight holds and who approves a booking. | Skim: routes and the approval limit (challenge 6) |
| [SD-900 product sheet](../data/documents/sd-900-product-sheet.md) | The drive unit itself: what it replaces and how long an installation takes. | Skim: what it replaces |
| [FS-04: Technician scheduling](../data/documents/technician-scheduling-fs-04.md) | When a certified technician can install at a customer, and how much notice they need. | Skim: the slot at Kolvo (challenge 4) |

While you read, note three things for your map: who **owns** what, what an agent **may not** do, and every **time** that matters tonight.

### Part F: Map the Strandvik world (8 min)

Map the world **on paper** (a whiteboard, a sheet, a Loop page, anything). Use what you read in Part E, [`data/README.md`](../data/README.md) and the CSV files in [`data/lakehouse/`](../data/lakehouse/).

Your map shows at least:

- The **units** that matter tonight (by serial), and where each one is.
- The **machines** they run on, and at which **customer** and **site**.
- The **reservations**, and the **person who owns** each one.
- Who owns the **Kolvo** account and who owns the **Poliden** account.
- One line per agent you expect to build: what it **may** do and what it **may not** do.

> [!TIP]
> Start from `machines.csv` (press line 2 is `KOL-PL2`), follow `drive_unit_serial` into `drive_units.csv`, then look for SD-900s with status `in_stock`. For each one, check `reservations.csv` and follow `owner_person_id` into `people.csv`. Watch out: not every SD-900 on a shelf is free, and not every drive unit fits a press.

Keep the map. You turn it into an ontology in challenge 3 and into instructions in every challenge after that.

### If you run in GitHub Codespaces (optional)

Not needed for the hack. Use it only if you are a developer and want to run the optional notebooks (`00-load-the-world` for Parts C and D, `02-knowledge-graph-stretch` for the challenge 4 stretch), or run the Cloud Shell script from your own terminal.

> [!IMPORTANT]
> The hack does not provide Codespaces billing. **Fork the hack repository to your own GitHub account** and create the Codespace on your fork, using your own account's Codespaces allowance (personal GitHub accounts include free Codespaces hours every month). Or clone the repository to your machine.

**In a Codespace**

1. On **your fork**, select **Code** > **Codespaces** > **...** > **New with options...**.
2. Under **Dev container configuration**, choose **Azure / AI / Microsoft IQ**. Select **Create codespace**.
3. Wait until VS Code opens in the browser with the hack folder in the explorer and a terminal whose prompt starts with `(.venv)`. The setup takes a few minutes. Its log is under **View** > **Command Palette** > **Codespaces: View Creation Log**.

<!-- SHOT: c01-codespace-ready | GitHub Codespaces (VS Code in the browser) | Hack folder open in the explorer, terminal with the (.venv) prompt | Highlight the hack folder and the (.venv) prompt -->
![Codespace ready](../images/c01-codespace-ready.png)

4. In the terminal (the hack folder is the working folder), run:

   ```bash
   bash create-env.sh
   ```

5. When asked, open `https://microsoft.com/devicelogin`, enter the code and sign in with the **lab user**.
6. The script finds the lab resource group (tagged `microhack=15_Microsoft_IQ`), only reads from Azure, and writes `.env` with every endpoint and key the notebooks need. At the end it prints the Foundry links for **strandvik** and **kolvo**, the Azure portal link, the Fabric workspace link, the Work IQ viewer and the procurement board.

<!-- SHOT: c01-create-env-output | Codespace terminal | Output of bash create-env.sh: "Your lab is ready", the project links, the viewer and board URLs | Highlight "Your lab is ready". Blur the subscription, the account and the links -->
![create-env.sh output](../images/c01-create-env-output.png)

7. To run a notebook: open it, **Select Kernel** > **Jupyter Kernel** > **Python (Microsoft IQ)**, then **Run All**. Notebook 00 takes 3 to 8 minutes and is safe to run again: section 1 uploads the documents; section 2 creates the lakehouse, loads every CSV as a table and refreshes the SQL endpoint metadata.

**On your own machine**

Clone the repository (your fork or the original). You need Python 3.11 or later and the Azure CLI. Run `az login` with the lab user, then from the hack folder run `bash create-env.sh` (on Windows without bash: `./create-env.ps1` in PowerShell). Install the notebook packages with `pip install jupyter -r notebooks/requirements.txt`. VS Code with **Dev Containers** and the same dev container works too.

> [!IMPORTANT]
> Never commit `.env`. It holds your Work IQ keys.

| Symptom | Fix |
|---|---|
| `create-env.sh` says "no Microsoft IQ lab found" | You signed in with the wrong account. Run `az logout`, then run the script again and sign in with the lab user. Or pass the resource group: `bash create-env.sh <rg>`. |
| `FABRIC_WORKSPACE_ID` stays empty | Create the workspace (name starting with `strandvik`) on the lab capacity (Part B), then run the script again. |

## Success criteria

- [ ] Every team member can open the lab dashboard and has signed in to the three portals with the lab user.
- [ ] The team has downloaded and unzipped `strandvik-documents.zip` and `strandvik-lakehouse-csv.zip` on at least one machine.
- [ ] The coach sees 7 `.md` files in the `documents` container (Azure portal > storage account > Storage browser).
- [ ] The coach sees 14 tables in `strandvik_lakehouse` in Fabric, and a preview of `reservations` shows `RSV-2291`.
- [ ] Your team can explain what **Load to Tables** did for `account_owners`, and what the notebook did for the other 13 files.
- [ ] Between you, the team has read the seven documents, and every team member can say in one sentence what EAP-01 and RES-02 are for.
- [ ] Your paper map answers, without a laptop: *Which unit runs press line 2? Which two SD-900s could replace it? Who owns the Rotterdam one?*
- [ ] Every team member can open the Kolvo project and see `maria-procurement`.

## Troubleshooting

| Symptom | Fix |
|---|---|
| The portals show no lab resources, or "You don't have access" | You are signed in with your corporate account. Use a private browser window and sign in with the lab user from the lab dashboard. |
| A zip download is blocked or very slow | Open the files in [`data/documents/`](../data/documents/) and [`data/lakehouse/`](../data/lakehouse/) on GitHub one by one and select **Download raw file**. |
| Upload shows a `.zip` file, or no files | Unzip first. Upload the 7 `.md` files and the 14 `.csv` files, not the zips. |
| No `strandvik-<hash>` workspace in Fabric | Create it on the lab capacity (Part B note). |
| Cloud Shell does not open, or is blocked by a policy | Tell your coach. A teammate who runs the optional Codespace (or a local clone with the Azure CLI) can run the same script for the team in challenges 2, 6 and 7. |
| Storage browser: "This request is not authorized" | Switch **Authentication method** to **Microsoft Entra user account**. Right after the lab is created, wait a minute for the role to apply. |
| Fabric: **Load to Tables** is greyed out | You selected a folder or a non-CSV file. Select one CSV file. |
| Fabric: HTTP 430, or a load or the notebook hangs | A finished job still holds the Spark cores. **Workspace settings** > **Data Engineering/Science** > **Spark settings** > **Jobs** > **View job submission details**: cancel the jobs still running, then **Run all** again. |
| Notebook: "No default lakehouse" | Attach `strandvik_lakehouse` in the notebook **Explorer**: **Add data items** > **From OneLake catalog** > the **Lakehouse** row (not the SQL analytics endpoint) > **Add** (Part D, step 5). Then **Run all** again. |
| Notebook: "Expected 14 CSV files" | Some files did not upload. Upload the missing ones to **Files**, then **Run all** again. |
| No **Import** in the workspace, or the notebook cannot be imported | Load the other 13 files by hand, one at a time, as in step 3 (about 15 minutes more), or ask your coach. |
| Fabric: cannot create the lakehouse, or the workspace shows a Pro icon | The workspace is not on your capacity. **Workspace settings** > **Workspace type** > **Edit** > **Fabric** > `iqcap<hash>` > **Select**. |
| A table is missing in the SQL analytics endpoint | Open the SQL analytics endpoint view and select the ribbon icon **Sync metadata from the Lakehouse**. |
| Fabric capacity paused | Azure portal > `iqcap<hash>` > **Resume**. |

## Go further

- Add the **sites** and **transport options** to your map: where would a unit from Pune or Rotterdam travel to reach Gothenburg?
- Read [`EAP-01`](../data/documents/external-agent-access-policy-eap-01.md) and mark on your map which agents may talk to outsiders at all.

## Reflection

- Which facts on your map would an agent get wrong if it only had the documents, and which if it only had the tables?
- Why does it matter tonight **who owns** each reservation, not just where each unit is?
- Which "may not" line on your map would hurt Strandvik most if an agent broke it?

## Learning resources

- [What is Microsoft Foundry Agent Service?](https://learn.microsoft.com/azure/ai-foundry/agents/overview)
- [Upload, download and list blobs in the Azure portal](https://learn.microsoft.com/azure/storage/blobs/storage-quickstart-blobs-portal)
- [Lakehouse: Load to Delta Lake tables](https://learn.microsoft.com/fabric/data-engineering/load-to-tables)
- [How to use Microsoft Fabric notebooks](https://learn.microsoft.com/fabric/data-engineering/how-to-use-notebook)
- [What is Fabric IQ?](https://learn.microsoft.com/fabric/iq/overview)

**[Home](../README.md)** - [Next Challenge](challenge-02.md)
