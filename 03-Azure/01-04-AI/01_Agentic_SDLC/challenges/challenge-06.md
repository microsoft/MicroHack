# Challenge 6 - Monitor the deployed app with the Azure SRE Agent

**[Home](../Readme.md)** - [Previous Challenge](challenge-05.md) - [Next Challenge](challenge-07.md)

## Goal

Use agents to monitor the deployed Octocat Supply application and improve its reliability, leveraging the **Azure SRE Agent**. Now that the app is deployed, the team wants agentic monitoring — detect, diagnose, and help remediate issues.

## Before you start

* A **reachable deployment** from Challenge 5. If your team doesn't have one, pair with another team or use a shared reference deployment so you can still practise the loop.
* Permission to create an Azure SRE Agent: **Owner**, or **Contributor** plus **User Access Administrator**, on the subscription or resource group where the agent lives. To let the agent read your app's resource group you also need **Owner** or **User Access Administrator** there.
* A region where Azure SRE Agent is offered (on the MicroHack platform, the **AzureRegion** in your lab credentials is one), and browser access to `https://sre.azure.com` and `*.azuresre.ai`. Create the agent at [sre.azure.com](https://sre.azure.com) in your lab resource group and keep the default **Model provider**. Then select **Set up your agent** > **Azure resources** > **Resource group**, pick your app's resource group and keep the default **Reader** permission level (read-only: the agent diagnoses, your team applies the fix).
* SRE Agent has an always-on charge after the evaluation period. Delete the agent when the event is over.

> **No Azure subscription or no SRE Agent access?** This challenge is optional. Instead, run the same detect, diagnose, remediate loop locally with **Copilot Chat in agent mode**: add a `/health` endpoint to your API, break something on purpose (for example rename `src/database/migrations` or stop the API), let the agent read the logs and test output to find the root cause, fix it, and confirm `/health` and `make test-e2e` are green again. Record what the agent found versus what you found yourself.

## Actions

* **Enable observability** — Confirm the deployed app emits the telemetry needed for monitoring (logs, metrics, health checks). Add health/readiness endpoints if it doesn't already expose them.
* **Set up the SRE Agent** — Connect the Azure SRE Agent to the deployed resources so it can observe application health.
* **Simulate an issue** — Introduce or trigger a fault (e.g. a failing dependency or a bad deploy) that clearly affects health.
* **Investigate with the agent** — Use the SRE Agent to identify root cause and suggest remediation.
* **Remediate** — Apply the fix and confirm the agent reports healthy status.

## Success criteria

* The deployed application emits usable telemetry for monitoring.
* The Azure SRE Agent is monitoring the application.
* An induced issue is detected and diagnosed with agent assistance (not just noticed manually).
* The issue is remediated and health is restored.

> Capture **what the agent surfaced vs. what you had to investigate manually**, and note reliability improvements to feed back into the backlog.

## Learning resources

* [Azure SRE Agent documentation](https://learn.microsoft.com/en-us/azure/sre-agent/)
* [Create and set up Azure SRE Agent](https://learn.microsoft.com/en-us/azure/sre-agent/create-and-set-up)
* [Azure Monitor overview](https://learn.microsoft.com/en-us/azure/azure-monitor/overview)
* [Health probes in Azure Container Apps](https://learn.microsoft.com/en-us/azure/container-apps/health-probes)
