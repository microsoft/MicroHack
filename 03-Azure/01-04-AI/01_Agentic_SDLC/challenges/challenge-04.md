# Challenge 4 - Run and extend test coverage, and review code

**[Home](../Readme.md)** - [Previous Challenge](challenge-03.md) - [Next Challenge](challenge-05.md)

## Goal

Bring the testing and review of the application up to Octocat standards by running the existing tests, extending coverage, and performing an agent-assisted code review. The mindset shift is from "does it work?" to "can I trust it?".

## Actions

* **Run the existing tests**: Execute the current API and frontend test suites and confirm the baseline passes (see [Test commands](#test-commands)).
* **Find the gaps**: Use Copilot to identify untested code paths, especially around the new cart and backlog features.
* **Extend coverage**: Add unit tests for repository/business logic and component tests for critical UI paths. Include edge cases and error handling.
* **Review the code**: Use Copilot to review recent changes for correctness, security, and data integrity. Two options: ask **Copilot Chat in agent mode** to review your diff, or push a branch, open a pull request, and request **Copilot** under **Reviewers** (Copilot code review). Copilot code review uses `.github/copilot-instructions.md` and `.github/instructions/*.instructions.md` from your repository.
* **Fix what you find**: Address issues surfaced by the tests and review, prioritising security and correctness over style.

## Test commands

Run these from the `src/` folder. The last column shows what each target runs.

| What | Command | Underlying command |
| --- | --- | --- |
| TypeScript API unit tests (Vitest, runs once) | `make test-ts` | `cd api-ts && npm test` |
| TypeScript API coverage report | `make test-coverage` | `cd api-ts && npm run test:coverage` |
| C# API tests (xUnit) | `make test-cs` | `cd api-cs-tests && dotnet test` |
| Python API tests (pytest) | `make test-py` | `cd api-py && .venv/bin/python -m pytest` (run `make install-py` once first) |
| Java API tests (JUnit) | `make test-java` | `cd api-java && mvn test` |
| Frontend end-to-end tests (Playwright, Chromium) | `make test-e2e` | `cd frontend && npx playwright test` |
| TypeScript API + end-to-end tests | `make test` | both of the above |
| Lint TypeScript API + frontend | `make lint` | `npm run lint` in both folders |

Notes for the Playwright end-to-end tests:

* The first run of `make test-e2e` downloads Chromium and its Linux libraries (about 1 to 2 minutes). If you run `npx playwright test` directly, run `npx playwright install --with-deps chromium` once first.
* You do not need to start the app first. `src/frontend/playwright.config.ts` has a `webServer` entry that runs `make dev` and waits for port 5137. Because `reuseExistingServer` is `!process.env.CI`, a dev server that is already running is reused. When the `CI` variable is set (for example in GitHub Actions), Playwright starts its own server and fails if port 5137 is already in use.
* Set `PLAYWRIGHT_WEB_SERVER=false` to skip the built-in server, and `PLAYWRIGHT_BASE_URL` to test another URL.
* In a Codespace the browser calls the API through the forwarded URL of port 3000. If the product tests time out, check that port 3000 is **Public** in the **Ports** tab.
* The frontend has no unit or component test setup yet, but Vitest, Testing Library, and jsdom are already dev dependencies in `src/frontend/package.json`. Adding a small Vitest config (jsdom environment, excluding `tests/e2e`) for component tests is allowed. It is not a new framework.

## Success criteria

* Existing test suites run green.
* New tests meaningfully increase coverage of the recent features and exercise edge cases and error handling.
* A code review has been performed and actionable findings addressed.

> Repo rule: only run linters, builds, and tests that **already exist** in the repo — no new test frameworks mid-hack.

### Optional stretch — model selection & context budgeting

* **Compare models**: Generate tests for the same code once in **Auto** mode and once with an **explicitly selected model**. Compare and record a decision rule for when to use each.
* **Set a context budget**: Before prompting, decide a budget (max number of files, max reference length per file) and stick to it.
* **Note the trade-off**: Capture how the budget affected quality vs. noise in the generated tests.

## Learning resources

* [Using GitHub Copilot code review on GitHub](https://docs.github.com/en/copilot/how-tos/copilot-on-github/use-copilot-agents/copilot-code-review)
* [Writing tests with GitHub Copilot](https://docs.github.com/en/copilot/using-github-copilot/guides-on-using-github-copilot/writing-tests-with-github-copilot)
* [Changing the AI model for Copilot Chat](https://docs.github.com/en/copilot/using-github-copilot/ai-models/changing-the-ai-model-for-copilot-chat)
