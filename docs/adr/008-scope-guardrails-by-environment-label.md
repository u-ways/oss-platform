# ADR 008: Scope the guardrails by OpenChoreo's environment label

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-01 | u-ways | u-ways | none |

## Problem statement

The admission policies (CVE scan data, coverage, non-root, production requires Argo Rollouts)
must police the workloads OpenChoreo deploys into `staging` and `production`, and nothing else:
OpenChoreo's own components, Gatekeeper, Falco, Argo Rollouts and monitoring run in system
namespaces and must never be blocked. OpenChoreo 1.3.3 renders one cell namespace per project and
environment, named `dp-<namespace>-<project>-<environment>-<hash>`
([`projectreleasebinding_types.go`](https://github.com/openchoreo/openchoreo/blob/v1.3.3/api/v1alpha1/projectreleasebinding_types.go)),
so the course's lists of namespace names cannot work, and Gatekeeper's namespace wildcards match
only a prefix or a suffix ([exempting namespaces](https://open-policy-agent.github.io/gatekeeper/website/docs/exempt-namespaces)).
The default `ClusterProjectType` labels every cell with `openchoreo.dev/environment`, but merges
the binding's own `namespaceLabels` over that label (`${oc_merge(metadata.labels,
environmentConfigs.namespaceLabels)}`), and the right-hand map wins. A live test on 2026-12-01
showed that a binding with `namespaceLabels: {openchoreo.dev/environment: none}` renders its cell
labelled `none`.

## Decision

Workload constraints select namespaces only through `openchoreo.dev/environment`
(`staging` and `production`; `production` alone for the Rollout rule), so `development` and every
unlabelled namespace are never evaluated. The label is protected at admission by the constraint
`protect-cell-environment-labels`, which denies any ProjectReleaseBinding that sets a namespace
label under `openchoreo.dev/`, and checked live by `just verify-policies`: `scope-cells-labelled`
(every binding's cell carries its environment, every `dp-*` namespace carries one) and
`scope-env-labels` (no namespace outside `dp-*` carries it, apart from throwaway verification
namespaces). As a second line, the Gatekeeper `Config` excludes the platform's system namespaces
by name from every Gatekeeper process.

## Reasons for the decision

The label is the one fact OpenChoreo sets on every cell, team cells included, and its value is the
environment name the policies care about. Protecting it closes the only way the people being
policed could move a cell out of scope; the live checks catch what admission cannot see, because
the webhooks fail open and a project type could leave the label out.

| Alternative | Reason not chosen |
| --- | --- |
| `match.namespaces` with wildcards such as `dp-*-production-*` | Wildcards are prefix or suffix only; the hash suffix defeats them |
| A platform-owned label set through `namespaceLabels` | The same merge lets a binding override it |
| A label hard-coded after the merge in every ClusterProjectType | Robust, but edits project types that `add-openchoreo-core` and `add-team-tenancy` own; kept as the fallback |
| Exempting system namespaces with the webhook's ignore label | Every namespace must exist at install time, and nothing then polices the label itself |
| Policing `development` too | Developers iterate there; compliance is enforced where a release is promoted |

## Consequences

**Positive:**

- New projects and teams are policed in staging and production with no change to the policies.
- System components stay out of scope twice over, and a stray label is reported.

**Negative:**

- A binding can no longer set any `openchoreo.dev/` namespace label, even a harmless one.
- The policies depend on an OpenChoreo label: a release that renames it breaks the scope, which
  the two scope checks report.

**Neutral:**

- Throwaway verification namespaces may carry the label when they are labelled
  `oss-platform.dev/verify`, which both layers' scope checks exempt.

## Work needed

If OpenChoreo ever stops merging `${metadata.labels}` into cells, or the protection proves
insufficient, hard-code `oss-platform.dev/environment: ${metadata.environmentName}` after the
merge in the `ClusterProjectType` templates (`add-openchoreo-core`, `add-team-tenancy`) and select
on that label instead.

## Related documents

- OpenSpec change `add-policy-guardrails` (design D3) and [`policies/README.md`](../../policies/README.md)
- [`docs/policy-guardrails.md`](../policy-guardrails.md)
- [Gatekeeper constraint `match` fields](https://open-policy-agent.github.io/gatekeeper/website/docs/howto)
