# Architecture decision records

An architecture decision record (ADR) captures one significant decision: the problem, what
was decided, the alternatives and why they lost, and the consequences. ADRs are the
project's memory of why it looks the way it does, and they win over any other document.

## Writing rules

- One decision per ADR, readable on its own, about 100 lines or fewer.
- Copy [`000-template.md`](000-template.md) to `NNN-kebab-title.md` with the next free
  number, and title it with the decision as an imperative.
- Link every claim to a public source: upstream documentation, release notes, licences.
- Write what is true when the ADR is written, and date the facts that may change.
- British English, plain direct prose, sentence-case headings, and no mention of the tools
  used to write the ADR.
- An accepted ADR is never rewritten. A new ADR supersedes it, and this index records the
  supersession.

## Statuses

| Status | Meaning |
| --- | --- |
| Proposed | Written and under review, not yet in force. |
| Accepted | In force. Dated the day the implementing pull request merged. |
| Superseded | Replaced by a later ADR, named in the index below. |
| Deprecated | No longer in force, with nothing replacing it. |

## Index

The index is the only place where supersession is recorded.

| ADR | Decision | Status |
| --- | --- | --- |
| [001](001-build-the-idp-on-openchoreo.md) | Build the IDP on OpenChoreo | Accepted |
| [002](002-adopt-spec-driven-development-with-openspec.md) | Adopt spec-driven development with OpenSpec | Accepted |
| [003](003-use-just-as-the-only-command-surface.md) | Use just as the only command surface | Accepted |
| [004](004-bind-platform-ports-to-loopback.md) | Bind every platform port to loopback and reach UIs through same-port tunnels | Accepted |
| [005](005-pull-images-from-public-registries.md) | Pull images from public registries and run no local registry | Accepted |
| [006](006-keep-platform-credentials-out-of-the-workload-secret-store.md) | Keep platform credentials out of the workload secret store | Accepted |
| [007](007-install-openchoreo-without-the-workflow-plane.md) | Install OpenChoreo without the workflow plane | Accepted |
| [008](008-scope-guardrails-by-environment-label.md) | Scope the guardrails by OpenChoreo's environment label | Accepted |
| [009](009-write-policies-in-rego-v1.md) | Write the policies in Rego v1 | Accepted |
| [010](010-reuse-openchoreo-metrics-module.md) | Reuse OpenChoreo's metrics module as the only Prometheus | Accepted |
| [011](011-ship-production-as-a-canary-through-workloadref.md) | Ship production as a canary Rollout that references a parked Deployment | Accepted |
| [012](012-detect-runtime-threats-with-falco-modern-ebpf.md) | Detect runtime threats with Falco on the modern eBPF probe | Accepted |
| [013](013-reconcile-teams-with-a-small-in-cluster-controller.md) | Reconcile teams with a small in-cluster controller | Accepted |
| [014](014-register-apps-through-the-openchoreo-api-with-the-callers-own-login.md) | Register apps through the OpenChoreo API with the caller's own login | Accepted |
| [015](015-register-each-app-as-a-component-in-its-teams-project.md) | Register each app as a Component in its team's project | Accepted |
| [016](016-prove-the-platform-with-verify-and-prove.md) | Prove the platform with a read-only verify and a separate end-to-end proof | Accepted |
| [017](017-limit-team-publication-to-one-reviewed-lab-rehearsal.md) | Limit team publication to one reviewed lab rehearsal | Accepted |
| [018](018-preview-the-portal-on-the-lab-cluster.md) | Preview the portal on the lab cluster | Accepted |
