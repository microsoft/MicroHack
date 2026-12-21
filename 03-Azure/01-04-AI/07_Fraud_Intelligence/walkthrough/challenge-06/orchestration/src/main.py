# Copyright (c) Microsoft. All rights reserved.

import os

from agent_framework import AgentExecutor, WorkflowBuilder
from agent_framework.foundry import FoundryAgent
from agent_framework_foundry_hosting import ResponsesHostServer
from azure.ai.agentserver.core.tasks import set_resilient_tasks_enabled
from azure.ai.projects import AIProjectClient
from azure.identity import DefaultAzureCredential
from business_metrics import alert_metrics_executor, evidence_metrics_executor, regulatory_metrics_executor
from dotenv import load_dotenv

# Load environment variables from .env file
load_dotenv()

def get_foundry_agent(
    *,
    project_endpoint: str,
    credential: DefaultAzureCredential,
    env_prefix: str,
    default_name: str,
) -> FoundryAgent:
    # Names and versions come from .env, for example AML_REPORT_AGENT_VERSION=3.
    # Without a version, the latest version saved in Microsoft Foundry is used.
    agent_name = os.getenv(f"{env_prefix}_NAME") or default_name
    agent_version = os.getenv(f"{env_prefix}_VERSION")
    if not agent_version:
        with AIProjectClient(endpoint=project_endpoint, credential=credential) as client:
            agent_version = client.agents.get(agent_name=agent_name).versions.latest.version
    print(f"Getting Foundry agent: {agent_name} v{agent_version}")
    return FoundryAgent(
        project_endpoint=project_endpoint,
        agent_name=agent_name,
        agent_version=agent_version,
        credential=credential,
    )


def main():
    set_resilient_tasks_enabled(True)
    print("=== Fraud intelligence orchestration ===\n")

    project_endpoint = os.environ["FOUNDRY_PROJECT_ENDPOINT"]
    credential = DefaultAzureCredential()

    evidence_enrichment_agent = get_foundry_agent(
        project_endpoint=project_endpoint,
        credential=credential,
        env_prefix="EVIDENCE_ENRICHMENT_AGENT",
        default_name="EvidenceEnrichmentAgent",
    )

    regulatory_assessment_agent = get_foundry_agent(
        project_endpoint=project_endpoint,
        credential=credential,
        env_prefix="REGULATORY_ASSESSMENT_AGENT",
        default_name="RegulatoryAssessmentAgent",
    )

    aml_report_agent = get_foundry_agent(
        project_endpoint=project_endpoint,
        credential=credential,
        env_prefix="AML_REPORT_AGENT",
        default_name="AMLReportAgent",
    )

    alert_manager_agent = get_foundry_agent(
        project_endpoint=project_endpoint,
        credential=credential,
        env_prefix="ALERT_MANAGER_AGENT",
        default_name="AlertManagerAgent",
    )

    # Set the context mode to `last_agent` so that each agent only sees the output of the
    # previous agent instead of the full conversation history
    evidence_enrichment_executor = AgentExecutor(evidence_enrichment_agent, context_mode="last_agent")
    regulatory_assessment_executor = AgentExecutor(regulatory_assessment_agent, context_mode="last_agent")
    aml_report_executor = AgentExecutor(aml_report_agent, context_mode="last_agent")
    alert_manager_executor = AgentExecutor(alert_manager_agent, context_mode="last_agent")

    workflow_agent = (
        WorkflowBuilder(
            start_executor=evidence_enrichment_executor,
            # Limiting the output to only the final formatted result.
            # If this is not set, all intermediate results will be included in the output.
            output_from=[aml_report_executor],
        )
        .add_edge(evidence_enrichment_executor, evidence_metrics_executor)
        .add_edge(evidence_metrics_executor, regulatory_assessment_executor)
        .add_edge(regulatory_assessment_executor, regulatory_metrics_executor)
        .add_edge(regulatory_metrics_executor, aml_report_executor)
        .add_edge(regulatory_metrics_executor, alert_manager_executor)
        .add_edge(alert_manager_executor, alert_metrics_executor)
        .build()
        .as_agent()
    )

    server = ResponsesHostServer(workflow_agent)
    server.run()


if __name__ == "__main__":
    main()
