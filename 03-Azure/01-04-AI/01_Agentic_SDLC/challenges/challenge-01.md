# Challenge 1 - Dev environment, Copilot access & repo overview

**[Home](../Readme.md)** - [Next Challenge](challenge-02.md)

> **Before you start.** Sign in to GitHub with the **hackathon-provided GitHub account** from your lab credentials (for example `labuser-0000_ms000000`), not your personal or corporate account. That account has a GitHub Copilot seat and belongs to the **event organization** assigned to your lab. You work in your own fork of the `microhack` repository in that organization.

## Goal

Configure your development environment, confirm GitHub Copilot access, and get familiar with the **Octocat Supply** application so the later challenges run without setup interruptions.

The Octocat team is behind schedule and adopting Agentic Development practices. Before you can help deliver features, you need a working environment, Copilot enabled, and a clear picture of the codebase.

## Actions

* **Fork the repository**: on github.com, open the event organization assigned to your lab account (your avatar > **Organizations**), then open the `microhack` repository and select **Fork**. Choose the organization as the owner and give the fork a unique name by appending your lab user, for example `microhack-labuser-0000`. On the fork, open **Settings** > **General** > **Features** and tick **Issues**, then open the **Actions** tab and select **I understand my workflows, go ahead and enable them**. Forks start with both turned off.
* **Open a Codespace**: on your fork, select **Code** > **Codespaces** > **...** > **New with options**. For **Dev container configuration** select **Azure / AI / Agentic SDLC**, not the default, then select **Create codespace**. The first start takes about 5 to 10 minutes because it runs `make install` and `make build`.
* **Set up your fork**: in the Codespace terminal run `bash scripts/setup-fork.sh`. It points the GitHub CLI at your fork, checks that Issues are on, and copies this hack's Copilot instructions, custom agents, skills and workflows to the root `.github/` folder of the fork, because the Copilot cloud agent, Copilot code review and GitHub Actions only read the repository root. It commits and pushes that change for you.
* **Seed the backlog**: run `bash scripts/seed-backlog.sh`. It creates the 8 backlog items from `assets/backlog.md` as labelled GitHub Issues in your fork, which you use in Challenge 3. Use `--dry-run` first if you want to preview.

> If `gh` reports that it is not signed in or a permission error, run `unset GITHUB_TOKEN`, then `gh auth login` (GitHub.com, HTTPS, log in with a web browser, using the lab account), and run the script again.
* **Verify runtimes**: confirm `node --version`, `python --version`, `dotnet --version`, and `java -version` work. The dev container preinstalls Node.js 24, Python 3.13, .NET 10, and Java 17. You only need the runtime of the API track you pick plus Node.js for the frontend.
* **Enable GitHub Copilot**: open the **Chat** view in VS Code, switch the mode picker to **Agent**, and ask a question about a file. A real answer proves your license works.
* **Explore the repo**: review `src/` (the app, with `src/docs/` architecture guidance), `infra/` and `scripts/` (Azure setup and deployment), `assets/` (Challenge 3 backlog and WorkIQ inputs), and `.github/` (Copilot custom instructions, custom agents, and workflows). Read `src/README.md` for the code structure and build commands.
* **Run the app**: in a terminal run `cd src && make dev`. It starts the TypeScript API on port **3000** and the frontend on port **5137**. Open port 5137 from the **Ports** tab. In a Codespace the browser calls the API through the forwarded URL of port 3000, so port 3000 must be **Public** (the dev container sets this; if the Products page stays empty, right-click port 3000 in the **Ports** tab and set **Port Visibility** > **Public**). To run another API track use `make dev-cs`, `make dev-py`, or `make dev-java` (run `make install-cs`, `make install-py`, or `make install-java` once first). Stop the app with `Ctrl+C`.

## Success criteria

* Your fork is open in a Codespace with the **Azure / AI / Agentic SDLC** configuration, and Copilot Chat in agent mode is responding.
* `setup-fork.sh` has run and the backlog issues exist in your fork.
* You can build and run the frontend and at least one API.
* You can describe, at a high level, how the frontend, APIs, and database fit together.

### Optional stretch — repo-wide agent context

Give Copilot persistent, repo-wide context so later challenges start with your conventions loaded.

* Extend `.github/copilot-instructions.md` (it already exists; after editing, run `bash scripts/setup-fork.sh` again to copy it to the repository root) and/or add an `AGENTS.md` recording coding conventions, naming, and preferred patterns.
* Record the exact **build and test commands** for your API track (and the frontend) so an agent can verify its own work.
* Add explicit **scope rules** (e.g. don't touch generated files, infra, unrelated services) to keep agent diffs minimal.
* In a fresh Copilot Chat, ask a question that relies on those conventions **without restating them** and confirm they're applied.

## Learning resources

* [Setting up GitHub Copilot](https://docs.github.com/en/copilot/quickstart)
* [GitHub Codespaces](https://docs.github.com/en/codespaces/overview)
* [Fork a repository](https://docs.github.com/en/pull-requests/collaborating-with-pull-requests/working-with-forks/fork-a-repo)
* [Development Containers](https://containers.dev/)
* [Adding repository custom instructions for Copilot](https://docs.github.com/en/copilot/customizing-copilot/adding-repository-custom-instructions-for-github-copilot)