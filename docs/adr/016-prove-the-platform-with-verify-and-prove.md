# ADR 016: Prove the platform with a read-only verify and a separate end-to-end proof

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-02 | u-ways | u-ways | none |

## Problem statement

Every layer of the platform ships its own live checks (`just verify-foundation`,
`just verify-policies`, `just verify-teams` and so on), but nothing ran them together, nothing
noticed when a layer stopped reporting a check, and the end-to-end items of the
platform-engineering capstone (a new app reaching a production canary, a team appearing and going,
a canary that promotes and aborts) take 30 to 60 minutes and change production. The capstone is
graded on exactly that integration, so the proof has to be repeatable on demand and has to fail
loudly, not pass silently.

## Decision

`just verify` runs every layer listed in a registry, `verify/layers.toml`, one at a time (server
layers in one delegated call), reads each layer's v1 rows from the file `VERIFY_ROWS` names, fails
any declared check that was not reported, sweeps each layer's declared residue, and prints one
table, a rubric summary and one `RESULT` line. It is read-only. The end-to-end items run only in
`just prove-capstone` (platform verify, golden path, team lifecycle, drill, full verify), whose
report `just verify` re-reads through its `evidence` layer while it is recent. A proof catalogue,
`verify/catalogue.toml`, maps every capstone item to its checks and generates the map in
[`docs/capstone.md`](../capstone.md).

## Reasons for the decision

A registry with declared checks makes a forgotten layer or a renamed check a failure, and the
row protocol is the one `scripts/lib/report.sh` already writes, so no layer changes. Keeping the
long, side-effecting proof out of `verify` keeps `verify` fast enough to run before every demo,
while the evidence layer still shows the proof that exists.

| Alternative | Reason not chosen |
| --- | --- |
| A chain of `just verify-<layer>` calls in one recipe | No merged table, stops at the first failure, and a layer left out of the chain is invisible |
| One pytest suite that re-implements the layer checks | Duplicates every layer's checks and needs a Python test toolchain on the server |
| Parse each layer's printed PASS/FAIL text | The formats differ per layer; one JSON line per check is one `printf` |
| Run the golden path and the drill inside `just verify` | 40 minutes and changes to production in a command meant to be read-only |
| Leave the end-to-end rubric lines at "not run" in `just verify` | Hides proof that exists; the evidence layer re-reports it with its date and commit instead |
| Run layers in parallel | Layers share state (the guardrails audit, Falco's noise budget, the workstation lock) |

## Consequences

**Positive:**

- One command answers "does the platform still meet the capstone?", with a report that is
  redacted and kept under `.evidence/capstone/`.
- A layer that stops reporting a declared check fails the run with `not reported`, and the
  catalogue check in `just check` fails when a mapped check id disappears.
- The capstone map cannot drift from the checks: it is generated and checked in CI.

**Negative:**

- The registry must follow the layers: a new check id is not proven until it is declared.
- The end-to-end proof is only as fresh as its last run; after 14 days its rows show SKIP.

**Neutral:**

- Layers that print their own format (`verify-promql`) are registered as `exit` layers and their
  declared checks inherit the exit status.

## Related documents

- OpenSpec change `add-capstone-demo` (design D1, D2, D3, D11 and D16).
- [`docs/capstone-demo.md`](../capstone-demo.md): the operator guide.
- [ADR 003](003-use-just-as-the-only-command-surface.md): just as the only command surface.
