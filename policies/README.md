# Policies

OPA Gatekeeper admission policies for the workloads that OpenChoreo deploys into its `staging`
and `production` environments (OpenSpec change `add-policy-guardrails`). Each folder holds one
policy: `template.yaml` (the ConstraintTemplate, Rego v1), `constraint.yaml` (the one
constraint, with its parameters and data), `suite.yaml` (the gator suite) and `examples/`, whose
`allowed-*.yaml` and `denied-*.yaml` objects drive the offline suites, the cross-policy check and
the live replay. `examples/reviews/` holds AdmissionReview requests (a subresource such as
`deployments/scale` or `pods/ephemeralcontainers`) that only `gator verify` can run.
[`_fixtures/namespaces.yaml`](_fixtures/namespaces.yaml) holds the namespaces every namespaced
case lists as inventory.

How to install, apply, verify and operate them is in
[`docs/policy-guardrails.md`](../docs/policy-guardrails.md).

## Catalogue

| Folder | Constraint | Kind | Matches | Scope |
| --- | --- | --- | --- | --- |
| [`vulnerability-scan/`](vulnerability-scan/) | `enforce-vulnerability-scanning` | `VulnerabilityScan` | Deployment, Rollout | staging, production |
| [`code-coverage/`](code-coverage/) | `enforce-code-coverage-simple` | `CodeCoverageSimple` | Deployment, Rollout | staging, production |
| [`root-prevention/`](root-prevention/) | `enforce-falco-root-prevention` | `FalcoRootPrevention` | Pod, Deployment, Rollout | staging, production |
| [`require-rollout/`](require-rollout/) | `production-requires-argo-rollouts` | `K8sRequireArgoRollout` | Deployment, Rollout, Scale, ReplicaSet, Pod | production |
| [`cell-labels/`](cell-labels/) | `protect-cell-environment-labels` | `ProtectedCellLabels` | ProjectReleaseBinding | every namespace |
| [`required-labels/`](required-labels/) | `ns-must-have-gk` | `K8sRequiredLabels` | Namespace | `gk-demo-*` only |

What each one denies, with its message:

- `enforce-vulnerability-scanning`: an image of any container or init container with more than
  `maxCriticalCVEs` (0) critical or `maxHighCVEs` (3) high CVEs (`Image httpd:2.4 has 2 critical
  CVEs, exceeding maximum allowed (0)`), or with no scan data (`No vulnerability scan data found
  for image busybox:1.37. All images must be scanned before deployment.`). Repositories listed in
  `allowedImages` need no scan data.
- `enforce-code-coverage-simple`: a missing or empty `commit-sha` annotation (`Missing required
  annotation: commit-sha`), a commit without coverage data (`No coverage data found for commit
  deadbeef`), or coverage below `minimumCoverage` (80) (`Code coverage 72% is below required
  minimum of 80% for commit <sha>`).
- `enforce-falco-root-prevention`: a container, init container or ephemeral container whose
  effective `runAsUser` is 0 or unset (`Container app is configured to run as root (UID: -1).
  Falco security policy violation.`; the container's value wins over the pod's), or that runs
  privileged (`Container app is running in privileged mode. …`). Despite the name it is an
  admission check; Falco itself watches at runtime (`add-runtime-security`). It judges the UID
  and `privileged` only, not every way back to root (see "Known gaps").
- `production-requires-argo-rollouts`: in production, a Deployment whose `replicas` is not 0
  (unset counts as 1), scaling such a Deployment above 0 through `deployments/scale`, a
  ReplicaSet that no Rollout or Deployment controls, a Pod that no ReplicaSet, StatefulSet,
  DaemonSet or Job controls, and a Rollout with neither `spec.strategy.canary` nor
  `spec.strategy.blueGreen`. Only the owner reference with `controller: true` counts, matched by
  apiVersion and kind (`argoproj.io/v1alpha1` Rollout or `apps/v1` Deployment for a ReplicaSet;
  `apps/v1` ReplicaSet, StatefulSet or DaemonSet or `batch/v1` Job for a Pod). Every message says how to fix
  it, for example `… To keep the Deployment, set replicas: 0 and reference it from a Rollout via
  spec.workloadRef.`
- `protect-cell-environment-labels`: a ProjectReleaseBinding whose
  `spec.environmentConfigs.namespaceLabels` sets a key under `openchoreo.dev/` (the environment
  label decides which guardrails apply), `admission.gatekeeper.sh/` (the ignore label takes a
  namespace out of the webhook's view) or `oss-platform.dev/` (platform labels, such as the
  verify label the scope checks exempt) (`ProjectReleaseBinding default/guardrails-example must
  not set the namespace label openchoreo.dev/environment: labels under openchoreo.dev/ are
  reserved for the platform and decide where the guardrails apply. Remove it from
  spec.environmentConfigs.namespaceLabels.`).
- `ns-must-have-gk`: the introductory demo; a `gk-demo-*` Namespace without the label
  `admission` (`you must provide labels: {"admission"}`).

## Scope

The workload constraints select namespaces only by the label `openchoreo.dev/environment`,
which OpenChoreo puts on every cell namespace it renders
(`dp-<namespace>-<project>-<environment>-<hash>`):

```yaml
namespaceSelector:
  matchExpressions:
    - key: openchoreo.dev/environment
      operator: In
      values: [staging, production] # [production] for the Rollout rule
```

- `development` is not policed: developers iterate freely there, and compliance is enforced
  where a release is promoted.
- OpenChoreo, Gatekeeper, Argo Rollouts, Falco and monitoring namespaces carry no environment
  label, so no workload policy evaluates them. As a second line, the Gatekeeper `Config` in
  [`platform/gatekeeper/config.yaml`](../platform/gatekeeper/config.yaml) excludes the
  platform's system namespaces by name from every Gatekeeper process.
- The label is protected. OpenChoreo merges a binding's `namespaceLabels` over its own labels,
  so a binding could otherwise relabel its production cell out of scope;
  `protect-cell-environment-labels` denies that. It also denies a binding that asks for
  Gatekeeper's ignore label on its cell: Gatekeeper's own `check-ignore-label` webhook rejects
  that namespace write only while it is up, and it fails open, so the request would otherwise
  land at the next brief outage and keep every policy away from the cell from then on. Because admission fails open,
  `just verify-policies` also checks the label from the other side: `scope-cells-labelled`
  (every binding's cell carries its environment) and `scope-env-labels` (no namespace outside
  `dp-*` carries the label, apart from throwaway verification namespaces labelled
  `oss-platform.dev/verify`).

## Deviations from the course policies

The kinds, constraint names, parameters and messages follow the course, so the capstone
evidence reads the same. The Rego is our own (Rego v1), and these behaviours differ on purpose:

- Every workload policy covers `argoproj.io/Rollout` as well as `apps/Deployment`; the root
  policy also covers Pods.
- Scope follows the OpenChoreo environment label, not namespace names.
- `allowedImages` lists exact repositories compared with the image's repository (tag and digest
  removed), not substrings, so an entry neither fails silently nor exempts a whole registry.
- Scan data is looked up by the reference without its digest first, then by the repository; a
  registry port is kept (`registry.test:5000/team/api:1.0.0@sha256:…` →
  `registry.test:5000/team/api:1.0.0`, then `registry.test:5000/team/api`).
- Init containers are checked by the CVE gate; init and ephemeral containers by the root gate.
- The unused `exemptUsers` parameter is dropped, and an empty `commit-sha` counts as missing.
- `ns-must-have-gk` only evaluates `gk-demo-*` namespaces, so it can stay installed.
- The Rollout rule also denies scaling a parked Deployment, bare ReplicaSets and bare Pods.

## Lab data and key rules

The scan data (`vulnerabilityData` in
[`vulnerability-scan/constraint.yaml`](vulnerability-scan/constraint.yaml)) and coverage data
(`coverageData` in [`code-coverage/constraint.yaml`](code-coverage/constraint.yaml)) are static
maps in the constraints' parameters. The entries there today are illustrative fixture values,
not scan results.

- **Scan data keys** are either the exact image reference without its digest
  (`ghcr.io/u-ways/<app>:<tag>`), which judges that one release, or the repository
  (`ghcr.io/u-ways/<app>`), which applies to every tag without an exact entry. An exact entry
  wins. Never a digest: `just check-policies` rejects a key containing `@`.
- **Coverage data keys** are exactly the workload's `commit-sha` value: 7 to 40 lower-case hex
  characters, always quoted so YAML never reads them as numbers. Applications use the full
  40-character SHA.

## Workload contract

Anything rendered into a staging or production cell, by OpenChoreo's component types, by a
team's project type or by the platform itself, must:

- carry `metadata.annotations.commit-sha` on the Deployment and on the Rollout, with an entry
  under the same key in `coverageData` at 80 or more;
- use images whose exact reference or repository has scan data within the limits, or whose
  repository is listed in `allowedImages`;
- set a non-zero `runAsUser` on the pod or on every container, and never run privileged (the
  platform's types also set `allowPrivilegeEscalation: false` and drop all capabilities, which no
  policy here enforces);
- in production, be an Argo Rollout with a `canary` or `blueGreen` strategy, or a Deployment at
  `replicas: 0` referenced by such a Rollout through `spec.workloadRef`, with ReplicaSets and
  Pods created only by those controllers;
- live in a cell whose namespace keeps `openchoreo.dev/environment`: no binding sets
  `openchoreo.dev/`, `admission.gatekeeper.sh/` or `oss-platform.dev/` keys in
  `namespaceLabels`, and every project type merges `${metadata.labels}` into the cell namespace.

## Supplying scan and coverage data

- **In this lab.** A pull request adds the image's scan entry and the commit's coverage entry
  to the constraint files; `just check-policies` validates them, and `just apply-policies`
  publishes them. Reviewed entries live in git.
- **Entries recorded live (a documented exception).** The capstone's golden path cannot merge
  its own pull request, so it server-side applies single keys with the field manager
  `capstone-golden-path`. `just apply-policies` uses its own field manager
  (`policy-guardrails`) and never forces conflicts, so it keeps those keys; a re-created cluster
  loses them until the golden path records them again.
- **In a real platform** (not built here). CI already produces an SBOM (syft), a vulnerability
  report (grype) and coverage. It would sign them as attestations bound to the image digest
  (cosign keyless with the GitHub OIDC token) and push them next to the image. Admission would
  verify the signature and read the predicates through Gatekeeper's external data interface
  (for example the CNCF Ratify project), keyed by digest rather than by name, and take the
  commit from the image's provenance or its `org.opencontainers.image.revision` label instead
  of a free-form annotation. Thresholds would stay in constraint parameters, deny-by-default
  would stay, and exceptions would become time-boxed entries.

## Known gaps

Accepted for the lab:

- The CVE and coverage gates read Deployments and Rollouts only, so a bare Pod, a ReplicaSet, a
  StatefulSet, a DaemonSet, a Job or a CronJob in staging escapes them (the root gate still sees
  their Pods). In production the Rollout rule narrows this: a ReplicaSet or Pod must carry a
  controller owner reference of an expected kind (next item).
- Owner references are written by the client. The Rollout rule checks that the controller
  reference has the right apiVersion and kind, not that the owner exists, nor that it is a
  Rollout rather than, say, a parked `replicas: 0` Deployment whose UID a hand-made ReplicaSet
  copies. The garbage collector deletes an object whose owner does not exist, and a real
  Deployment or Rollout controller scales down or releases a ReplicaSet it did not create, but
  proving the owner at admission needs Gatekeeper to sync the owners into `data.inventory` and a
  lookup there, which this layer does not set up.
- The Rollout rule does not cover StatefulSet, DaemonSet, Job or CronJob, which Argo Rollouts
  cannot manage; their Pods are admitted in production.
- The root gate judges the effective `runAsUser` and `privileged`, as the course policy does, and
  nothing else. A container that runs as a non-zero UID but leaves `allowPrivilegeEscalation`
  unset (which means true) can regain UID 0 through a setuid-root binary in its image, and
  `capabilities.add`, `hostPID`, `hostNetwork`, `hostIPC` and `hostPath` volumes are not checked
  either. Pod Security Admission at the `restricted` level on the cells would cover these at
  admission, and Falco's root-process rule (`add-runtime-security`) is the runtime layer that
  watches for processes running as root.
- Both validating webhooks fail open, so while every Gatekeeper pod is down everything is
  admitted. The audit (every 60 s) reports what got through once Gatekeeper is back, and
  `just verify-policies` proves enforcement.
- The data is static and keyed by name: a repository key approves every tag of an image.

## Adding a policy

1. Create `policies/<name>/` with `template.yaml` (`templates.gatekeeper.sh/v1`, a structural
   parameter schema, Rego v1 under `code[]`, named after the lower-cased kind) and
   `constraint.yaml` (`enforcementAction: deny`). A workload policy matches `apps/Deployment`
   and `argoproj.io/Rollout` and selects namespaces only by `openchoreo.dev/environment`. Start
   every `violation` rule with the deletion guard the other templates use (`judged if not
   input.review.object.metadata.deletionTimestamp`), so an object that no longer complies can
   still lose its finalizers and go, and prove it with
   `examples/reviews/allowed-update-while-deleting.yaml`.
2. Add `examples/allowed-*.yaml` and `examples/denied-*.yaml`, each changing exactly one thing
   from a compliant object and set in a namespace of `_fixtures/namespaces.yaml`, and a
   `suite.yaml` with one case per example, named after its file. Allowed cases assert only
   `violations: "no"`; denied cases assert the count and the message; namespaced cases list
   `../_fixtures/namespaces.yaml` as inventory.
3. Add a row to the catalogue above, then run `just check-policies`: it fails if any rule
   above is broken, if a suite fails, or if any example trips another policy.
4. Introduce it on the cluster with `enforcementAction: warn` first, as
   [`docs/policy-guardrails.md`](../docs/policy-guardrails.md) describes, and switch to `deny`
   once `just list-violations` is clean.
