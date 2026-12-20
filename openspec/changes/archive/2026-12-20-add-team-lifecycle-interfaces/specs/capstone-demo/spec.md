## ADDED Requirements

### Requirement: A guided team lifecycle from both clients

`just run-demo teams` SHALL guide portal creation and confirmed deletion of Demo Orbit
from the workstation. A separate `just run-demo teams cli` rehearsal SHALL follow both CLI
writes in a fresh session. Neither walkthrough SHALL change a seeded team or hold the server
lock while waiting. The established automated controller drift proof SHALL remain in place.

#### Scenario: Before submission

- **WHEN** the presenter starts the walkthrough
- **THEN** it checks `osp doctor`, `just verify-teams`, a clean worktree, the target, revision,
  original team identities and source hash and stops if the reviewed name is occupied

#### Scenario: Observe the complete transition

- **WHEN** a rehearsal succeeds
- **THEN** redacted evidence identifies the submitting client, target, revision, hashes,
  post-publication controller passes, labelled namespace UID, cells and user and controller times
- **AND** it shows the namespace, project, access and group within 30 s, three ready cells within
  120 s, revocation and removal started within 30 s and absence within another 180 s
- **AND** closing checks prove original teams and hash, unchanged unrelated resources, a clean
  worktree and `just verify-teams` agreement

#### Scenario: Incomplete cleanup

- **WHEN** observations are stale, incomplete or late or a namespace is still terminating
- **THEN** the step cannot pass, the presenter sees what remains outstanding and the script
  provides a fallback within the 600 s budget

### Requirement: Client evidence stays attributable

`just verify` SHALL only read the latest client rehearsal evidence. The evidence layer
and catalogue SHALL identify each client separately and leave browser navigation and
visual parity as manual checks. A pair of successful recordings MUST show the same lab
target in different sessions with distinct namespace UIDs.

#### Scenario: Separate rehearsals on different clusters

- **WHEN** the two current recordings refer to different lab targets
- **THEN** the evidence layer cannot pass both client checks

#### Scenario: No current recording

- **WHEN** a client has no recording or its recording is too old
- **THEN** that client's row is skipped, and a controller drift proof cannot satisfy it

#### Scenario: Failed rehearsal

- **WHEN** the latest rehearsal failed, or its required observations are missing
- **THEN** the corresponding evidence row fails without changing the platform
