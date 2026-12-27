# Sovereign Cloud lab automation

This directory is the MicroHack platform content for the Sovereign Cloud hack. The
platform stages it as `CONTENT_ROOT/lab`; the rest of the hack is staged separately
(`CONTENT_ROOT/solutions` and `CONTENT_ROOT/challenges`), so scripts here never use
`..\` paths to hack content without a resolver. The organizer runbook is
[resources/hosted-events/readme.md](../resources/hosted-events/readme.md).

## Hooks

| Script | Runs | Purpose |
| --- | --- | --- |
| `global-event-deploy.ps1` | Once per event, before participants can start | Shared Challenge 5/7 AKS platform and the shared LocalBox for Challenge 6 |
| `shared-deploy-lab.ps1` | Once per event subscription | Subscription preparation |
| `deploy-lab.ps1` | Once per participant | Participant resource group and RBAC; deploys no compute |

Challenges 1 to 4 use the participant resource group, Challenges 5 and 7 the shared
AKS platform, and only Challenge 6 needs LocalBox.

## What the global hook waits for

The platform runs `global-event-deploy.ps1` as a job, and the whole event cannot
start until that job finishes. The hook therefore waits only for the fast stages:

1. Resource providers, the hosted tag policy and Defender for Servers.
2. The shared Challenge 5/7 AKS platform (`shared-platform.ps1`). A failure is
   reported as **Shared AKS Status: Not ready** and does not stop the event.
3. The LocalBox host VM: the `localbox-*` ARM deployment from `deploy-localbox.ps1`,
   with the E32s v6 then v5 capacity fallback per preferred region.
4. Participant RBAC on `rg-localbox-shared`.
5. The handoff: `Start-LocalBoxHostedAutomation` (in `localbox-automation.ps1`)
   submits one asynchronous Run Command, `sovereign-localbox-prepare`, on
   LocalBox-Client, waits up to 15 minutes for it to report Running, and returns.

Everything after that runs inside LocalBox-Client without the hook. The Run
Command (guest runner `resources/invoke-localbox-automation.ps1`) waits for the
upstream Jumpstart startup and the `localcluster-validate` and
`localcluster-deploy` ARM deployments that the VM starts itself, retries the known
7200-second validation download timeout once, then runs
`resources/prepare-localbox.ps1` and the health tests. It writes `status.json`,
the test reports and its log to the private `microhack-automation` container of
the LocalBox staging storage account, exactly as before.

The hook still fails (red) for early failures: no host capacity anywhere, a host
deployment that fails again after the one automatic bootstrap recovery, or a
pipeline that fails within the handoff window.

## Readiness credentials

The hook publishes, to every participant:

- **Shared LocalBox Status**: `Preparing`, or `Ready` when a rerun has verified a
  successful run.
- **Shared LocalBox Readiness Check**: an `az vm run-command show` command that
  prints the live state of `sovereign-localbox-prepare` (`Running`, `Succeeded`
  or `Failed`). Participants have Reader on `rg-localbox-shared`, so it works
  for them too.
- **Shared LocalBox Results**: the private `status.json` URL for facilitators.

## Reruns

Rerunning the hook is idempotent:

- A running or succeeded `sovereign-localbox-prepare` is never resubmitted.
- A failed one is resubmitted once (attempt 2 of 2) after its diagnostics are
  printed; a second failure fails the hook. Delete the Run Command to allow a
  fresh attempt after fixing the cause.
- An active command for different content or a different event group is never
  replaced.
- A host that failed in the upstream `Bootstrap` extension before Azure Local
  registration started (no Arc machines, Azure Local, Resource Bridge, custom
  location or `localcluster-*` deployment) is deleted and redeployed once in the
  same region and size. Every other existing VM still blocks automatic region or
  size changes.
- A capacity failure, including one that only ARM preflight of the nested
  `hostVmDeployment` reports, moves on to the next size and then the next region.
  The hook deletes `rg-localbox-shared` first when it contains no VM, no Azure
  Local or Arc resources and no running deployment, so leftover networking does
  not pin later candidates or reruns to the failed region.

## Where the time goes

| Stage | Duration | Where |
| --- | --- | --- |
| Shared Challenge 5/7 AKS | about 10 minutes | Hook |
| LocalBox host VM | about 15 minutes | Hook |
| Azure Local build (upstream startup, base images, validation, deployment) | about 5 hours | LocalBox-Client |
| AKS on Azure Local, proxy access and MetalLB | about 1 hour | LocalBox-Client |
| Edge Marketplace VM image import (1.9 GB) | 2 to 13 hours; the 27 December 2026 run progressed at about 1% per 8 minutes | LocalBox-Client |
| Reference VM, MDE, update assessment, health tests | about 1 to 2 hours | LocalBox-Client |

The event can open after about 30 to 60 minutes. Challenge 6 is typically ready
10 to 12 hours after the global deployment starts, and up to about 20 hours when
the image download is slow. The image download rate depends on the Edge
Marketplace and the nested network path; the automation does not change it. AKS
creation and the image import run one after the other because both load the same
nested cluster and an overlapped import failed with a transient MOC download error.
A Failed image import is deleted and imported again up to twice in the same run.

## Guest sources

The guest files in `resources` are packaged into the Run Command. When the
platform content mount has no `resources` directory, they are downloaded from the
repository and commit pinned in `localbox-automation-source.json` and checked
against its SHA256 hashes. Host-owned helpers that the guest needs, such as
`localbox-validation-retry.ps1`, are packaged from this directory instead.

## Tests

Offline Pester suites are in `resources/tests/*.tests.ps1`:

```powershell
Invoke-Pester -Path ../resources/tests/global-localbox.tests.ps1, ../resources/tests/localbox-automation.tests.ps1
```
