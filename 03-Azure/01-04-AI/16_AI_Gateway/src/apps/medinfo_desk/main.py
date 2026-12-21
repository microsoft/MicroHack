"""Caldova MedInfo Desk: a small web app that calls models only through AI Gateway.

The browser talks to this server; the server adds the gateway key (or Entra token) and returns both the answer
and what the gateway did with the call: served model, status, tokens, latency and gateway headers.

Run from src/:  uv run uvicorn apps.medinfo_desk.main:app --port 8000
"""
import json
import time
from pathlib import Path

import httpx
from fastapi import FastAPI
from fastapi.responses import FileResponse, StreamingResponse
from pydantic import BaseModel

from caldova.config import auth_headers, models_base_url, setting

SYSTEM = (
    "You are the Caldova Pharmaceuticals Medical Information assistant (a fictional company). "
    "Caldova launches Aurelis 10 mg tablets on Day 7 in Sweden, Norway, Germany and the Netherlands, and markets "
    "Caldova Relief 20 mg, Breezal 100 mcg and Cryovane 5 mg. Answer product questions in at most 120 words. "
    "Never give individual medical or dosing advice: refer people to their prescriber or pharmacist."
)
KEYS = {"medinfo-desk": "AI_GATEWAY_API_KEY", "field-sales": "FIELD_SALES_API_KEY"}
INTERESTING = ("x-ms-", "retry-after", "x-ratelimit", "remaining", "x-aigw", "apim")

app = FastAPI(title="Caldova MedInfo Desk")
STATIC = Path(__file__).parent / "static"


class Chat(BaseModel):
    message: str
    alias: str | None = None
    caller: str = "medinfo-desk"
    history: list[dict] = []


def _request(chat: Chat, stream: bool) -> tuple[str, dict, dict]:
    body = {
        "model": chat.alias or setting("CALDOVA_ALIAS", "caldova-chat"),
        "messages": [{"role": "system", "content": SYSTEM}, *chat.history[-6:], {"role": "user", "content": chat.message}],
    }
    if stream:
        body["stream"] = True
        body["stream_options"] = {"include_usage": True}
    return f"{models_base_url()}/chat/completions", auth_headers(KEYS.get(chat.caller, "AI_GATEWAY_API_KEY")), body


def _gateway_headers(resp: httpx.Response) -> dict:
    return {k: v for k, v in resp.headers.items() if any(k.lower().startswith(p) or p in k.lower() for p in INTERESTING)}


@app.get("/")
def index():
    return FileResponse(STATIC / "index.html")


@app.post("/api/chat")
def chat(chat: Chat):
    url, headers, body = _request(chat, stream=False)
    started = time.perf_counter()
    resp = httpx.post(url, headers=headers, json=body, timeout=120)
    result = {
        "status": resp.status_code,
        "alias": body["model"],
        "caller": chat.caller,
        "ms": int((time.perf_counter() - started) * 1000),
        "headers": _gateway_headers(resp),
    }
    try:
        data = resp.json()
    except ValueError:
        data = {"error": {"message": resp.text[:500]}}
    if resp.is_success:
        result["answer"] = data["choices"][0]["message"]["content"]
        result["served_model"] = resp.headers.get("x-ms-served-model") or data.get("model")
        result["usage"] = data.get("usage")
    else:
        result["error"] = data.get("error", data)
    return result


@app.post("/api/chat/stream")
def chat_stream(chat: Chat):
    url, headers, body = _request(chat, stream=True)

    def events():
        started = time.perf_counter()
        first = None
        with httpx.stream("POST", url, headers=headers, json=body, timeout=120) as resp:
            meta = {"type": "meta", "status": resp.status_code, "alias": body["model"], "caller": chat.caller,
                    "headers": _gateway_headers(resp), "served_model": resp.headers.get("x-ms-served-model")}
            yield f"data: {json.dumps(meta)}\n\n"
            if not resp.is_success:
                yield f"data: {json.dumps({'type': 'error', 'error': resp.read().decode()[:500]})}\n\n"
                return
            for line in resp.iter_lines():
                if not line.startswith("data: ") or line == "data: [DONE]":
                    continue
                chunk = json.loads(line[6:])
                if chunk.get("usage"):
                    yield f"data: {json.dumps({'type': 'usage', 'usage': chunk['usage']})}\n\n"
                for choice in chunk.get("choices", []):
                    text = (choice.get("delta") or {}).get("content")
                    if text:
                        first = first or time.perf_counter()
                        yield f"data: {json.dumps({'type': 'delta', 'text': text})}\n\n"
        done = {"type": "done", "ms": int((time.perf_counter() - started) * 1000),
                "first_token_ms": int(((first or time.perf_counter()) - started) * 1000)}
        yield f"data: {json.dumps(done)}\n\n"

    return StreamingResponse(events(), media_type="text/event-stream")
