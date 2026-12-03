"""Shared settings for the Caldova samples, read from .env at the hack root or the environment."""
import os
from pathlib import Path

from dotenv import load_dotenv

load_dotenv(Path(__file__).resolve().parents[2] / ".env")


def setting(name: str, default: str | None = None) -> str:
    value = os.getenv(name, default)
    if value is None or value == "":
        raise SystemExit(f"Set {name} in .env (copy .env.example) or in your shell.")
    return value


def gateway_url() -> str:
    return setting("AI_GATEWAY_URL").rstrip("/")


def models_base_url() -> str:
    """OpenAI-compatible base URL for model aliases on the gateway."""
    return f"{gateway_url()}/default/models/openai/v1"


def mcp_url(server: str | None = None) -> str:
    return f"{gateway_url()}/default/toolservers/{server or setting('CALDOVA_MCP_SERVER', 'caldova-ops')}/mcp"


def credential(key_env: str = "AI_GATEWAY_API_KEY") -> str:
    """The secret to send as a Bearer token: an API key, or a Microsoft Entra token when USE_ENTRA=true (challenge 6)."""
    if os.getenv("USE_ENTRA", "").lower() == "true":
        from azure.identity import DefaultAzureCredential

        return DefaultAzureCredential().get_token(setting("AI_GATEWAY_SCOPE", "https://ai.gateway.azure.com/.default")).token
    return setting(key_env)


def auth_headers(key_env: str = "AI_GATEWAY_API_KEY") -> dict[str, str]:
    """The gateway takes API keys and Entra tokens the same way, in one Authorization header."""
    return {"Authorization": f"Bearer {credential(key_env)}"}