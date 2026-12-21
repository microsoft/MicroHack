#!/usr/bin/env bash
# setup-fork.sh - Prepare your fork of the MicroHack repository for the Agentic SDLC hack.
#
# Run once in the Codespace terminal (Challenge 1):
#   bash scripts/setup-fork.sh
#
# What it does:
#   1. Points the GitHub CLI at your fork (not the repository you forked from).
#   2. Checks that Issues are on in the fork (forks start with Issues off; turn them on in Settings).
#   3. Copies this hack's Copilot files (.github/copilot-instructions.md, instructions,
#      agents, skills) and workflows to the root .github/ folder of the fork. The Copilot
#      cloud agent, Copilot code review and GitHub Actions only read the repository root.
#   4. Removes the MicroHack PR compliance workflows from the fork, so they do not run on
#      your pull requests.
#   5. Commits and pushes the result.
# Safe to run again.
set -euo pipefail

HACK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="$(git -C "$HACK_DIR" rev-parse --show-toplevel)"
REL="${HACK_DIR#"$ROOT"/}"

if [[ "$ROOT" == "$HACK_DIR" ]]; then
  echo "This hack is already the repository root. Nothing to copy."
  exit 0
fi

ORIGIN="$(git -C "$ROOT" remote get-url origin)"
REPO="$(echo "$ORIGIN" | sed -E 's#(\.git)?/?$##; s#.*github\.com[:/]##')"
echo "Fork:        $REPO"
echo "Hack folder: $REL"

if ! gh auth status >/dev/null 2>&1; then
  echo "The GitHub CLI is not signed in. Run: gh auth login   (GitHub.com, HTTPS, browser, lab account)"
  echo "Then run this script again."
  exit 1
fi

gh repo set-default "$REPO"

# A Codespace token cannot change repository settings, so only check them here.
if [[ "$(gh api "repos/$REPO" --jq .has_issues 2>/dev/null)" != "true" ]]; then
  echo "Issues are off in your fork. On github.com open your fork > Settings > General > Features,"
  echo "tick Issues, then run this script again."
  exit 1
fi
echo "Issues: on. Actions: open the Actions tab of your fork once and enable workflows if GitHub asks."
echo "Copying Copilot files and workflows to the repository root..."
mkdir -p "$ROOT/.github"
for item in copilot-instructions.md instructions agents skills workflows; do
  [[ -e "$HACK_DIR/.github/$item" ]] && cp -r "$HACK_DIR/.github/$item" "$ROOT/.github/"
done

# Path-specific instructions use paths relative to the hack folder; make them repo-relative.
for f in "$ROOT"/.github/instructions/*.instructions.md; do
  [[ -f "$f" ]] || continue
  sed -i -E "/^applyTo:/ s#(\"|, )src/#\1$REL/src/#g" "$f"
done

NOTE="> This repository is a fork of MicroHack. The Octocat Supply app lives in \`$REL/\`; all paths below are relative to that folder. Run build and test commands from \`$REL/src\`."
if ! grep -qF "$NOTE" "$ROOT/.github/copilot-instructions.md"; then
  printf '%s\n\n%s' "$NOTE" "$(cat "$ROOT/.github/copilot-instructions.md")" > "$ROOT/.github/copilot-instructions.md"
fi

rm -f "$ROOT/.github/workflows/pr-compliance-check.yml" "$ROOT/.github/workflows/pr-compliance-comment.yml"

cd "$ROOT"
git add -A .github
if git diff --cached --quiet; then
  echo "Already set up. Nothing to commit."
else
  git commit -q -m "Set up the Agentic SDLC hack at the repository root"
  git push -q
  echo "Pushed the root .github/ setup to $REPO."
fi
echo "Done."
