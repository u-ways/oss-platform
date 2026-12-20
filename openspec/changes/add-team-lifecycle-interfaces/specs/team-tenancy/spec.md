## MODIFIED Requirements

### Requirement: Published team snapshot

The cluster SHALL read teams only from a snapshot of all `teams/*.yaml` files that
`just apply-teams` publishes atomically after review, identified by the SHA-256 of its canonical
content. The sole alternative publisher SHALL be the conditional lab operation for the reviewed
addition and removal of `demo-orbit`, only when ADR 017 is accepted.
`just apply-teams` MUST refuse to publish a set that fails validation or is empty.

#### Scenario: Publishing waits for the result

- **WHEN** `just apply-teams` publishes a changed snapshot
- **THEN** it waits until the controller reports that snapshot's hash as observed and prints the
  per-team outcome, failing after 60 s if it is not observed

#### Scenario: An empty folder is not published

- **WHEN** `teams/` contains no team files and `just apply-teams` runs
- **THEN** it exits non-zero without changing the published snapshot

### Requirement: Documented team journey

`docs/team-tenancy.md` SHALL trace one team from the portal link and the shared API through the
file, pull request, `just plan-teams`, `just apply-teams`, controller log, OpenChoreo, Kubernetes,
ThunderID, live and offline `osp team list`, and confirmed removal. It SHALL distinguish the lab
exception, the manual portal observations and the separate portal Group synchronisation gap.

#### Scenario: Every journey step is runnable

- **WHEN** `just check` runs the team documentation test and the docs link check
- **THEN** every recipe the journey names appears in `just --summary`, every linked file exists,
  and each step names the command or portal page that shows its result

## ADDED Requirements

### Requirement: Workstation Teams API

`just serve-teams` SHALL serve a loopback Teams view and one API for both clients. Only the
workstation owner through a private local socket or a browser paired by that owner for a
short session SHALL have access. The API MUST check Host, enforce same-origin browser writes
with a session header and JSON, reject unrecognised inputs and keep credentials out of URLs,
command arguments, logs and the synced checkout.

#### Scenario: Pairing grants limited access

- **WHEN** an operator pairs with a single-use code and refreshes `GET /api/teams`
- **THEN** the session can read team status until expiry and the code cannot be reused

#### Scenario: Cross-origin and anonymous requests

- **WHEN** a request lacks authority, has an untrusted Host or Origin, or tries to write with a form
- **THEN** no team data is returned and neither a file nor the source changes

### Requirement: One reviewed team change

`POST /api/teams` SHALL accept only name, display name, bare code owners and preview controls.
`DELETE /api/teams/<name>` MUST require the exact name and revision bound to file, source and
live identity. Serialise writes and recovery. Validate previews and submissions with
`just validate-teams` before editing. Ordinary writes SHALL atomically edit only that declaration
and show Awaiting review, the diff and next action without committing, merging or publishing.

#### Scenario: Preview then create

- **WHEN** a valid new team is previewed and then submitted
- **THEN** preview makes no change, submission creates the one file with defaults, and refreshing
  the other client shows the same outstanding review

#### Scenario: Invalid or occupied creation

- **WHEN** the name is a path, Git ignores the resulting file, the file is a symlink, the set
  fails validation, the request has an unknown field or a same-name file, namespace, access
  binding or group is already present
- **THEN** creation fails without editing or publishing any team

#### Scenario: Unsafe deletion

- **WHEN** the name or revision differs, the team is seeded, has Components or extra projects,
  has foreign or replaced resources, or any required inventory or ownership check is unavailable
- **THEN** deletion fails with a reason before the file or snapshot changes

### Requirement: Restricted lab publication

After ADR 017 acceptance, an explicit session in a dedicated clean worktree at the reviewed
revision SHALL publish only the reviewed `demo-orbit` addition and its own unchanged empty team's
removal. One locked server operation MUST check target, non-empty source, candidate, hashes,
exact diff, complete inventory, ownership and plan before a conditional version update.
Reject pending approval and unrelated actions. Only the guarded controller reconciles.

#### Scenario: Stale candidate or wrong target

- **WHEN** the target, source identity, version, candidate, plan or lab session changes under a request
- **THEN** the guarded operation refuses publication and never force-applies an old snapshot

#### Scenario: Lost reply or interrupted operation

- **WHEN** the owner retries the same request or restarts during an operation
- **THEN** the API compares its private record with current files, hashes, session and identities,
  returns the observed outcome without duplicating work, and stops on ambiguity
- **AND** only a proven unpublished edit belonging to the request can be undone

### Requirement: Observed team lifecycle

Both clients SHALL show phase and reason from the validated snapshot, recent matching pass
and fresh inventory. Unavailable source MUST fail. Ready requires the labelled managed namespace,
project, access, group and three environment cells with Ready and ResourcesReady bindings.
Keep deletion visible until all resources and recorded cells are gone. The lab MUST see a new
pass after each publication even when the initial hash returns.

#### Scenario: Hash observed before readiness

- **WHEN** the hash matches but a binding or cell is missing
- **THEN** the team is Reconciling and a held or failed reconciliation shows its reason

#### Scenario: Removal returns to a previous hash

- **WHEN** the initial hash is restored but the matching report predates the removal, the namespace
  is terminating or a recorded cell still exists
- **THEN** the team cannot be reported as deleted
