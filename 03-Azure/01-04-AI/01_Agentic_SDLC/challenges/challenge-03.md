# Challenge 3 - Add another feature from the backlog (agentic loop)

**[Home](../Readme.md)** - [Previous Challenge](challenge-02.md) - [Next Challenge](challenge-04.md)

## Goal

Pick up an additional feature from the Octocat Supply backlog and deliver it with a fuller **agentic loop** — plan → implement → test → review. With the cart underway, the team needs to keep burning down the backlog before launch.

## Actions

* **Choose a backlog item**: Pick a meaningful feature from `assets/backlog.md` (e.g. payment integration for the cart, order history, product search/filtering, or inventory management). You seeded these as **GitHub Issues** in Challenge 1. Check the Issues tab and pick one.
* **Plan with an agent**: Use GitHub Copilot to break the work into steps and identify the files and layers involved (frontend, API, database) **before** writing code.
* **Implement**: Build the feature across the stack, keeping changes consistent with existing patterns and type-safe. Choose where the agent runs:
  * **VS Code Copilot Chat in agent mode** in your Codespace. You watch and steer each step.
  * **Copilot cloud agent** (formerly Copilot coding agent) on github.com. Open the issue, select **Assignees** > **Copilot**, add an optional prompt, and select **Assign**. Keep the task small: in the prompt name **one** API track, for example *Implement this in the TypeScript API (`src/api-ts`) and the frontend only, with tests*. A session has a time limit of about an hour, and an issue that touches all four API tracks can run out of time before the pull request is ready. Copilot works in the background in GitHub Actions and opens a pull request for you to review. Comment `@copilot ...` on the pull request to ask for changes.
* **Add tests**: Cover the new logic with unit tests (API/repository) and component tests where relevant.
* **Review**: Use Copilot to review your own change before considering it done.

## Success criteria

* A new, working backlog feature is delivered end to end and demonstrable in the running app.
* The feature has appropriate automated test coverage.
* Code follows existing repository conventions and is type-safe.
* You used an agentic plan → implement → test → review loop and can point to the agent's plan, the implementation, the tests, and the review pass.

### Optional stretch — harnesses, MCP & requirement refinement

* **Compare harnesses**: Run the planning step twice: once in **GitHub Copilot CLI** and once in **VS Code Copilot Chat in agent mode**. In the Codespace terminal, install the CLI with `npm install -g @github/copilot` and start it with `copilot`. If you have the **GitHub Copilot app** (desktop) installed locally, you can use it as a third harness. Note which gave the more implementation-ready plan for a quick fix vs. a multi-file change, and write down a decision rule.
* **Wire in an MCP server**: `.vscode/mcp.json` already configures the hosted **GitHub MCP server** as `github-remote`. Open the file, select **Start** above the server, and sign in to GitHub when asked. Then let the agent pull real backlog context such as issues and PRs. Note what stays local-only vs. what the server can see.
* **Refine a requirement from organizational signal**: Point your agent at `assets/workiq/`, the mock **WorkIQ** organizational knowledge (Teams thread, support-ticket digest, stakeholder email). Have it synthesize the signal across those artifacts, separate a genuinely-new need from noise and from work **already in the backlog**, and shape one unmet need into an **issue-ready requirement**: problem statement → acceptance criteria → scoped tasks (optionally opening it as a GitHub Issue). There's no answer key. The skill is the refinement. A ready-made **Requirement Refiner** custom agent (`.github/agents/requirement-refiner.agent.md`) can guide this. Select it from the agent picker in the VS Code **Chat** view.

## Learning resources

* [Get started with Copilot agents on GitHub (cloud agent)](https://docs.github.com/en/copilot/how-tos/copilot-on-github/use-copilot-agents/overview)
* [About GitHub Copilot CLI](https://docs.github.com/en/copilot/concepts/agents/about-copilot-cli)
* [Extending Copilot Chat with the Model Context Protocol (MCP)](https://docs.github.com/en/copilot/customizing-copilot/extending-copilot-chat-with-mcp)
* [GitHub MCP server](https://github.com/github/github-mcp-server)
