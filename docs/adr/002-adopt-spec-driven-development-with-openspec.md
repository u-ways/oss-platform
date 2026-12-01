# ADR 002: Adopt spec-driven development with OpenSpec

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-01 | u-ways | u-ways | none |

## Problem statement

The platform is built as ten changes, largely by automation working unattended on a
headless server. Each change needs a contract that a reviewer can read and CI can check
before any code exists, and the behaviour they add up to must stay written down after the
change lands, not only in the history of merged pull requests.

## Decision

Use OpenSpec 2.x (pinned in `versions.env`). Every change is a folder under
`openspec/changes/<id>/` with a proposal, delta specs, a design and tasks. CI validates
every change with `openspec validate --all --strict`, and the pull request that implements
a change archives it, which merges its deltas into the living specs in `openspec/specs/`.

## Reasons for OpenSpec

OpenSpec separates the living specs from the deltas a change proposes, so a change is
reviewed as a diff against current behaviour and archiving keeps the specs current. Its
requirements must carry scenarios, which `--strict` validation enforces, so every
requirement names a check that can prove it. It is MIT licensed and ships release binaries
with a `SHA256SUMS` file, so it installs pinned and checksum-verified like every other tool
here ([OpenSpec](https://github.com/Fission-AI/OpenSpec),
[v2.2.0 release](https://github.com/Fission-AI/OpenSpec/releases/tag/v2.2.0)).

| Alternative | Reason not chosen |
| --- | --- |
| ADRs and issues only | No testable requirements and no living spec: behaviour would be scattered across closed issues. |
| [GitHub Spec Kit](https://github.com/github/spec-kit) (MIT) | Heavier per-feature scaffolding that is tied to agent prompts, and no delta-and-archive model for living specs. |
| Free-form design documents | Nothing to validate in CI, so they drift from the code unnoticed. |

## Consequences

**Positive:**

- Each pull request has a contract written before the code, and CI rejects a change whose
  requirements lack scenarios.
- `openspec/specs/` describes the platform as built, one capability per folder.

**Negative:**

- Every change costs a proposal, a design and tasks before implementation starts.
- An invalid change folder anywhere fails CI for every pull request until it is fixed.

**Neutral:**

- ADRs stay for decisions that outlive a single change; designs record a change's own
  choices.

## Related documents

- [OpenSpec v2.2.0 release](https://github.com/Fission-AI/OpenSpec/releases/tag/v2.2.0)
- [ADR 003: Use just as the only command surface](003-use-just-as-the-only-command-surface.md)
