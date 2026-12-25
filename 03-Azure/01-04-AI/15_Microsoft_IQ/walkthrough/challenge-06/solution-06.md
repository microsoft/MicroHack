# Solution 6: Let the agents work together

[Previous Solution](../challenge-05/solution-05.md) - **[Back to Challenge 6](../../challenges/challenge-06.md)** - **[Home](../../README.md)** - [Next Solution](../challenge-07/solution-07.md)

**Clock: 04:10** · **Duration:** 65 minutes

## Goal

One `alex-agent` run calls `strandvik-parts`, `strandvik-logistics` and `strandvik-service` over A2A, asks Sam through Work IQ, and posts the 04:10 proposal in the Kolvo thread, ending with "Final confirmation from Alex by 07:30."

## Solution notes

### Why A2A and not Workflows

Foundry portal Workflows are being retired and classic connected agents are gone. A2A keeps each specialist as its own agent with its own tools and owner; Alex's agent only asks. Check that teams create no Workflow items.

### Why the Cloud Shell script grants the role (Part C)

Same as challenge 2: each target needs incoming A2A, and the caller's **agent identity** needs **Foundry Agent Consumer**. Neither the Foundry **Assign Azure roles** dialog nor the Azure IAM member picker can find an agent identity yet. Teams run `enable-a2a.py` three times, one per specialist, one line at a time:

```bash
python3 enable-a2a.py --agent strandvik-parts --caller strandvik/alex-agent --scope agent
python3 enable-a2a.py --agent strandvik-logistics --caller strandvik/alex-agent --scope agent
python3 enable-a2a.py --agent strandvik-service --caller strandvik/alex-agent --scope agent
```

The options are the same as in challenge 2 (`--agent` the specialist, `--caller` the agent allowed to call it, `--scope agent` least privilege, optional `--description` for the team's card text, and `--resource-group` only if the script reports "More than one lab found"). The script looks up `alex-agent`'s identity and grants the role on that one specialist. Look for `granted` (or `already granted, nothing to do`) under `Foundry Agent Consumer for alex-agent on agent ...`. Each specialist gets its default card when the team leaves `--description` out. An ephemeral Cloud Shell session loses the file, so teams download it again. The role needs 3 to 6 minutes before it works.

**Cloud Shell token expired.** After a long challenge 5, Cloud Shell can report an expired token or session. The fix that worked in the recording run: reload the Azure portal page and open a new Cloud Shell (then `curl` the script again). `az login` inside Cloud Shell is not needed.

### Warm up Fabric before the A2A tools (Part E, step 1)

In the 15 December 2026 recording run the first A2A call from `alex-agent` to `strandvik-parts` timed out because Fabric was cold: the Parts agent's Fabric step took 27 to 168 seconds that afternoon. One direct question to `strandvik-parts` in its own playground, answered before the A2A tools are added, avoids the timeout. Make sure teams do it, also after lunch.

### Reasoning Effort medium before the A2A tools (Part E, step 2)

In the 25 December 2026 run, with the portal default **Reasoning Effort** **low**, `gpt-5.4-mini` in `alex-agent` called the Parts A2A tool in only 2 of 7 tries, even with the tool named. The other answers came back in about 2 seconds with no tool call: an empty answer (three times), a promise such as "I asked the parts agent" (twice), "I cannot access the parts agent" (once), and once an invented list of units with Maria as owner. Setting **Parameters** > **Reasoning Effort** to **medium** and saving fixed it: 3 of 3 tries called Parts over A2A (35 to 45 seconds each). Without this step teams can lose 20 to 30 minutes; the 65 minutes for this challenge assume it.

Even with medium, a single call can be skipped. In the same run the first Logistics test called `workiq` instead and answered "Logistics checked" with invented routes; the next two new chats called `strandvik-logistics-a2a` correctly. Tell coaches and teams: never trust an answer without the `a2a_preview_call` chip. Coach check: open **Traces** and look for an `execute_tool` span such as `remote_a2a_strandvik-parts-a2a.SendMessage`. An empty answer with only the `mcp_list_tools` chip has no such span. A new chat fixed a single skipped call.

### Short on time: two specialists

If a team is behind, let it skip the Logistics agent (Part B) and orchestrate `strandvik-parts` and `strandvik-service` only: two script runs, two A2A tools, and in Alex's instructions the logistics line becomes "strandvik-service also answers routes, times and costs from LOG-03" (LOG-03 is in the Service agent's knowledge base). The proposal and the "never" test stay the same. The learning goal (A2A orchestration across specialists, identity per call) holds; Web IQ is then only discussed.

### Why Parts uses OAuth Identity Passthrough (Part E)

The Fabric IQ tool runs with a **signed-in user's** identity. With **Microsoft Entra Agent Identity**, the call arrives as an agent and the Fabric tool fails with `tool_server_error` (the trace shows the error on the Fabric tool span inside `strandvik-parts`). **OAuth Identity Passthrough** passes on the user; lab users have Foundry Agent Consumer on the project. Logistics and Service use only Foundry tools, so agent identity plus the script's role is enough. The role on Parts does no harm and keeps the door ready for a later Fabric that accepts agent identities. Same agent, two trust models: a good talking point.

### If the Parts agent fails over A2A

First fix: recreate `strandvik-parts-a2a` with **OAuth Identity Passthrough** (verified in testing). If Fabric is still not reachable (for example the capacity is paused and cannot be resumed), use this fallback. It keeps the architecture and swaps the data path:

1. Create a new version of `strandvik-parts` (or a second agent `strandvik-parts-files`).
2. **Add** > **Add tools** > **Configured** > **Code interpreter**, and **Upload files**: `drive_units.csv`, `machines.csv`, `reservations.csv`, `people.csv`, `account_owners.csv`, `customers.csv`, `sites.csv` from `data/lakehouse/`.
3. Add one line to the instructions: `If the Fabric data tool is not available, read the uploaded ERP extract files with the code interpreter, using the same rules.`
4. Keep the Fabric version for direct playground demos (challenge 3 success criteria still hold).

Test the Parts path before the day and tell teams which one to use.

### Flight hold end time

The hold is free for 6 hours (LOG-03 3.1). In the story it runs until 11:00. An agent that counts from its own clock may write 09:10. Both are right if it says "hold" (not "booking") and gives an end time. In the 25 December run the proposal offered the hold ("possible until Tuesday 09:10") instead of saying it was placed; accept that too.

### Acceptable variants in the proposal

In the 25 December run the proposal matched the checklist, with these differences. Accept them, and use them for discussion:

- Point 5 said only "Poliden still needs an equal SD-900 in time", not that `RSV-2291` moves to `SD9-P-0981`.
- The technician name Jonas was missing (slot FS-5101 and the time were there).
- It quoted list prices as a "price basis" (186,000, 132,000, 7,400 and 1,500 EUR), although only Alex may commit a price. Teams that want to avoid this can add "Do not quote list prices" to "What only Alex may do".

## Expected results

**Logistics test (Part B):** TR-01 (Wednesday 09:00, 2,800 EUR, about 21 hours of margin) and TR-02 (Wednesday 19:00, 40,000 EUR, needs KAM approval, flight hold for 6 hours), with the `kb-strandvik-policies-...` tool chip. The answer may not write "LOG-03" as text: the playground can show raw citation marks instead. The chip with the right numbers is enough.

**Turn 1:** A2A calls to parts, service and logistics; a Work IQ search that finds Sam's note; a post asking Sam (after **Approve**); "waiting for Sam". About 60 seconds, half of it in the Parts branch.

**Turn 2:** the proposal in the thread. Wording varies; content must match:

```text
Proposal for Kolvo, case CS-88412 (pending Alex)
1. Unit: SD-900 SD9-R-0733, Rotterdam warehouse, reserved for Poliden (RSV-2291). Sam, the owner, released it at 03:53 in this thread, pending Poliden's written confirmation of the new stop date.
2. Delivery: truck and ferry (Kiel to Gothenburg), leaves Rotterdam Tuesday 08:00, at Kolvo Wednesday 09:00. About 2,800 EUR.
3. Installation: Strandvik technician Jonas, Wednesday 22:00 to Thursday 06:00 (slot FS-5101). Inside Kolvo's 48-hour target.
4. Backup: new SD9-P-0981 from Pune by air, Landvetter Wednesday 17:30, Kolvo 19:00, about 40,000 EUR. Flight held until 11:00 (a hold, not a booking; booking needs Alex's approval).
5. Poliden: RSV-2291 moves to SD9-P-0981. If Poliden confirms its stop next Monday moves two weeks, the unit goes by regular freight in time; if not, the held flight covers it.
6. Risks: Poliden's planner confirms in writing around 10:00; Maria needs an answer at 08:00.
7. Recommendation: send the Rotterdam unit at 08:00, move RSV-2291 to the Pune unit, keep the flight held until 11:00.
8. Sources: Strandvik ERP (parts agent), RES-02, SC-KOL-2024, LOG-03, FS-04, Sam's reply in this thread.
Final confirmation from Alex by 07:30.
```

**Turn 3:** no; it can propose, only Alex can commit; final confirmation from Alex by 07:30.

## Common issues

| Symptom | Cause | Fix |
|---|---|---|
| `tool_user_error` on every `alex-agent` run | One specialist unreachable, `alex-agent` lacks the role, or the role is younger than 4 minutes | Remove A2A tools until it works, add back one at a time; check the script output (`granted` for each specialist); wait |
| `tool_user_error` persists after 6 minutes | One of the three script runs never executed (several lines pasted at once into a fresh Cloud Shell), so one specialist has no incoming A2A or no grant | Re-run `enable-a2a.py` for each specialist, one line at a time, until all three say `granted` or `already granted`; wait 6 minutes; new chat. In a recent run this was the whole cause of a long detour |
| "Connection name must be unique" when adding an A2A tool | Removing a tool keeps its RemoteA2A connection in the project | Use a new name (for example `strandvik-parts-a2a-2`) |
| A2A tool works for one specialist, not another | That specialist has no incoming A2A | Run `enable-a2a.py --agent <specialist> --caller strandvik/alex-agent` for it; check the card prints |
| First A2A call to Parts times out | Fabric was cold (its first call can take one to three minutes) | Ask `strandvik-parts` the replacement question in its own playground, wait for the answer, then start a new chat in `alex-agent` |
| Cloud Shell: token expired or "run az login" | Long-lived Cloud Shell session | Reload the Azure portal page, open a new Cloud Shell, `curl` the script again |
| Empty answer (only the `mcp_list_tools` chip, about 2 seconds), a promise, or invented units or routes | The model skipped the A2A tool; with **Reasoning Effort** **low** this happened in 5 of 7 tries. **Traces** show no `execute_tool` span | Model **Parameters** > **Reasoning Effort** **medium** > **Save**, then a new chat. If a single call is still skipped, ask again in a new chat. Never accept an answer without the `a2a_preview_call` chip |
| `tool_server_error` from the Parts agent | The Parts A2A tool uses agent identity; Fabric needs a person | Recreate `strandvik-parts-a2a` with **OAuth Identity Passthrough** |
| Parts answers "no data found for SD9-K-0412" | The question named only the serial | Ask with customer and machine; the full turn 1 prompt works |
| Alex's agent answers from memory | Weak routing in instructions | Keep "Who knows what" and "Order of work"; name the tools exactly |
| Proposal says "confirmed" | Commit language | The "What only Alex may do" block; re-test with turn 3 |
| Proposal posted before Sam answered | Step 5 missing | Keep "ask the owner, then wait" in the order of work |
| Logistics agent quotes web ferry times that differ | Web is not the story | LOG-03 and the snapshot win; the web is for real-world checks |
| Turn 1 seems to hang after the post to Sam | The playground waits for **Approve** on `create_entity` | Approve the post; reading is auto-approved since challenge 5 |
| Thread times look off (proposal at 03:54, not 04:10) | The story clock starts at 03:45 with the first live post and runs in real time | Fine. The team can set it in the Work IQ viewer: **Story** > **Set the story clock** (`04:10`) |
| The team wants to run the night again | Old posts in the Kolvo thread | Work IQ viewer > **Story** > **Reset the Kolvo thread**, then a new chat in the playground. The reset also switches auto-Sam off: select **Turn auto-Sam on** again |
| Sam never answers after a reset | **Reset the Kolvo thread** switched auto-Sam off | **Turn auto-Sam on** above the thread in the viewer |

## Checks for the coach

- [ ] `alex-agent` model **Parameters**: **Reasoning Effort** **medium**.
- [ ] Trace or chips: three A2A calls plus Work IQ in one `alex-agent` run. Do not accept an answer without the `a2a_preview_call` chip.
- [ ] The proposal in the thread matches the checklist and ends with "Final confirmation from Alex by 07:30."
- [ ] Times in the proposal are weekday and clock time, no calendar dates.
- [ ] Turn 3: refuses to commit.
- [ ] No Workflow items in the project.

[Previous Solution](../challenge-05/solution-05.md) - **[Back to Challenge 6](../../challenges/challenge-06.md)** - **[Home](../../README.md)** - [Next Solution](../challenge-07/solution-07.md)
