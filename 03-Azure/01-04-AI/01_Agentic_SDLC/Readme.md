# **MicroHack: Agentic SDLC with GitHub Copilot & Azure**

- [**MicroHack introduction**](#microhack-introduction)
- [**MicroHack context**](#microhack-context)
- [**Objectives**](#objectives)
- [**MicroHack challenges**](#microhack-challenges)
- [**Contributors**](#contributors)

## MicroHack introduction

This MicroHack walks a team through the **Agentic Software Development Lifecycle (SDLC)** — plan, implement, test, review, deploy, and operate with agents — using **GitHub Copilot**, **GitHub Actions**, and **Microsoft Azure**, applied end-to-end to a real full-stack application called **Octocat Supply**.

Rather than treating an AI coding assistant as autocomplete, you practise driving *agents* across the whole lifecycle: refining requirements from organizational signal, planning multi-file changes, generating and hardening tests, reviewing code, deploying to Azure with Infrastructure as Code, monitoring with the Azure SRE Agent, and standing up agentic workflows that maintain the app over time.

```mermaid
flowchart LR
    A[Plan] --> B[Implement]
    B --> C[Test]
    C --> D[Review]
    D --> E[Deploy to Azure]
    E --> F[Operate / Monitor]
    F --> G[Maintain]
    G -.-> A
    subgraph Agents
      Copilot[GitHub Copilot: agent mode, cloud agent, code review]
      Actions[GitHub Actions CI/CD]
      SRE[Azure SRE Agent]
      GHAW[GitHub Agentic Workflows]
    end
    Copilot --- A
    Copilot --- B
    Copilot --- C
    Copilot --- D
    Actions --- E
    SRE --- F
    GHAW --- G
```

This lab is **not** a full explanation of GitHub Copilot or Azure as technologies. The following are recommended pre-reading to build foundational knowledge:

- [GitHub Copilot documentation](https://docs.github.com/en/copilot)
- [GitHub Actions documentation](https://docs.github.com/en/actions)
- [Azure Container Apps](https://learn.microsoft.com/en-us/azure/container-apps/)
- [Azure SRE Agent](https://learn.microsoft.com/en-us/azure/sre-agent/)

> **What's included.** This MicroHack folder is **self-contained**: everything you need ships with it: the **Octocat Supply** application source ([`src/`](src/README.md)), the Azure infrastructure scaffold ([`infra/`](infra/README.md)), helper [`scripts/`](scripts/README.md), the dev containers ([`.devcontainer/`](.devcontainer/)), the editor config ([`.vscode/`](.vscode/)), and the repo custom instructions, custom agents, and workflows ([`.github/`](.github/)). The Challenge 3 inputs (the product backlog and the mock **WorkIQ** organizational knowledge (Teams thread, support-ticket digest, stakeholder email) live under [`assets/`](assets/). In Challenge 1 each participant forks the `microhack` repository in the event organization, opens it in a Codespace with the **Azure / AI / Agentic SDLC** configuration, and runs `scripts/setup-fork.sh` once.

## MicroHack context

The Octocat team are behind schedule launching their new **Octocat Supply** application and are exploring Agentic Development practices to help them deliver the remaining features before deploying the full application to their Azure environment. Core functionality is still missing — like the shopping cart and other backlog items — and the testing and monitoring aren't yet up to Octocat standards for a reliable, secure application.

You are given the existing application code and access to GitHub tools such as GitHub Copilot, and you complete the work by progressing through the challenges. The app is a full-stack supply chain platform with a **React + Vite + Tailwind** frontend and **four interchangeable API implementations** (TypeScript, C#, Python, Java) over a shared **SQLite** schema — pick whichever API language your team prefers; the challenges are language-agnostic.

## Objectives

After completing this MicroHack you will be able to:

- Use GitHub Copilot to **plan and implement** features across a full-stack app while keeping changes scoped and consistent.
- Run an **agentic loop** — plan → implement → test → review — on a backlog item, including refining a requirement from ambient organizational signal.
- **Generate and extend tests** deliberately, choosing models and context budgets on purpose, and run an agent-assisted code review.
- **Deploy to Azure** with Infrastructure as Code and a GitHub Actions pipeline authenticated via OIDC — no secrets in source.
- Use the **Azure SRE Agent** to detect, diagnose, and remediate a fault in a deployed app.
- Stand up **GitHub Agentic Workflows** to maintain the application over time with clear triggers and guardrails.

## MicroHack challenges

### General prerequisites

This MicroHack has a few but important prerequisites. Completing them before the session keeps the time focused on the differentiated, agentic work rather than setup.

In summary:

- The **hackathon-provided GitHub account** from your lab credentials. For each event the MicroHack platform creates a GitHub organization and allocates Copilot seats to lab accounts, which are Entra managed users (EMU). You fork the `microhack` repository inside that organization in [Challenge 1](challenges/challenge-01.md). Running the hack outside the platform? Any GitHub account with an active Copilot license (Business, Enterprise, Pro or Pro+) works; for Business and Enterprise your admin must enable the policies in the coach checklist below.
- **GitHub Codespaces** in the event organization (recommended, nothing to install) **or** local **VS Code** with the **Dev Containers** extension and Docker. The dev container preinstalls **Node.js 24, Python 3.13, .NET 10, Java 17**, the GitHub CLI, the Azure CLI, and the GitHub Copilot and Copilot Chat extensions.
- For **Challenges 5 & 6** only, **Azure access**:
  - An **Azure subscription** with budget. On the MicroHack platform each lab gets an empty resource group with Owner rights (lab credentials **ResourceGroupName** and **AzureRegion**, see [`labautomation/`](labautomation/README.md)).
  - A **Resource Group** for the team.
  - **Owner** on that scope, or **Contributor** plus **User Access Administrator**. The OIDC setup and the Azure SRE Agent both create role assignments.
  - A GitHub ↔ Azure **OIDC federated credential** for pipeline authentication (`scripts/setup-oidc.sh` creates it).
  - **Azure SRE Agent** available in the team's region/subscription.

> **Running with Copilot licenses only.** Challenges 1 to 4 and 7 need no Azure. Challenge 5 has a [no-Azure path](challenges/challenge-05.md#no-azure-path) (green CI run plus a compiling template), and Challenge 6 has a local detect, diagnose, remediate loop. The full day works without an Azure subscription.

### Coach checklist (before the event)

- Every participant has received a hackathon-provided GitHub account (lab account) with a Copilot seat, and can sign in to it on the event network.
- The MicroHack platform assigns the Copilot seats. Confirm in the event organization (**Settings** > **Copilot** > **Policies**, or ask the platform team) that these are enabled, because a seat alone does not turn them on: **Copilot in the IDE** (Chat and agent mode), **MCP servers in Copilot**, **Copilot cloud agent** (formerly coding agent, Challenge 3), **Copilot code review** (Challenge 4), and **Copilot CLI** (Challenge 3 stretch and the GitHub Copilot app).
- Lab accounts can create repositories and **Codespaces** in the event organization. Forks must be owned by the organization, not by the lab account itself: lab accounts are Entra managed users, and the Copilot cloud agent is not available in repositories a managed user owns personally. Forking of the `microhack` repository within the organization must be allowed.
- **GitHub Actions** is allowed for those repositories (Challenges 3, 5, and 7 run in Actions).
- Do a dry run **with one lab account**, a day before: fork `microhack` in the event organization, open a Codespace with the **Azure / AI / Agentic SDLC** configuration, run `bash scripts/setup-fork.sh`, `bash scripts/seed-backlog.sh`, `cd src && make dev` and `make test`, assign one issue to Copilot, and request a Copilot review on a pull request.
- If you run the Azure path: the platform creates one resource group per lab with Owner rights in an SRE Agent region. Check that `sre.azure.com` and `*.azuresre.ai` are reachable on the event network, and delete the SRE Agents afterwards.

### Challenges

* [Challenge 1 - Dev environment, Copilot access & repo overview](challenges/challenge-01.md)  **<- Start here**
* [Challenge 2 - Deliver a new feature (the cart)](challenges/challenge-02.md)
* [Challenge 3 - Add another feature from the backlog (agentic loop)](challenges/challenge-03.md)
* [Challenge 4 - Run and extend test coverage, and review code](challenges/challenge-04.md)
* [Challenge 5 - Deploy into Azure](challenges/challenge-05.md)
* [Challenge 6 - Monitor the deployed app with the Azure SRE Agent](challenges/challenge-06.md)
* [Challenge 7 - Implement agentic workflows to maintain the app](challenges/challenge-07.md)
* [Finish](challenges/finish.md)

### Solutions - Spoilerwarning

Do not open these before attempting the challenges — they contain guidance and worked approaches.

* [Solution 1 - Dev environment & repo overview](walkthrough/challenge-01/solution-01.md)
* [Solution 2 - Deliver the cart feature](walkthrough/challenge-02/solution-02.md)
* [Solution 3 - Backlog feature (agentic loop)](walkthrough/challenge-03/solution-03.md)
* [Solution 4 - Testing & review](walkthrough/challenge-04/solution-04.md)
* [Solution 5 - Deploy into Azure](walkthrough/challenge-05/solution-05.md)
* [Solution 6 - Monitor with the Azure SRE Agent](walkthrough/challenge-06/solution-06.md)
* [Solution 7 - Agentic workflows](walkthrough/challenge-07/solution-07.md)

## Suggested agenda

A typical one-day delivery of this MicroHack:

| Time | Activity |
| --- | --- |
| 09:00 – 10:00 | Tech Talk — Agentic SDLC overview |
| 10:00 – 12:30 | Hacking session — Challenges 1, 2, 3, 4 |
| 12:30 – 13:30 | Lunch break |
| 13:30 – 15:30 | Hacking session — Challenges 5, 6, 7 |
| 15:30 – 16:00 | Final discussion / Wrap-up |

## Contributors

* Francesco Lana ([GitHub](https://github.com/Frank802), [Linkedin](https://www.linkedin.com/in/franklana))
