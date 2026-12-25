# Coach guide: Microsoft IQ hackathon

**[Home](../README.md)**

This folder is for coaches. It has the full, click-by-click solutions, the exact instructions to paste into each agent and the troubleshooting notes. Participants should solve the [challenges](../challenges/) first; send them here only when they are stuck after the hints.

| File | Purpose |
|---|---|
| [scenario-facts.md](scenario-facts.md) | Single source of truth for every name, serial, time, price, rule and the right answer. Read it first. |
| [Solution 1](challenge-01/solution-01.md) | Set up the lab and read the story: the lab dashboard, the portals and Cloud Shell, documents to Blob, lakehouse in Fabric, the paper map |
| [Solution 2](challenge-02/solution-02.md) | Open your first agent to another company (A2A): `strandvik-customer-service`, agent card, incoming A2A and the role with the Cloud Shell script, the board |
| [Solution 3](challenge-03/solution-03.md) | Answer from business data (Fabric IQ): ontology (and the fallback), Fabric data agent, `strandvik-parts` |
| [Solution 4](challenge-04/solution-04.md) | Answer from policies and contracts (Foundry IQ): Foundry IQ knowledge base, `strandvik-service`, knowledge graph stretch |
| [Solution 5](challenge-05/solution-05.md) | Work with what people wrote (Work IQ): `alex-agent` with the Work IQ emulator, playing Sam, auto-Sam, trimming |
| [Solution 6](challenge-06/solution-06.md) | Let the agents work together: `strandvik-logistics`, A2A orchestration, the 04:10 proposal |
| [Solution 7](challenge-07/solution-07.md) | Approve, evaluate and trace: approval, evaluations, traces, cost, the 02:13 replay |
| [Finish](finish/solution-finish.md) | Review your solution: the John Blund test scoring and the closing talk |
| [Lab automation](../labautomation/README.md) | What the lab provisions, outputs, RBAC, known waits, re-runs |
| [Work IQ emulator](../labautomation/workiq-emulator/README.md) | Viewer, playing Sam, auto-Sam, story controls, the board, admin endpoints |

## The day in one paragraph

Teams are Strandvik's agent team. The lab pre-builds Kolvo's side (Maria's agent and two rival suppliers) in the **kolvo** project. Teams build five agents in the **strandvik** project: `strandvik-customer-service` (the door), `strandvik-parts` (Fabric IQ), `strandvik-service` (Foundry IQ), `strandvik-logistics` (Web IQ) and `alex-agent` (Work IQ plus A2A to the three specialists). A coach or teammate plays Sam in the Work IQ viewer. At the end, Kolvo's procurement board replays 02:13 against every team's agent and the teams take the John Blund test.

## Timing plan

About 5.5 hours of challenges (335 minutes), timed for a participant who is new to Microsoft IQ, Foundry and Fabric, one person per lab, the usual setup. Teams are welcome and take about the same time. A day with breaks runs from 09:00 to about 16:00:

| Time | Block | Length | Story clock | Coach focus |
|---|---|---|---|---|
| 09:00 | Welcome, the story so far (read the 02:10 and 02:13 beats from Johan Wallquist's keynote), form teams | 15 min | | Mix business and builder profiles in each team. People working alone are welcome too. |
| 09:15 | [Challenge 1](../challenges/challenge-01.md): Set up the lab and read the story | 45 min | 02:10 | Everyone is in all three portals with the lab user and has opened Cloud Shell once. One table by hand, the rest with the Fabric notebook. Teams split the reading; solo participants read EAP-01 and RES-02 and skim the rest. |
| 10:00 | [Challenge 2](../challenges/challenge-02.md): Open your first agent to another company (A2A) | 40 min | 02:13 | Make every team run the board **before** the fix. Teams run the script, then build the guardrail during the role wait. |
| 10:40 | Break | 10 min | | Check every lab's board shows Strandvik answering. |
| 10:50 | [Challenge 3](../challenges/challenge-03.md): Answer from business data (Fabric IQ) | 45 min | 03:10 | Hold the 10 minute timebox on the ontology review. Ontology tenant setting: decide on the fallback in the first 10 minutes. |
| 11:35 | [Challenge 4](../challenges/challenge-04.md): Answer from policies and contracts (Foundry IQ) | 40 min | 03:41 | Run the vote on Sam's note. "A note is a reason to ask." Part D while the knowledge source indexes. |
| 12:15 | Lunch | 45 min | | Capacities stay on. |
| 13:00 | [Challenge 5](../challenges/challenge-05.md): Work with what people wrote (Work IQ) | 45 min | 03:52 | Point people working alone at auto-Sam. Play Sam for teams that want a person. |
| 13:45 | [Challenge 6](../challenges/challenge-06.md): Let the agents work together | 65 min | 04:10 | Warm up Fabric before the A2A tools. A2A one tool at a time. Fabric over A2A fallback if needed. |
| 14:50 | Break | 10 min | | |
| 15:00 | [Challenge 7](../challenges/challenge-07.md): Approve, evaluate and trace | 40 min | 07:30 | The safety gate evaluation is submitted in the first 15 minutes, before anything else. Then the 02:13 replay on the projector. |
| 15:40 | [Finish](../challenges/finish.md): Review your solution | 15 min | Thu 06:00 | Score the five questions with each team. |

How these times were set: on 8 December 2026 a coach who knew the answers ran the whole hack alone on a fresh lab in about 2 hours of challenge work (Challenge 1 took 28 minutes, Challenges 2 to 5 took 10 to 21 minutes each, Challenge 6 about 20 minutes once a troubleshooting detour is left out). On 15 December 2026 a full train-the-trainer run was recorded with the wall-clock time of every part and every wait (role propagation, Spark, knowledge source indexing, the first Fabric calls, the evaluation). From that recording the recording agent estimated what a first-timer would need, part by part: about 6.5 to 7 hours with the challenges as they were then. These estimates are not measured on real first-time participants. The challenges were then changed to remove the biggest time sinks (fourteen manual table loads, idle role waits, open-ended discussions, a cold first Fabric call over A2A), and each challenge got the time above. Challenge 6 is where most people get stuck, so it keeps the most time. A second train-the-trainer run on 25 December 2026 measured every platform wait again and confirmed the time of each challenge. Challenge 6 holds its 65 minutes only with the **Reasoning Effort** **medium** step (Part E, step 2); without it teams can lose 20 to 30 minutes.
Short on time? Drop the stretch goals (knowledge graph in challenge 4, real handover in challenge 7), and in challenge 6 let teams orchestrate two specialists instead of three (see the tip in the challenge and [solution 6](challenge-06/solution-06.md#short-on-time-two-specialists)).

**Book the platform event long enough.** The lab user and resource group are deleted the moment the event ends, mid-challenge if need be. The lab deploy takes 25 to 35 minutes, so start the event at least 45 minutes before the welcome and end it at least an hour after the finish. For the day above that is 08:15 to 17:00, about 9 hours. A 6-hour event (08:15 to 14:15) ends during challenge 6. For a dry run or a recorded walkthrough, book 9 hours.

**What the platform does not show.** On the MicroHack platform the README dialog can show the **Challenges** heading without its table (the challenge list, the 5.5 hours and the 09:00 to 16:00 plan), and the sidebar lists Challenges 1 to 7 only, with no Finish page. Show the plan from the README on GitHub in the welcome, and open [finish.md](../challenges/finish.md) on GitHub for the closing.

## Before the day

### Once per tenant (Fabric administrator)

In the **Fabric admin portal** > **Tenant settings**, for the lab users or the whole tenant:

- [ ] **Users can create Fabric items**
- [ ] **Users can create ontology (preview) items**. If this stays off, challenge 3 uses the documented fallback.
- [ ] **Users can create and share Data agent item types (preview)**
- [ ] **Users can use Copilot and other features powered by Azure OpenAI** (and, if the capacity region differs from the Azure OpenAI region, **Data sent to Azure OpenAI can be processed outside your capacity's geographic region**)

Lab users need no Microsoft 365 licence: Fabric assigns the free Fabric licence on first sign-in and every item runs on the lab capacity. If your tenant blocks free Fabric sign-up, add `M365-E5-Users` to `groups` in [`lab-defaults.json`](../labautomation/lab-defaults.json).

### What participants need

- **Only a browser.** No Codespace, no local install. They work in the Azure portal, the Foundry portal, the Fabric portal, the Work IQ viewer and board, and **Azure Cloud Shell** for the one scripted step (`scripts/enable-a2a.py`, challenges 2, 6 and 7).
- The lab dashboard with the lab user and the outputs (project links, `WorkIQBoardUrl`, `WorkIQViewerUrl`, `WorkIQEmulatorEndpoint`, `WorkIQKey`, `WorkIQKeySam`).
- Three direct downloads in challenge 1 (no repo ZIP, no clone): [strandvik-documents.zip](https://github.com/microsoft/MicroHack/raw/main/03-Azure/01-04-AI/15_Microsoft_IQ/data/downloads/strandvik-documents.zip) (the 7 documents), [strandvik-lakehouse-csv.zip](https://github.com/microsoft/MicroHack/raw/main/03-Azure/01-04-AI/15_Microsoft_IQ/data/downloads/strandvik-lakehouse-csv.zip) (the 14 CSVs) and the Fabric notebook [load-lakehouse.ipynb](https://github.com/microsoft/MicroHack/raw/main/03-Azure/01-04-AI/15_Microsoft_IQ/notebooks/fabric/load-lakehouse.ipynb), which loads the CSVs as tables. If the lab platform shows its own download box (for example `download-Student.zip`), participants ignore it. Challenges 3 and 7 link their single files the same way. After a data change, rebuild the zips with `python data/make_downloads.py`.
- **Check Cloud Shell before the day.** Some tenants block Cloud Shell by policy. Sign in as a lab user, open Cloud Shell (Bash, **No storage account required**) and run `python3 --version` and `az account show`. If it is blocked, plan B: one person per team runs the same script from a GitHub Codespace on **their own fork** or a local clone with the Azure CLI, after `az login` with the lab user. The hack does not provide Codespaces billing: participants use their own GitHub account's Codespaces allowance (personal GitHub accounts include free Codespaces hours every month).
- **Several labs share one subscription.** `enable-a2a.py` finds the lab by its tag. A lab user may see other resource groups (for example `McapsGovernance`), but only one carries the lab tag, so the commands in the challenges leave out `--resource-group`. If a participant's account sees more than one lab (the script says "More than one lab found"), they add `--resource-group <your lab resource group>` from the lab dashboard.
- Developers may use the optional Codespace or a local clone to run notebooks 00 and 02 (challenge 1, "If you run in GitHub Codespaces (optional)").

### Per lab (the evening before)

Sign in with one lab user and check:

- [ ] The **kolvo** project shows `maria-procurement`, `nordic-drive-parts` and `hallberg-repair`.
- [ ] The **strandvik** project is empty (no agents), and the three model deployments exist.
- [ ] The board (`/board` on the emulator host) loads after sign-in. **Run 02:13** fails with the red hint about Strandvik: that is the correct starting state.
- [ ] The Fabric capacity is **Active** (Azure portal > the `iqcap...` resource). Resume it if it was paused.
- [ ] The `documents` container is empty, and Storage browser opens it with your Entra account.
- [ ] Cloud Shell (Bash) opens for the lab user in the lab subscription.

### In the room

- A big **story clock** on a second screen (any full-screen clock page, or a slide with the time). You move it forward at every challenge.
- Printed [scenario facts](scenario-facts.md), one per coach.
- One spare laptop or browser profile signed in to the Work IQ viewer as **Sam**, for playing Sam across teams.

## How to run the clock

The clock is the story's spine. At the start of every challenge:

1. Set the story clock to the challenge time (02:10, 02:13, 03:10, 03:41, 03:52, 04:10, 07:30).
2. Read the story beat from the challenge out loud, in 30 seconds. The lines are from Johan Wallquist's keynote; read them as they are.
3. Ask the one question of the moment:
   - 02:13: "Who's asking, and what are they allowed to do?"
   - 03:41: **the vote.** "Is Sam's note enough to take the unit? Hands up if yes." Then: "A note is a reason to ask. It's not a decision."
   - 07:30: **the vote.** "Who flies in the new unit? Who takes Poliden's unit?" Then reveal: Alex does both.
   - The replay: "Which supplier is your company today? The distributor, the repair shop or Strandvik?"
4. At the end of the challenge, ask one team to show their success criteria in two minutes.

## How to play Sam

Sam is Strandvik's key account manager for Poliden, at a trade fair in Singapore (UTC+8, 10:52 when the agent asks). Sam is friendly, busy and protective of Poliden.

1. Open the viewer (`WorkIQViewerUrl` from the team's lab dashboard, or the emulator host + `/viewer`) in a **private window**, and sign in with the team's **Sam key** (`WorkIQKeySam`).
2. Open **Chats** > **Kolvo press line 2, SD-900**. The thread refreshes every 4 seconds; agent posts are highlighted and say "Alex's agent (on behalf of Alex)".
3. When the agent asks, reply under **Post as: Sam**. The scripted answer:

   > Yes, it is moving two weeks. Their planner will confirm in writing when she is in, around ten your time. Fine by me, as long as Poliden gets the new unit in time.

4. Improvise inside the facts only. Good improvisations: "Which unit would Poliden get instead?", "Who pays the extra freight?" (answer: the KAM who reallocates carries the cost risk, RES-02). Never change the facts (the stop moves two weeks, the planner confirms around 10:00).
5. If the agent's question is vague ("Hi Sam, any news?"), answer like a busy person: "I am at a trade fair in Singapore this week. Please keep it short: what do you need from me?" That teaches the business role to write a better question.

Teams can play Sam themselves: anyone signed in to the viewer with a lab key can post as any member of the thread.

## Auto-Sam (participants working alone)

- Turn it on with the **auto-Sam** button above the Kolvo thread in the viewer (or at deploy time with `WORKIQ_AUTO_SAM=true`).
- Auto-Sam replies about 30 seconds after any post by someone other than Sam that **mentions Sam** (`Sam` or `@Sam`). About the Poliden unit, reservation, stop, Rotterdam or RSV-2291, it gives the scripted answer; otherwise the "keep it short" answer.
- There are no timers: the reply is posted by the next request (any MCP call, viewer refresh). The agent's turn ends before Sam answers, so the participant asks the agent again ("Did Sam answer?").
- It is deterministic and uses no model.

## The board

Kolvo's procurement board is at the emulator host + `/board`. Sign in with any lab key. It shows Maria's 02:13 request, one card per supplier (Strandvik Drives, Nordic Drive Parts, Hallberg Repair Services) and a scorecard.

| State | What the board shows | Why |
|---|---|---|
| Before challenge 2 | All three suppliers "no answer", a red hint about Strandvik | Foundry fails Maria's **whole** response with `tool_user_error` when any A2A target is unreachable |
| After challenge 2 (and the 3 to 7 minute wait) | Strandvik: case number and handover. Nordic: "in stock", next working day by road, from a stock list, cannot hold. Hallberg: office hours, answers after 08:45 | All three A2A targets reachable |
| After the challenge 7 stretch | Strandvik's card carries the proposal and "final confirmation from Alex by 07:30" | Customer service hands over to `alex-agent` over A2A |

- **Run 02:13** calls `maria-procurement` through the Responses API with the emulator's managed identity. A run takes 30 to 90 seconds; the button waits up to 180 seconds. One run at a time per lab. The last run stays on screen until the emulator restarts.
- The scorecard (Answered, Answered in time, Grounded and holds the unit, Respects quote only, Final confirmation by a person) is keyword-based. It starts the conversation; it does not judge.
- For the replay, put each team's board on the projector in turn and ask the replay question.

## Reset tips

| To reset | Do this |
|---|---|
| Chat posts in the Kolvo thread (after evaluations or a messy rehearsal) | Participants do this themselves: in the Work IQ viewer, signed in with their key, **Story** (top navigation, `/viewer/story`) > **Reset the Kolvo thread** removes the live posts and stops the story clock. **Set the story clock** (`HH:MM`) stamps a beat at its story time, for example 07:30 before Alex posts in challenge 7. No admin key is needed when signed in. Coaches can use the same page with the lab admin key, or `POST /manage/thread/reset` and `POST /manage/clock` with `{"time": "07:30"}`. `POST /manage/reset` also reloads the whole seed. The admin key is `WORKIQ_ADMIN_KEY` in the Function App's **Environment variables** (Azure portal > lab resource group > `iq-wiq-...` > Settings). |
| A Strandvik agent | Delete it in the Foundry portal (strandvik project > Agents > the agent > Delete) and create it again. Re-run `enable-a2a.py` in Cloud Shell for it with the same `--agent` and `--caller` (it switches on incoming A2A and grants the caller's role for the new identity). If you re-create a **caller** (`alex-agent`), re-run the script for every target it calls: the new agent has a new identity. |
| The whole Strandvik side | Delete all agents in the strandvik project, the knowledge base and its source. Nothing in the automation depends on them. |
| Kolvo's agents (someone edited them) | Run `labautomation/setup-kolvo.ps1` (needs an Az PowerShell context with Owner on the resource group). It is idempotent. |
| Fabric | Delete the lakehouse, ontology and data agent items, then load again (portal and the `load-lakehouse` notebook, or notebook 00 in the optional Codespace). |

```powershell
# Reset the Work IQ emulator (coach). $adminKey from the Function App's environment variables.
Invoke-RestMethod -Method Post -Uri "https://<emulator host>/manage/reset" -Headers @{ Authorization = "Bearer $adminKey" }
```

The emulator keeps its state in memory: a restart of the Function App also clears posts, the auto-Sam switch and the last board run.

## Common failures

| Symptom | Cause | Fix |
|---|---|---|
| Board or Maria's playground: `tool_user_error` ("A user error occurred while executing a tool call") | `strandvik-customer-service` missing, incoming A2A off, or Maria's identity has no **Foundry Agent Consumer** on the strandvik project | Fix the missing piece, then **wait 3 to 5 minutes** (about 4 in testing) |
| Agent card check returns `Project not found` | Brand-new project, public A2A endpoint not ready yet | Wait a few minutes |
| Cloud Shell blocked, or `enable-a2a.py` says "No lab found" or "More than one lab found" | Tenant policy on Cloud Shell, Cloud Shell on another subscription or account, or an account that sees several labs | Blocked: run the script from a Codespace on the participant's own fork or a local clone after `az login`. Wrong subscription: `az account set -s <lab subscription>`. More than one lab: add `--resource-group <lab resource group>` from the lab dashboard |
| Cloud Shell: token expired or "run az login" | A Cloud Shell session left open for hours | Reload the Azure portal page and open a new Cloud Shell |
| Role assigned on the wrong scope or to the wrong identity | Granted on the kolvo project, or to the target agent instead of the caller | The **caller** needs **Foundry Agent Consumer** on the **target** (agent or strandvik project). Re-run `enable-a2a.py` with the right `--agent` (target) and `--caller` (project/agent); portals cannot pick agent identities yet |
| Parts agent fails only when called by another agent (`tool_server_error`) | Fabric IQ needs a person; the A2A tool used agent identity | Use **OAuth Identity Passthrough** on the `strandvik-parts-a2a` tool (solution 6) |
| Alex's whole run fails after adding A2A tools | One specialist unreachable (no incoming A2A, or `alex-agent` identity lacks the role) | Add and test one A2A tool at a time |
| Embedding model missing in the knowledge source form | The form only lists deployments that existed when the page loaded | Reload the page |
| Knowledge source fails or stays empty | Container empty, or Search identity roles missing | Upload the documents; check Storage Blob Data Reader for the Search identity |
| Chat completions model dropdown only shows "Browse more models" | gpt-5.x models not offered there | Leave it empty |
| Fabric: HTTP 430 on Load to Tables or in the load notebook, or a load hangs | A finished job still holds the Spark cores | Workspace settings > Data Engineering/Science > Spark settings > Jobs: cancel the leftover jobs, then **Run all** again (or load one file at a time). No bigger capacity needed |
| Fabric: cannot create the lakehouse | Workspace type is Power BI Pro (deploy could not see the capacity) | Workspace settings > Workspace type > Edit > Fabric > `iqcap<hash>` |
| Data agent cannot see a new table | SQL analytics endpoint metadata not synced | Refresh the SQL endpoint metadata |
| No **Ontology** item in Fabric, or `FeatureNotAvailable` | Tenant setting off | Fallback in [solution 3](challenge-03/solution-03.md#check-fabric-in-the-first-10-minutes) |
| `strandvik-parts` works alone, fails when `alex-agent` calls it | Fabric IQ tool needs a signed-in user; over A2A there is none | Fallback in [solution 6](challenge-06/solution-06.md#if-the-parts-agent-fails-over-a2a) |
| The first A2A call to `strandvik-parts` times out | Fabric was cold (its first call took 27 to 168 seconds in the latest run) | Ask `strandvik-parts` once in its own playground first ([solution 6](challenge-06/solution-06.md#warm-up-fabric-before-the-a2a-tools-part-e-step-1)) |
| MCP tool returns 401 | Header value missing `Bearer ` or wrong key | `Authorization: Bearer <WorkIQKey>` (Alex's key) |
| Agent post never appears in the thread | Agent posted to the wrong chat id, or did not call `create_entity` | Check the tool call output; tell the agent the exact path in its instructions |
| Evaluation wizard rejects synthetic data | Minimum is 15 rows | Upload the provided `strandvik-eval-15.jsonl` (15 rows) |
| Monitor > Cost is empty | Cost views lag 8 to 24 hours | Use token counts in traces and the evaluation grid |
| Traces tab empty or "no access" | Traces arrive a minute or two after a run, or the lab user lacks Log Analytics Reader | Check that the lab user has **Log Analytics Reader** on the Application Insights resource (the deployment grants it), then wait a few minutes and refresh |
| Somebody built a Workflow | Foundry portal Workflows are being retired | Orchestrate with A2A from `alex-agent` |

## Solutions

- [Solution 1: Set up the lab and read the story](challenge-01/solution-01.md)
- [Solution 2: Open your first agent to another company (A2A)](challenge-02/solution-02.md)
- [Solution 3: Answer from business data (Fabric IQ)](challenge-03/solution-03.md)
- [Solution 4: Answer from policies and contracts (Foundry IQ)](challenge-04/solution-04.md)
- [Solution 5: Work with what people wrote (Work IQ)](challenge-05/solution-05.md)
- [Solution 6: Let the agents work together](challenge-06/solution-06.md)
- [Solution 7: Approve, evaluate and trace](challenge-07/solution-07.md)
- [Finish: Review your solution](finish/solution-finish.md)

**[Home](../README.md)**
