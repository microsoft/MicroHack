# Challenge 7 - Implement agentic workflows to maintain the app

**[Home](../Readme.md)** - [Previous Challenge](challenge-06.md) - [Next Challenge](finish.md)

## Goal

Implement **GitHub Agentic Workflows** to help maintain the Octocat Supply application over time. Delivering the app is only the beginning — the team needs sustainable, agent-driven maintenance: triaging issues, keeping dependencies current, and responding to changes in the repository.

## Actions

* **Identify maintenance tasks**: Choose a recurring task that benefits from automation (e.g. issue triage/labelling, dependency updates, test/lint on change, documentation upkeep). Start with a **low-risk** task.
* **Author an agentic workflow**: Create a GitHub Agentic Workflow that performs one of these tasks autonomously. In the Codespace terminal, install the CLI extension with `gh extension install github/gh-aw`. Start from a sample with `gh aw add-wizard githubnext/agentics/issue-triage` (or `daily-repo-status`), or write your own `.github/workflows/<name>.md`. The Markdown file is the source; `gh aw compile` turns it into the `.lock.yml` file that GitHub Actions runs. Commit both files.
* **Define triggers and guardrails**: Configure when it runs (schedule, PR, issue) and constrain what it is allowed to do — least privilege.
* **Test the workflow**: Trigger it and observe the agent completing the task. `gh aw run <name>` starts a run, or open an issue if your trigger is `issues: opened`.
* **Review the output**: Confirm the agent's actions are correct and safe before enabling it broadly.

> **Engine authentication.** With the default Copilot engine, the workflow needs either `permissions: copilot-requests: write` in its frontmatter (uses the Actions token) or a `COPILOT_GITHUB_TOKEN` repository secret (a fine-grained personal access token with the **Copilot Requests** permission). The `add-wizard` command guides you. In a Codespace, if `gh aw` reports missing permissions, run `unset GITHUB_TOKEN`, then `gh auth login --scopes repo,workflow`, and try again.

## Success criteria

* At least one agentic workflow is implemented and completes a real run.
* The workflow has clear triggers and appropriate, least-privilege guardrails.
* The agent completes a real maintenance task on the repository (not a no-op).
* The workflow's output is reviewed for correctness and safety.

### Optional stretch — package a reusable skill / slash command

* Pick a repeatable flow you've done by hand (e.g. "read instructions → scaffold tests → run validation").
* Package it as a reusable **prompt file** (`.github/prompts/<name>.prompt.md`, run it as `/<name>` in Copilot Chat), a **custom agent** (`.github/agents/<name>.agent.md`, see [`.github/agents/README.md`](../.github/agents/README.md)), or an **agent skill** (`.github/skills/<name>/SKILL.md`, see the `frontend-design` example) so it can be invoked in one step.
* Invoke it against a real task and confirm it performs the steps.
* Document where **human review stays mandatory** (e.g. before merging generated tests or committing changes).

## Learning resources

* [Your first agentic workflow](https://docs.github.com/en/copilot/how-tos/github-agentic-workflows/quickstart)
* [Creating GitHub Agentic Workflows](https://docs.github.com/en/copilot/how-tos/github-agentic-workflows/creating-github-agentic-workflows)
* [GitHub Agentic Workflows (gh-aw)](https://github.com/github/gh-aw)
* [About GitHub Actions](https://docs.github.com/en/actions/learn-github-actions)
* [Controlling permissions for GITHUB_TOKEN](https://docs.github.com/en/actions/security-guides/automatic-token-authentication#permissions-for-the-github_token)
