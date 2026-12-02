#!/bin/sh
# Container entrypoint used by the lab automation.
# Runs on a stock Microsoft Python image: downloads the service code from GitHub, installs it, starts it.
set -e
: "${SOURCE_BASE_URL:?SOURCE_BASE_URL is required}"
mkdir -p /app/data && cd /app
python3 - <<'PY'
import os, urllib.request
base = os.environ["SOURCE_BASE_URL"].rstrip("/")
for f in ["app.py", "requirements.txt", "data/northwind.json"]:
    urllib.request.urlretrieve(f"{base}/{f}", f)
PY
python3 -m pip install --no-cache-dir -q -r requirements.txt
exec python3 -m uvicorn app:app --host 0.0.0.0 --port 8000 --proxy-headers --forwarded-allow-ips '*'