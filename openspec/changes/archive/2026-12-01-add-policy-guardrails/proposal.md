# Proposal: add-policy-guardrails

## Why

The platform has to stop unsafe changes at the point of change, not after they reach a
cluster: an image with critical CVEs, a build below the coverage bar, a container running as
root, or a plain Deployment going straight to production when the SRE rule says production
releases go through an Argo Rollout. The capstone requires exactly these admission guardrails,
and OpenChoreo (installed by `add-openchoreo-core`) is now the thing that puts workloads into
environments, so the guardrails must exist before progressive delivery and the capstone demo
are built on top of them.

Two lessons from the earlier, course-based build shape this change:

- The course policies matched only `apps/Deployment`. Once production moved to Argo Rollouts,
  the CVE and coverage gates silently stopped applying. Every workload policy here covers
  `apps/Deployment` and `argoproj.io/Rollout`.
- The course scoped policies by literal namespace names (`production`, `staging`). OpenChoreo
  deploys into generated namespaces (`dp-<namespace>-<project>-<environment>-<hash>`), so
  scoping has to follow the environment labels OpenChoreo puts on those namespaces, which
  also keeps OpenChoreo's own system namespaces out of scope. Because OpenChoreo lets a
  ProjectReleaseBinding merge its own labels over those, the scope label itself has to be
  protected and its presence checked.

The course material has no licence, so we write our own Rego and keep only the observable
behaviour: the same constraint kinds, constraint names and denial messages, so that the
capstone evidence reads the same.

## What Changes

- Install OPA Gatekeeper **v3.23.1** (latest stable on 2026-12-01; Helm chart `gatekeeper`
  3.23.1) into `gatekeeper-system`. The chart archive is pinned by sha256 and every image by
  `tag@digest` in the single versions file, with a committed values file. Both validating
  webhooks fail open (`Ignore`, 3 s timeout), the mutating webhook is not installed, and
  denials are logged and raised as events in the workload's namespace. The install waits until
  the webhook has ready endpoints before the next layer starts, and recovers a release that an
  interrupted run left pending, which Helm refuses to upgrade.
- Add six policies, one folder each under `policies/` (`template.yaml`, `constraint.yaml`,
  gator `suite.yaml`, `examples/allowed-*.yaml`, `examples/denied-*.yaml`, and
  `examples/reviews/` for AdmissionReview cases that only gator can run), written as
  **Rego v1** in `templates.gatekeeper.sh/v1` ConstraintTemplates:
  - `VulnerabilityScan` / `enforce-vulnerability-scanning`: static scan-data map looked up by
    the exact image reference first and by the repository second, at most 0 critical and
    3 high CVEs, deny when an image has no scan data; exemptions name exact repositories.
  - `CodeCoverageSimple` / `enforce-code-coverage-simple`: `commit-sha` annotation looked up
    in a coverage map, minimum 80%.
  - `FalcoRootPrevention` / `enforce-falco-root-prevention`: deny root, unset `runAsUser`
    and privileged containers, including init and ephemeral containers; matches Pods as well
    as workloads.
  - `K8sRequireArgoRollout` / `production-requires-argo-rollouts`: in production, no running
    Deployment (replicas 0 is allowed for the Rollout `workloadRef` pattern, and the scale
    subresource cannot bring it back), no ReplicaSet that a Rollout or Deployment does not
    control, no Pod that a ReplicaSet, StatefulSet, DaemonSet or Job does not control (only the
    `controller: true` owner reference of the expected apiVersion and kind counts), and every
    Rollout must define `canary` or `blueGreen`; each denial says how to fix it.
  - `ProtectedCellLabels` / `protect-cell-environment-labels`: a ProjectReleaseBinding may
    not set namespace labels under `openchoreo.dev/`, `admission.gatekeeper.sh/` or
    `oss-platform.dev/`, so nobody can relabel their production cell out of the guardrails'
    scope, leave a request for Gatekeeper's ignore label that lands at the next outage, or claim
    a platform label.
  - `K8sRequiredLabels` / `ns-must-have-gk`: the introductory demo, scoped to throwaway
    `gk-demo-*` namespaces so it can stay installed without affecting anything else.
- Every policy leaves alone an object whose `metadata.deletionTimestamp` is set (a deletion
  guard found live: OpenChoreo removes a binding's finalizer with an update, which a policy the
  binding breaks would otherwise deny, so the deletion never finished), proven per policy by an
  `examples/reviews/allowed-update-while-deleting` AdmissionReview that `gator verify` runs.
- Scope the workload policies with a `namespaceSelector` on the OpenChoreo label
  `openchoreo.dev/environment` (`staging` and `production`; `production` only for the Rollout
  rule). OpenChoreo, Gatekeeper, Argo Rollouts, Falco and monitoring namespaces carry no
  environment label and are therefore never evaluated; as a second line, a Gatekeeper `Config`
  also excludes the platform's system namespaces by name. Workloads the platform itself deploys
  into staging or production must comply.
- Add `just` recipes in `just/policy-guardrails.just`, imported by the root `justfile`:
  `install-gatekeeper` (optional
  `--force-upgrade`), `apply-policies` (templates, wait until every webhook pod has loaded
  them, then constraints with retries, wait for enforcement on every Gatekeeper pod),
  `check-policies` (offline: layout rules, `gator verify`, and a cross-policy check; part of
  `just check` and CI), `verify-policies` (live: replay every example with server-side dry
  runs in throwaway namespaces that it deletes by name, the capstone denials with Gatekeeper's
  tagged lines, events, webhook, scope and audit checks, with stable check ids;
  `--require-rollouts` turns missing Rollout support into a failure) and `list-violations`. Entry points follow the repository's convention
  `scripts/<capability>/<recipe>.sh`: `scripts/policies/<recipe>.sh`.
- Reuse the shared `GATEKEEPER_VERSION` pin in `versions.env` (gator v3.23.1, installed with its
  sha256 by the tool installer) for the chart and images, add the chart repository, chart
  checksum and image digests, and add gator to the `check` tool group so CI has it.
- Document the workload contract that later changes must meet and how applications supply
  scan and coverage data: static maps in constraint parameters, changed by pull request, in
  the lab, with entries recorded live by the capstone's golden path kept as a documented
  exception; signed attestations checked at admission in a real platform.
- Correct the masterplan diagram, which still shows the guardrails in every environment.

## Capabilities

### New Capabilities

- `policy-guardrails`: admission-time policy for workloads in OpenChoreo environments: the
  Gatekeeper installation, the six policies and their scope, the policy folder layout, the
  offline and live verification recipes, and the data-supply contract.

### Modified Capabilities

None. `platform-foundation` and `platform-core` are consumed (cluster, versions file, tool
installer, shared shell helpers, OpenChoreo environments and the namespace and label contract)
but their requirements do not change. The scope check reuses `stray_environment_namespaces`, the
helper `add-openchoreo-core` adds to `scripts/lib/kube.sh`, which already ignores throwaway
namespaces labelled `oss-platform.dev/verify` (its "Namespace and label contract").

## Out of scope

- Falco runtime detection and its rules (`add-runtime-security`). The policy here only
  borrows the course's "Falco" naming for the admission-time root check.
- Installing Argo Rollouts and making the production ComponentType render a compliant
  Rollout (`add-progressive-delivery`, `add-openchoreo-core`). This change states the contract
  and tests it with examples; the Rollout examples run live once the Rollout CRD exists.
- A real scanner or coverage service at admission time (Gatekeeper external data, signed
  attestations). Documented as the real-world path only.
- Mutation policies; image signature verification; policing the `development` environment.
- Known bypasses, accepted for the lab and listed in `policies/README.md`:
  - the CVE and coverage gates read Deployments and Rollouts only, so a bare Pod, a ReplicaSet,
    a StatefulSet, a DaemonSet, a Job or a CronJob in staging escapes them (in production the
    Rollout rule requires a controller owner reference of the expected kind on ReplicaSets and
    Pods);
  - owner references are written by the client: the Rollout rule checks their kind, not that
    the owner exists (that needs Gatekeeper's inventory sync);
  - the root gate judges the effective `runAsUser` and `privileged` only, as the course policy
    does; `allowPrivilegeEscalation`, added capabilities and host namespaces are left to Pod
    Security Admission or the runtime layer;
  - the Rollout rule does not cover StatefulSet, DaemonSet, Job or CronJob, which Argo Rollouts
    cannot manage;
  - while every Gatekeeper pod is down, admission fails open (the audit and `verify-policies`
    report what got through afterwards).
- Gatekeeper metrics scraping and dashboards (`add-observability` may add them).

## Impact

- New files: `platform/gatekeeper/values.yaml`, `platform/gatekeeper/config.yaml`,
  `policies/**`, `scripts/policies/{install-gatekeeper,apply-policies,check-policies,verify-policies,list-violations}.sh`
  and their helpers `scripts/policies/{lib,check-layout}.sh`, `tests/policies/*.bats` and
  `tests/fixtures/policies/`, recipes in `just/policy-guardrails.just` (one `import` line in the root `justfile`),
  entries in the versions
  file, two ADRs, `policies/README.md` and `docs/policy-guardrails.md`. Edited:
  `docs/masterplan.drawio` and its PNG exports, the Proof cells of the guardrail rows in
  `docs/capstone.md` (`GRD-1` to `GRD-3`, `M8-3` to `M8-5`, `GAP-1`, `GAP-5`), the README.
- Cluster: namespace `gatekeeper-system` with two webhook replicas and one audit pod (about
  1.5 GiB of memory requests), and cluster-wide validating webhooks that fail open.
- Contract for later changes: anything rendered into a staging or production environment
  namespace must carry a `commit-sha` annotation with coverage data, use images that have scan
  data, set a non-zero `runAsUser`, and (in production) be an Argo Rollout with a progressive
  strategy or a Deployment at `replicas: 0` referenced by one; ProjectReleaseBindings must not
  set `openchoreo.dev/`, `admission.gatekeeper.sh/` or `oss-platform.dev/` namespace labels.
- Public sources: Gatekeeper v3.23.1 release notes, docs and chart (ConstraintTemplates and
  Rego v1, gator, exempting namespaces, Helm chart values and templates, the chart repository
  index digest), OpenChoreo v1.3.3 source (`api/v1alpha1/projectreleasebinding_types.go`,
  `internal/template/custom_functions.go` for `oc_merge`, `internal/labels/labels.go`, the
  default `ClusterProjectType`, data-plane namespace naming), and the Argo Rollouts
  documentation on `workloadRef`.
