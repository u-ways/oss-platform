# ADR 009: Write the policies in Rego v1

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-01 | u-ways | u-ways | none |

## Problem statement

The course's policies are Rego v0 in `templates.gatekeeper.sh/v1beta1` ConstraintTemplates, for
Gatekeeper 3.14. OPA 1.0 made Rego v1 the default syntax, and since Gatekeeper 3.19 a
ConstraintTemplate can carry Rego v1 under `spec.targets[].code[]` with `engine: Rego` and
`source.version: "v1"`, while the legacy `rego` field stays Rego v0
([Gatekeeper: Rego v1 in ConstraintTemplates](https://open-policy-agent.github.io/gatekeeper/website/docs/constrainttemplates#enable-opa-rego-v1-syntax-in-constrainttemplates)).
Gatekeeper v3.23.1 and its gator CLI embed OPA v1.17.1 (2026-12-01). The course repository has no
licence, so the Rego is written from scratch anyway.

## Decision

Every ConstraintTemplate uses `templates.gatekeeper.sh/v1`, a structural parameter schema, and
exactly one Rego v1 source under `code[]`. The legacy `rego` field is never used, and
`just check-policies` rejects it.

## Reasons for the decision

Rego v1 is the supported syntax of the engine Gatekeeper runs; its keywords (`if`, `contains`,
`some … in`) make each rule's intent explicit, and gator uses the same engine, so the offline
suites match the cluster. The structural schema makes the API server reject a mistyped parameter
(a live test on 2026-12-01 rejected `maxHighCVEs: "three"`). The live spike accepted every
template on the first try, so the fallback below was not needed.

| Alternative | Reason not chosen |
| --- | --- |
| The legacy `rego` field with Rego v0 (course parity) | Legacy syntax in OPA 1.x; a dead end |
| The legacy field with `import rego.v1` | Works, but keeps the field Gatekeeper calls legacy; kept as the fallback |
| Gatekeeper's CEL engine (`K8sNativeValidation`) | Fine for simple checks, but the image-key lookups and map reads are clearer in Rego, and the course messages use `sprintf` |

## Consequences

**Positive:**

- The policies run on the current engine without deprecation warnings, and offline and live
  results agree.

**Negative:**

- The templates need Gatekeeper 3.19 or later.

**Neutral:**

- Kinds, constraint names, parameters and messages follow the course, so the capstone evidence
  reads the same.

## Related documents

- OpenSpec change `add-policy-guardrails` (design D2, D6) and [`policies/README.md`](../../policies/README.md)
- [`docs/policy-guardrails.md`](../policy-guardrails.md)
- [Upgrading Rego from v0 to v1](https://www.openpolicyagent.org/docs/v0-upgrade)
