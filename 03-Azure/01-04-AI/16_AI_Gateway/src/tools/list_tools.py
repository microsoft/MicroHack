"""List the tools that MCP servers on your gateway expose, and optionally call one.

Run from src/:
  uv run python tools/list_tools.py caldova-ops caldova-api
  uv run python tools/list_tools.py caldova-ops --call ops_release_batch '{"batch_id": "B-2611-AU2", "reason": "test"}'
"""
import argparse
import asyncio
import json
import sys
from pathlib import Path

import httpx
from mcp import ClientSession
from mcp.client.streamable_http import streamable_http_client

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from caldova.config import auth_headers, mcp_url  # noqa: E402


async def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("servers", nargs="+", help="MCP server names on the gateway")
    p.add_argument("--call", nargs=2, metavar=("TOOL", "JSON_ARGS"), help="Call one tool on the first server")
    a = p.parse_args()

    for server in a.servers:
        async with httpx.AsyncClient(headers=auth_headers(), timeout=60) as http:
            async with streamable_http_client(mcp_url(server), http_client=http) as streams:
                async with ClientSession(streams[0], streams[1]) as session:
                    await session.initialize()
                    tools = (await session.list_tools()).tools
                    print(f"{server}: {', '.join(t.name for t in tools) or 'no tools'}")
                    if a.call and server == a.servers[0]:
                        result = await session.call_tool(a.call[0], json.loads(a.call[1]))
                        text = " ".join(c.text for c in result.content if getattr(c, "text", None))
                        print(f"{a.call[0]} -> {'ERROR: ' if result.is_error else ''}{text[:300]}")


if __name__ == "__main__":
    asyncio.run(main())
