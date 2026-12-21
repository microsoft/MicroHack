#!/usr/bin/env python
"""Pre-event readiness check: run it BEFORE the hack (standard library only, no `pip install` needed).

It checks the tools the challenges rely on and tells you exactly what to fix:

    python src/scripts/preflight.py

    ✅ good · ⚠️  optional or worth a look · ❌ fix before the event

Exit code 0 when nothing is ❌, 1 otherwise. Install links and the full checklist:
docs/before-you-arrive.md
"""
from __future__ import annotations

import json
import re
import shutil
import subprocess
import sys
from typing import List, Optional, Sequence, Tuple

MIN_PYTHON = (3, 11)
# 2.86.0 crashes `az containerapp up` (Challenge 4); see Azure/azure-cli#33369, fixed in 2.87.0.
MIN_AZ = (2, 87, 0)

OK, WARN, FAIL = "✅", "⚠️ ", "❌"

Result = Tuple[str, str]


def parse_version(text: str) -> Optional[Tuple[int, ...]]:
    """First dotted version in `text`: 'azure-cli  2.87.0' -> (2, 87, 0); None when there isn't one."""
    match = re.search(r"(\d+)\.(\d+)(?:\.(\d+))?", text or "")
    if not match:
        return None
    return tuple(int(part) for part in match.groups() if part is not None)


def at_least(found: Sequence[int], minimum: Sequence[int]) -> bool:
    """Numeric version comparison that ignores length: (2, 87) >= (2, 87, 0) and (2, 100) >= (2, 87)."""
    width = max(len(found), len(minimum))

    def pad(version: Sequence[int]) -> Tuple[int, ...]:
        return tuple(version) + (0,) * (width - len(version))

    return pad(found) >= pad(minimum)


def fmt(version: Sequence[int]) -> str:
    return ".".join(str(part) for part in version)


def run(args: List[str], merge_stderr: bool = True, timeout: int = 60) -> Tuple[Optional[int], str]:
    """Run a command. Returns (exit code, output), or (None, reason) when it can't be started."""
    try:
        proc = subprocess.run(
            args,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT if merge_stderr else subprocess.DEVNULL,
            universal_newlines=True,
            timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        return None, str(exc)
    return proc.returncode, proc.stdout or ""


def check_python() -> Result:
    found = tuple(sys.version_info[:3])
    label = "Python " + fmt(found)
    if found[:2] >= MIN_PYTHON:
        return OK, label
    return FAIL, "%s: need %s or newer: https://www.python.org/downloads/" % (label, fmt(MIN_PYTHON))


def check_azure_cli() -> Result:
    az = shutil.which("az")
    if not az:
        return FAIL, "Azure CLI (`az`) not found. Install it: https://learn.microsoft.com/cli/azure/install-azure-cli"

    version = None
    code, out = run([az, "version", "--output", "json"], merge_stderr=False)
    if code == 0:
        try:
            version = parse_version(json.loads(out).get("azure-cli", ""))
        except (ValueError, AttributeError):
            version = None
    if version is None:
        code, out = run([az, "--version"])
        version = parse_version(out) if code == 0 else None
    if version is None:
        return WARN, "Azure CLI found, but its version couldn't be read. Run `az --version` (need %s or newer)" % fmt(MIN_AZ)

    if at_least(version, MIN_AZ):
        return OK, "Azure CLI " + fmt(version)
    return FAIL, (
        "Azure CLI %s is too old: need %s or newer (run `az upgrade`; 2.86.0 breaks Challenge 4's deploy)"
        % (fmt(version), fmt(MIN_AZ))
    )


def check_azure_login() -> Optional[Result]:
    az = shutil.which("az")
    if not az:
        return None
    code, out = run([az, "account", "show", "--output", "json"], merge_stderr=False)
    if code != 0:
        return WARN, "Not signed in to Azure. Run `az login` (add `--use-device-code` on a headless or remote machine)"
    try:
        name = json.loads(out).get("name")
    except (ValueError, AttributeError):
        name = None
    return OK, "Signed in to Azure" + (" (subscription: %s)" % name if name else "")


def check_azd() -> Result:
    azd = shutil.which("azd")
    if not azd:
        return WARN, (
            "Azure Developer CLI (`azd`) not found. It's only needed if you self-host with `azd up`: "
            "https://learn.microsoft.com/azure/developer/azure-developer-cli/install-azd"
        )
    code, out = run([azd, "version"])
    version = parse_version(out) if code == 0 else None
    return OK, "azd " + (fmt(version) if version else "(version unknown)")


def check_git() -> Result:
    git = shutil.which("git")
    if not git:
        return WARN, "Git not found. It's only needed if you clone the repo; the student ZIP route doesn't need it: https://git-scm.com/downloads"
    code, out = run([git, "--version"])
    version = parse_version(out) if code == 0 else None
    return OK, "Git " + (fmt(version) if version else "(version unknown)")


def check_vscode() -> Result:
    if shutil.which("code"):
        return OK, "VS Code command-line launcher (`code`) found"
    return WARN, "`code` isn't on your PATH. That's fine if VS Code is installed (open it from the Start menu / Applications): https://code.visualstudio.com/"


def _force_utf8() -> None:
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass


def main() -> int:
    _force_utf8()
    print("Foundry CLM microhack: pre-event check\n")

    results: List[Optional[Result]] = [
        check_python(),
        check_azure_cli(),
        check_azure_login(),
        check_azd(),
        check_git(),
        check_vscode(),
    ]
    shown = [result for result in results if result is not None]
    for status, message in shown:
        print("%s %s" % (status, message))

    failures = sum(1 for status, _ in shown if status == FAIL)
    warnings = sum(1 for status, _ in shown if status == WARN)
    print()
    if failures:
        print("%s %d problem(s) to fix before the event. See docs/before-you-arrive.md for install links." % (FAIL, failures))
        return 1
    suffix = " (the ⚠️  items are optional)" if warnings else ""
    print("%s You're ready%s." % (OK, suffix))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
