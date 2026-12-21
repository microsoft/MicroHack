# Walkthrough Challenge 1 - Dev environment & repo overview

**[Home](../../Readme.md)** - [Next Challenge Solution](../challenge-02/solution-02.md)

Duration: 30 minutes

## Prerequisites

Please ensure you have satisfied the [General prerequisites](../../Readme.md#general-prerequisites) before continuing.

## Approach

The aim here is a smooth, fast start — a good setup means the rest of the day goes into building, not fighting toolchains.

### Task 1: Get the code and open an environment

- Sign in with the lab account, fork the `microhack` repository in the event organization (name it `microhack-<lab-user>`), and create the Codespace with **New with options** > **Azure / AI / Agentic SDLC**. The default configuration does not have the tools this hack needs.
- 💡 The first Codespace start runs `make install` and `make build` and takes about 5 to 10 minutes. Use that time to read `src/README.md`.
- 💡 If local setup takes more than ~15 minutes, **switch to Codespaces** rather than fighting a local toolchain.
- Turn on Issues and Actions in the fork (Settings and the Actions tab), then run `bash scripts/setup-fork.sh` once (checks Issues and creates the root `.github/` copy for the cloud agent, code review and workflows), then `bash scripts/seed-backlog.sh` so the Challenge 3 backlog exists as Issues in the fork.

### Task 2: Verify runtimes and enable Copilot

- In Codespaces / the Dev Container, Node.js 24, Python 3.13, .NET 10, and Java 17 are preinstalled. Locally, install only the runtime for your chosen API track plus Node.js.
- Sign in to GitHub Copilot in the IDE. **Proof that it works** is a real answer in the **Chat** view in **Agent** mode about a file you have open, not just the extension being installed. If the Chat view is empty or says you have no access, sign out and in, confirm your Copilot license is assigned to this GitHub account, and open a real source file so the agent has context.

### Task 3: Explore the repo

- 🔑 The quickest way to satisfy this is to **ask Copilot Chat to summarise the repository structure and the main entry points**.
- Identify: `src/` (the app — frontend + four API variants + shared SQLite schema, plus `src/docs/` architecture guidance), `infra/` + `scripts/` (Azure deployment), `assets/` (Challenge 3 backlog & WorkIQ inputs), `.github/` (Copilot custom instructions & agents). Read `src/README.md`.

### Task 4: Run the app locally

- Start the frontend and one API: `cd src && make dev` (TypeScript API on 3000, frontend on 5137), or `make dev-cs`, `make dev-py`, `make dev-java` for the other tracks. Open port 5137 from the **Ports** tab and check that the Products page lists products. If it is empty in a Codespace, set port 3000 to **Public**.
- Pick the API language your team is most comfortable with; the choice doesn't affect the concepts in later challenges.

## Optional stretch — repo-wide agent context

Create an `AGENTS.md` and/or extend the existing `.github/copilot-instructions.md` with:
- **Conventions** — concrete, repo-specific rules (naming, repository pattern, DTO/type usage), not generic advice.
- **Validation commands** — the exact build/test commands for your track and the frontend.
- **Scope rules** — explicit "do not touch" boundaries (generated files, infra, unrelated services).

Then, in a **fresh** Copilot Chat, ask something that relies on a convention **without restating it** and confirm the instructions were applied. This pays off directly in Challenges 2–4.

You successfully completed challenge 1! 🚀🚀🚀
