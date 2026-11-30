# Walkthrough Challenge 4 - Testing & review

**[Home](../../Readme.md)** - [Previous Challenge Solution](../challenge-03/solution-03.md) - [Next Challenge Solution](../challenge-05/solution-05.md)

Duration: 30 minutes

## Prerequisites

Complete [Challenge 3](../challenge-03/solution-03.md). Know the exact test commands for your API track and the frontend.

## Approach

Focus tests on the **cart and backlog features you just built** — not the whole app. Push for quality of tests (edge cases, error handling) over raw count.

Suggested pacing:

```
Run existing tests (baseline green)      ~5 min
Find the gaps with Copilot               ~5 min
Extend coverage (unit + component)      ~12 min
Agent-assisted review                    ~5 min
Fix findings                             ~3 min
```

### Task 1: Establish a green baseline

- Run the existing API and frontend suites and confirm they pass. The exact commands are in the [Challenge 4 test commands table](../../challenges/challenge-04.md#test-commands). A clean checkout is green: `make test-ts` (18 tests), `make test-cs` (2), `make test-py` (1), `make test-java` (5), and `make test-e2e` (3). If the baseline fails, it's usually an environment issue from Challenge 1. Common ones: Playwright browser libraries missing (run `make test-e2e`, which installs them), or port 3000 not **Public** in a Codespace. Fix that first, then re-run.

### Task 2: Find the gaps

- Ask Copilot to identify untested code paths in the cart and backlog features you added.

### Task 3: Extend coverage

- 🔑 **Generate tests from the existing types and interfaces** so they stay accurate and compile.
- Prompt explicitly for **edge cases and error handling** — not just happy paths.
- Repo rule: only use test frameworks that **already exist** in the repo.

### Task 4: Agent-assisted review

- Ask Copilot Chat in agent mode to review your diff, or open a pull request and request **Copilot** as a reviewer (Copilot code review). Both read the repo instructions in `.github/`.
- Triage findings by the escalation order: **security / data integrity → correctness → performance → maintainability → style.** Fix the top; note the rest. Don't drown in nits.
- Coach hint: the TypeScript API contains planted security issues for the review to find, for example a command injection in the `PUT /api/deliveries/:id/status` route (`src/api-ts/src/routes/delivery.ts`) and a committed sample private key (`src/api-ts/ca.key`). They are intentional challenge content. Teams fix them in their own copy; do not remove them from the MicroHack source.

### Task 5: Fix findings

- Address the security/correctness issues surfaced by tests and review; confirm the suites are green again.

## Optional stretch — model selection & context budgeting

- **Compare models** — generate tests once in Auto and once with an explicitly selected model; record a decision rule for when to use each.
- **Set a context budget** — decide a max number of files and max reference length per file before prompting, and stick to it.
- **Note the trade-off** — capture how the budget affected quality vs. noise. The reflection is the deliverable.

You successfully completed challenge 4! 🚀🚀🚀
