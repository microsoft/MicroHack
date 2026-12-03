"""Launch-day traffic: hammer one alias with many concurrent requests and summarise what the gateway did.

Shows throttling (429), budgets (403), content safety blocks (400), failover (served model) and weighted
routing (which models served the calls).

Run from src/:
  uv run python tools/launch_traffic.py --alias caldova-chat --requests 40 --concurrency 8
  uv run python tools/launch_traffic.py --alias caldova-chat --key-env FIELD_SALES_API_KEY
"""
import argparse
import asyncio
import re
import sys
import time
from collections import Counter
from pathlib import Path

import httpx

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from caldova.config import auth_headers, models_base_url  # noqa: E402

PROMPTS = [
    "Draft a 40-word note for pharmacists announcing that Aurelis 10 mg (fictional) launches on Day 7.",
    "Summarise in 40 words how Caldova Field Sales should introduce Aurelis 10 mg (fictional) to clinics.",
    "Write a 40-word internal update on Aurelis 10 mg (fictional) launch stock in Sweden and Norway.",
    "Write a 40-word FAQ answer on where Aurelis 10 mg (fictional) is available at launch.",
]


async def one(client: httpx.AsyncClient, url: str, headers: dict, alias: str, i: int) -> dict:
    body = {"model": alias, "messages": [{"role": "user", "content": PROMPTS[i % len(PROMPTS)]}]}
    started = time.perf_counter()
    try:
        r = await client.post(url, headers=headers, json=body)
    except httpx.HTTPError as e:
        return {"status": "network", "error": str(e), "ms": 0}
    out = {"status": r.status_code, "ms": int((time.perf_counter() - started) * 1000),
           "served": r.headers.get("x-ms-served-model", "-"), "retry_after": r.headers.get("retry-after")}
    if r.is_success:
        data = r.json()
        out["tokens"] = (data.get("usage") or {}).get("total_tokens", 0)
        # Some providers, such as Mistral, do not set x-ms-served-model: the body names the model.
        if out["served"] == "-":
            out["served"] = data.get("model", "-")
    else:
        try:
            body = r.json()
            err = body.get("error", body) if isinstance(body, dict) else {}
            if isinstance(err, str):
                err = {"message": err}
            # Group "Try again in 9 seconds" and "in 10 seconds" together.
            out["error"] = re.sub(r"\d+", "N", err.get("code") or str(err.get("message", "")))[:70]
        except ValueError:
            out["error"] = r.text[:80]
    return out


async def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--alias", default="caldova-chat")
    p.add_argument("--requests", type=int, default=30)
    p.add_argument("--concurrency", type=int, default=6)
    p.add_argument("--key-env", default="AI_GATEWAY_API_KEY", help="Environment variable that holds the API key")
    a = p.parse_args()

    url, headers = f"{models_base_url()}/chat/completions", auth_headers(a.key_env)
    sem = asyncio.Semaphore(a.concurrency)
    results: list[dict] = []

    async with httpx.AsyncClient(timeout=120) as client:
        async def run(i: int):
            async with sem:
                r = await one(client, url, headers, a.alias, i)
                results.append(r)
                mark = {200: ".", 429: "T", 403: "B", 400: "S"}.get(r["status"], "x")
                print(mark, end="", flush=True)

        started = time.perf_counter()
        await asyncio.gather(*(run(i) for i in range(a.requests)))
        elapsed = time.perf_counter() - started

    print(f"\n\n{a.requests} requests to '{a.alias}' with {a.key_env} in {elapsed:.1f}s")
    print("  . ok   T throttled (429)   B budget or forbidden (403)   S blocked (400)   x other\n")
    print("Status codes:  " + ", ".join(f"{k}: {v}" for k, v in sorted(Counter(r["status"] for r in results).items(), key=str)))
    print("Served models: " + ", ".join(f"{k}: {v}" for k, v in Counter(r.get("served") for r in results if r["status"] == 200).most_common()))
    errors = Counter(r.get("error") for r in results if r.get("error"))
    if errors:
        print("Errors:        " + ", ".join(f"{k}: {v}" for k, v in errors.most_common()))
    retry = [r["retry_after"] for r in results if r.get("retry_after")]
    if retry:
        print(f"Retry-After:   {retry[0]}s (first throttled call)")
    print(f"Tokens used:   {sum(r.get('tokens', 0) for r in results)}")


if __name__ == "__main__":
    asyncio.run(main())
