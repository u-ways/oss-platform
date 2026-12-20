# Design

## Context and scope

The controller already reconciles all team objects from a validated ConfigMap. The missing
step is a request a developer can submit, inspect and repeat from either client. Keep the
team contract, application registration, RBAC, controller and ordinary publication intact.
OpenChoreo 1.3.3 and all existing tool pins stay in `versions.env`.

## Decisions

### D1. Use a linked workstation view

The pinned portal has a configurable Backstage Support menu. A Teams link and a return
link avoid a portal fork, custom extension build or new always-on service. The view is
separate from OpenChoreo authentication. Bind only to `127.0.0.1:8765`, check Host and Origin,
require an expiring single-use pairing code and a per-session header, and serve local assets
without CORS. A private Unix socket gives the checkout's local `osp` the same API without
sending tokens to a process on a TCP port. No GitHub or OpenChoreo credential is involved.

### D2. Write at the source

Server sync replaces the server checkout. A single workstation process serialises both
clients, validates a temporary candidate with the existing schema and model and edits
one selected file atomically. A private operation record outside the synced tree binds
the request to the checkout, source, identities, before and after hashes and file contents.
On refresh or restart, observe first. Reject ambiguous changes, retain uncertain edits and
reverse only a known unpublished edit. Ordinary changes await review and publication
from updated `main`. A bot or second source of team truth would introduce extra authority.

### D3. Keep timed publication narrow

Propose ADR 017 as a single exception to ADRs 013 and 015. After acceptance it requires
a separate clean detached worktree at the reviewed `origin/main`, operator opt-in and a
lab cluster UID. Only the reviewed declaration outside `teams/` and its inverse qualify.
The existing force-apply publisher cannot safely run after a separate preview. One locked
server recipe checks the source and candidate, complete inventory and controller plan,
then uses a conditional update and session marker. The inverse also requires the recorded
resource identities and empty team. No approval or bulk update is possible.

### D4. Measure observed state

A read-only delegated recipe joins the source, controller report and live inventory. Keep
holds and termination visible and require a new pass after each publication. The presenter
runs the actual clients while a workstation observer checks timestamps, identities and
restoration. Feed sanitised observations into the read-only evidence layer, separately
from the existing controller suite. Record portal observations as manual.

## Risks and rollout

A lost reply can hide successful publication. Re-read the source and local record before
retrying and stop on any mismatch. Concurrent publishers and overlapping rehearsals are
unsupported. A server outage cannot be evidence of absence. Leave cleanup outstanding until
verified. Install the reviewed control-plane configuration through the existing recipe and
start the companion on demand. Finish any removal before stopping it. Rolling back the
link and workstation tool leaves existing declarations and the controller unchanged.
