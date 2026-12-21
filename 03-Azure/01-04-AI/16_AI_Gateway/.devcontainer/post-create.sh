#!/usr/bin/env bash
# Runs once when the Codespace or dev container is created (postCreateCommand).
# Safe to re-run:  bash .devcontainer/post-create.sh
set -euo pipefail

HACK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$HACK_DIR"

echo "==> jq"
if ! command -v jq >/dev/null 2>&1; then
  sudo apt-get update -qq && sudo apt-get install -y -qq jq
fi

echo "==> Azure CLI aigateway extension"
if ! az aigateway version >/dev/null 2>&1; then
  curl -fsSL https://aka.ms/aigateway-cli-install | sh
fi
az aigateway version || true

echo "==> uv"
export PATH="$HOME/.local/bin:$PATH"
if ! command -v uv >/dev/null 2>&1; then
  python3 -m pip install --quiet --upgrade uv \
    || curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR="$HOME/.local/bin" UV_NO_MODIFY_PATH=1 sh
fi
if ! grep -q 'HOME/.local/bin' "$HOME/.bashrc" 2>/dev/null; then
  echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.bashrc"
fi

echo "==> Python dependencies (uv sync in src/)"
# src/.venv is a Docker volume (see devcontainer.json); new volumes are root-owned.
if [ -d src/.venv ] && [ ! -w src/.venv ]; then
  sudo chown "$(id -u):$(id -g)" src/.venv
fi
# Behind a proxy or a package mirror? Export UV_DEFAULT_INDEX (and HTTPS_PROXY) and re-run this script.
( cd src && uv sync --link-mode=copy )

echo "==> .env"
if [ ! -f .env ]; then
  cp .env.example .env
  echo "    Created .env from .env.example: fill it in during challenge 1"
fi

echo ""
echo "============================================================"
echo " Ready. Start with challenges/challenge-01.md:"
echo "   1. az login --use-device-code   (your lab account)"
echo "   2. Create your AI Gateway, then fill in .env"
echo "   3. cd src && uv run uvicorn apps.medinfo_desk.main:app --port 8000"
echo "============================================================"
