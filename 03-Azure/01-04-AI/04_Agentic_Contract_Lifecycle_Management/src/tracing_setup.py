"""Challenge 3 — Tracing / observability setup.

Turns on the **Microsoft Agent Framework's** built-in OpenTelemetry
instrumentation and ships spans to Application Insights, tagged with the Foundry
project id, so you can inspect agent / model / tool spans in the Foundry portal
(Observe → Traces and Observe → Monitor). Traces span every agent in the GPT fleet,
one pane of glass across the orchestrator and specialists.

IMPORTANT: content-recording flag must be set BEFORE the agent framework is
imported anywhere, so import this module (or call enable_tracing()) at the very
top of your entry point.

Usage:
    import tracing_setup            # sets the env flag on import
    tracing_setup.enable_tracing()  # wires the exporter (call once at startup)
"""
from __future__ import annotations

import os
import re
import sys
from pathlib import Path

# Record prompt/tool payloads on spans. Agent Framework reads ENABLE_SENSITIVE_DATA;
# the Azure GenAI variable is kept for the underlying Azure OpenAI instrumentation.
os.environ.setdefault("ENABLE_SENSITIVE_DATA", "true")
os.environ.setdefault("AZURE_TRACING_GEN_AI_CONTENT_RECORDING_ENABLED", "true")

sys.path.insert(0, str(Path(__file__).resolve().parent))  # src (clm_common)

from clm_common.config import settings  # noqa: E402

_ENABLED = False

# The Foundry portal's Observe → Traces view only lists spans whose
# `microsoft.foundry.project.id` (or `gen_ai.azure_ai_project.id`) is the project's
# ARM id. Foundry-hosted agents get it for free; in-process Agent Framework runs
# (every demo in this hack) must stamp it themselves or the view stays empty.
_PROJECT_ID_KEYS = ("microsoft.foundry.project.id", "gen_ai.azure_ai_project.id")


def resolve_project_resource_id() -> str | None:
    """Return the Foundry project's ARM id (from .env, else Azure Resource Graph)."""
    if settings.project_resource_id:
        return settings.project_resource_id
    endpoint = settings.project_endpoint or ""
    match = re.match(r"https://([^.]+)\.services\.ai\.azure\.com/api/projects/([^/?#]+)", endpoint)
    if not match:
        return None
    account, project = match.groups()
    try:
        import requests

        from clm_common.config import credential

        token = credential().get_token("https://management.azure.com/.default").token
        query = (
            "resources | where type =~ 'microsoft.cognitiveservices/accounts/projects' "
            f"and name =~ '{account}/{project}' | project id | take 1"
        )
        resp = requests.post(
            "https://management.azure.com/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01",
            headers={"Authorization": f"Bearer {token}"},
            json={"query": query},
            timeout=30,
        )
        resp.raise_for_status()
        rows = resp.json().get("data") or []
        return rows[0]["id"] if rows else None
    except Exception as exc:  # noqa: BLE001 (tracing still works without the portal filter)
        print(f"⚠️  Could not resolve the Foundry project resource id ({exc}).")
        return None


def _project_id_processor(project_id: str):
    from opentelemetry.sdk.trace import SpanProcessor

    class _ProjectIdSpanProcessor(SpanProcessor):
        def on_start(self, span, parent_context=None):
            for key in _PROJECT_ID_KEYS:
                span.set_attribute(key, project_id)

    return _ProjectIdSpanProcessor()


def enable_tracing(project=None) -> None:
    """Configure Azure Monitor + turn on Agent Framework instrumentation. Safe to call once.

    :param project: optional AIProjectClient — used to fetch the App Insights
        connection string from the project if it isn't already in the env.
    """
    global _ENABLED
    if _ENABLED:
        return

    conn = settings.appinsights_connection_string
    if not conn and project is not None:
        conn = project.telemetry.get_application_insights_connection_string()

    if not conn:
        print("⚠️  No Application Insights connection string. Set "
              "APPLICATIONINSIGHTS_CONNECTION_STRING in .env (Challenge 1 sets this).")
        return

    from azure.monitor.opentelemetry import configure_azure_monitor
    from agent_framework.observability import enable_instrumentation

    project_id = resolve_project_resource_id()
    if not project_id:
        print("⚠️  Foundry project resource id unknown: spans reach Application Insights, but the "
              "portal Traces view won't list them. Set AZURE_AI_PROJECT_RESOURCE_ID in .env.")

    # 1) Register Azure Monitor exporters on the global OTel providers, tagging every
    #    span with the project id so the Foundry portal Traces view lists it.
    configure_azure_monitor(
        connection_string=conn,
        span_processors=[_project_id_processor(project_id)] if project_id else [],
    )
    # 2) Emit Agent Framework's invoke_agent / chat / execute_tool spans on them.
    enable_instrumentation(enable_sensitive_data=True)
    _ENABLED = True
    print("✓ Tracing enabled → Application Insights (content recording ON).")
    if project_id:
        print(f"✓ Spans tagged with Foundry project {project_id.rsplit('/', 1)[-1]} (portal: Observe → Traces).")


if __name__ == "__main__":
    from clm_common.foundry import get_project_client

    with get_project_client() as project:
        enable_tracing(project)
        print("Run an agent now, then open the Foundry portal → your project → Observe → Traces "
              "(spans appear after 2 to 5 minutes).")
