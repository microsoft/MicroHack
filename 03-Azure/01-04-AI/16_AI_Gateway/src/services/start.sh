#!/bin/sh
# Container entrypoint used by the lab automation.
# Runs on a stock Microsoft Python image: downloads the service code from GitHub, installs it, starts it.
# The image has no system CA bundle, so downloads use the one that ships with pip.
set -e
: "${SOURCE_BASE_URL:?SOURCE_BASE_URL is required}"
mkdir -p /app/data && cd /app
python3 - <<'PY'
import os, ssl, urllib.request
from pip._vendor import certifi
ctx = ssl.create_default_context(cafile=certifi.where())
base = os.environ["SOURCE_BASE_URL"].rstrip("/")
for f in ["app.py", "requirements.txt", "data/northwind.json"]:
    with urllib.request.urlopen(f"{base}/{f}", context=ctx) as r, open(f, "wb") as out:
        out.write(r.read())
PY
python3 -m pip install --no-cache-dir -q -r requirements.txt
exec python3 -m uvicorn app:app --host 0.0.0.0 --port 8000 --proxy-headers --forwarded-allow-ips '*'