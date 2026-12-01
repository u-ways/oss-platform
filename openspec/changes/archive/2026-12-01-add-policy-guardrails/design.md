# Design: add-policy-guardrails

## Context

See `proposal.md` for the motivation and `specs/policy-guardrails/spec.md` for the required
behaviour. This section only records the state this design builds on.

- **Earlier changes.** `bootstrap-repository` provides the root `justfile` (strict bash,
  `[group]`s, `[verb]-[noun]` names, capability files `just/<capability>.just` brought in with
  `import`), server delegation (`scripts/on-server.sh` resolves `scripts/<recipe>.sh`, else the
  single `scripts/*/<recipe>.sh`; only arguments travel to the server, no workstation variable does),
  `scripts/check-justfile.sh` (a `server` recipe needs the one-line delegation body and an
  executable `scripts/<recipe>.sh`), `versions.env` (every pin and sha256, tool groups
  `TOOLS_CHECK` and `TOOLS_SERVER`), `just check` (`check-lint` with shellcheck and yamllint,
  `check-tests` running `bats --recursive tests`) and CI that
  runs only `just check`. `add-platform-foundation` provides the k3d cluster `oss-platform`
  (k3s `v1.36.6-k3s1`), the kubeconfig, `scripts/lib/kube.sh` (cluster guard) and its extension
  of bootstrap's `scripts/lib/report.sh` (PASS/FAIL/SKIP lines and the `VERIFY_ROWS` rows that
  `add-capstone-demo`'s `just verify` later collects) and the gator binary from the
  shared `GATEKEEPER_VERSION` pin. `add-openchoreo-core` installs OpenChoreo v1.3.3 with the
  environments `development`, `staging` and `production` and publishes the namespace and label
  contract (`platform/openchoreo/namespaces.yaml`).
- **Where OpenChoreo puts workloads.** A ProjectReleaseBinding renders one "cell" namespace per
  project and environment, named `dp-<namespace>-<project>-<environment>-<hash>`, and reports it
  in `status.namespace` (`api/v1alpha1/projectreleasebinding_types.go`, v1.3.3). The default
  `ClusterProjectType` renders the namespace labels as
  `${oc_merge(metadata.labels, environmentConfigs.namespaceLabels)}`, where `metadata.labels`
  includes `openchoreo.dev/environment: <environment name>`
  (`samples/getting-started/cluster-project-types/default.yaml`). `oc_merge` lets the right-hand
  map override the left (`internal/template/custom_functions.go`), and the binding's
  `spec.environmentConfigs` is free-form. So whoever may write a binding can replace the
  environment label on its cell. OpenChoreo's `developer` role, which `add-team-tenancy` grants
  to every team, can create and update bindings, and `team-project` uses the same merge.
  OpenChoreo's own components run in `openchoreo-*`, `cert-manager`, `external-secrets`,
  `thunder` and `openbao`, none of which carry the label.
- **Course baseline.** Gatekeeper 3.14.2 with Rego v0 templates in `templates.gatekeeper.sh/v1beta1`,
  constraints matched by namespace name and, for CVE and coverage, by `apps/Deployment` only.
  The course repository has no licence, so nothing is copied; we keep kinds, constraint names,
  parameters and messages, which are facts about behaviour.
- **Gatekeeper today.** v3.23.1 (2026-08-27) is the latest stable release; v3.24.0-rc.0 is a
  pre-release. gator v3.23.1 embeds OPA v1.17.1. Since 3.19, ConstraintTemplates can carry
  Rego v1 under `spec.targets[].code[]` with `engine: Rego` and `source.version: "v1"`; the
  legacy `rego` field stays Rego v0.

### Verified on 2026-12-01

Offline, with the released gator v3.23.1 binary (sha256 checked) and a scratch prototype of all
six policies (the Rego below, the examples and suites described here):

- every suite passed `gator verify`, with Rego v1 under `code[]` and `templates.gatekeeper.sh/v1`,
  including the exact-reference lookup, the exact-repository exemptions, the ReplicaSet and
  bare-Pod rules, the init, ephemeral and privileged root cases and `ProtectedCellLabels`;
- the cross-policy check passed for all 53 top-level examples of the prototype: every allowed
  example raised nothing under all six policies together, and every denied one raised only its
  own constraint;
- `match.namespaceSelector` is evaluated in gator only when the case lists the Namespace objects
  as `inventory`; a relative path such as `../_fixtures/namespaces.yaml` works;
- **without** that inventory gator returns the match error `namespace selector for
  namespace-scoped object but missing Namespace` *as a violation*, so a `violations: yes` case
  passes for the wrong reason. Hence the layout rules on inventory and on messages;
- `gator verify` runs `AdmissionReview` cases (the `deployments/scale` subresource, kind
  `autoscaling/v1 Scale`, and the `pods/ephemeralcontainers` subresource, kind `Pod`), but
  `gator test` does not unwrap them: the scale review produced no violation there. So
  `examples/reviews/` is for `gator verify` only;
- `gator test -f <all templates and constraints> -f <namespace fixtures> -f <example> -o json`
  prints `null` and exits 0 for an allowed example, and exits 1 with a JSON list for a denied
  one; `jq '[(. // [])[].constraint.metadata.name] | unique'` reads both;
- `gator test` also reads stdin when stdin is not a terminal and then waits forever on an open
  pipe (as in CI or a `just` recipe), so every call must redirect `</dev/null`.

From the chart 3.23.1 source and public registries:

- `gatekeeper-3.23.1.tgz` from the chart repository has sha256
  `a944e64fa3587325b6dde41cd9f4480ee6767ef78346864b5d17469b522a1e55`, equal to the digest in the
  repository's `index.yaml`;
- multi-arch index digests on Docker Hub: `openpolicyagent/gatekeeper:v3.23.1`
  `sha256:dfc6fc78753f5564303429c1c1fdfe611df17be224ab22c09ce9d2a73c468a8d`,
  `openpolicyagent/gatekeeper-crds:v3.23.1`
  `sha256:ab3620e6bec901e2a3f71ea4a65e589cc2b8b362a9836832dd0cc6ff916e4ce5`,
  `curlimages/curl:8.20.0`
  `sha256:b3f1fb2a51d923260350d21b8654bbc607164a987e2f7c84a0ac199a67df812a`;
- the chart installs a second validating webhook, `check-ignore-label.gatekeeper.sh`, on
  Namespace CREATE and UPDATE outside `gatekeeper-system`, with
  `validatingWebhookCheckIgnoreFailurePolicy: Fail` by default;
- the CRD upgrade hook (`upgrade-crds-hook.yaml`) uses `image.crdRepository:image.release`
  unless `preInstall.crdRepository.image.repository` is set, so a digest in `image.release`
  would be applied to the wrong repository;
- `postUpgrade.labelNamespace` is disabled by default, so the ignore label comes only from the
  post-install hook;
- events are emitted for denied dry-run requests too (`pkg/webhook/policy.go`), with reason
  `FailedAdmission` and a message that names the constraint.

What still needs the live cluster is listed under "Spikes" and scheduled as the first tasks.

## Goals / Non-Goals

**Goals:**

- One source of truth per policy: the folder's `constraint.yaml` is what gator tests, what the
  live recipe applies and what the docs describe. The same example files drive the offline
  suites, the cross-policy check and the live replay.
- Each denied example breaks exactly one rule, so every denial printed by the live run names a
  single constraint, as the capstone evidence needs.
- Recipes that are safe to re-run, never leave objects behind and fail with the object's name.
- A scope that the people it polices cannot switch off, and a check that notices if it ever is.

**Non-Goals:**

- A general policy library or policy bundles (`gator policy`). Six policies, written for this
  platform.
- Mutation (defaulting `runAsUser`, injecting annotations). Admission only says no.
- Fail-closed admission.
- Recording scan or coverage data automatically.

## Decisions

### D1. Gatekeeper v3.23.1 from the upstream chart, pinned by checksum and digests

- **Choice.** `scripts/policies/install-gatekeeper.sh` fetches the archive with `helm pull gatekeeper
  --repo "$GATEKEEPER_CHART_REPO" --version "${GATEKEEPER_VERSION#v}" --destination
  ~/.cache/oss-platform/charts/` (outside the synced working tree, as the other layers do) and
  checks it with `sha256sum -c` before any cluster call. It then runs:

  ```bash
  helm upgrade --install gatekeeper ~/.cache/oss-platform/charts/gatekeeper-3.23.1.tgz \
    --namespace gatekeeper-system --create-namespace \
    --values platform/gatekeeper/values.yaml \
    --set-string image.release="v${GATEKEEPER_VERSION#v}@${GATEKEEPER_IMAGE_DIGEST}" \
    --set-string preInstall.crdRepository.image.repository=openpolicyagent/gatekeeper-crds \
    --set-string preInstall.crdRepository.image.tag="v${GATEKEEPER_VERSION#v}@${GATEKEEPER_CRDS_IMAGE_DIGEST}" \
    --set-string postInstall.labelNamespace.image.tag="v${GATEKEEPER_VERSION#v}@${GATEKEEPER_CRDS_IMAGE_DIGEST}" \
    --set-string postInstall.probeWebhook.image.tag="${GATEKEEPER_PROBE_IMAGE_VERSION}@${GATEKEEPER_PROBE_IMAGE_DIGEST}"
  ```

  followed by `kubectl rollout status` on `gatekeeper-controller-manager` and
  `gatekeeper-audit`. The `preInstall.crdRepository` values are needed because the CRD hook
  would otherwise pair the gatekeeper image digest with the `gatekeeper-crds` repository. No
  `helm --wait`: readiness is checked explicitly so the recipe does not depend on how the
  installed Helm major version implements waiting, and chart hooks already run synchronously.
- **Pins** (versions file, `# --- policy-guardrails ---` block; `GATEKEEPER_VERSION=3.23.1`
  already exists, bare as the foundation writes it and shared with gator, so image tags add the
  `v` themselves):

  | Key | Value |
  |---|---|
  | `GATEKEEPER_CHART_REPO` | `https://open-policy-agent.github.io/gatekeeper/charts` |
  | `GATEKEEPER_CHART_SHA256` | `a944e64fa3587325b6dde41cd9f4480ee6767ef78346864b5d17469b522a1e55` |
  | `GATEKEEPER_IMAGE_DIGEST` | `sha256:dfc6fc78753f5564303429c1c1fdfe611df17be224ab22c09ce9d2a73c468a8d` |
  | `GATEKEEPER_CRDS_IMAGE_DIGEST` | `sha256:ab3620e6bec901e2a3f71ea4a65e589cc2b8b362a9836832dd0cc6ff916e4ce5` |
  | `GATEKEEPER_PROBE_IMAGE_VERSION` | `8.20.0` |
  | `GATEKEEPER_PROBE_IMAGE_DIGEST` | `sha256:b3f1fb2a51d923260350d21b8654bbc607164a987e2f7c84a0ac199a67df812a` |

  The chart version is `${GATEKEEPER_VERSION#v}`; the values file holds no version.
- **Alternatives.** Installing straight from the repository URL: the only layer without a
  checksum, and tag-only images. The course's raw `deploy/gatekeeper.yaml`: no values, so
  replicas and flags need patches. v3.24.0-rc.0: a pre-release. Kyverno, or plain
  ValidatingAdmissionPolicy: the capstone asks for Gatekeeper, and we want gator tests and audit.
- **Compatibility.** Gatekeeper supports the Kubernetes versions that are in support upstream;
  3.23.1 is built against the 1.36 client libraries, which matches k3s `v1.36.6-k3s1`.

### D2. Rego v1 in `code[]`, `templates.gatekeeper.sh/v1`

- **Choice.** Every template uses `apiVersion: templates.gatekeeper.sh/v1`, a structural
  `openAPIV3Schema` (`type` at every level), and:

  ```yaml
  targets:
    - target: admission.k8s.gatekeeper.sh
      code:
        - engine: Rego
          source:
            version: "v1"
            rego: |
              package <template name>
              ...
  ```

- **Why.** We write the Rego from scratch anyway, so keeping v0 buys no fidelity. Rego v0 is
  legacy syntax in OPA 1.x. The v1 keywords (`if`, `contains`, `some … in`) make each rule's
  intent explicit, and gator uses the same engine, so offline results match the cluster. The
  structural schema makes the API server reject a mistyped parameter.
- **Alternatives.** Legacy `rego:` field with v0 syntax (course parity, but a dead end).
  Gatekeeper's CEL engine (`K8sNativeValidation`): fine for simple checks, but the image-key
  lookups and map reads are clearer in Rego, and the course messages use `sprintf`.
- **Fallback (spike S2).** If the live controller rejects `code[]`/v1, use the legacy `rego:`
  field with `import rego.v1` and the same rule bodies. Taking the fallback means amending, in
  this change and before section 3 of the tasks starts, the "Rego v1 constraint templates"
  requirement, check-layout rule 2 and the Rego ADR (D12).
- **Style.** Rego is indented with two spaces inside the block scalar (yamllint-safe), no tabs.

### D3. Scope by the OpenChoreo environment label, protected and checked

- **Choice.** Workload constraints use:

  ```yaml
  match:
    namespaceSelector:
      matchExpressions:
        - key: openchoreo.dev/environment
          operator: In
          values: ["staging", "production"]   # ["production"] for the Rollout rule
  ```

- **The label is protected at admission.** `protect-cell-environment-labels` (D6) denies a
  ProjectReleaseBinding whose `spec.environmentConfigs.namespaceLabels` has a key under
  `openchoreo.dev/`, `admission.gatekeeper.sh/` or `oss-platform.dev/`. That closes the override
  described in Context for every project type that merges the binding's labels, including
  `team-project`. The other two prefixes close two more requests a binding could make of its cell:
  `admission.gatekeeper.sh/ignore`, which Gatekeeper's `check-ignore-label` webhook rejects only
  while it is up, so with that webhook failing open (D10) and OpenChoreo retrying the render, the
  request would land at the next brief outage and from then on keep the webhook away from the
  cell; and platform labels such as `oss-platform.dev/verify`, which exempts a namespace from the
  scope checks. Team cells get `oss-platform.dev/team` from `team-project`'s typed `team` value,
  not from `namespaceLabels`, so no legitimate binding needs these prefixes.
- **The label is checked live.** Because admission fails open (D10), `verify-policies` also
  proves the scope from the other side:
  - `scope-cells-labelled`: every ProjectReleaseBinding's `status.namespace` exists and carries
    `openchoreo.dev/environment` equal to its `spec.environment` (a binding older than 60 s
    without `status.namespace` fails), and every `dp-*` namespace carries the label. A cell that
    lost its label, by override or by a ProjectType that leaves out `${metadata.labels}`, is
    named here even though no constraint and no audit can see it any more.
  - `scope-env-labels`: no namespace outside `dp-*` carries the label (the invariant of
    platform-core's "Namespace and label contract"), ignoring namespaces labelled
    `oss-platform.dev/verify` (any value), which are throwaway namespaces of a running
    verification. The check is the shared helper `stray_environment_namespaces` that
    `add-openchoreo-core` adds to `scripts/lib/kube.sh` and uses for its own `namespaces` check,
    so both layers apply the same exemption (D13); this change reuses it unchanged.
- **System-namespace safety net.** `platform/gatekeeper/config.yaml` (the Gatekeeper `Config`
  named `config` in `gatekeeper-system`) excludes the platform's system namespaces from every
  process (`processes: ["*"]`): `kube-*`, `gatekeeper-system`, `openchoreo-*`, `cert-manager`,
  `external-secrets`, `thunder`, `openbao`, `oss-platform-*` (system, teams and the
  foundation's probe namespace `oss-platform-probe`, contract C4), `argo-rollouts`,
  `falco-system`, `monitoring`. Later layers may extend the list; none needs to while its
  namespaces carry no environment label. The `kube-system` and `oss-platform-probe` entries
  meet the foundation's contract C4 twice over: neither namespace carries the label either.
- **Why.** Cell namespace names contain a hash, so the course's name lists cannot work. The
  label is set by OpenChoreo on every cell, including team cells. Unlabelled namespaces, which is
  every system namespace, are never evaluated. The `Config` list is a second line: even if a
  system namespace gained an environment label by mistake, Falco or OpenChoreo would not be
  blocked, and `scope-env-labels` reports the stray label.
- **`development` is not policed.** Compliance is enforced where a release is promoted
  (staging, production). Developers iterate freely in development, and adding it later is a
  one-value change in three constraints.
- **Alternatives.** `match.namespaces` with wildcards (`dp-*-production-*`): wildcards are
  prefix or suffix only, and the hash suffix defeats them. A platform-owned label set through
  `namespaceLabels`: the same merge lets a binding override it. A label hard-coded in each
  ClusterProjectType after the merge: robust, but it edits project types owned by
  `add-openchoreo-core` and `add-team-tenancy`; kept as the fallback (spike S3). Excluding
  system namespaces with the webhook's ignore label (`--exempt-namespace`): needs every
  namespace to exist at install time and a controller flag per namespace.

### D4. Workload kinds and the pod template

- CVE, coverage and root constraints match `apps/Deployment` and `argoproj.io/Rollout`; the root
  constraint also matches `""/Pod` (bare Pods and the Pods that ReplicaSets create, so a denial
  also shows in ReplicaSet events, and `kubectl debug`, which updates the
  `pods/ephemeralcontainers` subresource as kind `Pod`). Containers are read from
  `spec.template.spec` (or `spec` for a Pod): `containers` and `initContainers`, plus
  `ephemeralContainers` for the root check.
- A Rollout with `spec.workloadRef` has no template, so it yields no container violations; the
  Deployment it references is evaluated as a Deployment. The coverage check reads the
  annotation from the object's own metadata, so a workloadRef Rollout must still carry
  `commit-sha`.
- The Rollout rule also matches `autoscaling/Scale`, `apps/ReplicaSet` and `""/Pod`. The chart's
  validating webhook already sends `deployments/scale` (default `validatingWebhookSubResources`),
  so `kubectl scale` or an HPA cannot revive a parked production Deployment; scaling a Rollout
  (`rollouts/scale`) or a ReplicaSet is allowed. A ReplicaSet must be controlled by an
  `argoproj.io/v1alpha1` Rollout or an `apps/v1` Deployment, and a Pod by an `apps/v1`
  ReplicaSet, StatefulSet or DaemonSet or a `batch/v1` Job: the owner reference with
  `controller: true` that Argo Rollouts and the Kubernetes controllers set, matched by apiVersion
  and kind. Another owner reference (a ConfigMap, say, or one without `controller: true`) proves
  nothing, so neither a bare ReplicaSet nor a bare Pod can stand in for a Deployment in
  production. Owner references are still written by the client and the rule cannot see whether
  the owner exists; proving that needs Gatekeeper's sync of the owners into `data.inventory`,
  which this change does not set up (a known gap; the garbage collector deletes an object whose
  owner reference names no existing object). The drill Job of `add-progressive-delivery` is
  owned by a Job and its Pods by that Job, so it is unaffected.
- Accepted gaps, documented in `policies/README.md`: CVE and coverage checks read Deployments
  and Rollouts only, so a bare Pod, ReplicaSet, StatefulSet, DaemonSet, Job or CronJob in staging
  escapes them (the root check still sees their Pods); the Rollout rule does not cover
  StatefulSet, DaemonSet, Job or CronJob; the Rollout rule trusts a controller owner reference of
  the right kind without checking that the owner exists; and the root check judges the effective
  `runAsUser` and `privileged` only (see D11).

### D5. Same names and messages as the course, with deliberate deviations

| Kind | Constraint | Template name | Folder |
|---|---|---|---|
| `VulnerabilityScan` | `enforce-vulnerability-scanning` | `vulnerabilityscan` | `policies/vulnerability-scan/` |
| `CodeCoverageSimple` | `enforce-code-coverage-simple` | `codecoveragesimple` | `policies/code-coverage/` |
| `FalcoRootPrevention` | `enforce-falco-root-prevention` | `falcorootprevention` | `policies/root-prevention/` |
| `K8sRequireArgoRollout` | `production-requires-argo-rollouts` | `k8srequireargorollout` | `policies/require-rollout/` |
| `ProtectedCellLabels` | `protect-cell-environment-labels` | `protectedcelllabels` | `policies/cell-labels/` |
| `K8sRequiredLabels` | `ns-must-have-gk` | `k8srequiredlabels` | `policies/required-labels/` |

`ProtectedCellLabels` has no course counterpart. Deviations from the course, each recorded in
`policies/README.md`:

- `allowedImages` lists **exact repositories** compared with the image's repository (tag and
  digest removed). The course's substring `contains()` made `docker.io/company/tool:*` silently
  useless, and a registry-wide prefix would exempt every image in that registry.
- Scan data is looked up by the exact reference without its digest first
  (`ghcr.io/u-ways/api:3f9c2e1`), then by the repository (`ghcr.io/u-ways/api`); a registry port
  is kept (`registry.test:5000/team/api:1.0.0@sha256:…` → `registry.test:5000/team/api:1.0.0`,
  then `registry.test:5000/team/api`).
- Init containers are checked by the CVE gate; init and ephemeral containers by the root gate.
- The unused `exemptUsers` parameter is dropped.
- An empty `commit-sha` counts as missing.
- `ns-must-have-gk` requires the label `admission` (as the course) but only on `gk-demo-*`
  namespaces, so it never touches real namespaces and can stay installed.
- The Rollout rule gains the scale-subresource, ReplicaSet and bare-Pod checks.

### D6. Reference Rego (verified with gator v3.23.1)

Every template also carries a deletion guard, left out of the listings below for brevity:

```rego
# An object that is being deleted is not judged again, so that its controllers can still
# remove their finalizers (that update would otherwise be denied and the object never go).
judged if not input.review.object.metadata.deletionTimestamp
```

and every `violation` rule starts with `judged`. Found live in task 5.4: a ProjectReleaseBinding
that had set `openchoreo.dev/environment` during a Gatekeeper outage could not be deleted,
because OpenChoreo removes its finalizer with an update and `protect-cell-environment-labels`
denied that update; a non-compliant Deployment deleted in the foreground would hang the same
way. Deleting is never policed (`enableDeleteOperations: false`), so the guard only stops the
policies from blocking a deletion that is already under way.

`vulnerabilityscan`:

```rego
package vulnerabilityscan

# Deployment and Rollout both carry the pod template at spec.template.spec.
# A Rollout that uses spec.workloadRef has no template and yields no containers;
# the Deployment it references is checked on its own.
pod_spec := input.review.object.spec.template.spec

containers contains c if {
  some field in ["containers", "initContainers"]
  some c in object.get(pod_spec, field, [])
}

# The reference without its digest ("ghcr.io/u-ways/api:3f9c2e1") and the
# repository without tag or digest ("ghcr.io/u-ways/api"); a registry port stays.
without_digest(image) := split(image, "@")[0]

image_key(image) := regex.replace(without_digest(image), `:[^:/]+$`, "")

# allowedImages lists exact repositories, never prefixes.
exempt(image) if image_key(image) in object.get(input.parameters, "allowedImages", [])

scan_data := object.get(input.parameters, "vulnerabilityData", {})

# An entry for the exact reference wins over an entry for the repository.
scan_entry(image) := scan_data[without_digest(image)]

scan_entry(image) := scan_data[image_key(image)] if not scan_data[without_digest(image)]

max_critical := object.get(input.parameters, "maxCriticalCVEs", 0)

max_high := object.get(input.parameters, "maxHighCVEs", 3)

violation contains {"msg": msg} if {
  some c in containers
  not exempt(c.image)
  not scan_entry(c.image)
  msg := sprintf("No vulnerability scan data found for image %v. All images must be scanned before deployment.", [c.image])
}

violation contains {"msg": msg} if {
  some c in containers
  not exempt(c.image)
  critical := object.get(scan_entry(c.image), "critical", 0)
  critical > max_critical
  msg := sprintf("Image %v has %v critical CVEs, exceeding maximum allowed (%v)", [c.image, critical, max_critical])
}

violation contains {"msg": msg} if {
  some c in containers
  not exempt(c.image)
  high := object.get(scan_entry(c.image), "high", 0)
  high > max_high
  msg := sprintf("Image %v has %v high severity CVEs, exceeding maximum allowed (%v)", [c.image, high, max_high])
}
```

Schema: `maxCriticalCVEs` and `maxHighCVEs` integers ≥ 0; `allowedImages` array of strings;
`vulnerabilityData` object with `additionalProperties` of `{critical, high, medium, low}`
integers ≥ 0.

`codecoveragesimple`:

```rego
package codecoveragesimple

# Deployment and Rollout both carry the annotation on the object's own metadata.
commit_sha := object.get(object.get(input.review.object.metadata, "annotations", {}), "commit-sha", "")

coverage_data := object.get(input.parameters, "coverageData", {})

minimum := object.get(input.parameters, "minimumCoverage", 80)

violation contains {"msg": "Missing required annotation: commit-sha"} if {
  commit_sha == ""
}

violation contains {"msg": msg} if {
  commit_sha != ""
  not coverage_data[commit_sha]
  msg := sprintf("No coverage data found for commit %v", [commit_sha])
}

violation contains {"msg": msg} if {
  coverage := coverage_data[commit_sha]
  coverage < minimum
  msg := sprintf("Code coverage %v%% is below required minimum of %v%% for commit %v", [coverage, minimum, commit_sha])
}
```

Schema: `minimumCoverage` number 0–100; `coverageData` object with `additionalProperties`
numbers. CRD schemas cannot constrain map keys, so the key format is a check-layout rule (D9).

`falcorootprevention` (no parameters; schema `type: object`):

```rego
package falcorootprevention

pod_spec := input.review.object.spec if input.review.kind.kind == "Pod"

pod_spec := input.review.object.spec.template.spec if input.review.kind.kind != "Pod"

containers contains c if {
  some field in ["containers", "initContainers", "ephemeralContainers"]
  some c in object.get(pod_spec, field, [])
}

pod_uid := object.get(object.get(pod_spec, "securityContext", {}), "runAsUser", -1)

# The container's runAsUser wins over the pod's; unset in both places counts as root (-1).
effective_uid(c) := object.get(object.get(c, "securityContext", {}), "runAsUser", pod_uid)

violation contains {"msg": msg} if {
  some c in containers
  uid := effective_uid(c)
  uid <= 0
  msg := sprintf("Container %v is configured to run as root (UID: %v). Falco security policy violation.", [c.name, uid])
}

violation contains {"msg": msg} if {
  some c in containers
  object.get(object.get(c, "securityContext", {}), "privileged", false) == true
  msg := sprintf("Container %v is running in privileged mode. Falco security policy violation.", [c.name])
}
```

`k8srequireargorollout` (no parameters):

```rego
package k8srequireargorollout

fix := "To keep the Deployment, set replicas: 0 and reference it from a Rollout via spec.workloadRef."

rollout_rule := "production workloads must use an Argo Rollout (apiVersion: argoproj.io/v1alpha1, kind: Rollout) with a canary or blueGreen strategy."

# 1. No running Deployment in production. replicas: 0 stays allowed so a Rollout
#    can adopt its pod template with spec.workloadRef.
violation contains {"msg": msg} if {
  input.review.kind.kind == "Deployment"
  object.get(input.review.object.spec, "replicas", 1) != 0
  msg := sprintf("Deployment %v/%v is not allowed: %v %v", [input.review.object.metadata.namespace, input.review.object.metadata.name, rollout_rule, fix])
}

# 2. The scale subresource must not bring such a Deployment back to life.
violation contains {"msg": msg} if {
  input.review.kind.kind == "Scale"
  input.review.resource.resource == "deployments"
  replicas := object.get(input.review.object.spec, "replicas", 0)
  replicas != 0
  msg := sprintf("Deployment %v/%v cannot be scaled to %v replicas in production: scale the Argo Rollout that references it via spec.workloadRef instead.", [input.review.namespace, input.review.name, replicas])
}

# 3. A Rollout must use a progressive strategy.
violation contains {"msg": msg} if {
  input.review.kind.kind == "Rollout"
  strategy := object.get(input.review.object.spec, "strategy", {})
  not strategy.canary
  not strategy.blueGreen
  msg := sprintf("Rollout %v/%v must define spec.strategy.canary or spec.strategy.blueGreen.", [input.review.object.metadata.namespace, input.review.object.metadata.name])
}

# 4. A ReplicaSet must belong to a Rollout or a Deployment, so a bare ReplicaSet
#    cannot stand in for a Deployment.
violation contains {"msg": msg} if {
  input.review.kind.kind == "ReplicaSet"
  not controlled_by({"argoproj.io/v1alpha1/Rollout", "apps/v1/Deployment"})
  msg := sprintf("ReplicaSet %v/%v is not allowed: %v Only ReplicaSets owned by a Rollout or a Deployment are admitted.", [input.review.object.metadata.namespace, input.review.object.metadata.name, rollout_rule])
}

# 5. A Pod must have been created by a controller: a ReplicaSet, or one of the kinds this rule
#    leaves alone (StatefulSet, DaemonSet, Job).
violation contains {"msg": msg} if {
  input.review.kind.kind == "Pod"
  not controlled_by({"apps/v1/ReplicaSet", "apps/v1/StatefulSet", "apps/v1/DaemonSet", "batch/v1/Job"})
  msg := sprintf("Pod %v/%v is not allowed: %v Only Pods created by a controller are admitted.", [input.review.object.metadata.namespace, input.review.object.metadata.name, rollout_rule])
}

# Only the controller reference counts, matched by group, version and kind.
controlled_by(controllers) if {
  some ref in object.get(input.review.object.metadata, "ownerReferences", [])
  object.get(ref, "controller", false) == true
  sprintf("%v/%v", [ref.apiVersion, ref.kind]) in controllers
}
```

`protectedcelllabels` (schema: `protectedPrefixes` array of strings):

```rego
package protectedcelllabels

# OpenChoreo merges spec.environmentConfigs.namespaceLabels over its own labels when it
# renders the cell namespace, so a binding could otherwise replace openchoreo.dev/environment
# and move its cell out of the guardrails' scope, request admission.gatekeeper.sh/ignore, or
# set a platform label under oss-platform.dev/.
namespace_labels := object.get(input.review.object, ["spec", "environmentConfigs", "namespaceLabels"], {})

violation contains {"msg": msg} if {
  some key, _ in namespace_labels
  some prefix in object.get(input.parameters, "protectedPrefixes", [])
  startswith(key, prefix)
  msg := sprintf("ProjectReleaseBinding %v/%v must not set the namespace label %v: labels under %v are reserved for the platform and decide where the guardrails apply. Remove it from spec.environmentConfigs.namespaceLabels.", [input.review.object.metadata.namespace, input.review.object.metadata.name, key, prefix])
}
```

`k8srequiredlabels` (schema: `labels` array of strings):

```rego
package k8srequiredlabels

violation contains {"msg": msg, "details": {"missing_labels": missing}} if {
  provided := {label | some label, _ in object.get(input.review.object.metadata, "labels", {})}
  required := {label | some label in input.parameters.labels}
  missing := required - provided
  count(missing) > 0
  msg := sprintf("you must provide labels: %v", [missing])
}
```

### D7. Constraints and lab data

All constraints set `enforcementAction: deny` and carry the labels
`app.kubernetes.io/part-of: oss-platform` and `app.kubernetes.io/component: policy-guardrails`
(templates too; used for pruning, D9).

| Constraint | `match.kinds` | Scope | Parameters |
|---|---|---|---|
| `enforce-vulnerability-scanning` | apps/Deployment, argoproj.io/Rollout | staging, production | `maxCriticalCVEs: 0`, `maxHighCVEs: 3`, `allowedImages: [registry.k8s.io/pause]`, `vulnerabilityData` (below) |
| `enforce-code-coverage-simple` | apps/Deployment, argoproj.io/Rollout | staging, production | `minimumCoverage: 80`, `coverageData` (below) |
| `enforce-falco-root-prevention` | ""/Pod, apps/Deployment, argoproj.io/Rollout | staging, production | none |
| `production-requires-argo-rollouts` | apps/Deployment, argoproj.io/Rollout, autoscaling/Scale, apps/ReplicaSet, ""/Pod | production | none |
| `protect-cell-environment-labels` | openchoreo.dev/ProjectReleaseBinding | every namespace (bindings live in control-plane namespaces) | `protectedPrefixes: ["openchoreo.dev/", "admission.gatekeeper.sh/", "oss-platform.dev/"]` |
| `ns-must-have-gk` | ""/Namespace, `namespaces: ["gk-demo-*"]` | n/a | `labels: ["admission"]` |

`allowedImages` holds one entry, `registry.k8s.io/pause`, an image with no application code,
so the exemption path stays tested; it is not a registry-wide exception.

Lab data, marked in the file as illustrative fixture values, not scan results (flow style here
for brevity; the files use block style). Every key that can be mistaken for something other
than a string is quoted, and every `coverageData` key is quoted:

```yaml
vulnerabilityData:
  nginxinc/nginx-unprivileged: {critical: 0, high: 0}   # compliant base image of the examples
  nginx: {critical: 0, high: 1}
  httpd: {critical: 2, high: 4}                          # the "vulnerable image" demo
  ubuntu: {critical: 3, high: 8}
  registry.test:5000/guardrails/fixture: {critical: 0, high: 0}            # repository key: every tag
  "registry.test:5000/guardrails/fixture:9.9.9": {critical: 1, high: 0}    # exact key wins
  "registry.test:5000/guardrails/pinned:3f9c2e1": {critical: 0, high: 0}   # exact key only
coverageData:
  "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678": 85   # passes
  "b2c3d4e5f60718293a4b5c6d7e8f9012345678a1": 72   # below the minimum
  "c3d4e5f60718293a4b5c6d7e8f9012345678a1b2": 80   # exactly the minimum
```

Application entries (for example `ghcr.io/u-ways/<app>:<tag>` and its release commits) are added
by the changes that deploy those applications (`add-progressive-delivery`, `add-capstone-demo`).

### D8. Examples, fixtures and suites

- **Fixtures.** `policies/_fixtures/namespaces.yaml` holds five Namespaces:
  `dp-default-demo-development-0a1b2c3d`, `dp-default-demo-staging-5e6f7a8b`,
  `dp-default-demo-production-1a2b3c4d` (labelled `openchoreo.dev/environment` with their
  environment), `openchoreo-data-plane` (no label) and `default` (labelled
  `openchoreo.dev/control-plane: "true"`, where ProjectReleaseBindings live).
- **Compliant base.** Every workload example starts from one compliant workload: image
  `nginxinc/nginx-unprivileged:1.27-alpine`, annotation `commit-sha:
  a1b2c3d4e5f60718293a4b5c6d7e8f9012345678`, pod `securityContext` `{runAsNonRoot: true,
  runAsUser: 101}`, container `allowPrivilegeEscalation: false`; Rollouts add a canary strategy
  (`setWeight: 25`, `pause: {}`) and production uses Rollouts. A denied example changes exactly
  one thing. Bare Pod examples of the root policy live in staging, where the Rollout rule does
  not apply. Every namespaced example sets `metadata.namespace` to a fixture namespace.
- **Example sets** (file name = case name):
  - `vulnerability-scan`: `allowed-deployment`, `allowed-rollout`, `allowed-digest-and-port`,
    `allowed-exact-reference-key`, `allowed-registry-exception`, `allowed-unpoliced-namespace`,
    `allowed-rollout-workload-ref`, `denied-deployment-vulnerable`, `denied-rollout-vulnerable`,
    `denied-deployment-unscanned`, `denied-rollout-unscanned`, `denied-init-container`,
    `denied-parked-deployment-vulnerable` (production, `replicas: 0`, `httpd:2.4`: the
    workloadRef target is still scanned), `denied-exact-reference-overrides-repository`
    (`registry.test:5000/guardrails/fixture:9.9.9`), `denied-registry-not-exempt`
    (`registry.k8s.io/e2e-test-images/agnhost:2.53`).
  - `code-coverage`: `allowed-deployment`, `allowed-rollout`, `allowed-boundary`,
    `allowed-unpoliced-namespace`, `denied-deployment-low-coverage`,
    `denied-rollout-low-coverage`, `denied-deployment-missing-sha`, `denied-rollout-missing-sha`,
    `denied-deployment-unknown-sha`, `denied-rollout-unknown-sha`.
  - `root-prevention`: `allowed-deployment`, `allowed-rollout`, `allowed-pod`,
    `allowed-container-overrides-pod`, `allowed-unpoliced-namespace`,
    `denied-deployment-unset-uid`, `denied-rollout-root`, `denied-pod-root`,
    `denied-pod-privileged`, `denied-container-overrides-to-root`, `denied-init-container-root`,
    `denied-rollout-privileged`; and under `examples/reviews/`:
    `denied-ephemeral-container-root` (a `pods/ephemeralcontainers` UPDATE, as `kubectl debug`
    sends; the API server forbids ephemeral containers on Pod creation, so only gator can test
    this case).
  - `require-rollout`: `allowed-deployment-replicas-zero`, `allowed-deployment-staging`,
    `allowed-deployment-system`, `allowed-rollout-canary`, `allowed-rollout-blue-green`,
    `allowed-rollout-workload-ref`, `allowed-replicaset-owned-by-rollout`,
    `allowed-pod-owned-by-replicaset`, `denied-deployment-in-production`,
    `denied-rollout-no-strategy`, `denied-replicaset-in-production`,
    `denied-bare-pod-in-production`, `denied-replicaset-non-controller-owner`,
    `denied-replicaset-owner-of-another-group` (a `Deployment` of `example.test/v1`),
    `denied-pod-non-controller-owner`, `denied-pod-owned-by-configmap`; and under
    `examples/reviews/`: `denied-scale-deployment`, `allowed-scale-to-zero`,
    `allowed-scale-rollout`.
  - `cell-labels`: `allowed-no-namespace-labels`, `allowed-free-form-label`
    (`cost-centre: payments`), `denied-environment-label-override`
    (`openchoreo.dev/environment: none`), `denied-other-openchoreo-label`
    (`openchoreo.dev/project: other`), `denied-ignore-label`
    (`admission.gatekeeper.sh/ignore: "yes"`), `denied-platform-label`
    (`oss-platform.dev/verify: policy-guardrails`); all in `default`, named `guardrails-example`
    (a name no real binding uses), owner project `smoke`, environment `staging`.
  - The deletion guard: every policy folder has `examples/reviews/allowed-update-while-deleting`,
    an UPDATE that removes the last finalizer of an object that breaks the policy and has
    `metadata.deletionTimestamp` set (for `required-labels`, an unlabelled `gk-demo-unlabelled`
    Namespace, a cluster-scoped review that needs no inventory). The API server ignores a client's `deletionTimestamp` on
    create, so only gator can run these cases.
  - `required-labels`: `allowed-labelled`, `allowed-out-of-scope`, `denied-unlabelled`
    (cluster-scoped Namespaces, no inventory needed).
- **`examples/reviews/`** holds `AdmissionReview` requests. They are run by `gator verify`
  only: the cross-policy loop and the live replay skip them, because `gator test` does not
  unwrap them and `kubectl` cannot submit them.
- **Suites.** One `Suite` per folder with one test named after the constraint; `template:
  template.yaml`, `constraint: constraint.yaml`. Allowed cases assert `violations: no`. Denied
  cases assert an exact count and a `message` regex (the course message, anchored where
  practical). Every namespaced case lists `inventory: [../_fixtures/namespaces.yaml]`.
- **Named live checks.** D9 maps the capstone check ids to examples:

  | Check id | Example replayed |
  |---|---|
  | `deny-vulnerable-image-deployment` | `vulnerability-scan/denied-deployment-vulnerable` |
  | `deny-vulnerable-image-rollout` | `vulnerability-scan/denied-rollout-vulnerable` |
  | `deny-missing-commit-sha-deployment` | `code-coverage/denied-deployment-missing-sha` |
  | `deny-missing-commit-sha-rollout` | `code-coverage/denied-rollout-missing-sha` |
  | `deny-unknown-commit-sha` | `code-coverage/denied-deployment-unknown-sha` |
  | `deny-root-container-deployment` | `root-prevention/denied-deployment-unset-uid` |
  | `deny-root-container-rollout` | `root-prevention/denied-rollout-root` |
  | `deny-root-pod` | `root-prevention/denied-pod-root` |
  | `deny-plain-deployment-in-production` | `require-rollout/denied-deployment-in-production` |
  | `deny-rollout-without-strategy` | `require-rollout/denied-rollout-no-strategy` |
  | `deny-replicaset-in-production` | `require-rollout/denied-replicaset-in-production` |
  | `deny-bare-pod-in-production` | `require-rollout/denied-bare-pod-in-production` |
  | `deny-cell-label-override` | `cell-labels/denied-environment-label-override` |
  | `allow-replicas-zero-in-production` | `require-rollout/allowed-deployment-replicas-zero` |
  | `allow-deployment-outside-production` | `require-rollout/allowed-deployment-staging` |

### D9. Layout, recipes and scripts

```text
platform/gatekeeper/
  values.yaml                 Helm values (D10)
  config.yaml                 Gatekeeper Config: system-namespace exclusions (D3)
policies/
  README.md                   catalogue, deviations, lab data, workload contract, data supply, known gaps
  _fixtures/namespaces.yaml   gator inventory: dp-* namespaces per environment, one system namespace, default
  <policy>/                   vulnerability-scan, code-coverage, root-prevention, require-rollout,
                              cell-labels, required-labels
    template.yaml
    constraint.yaml
    suite.yaml
    examples/allowed-*.yaml
    examples/denied-*.yaml
    examples/reviews/*.yaml   optional: AdmissionReview requests, gator verify only
scripts/policies/
  install-gatekeeper.sh       recipe entry points (AGENTS.md: scripts/<capability>/<recipe>.sh)
  apply-policies.sh
  check-policies.sh
  verify-policies.sh
  list-violations.sh
  lib.sh                      policy discovery, fixture lookups, namespace mapping, waits, denial parsing
  check-layout.sh             structural rules (below)
tests/policies/
  install-gatekeeper.bats  apply-policies.bats  check-policies.bats
  verify-policies.bats  list-violations.bats  check-layout.bats  lib.bats
tests/fixtures/policies/constraints.json   recorded constraint JSON for list-violations
docs/policy-guardrails.md     operating guide with a "Verified on" section
docs/adr/NNN-scope-guardrails-by-environment-label.md
docs/adr/NNN-write-policies-in-rego-v1.md
```

The recipes live in `just/policy-guardrails.just`, imported by the root `justfile`, as
bootstrap's contract for later changes defines: the four live recipes in
`[group('server')]` with `[positional-arguments]`, a `*args` parameter and the body
`@scripts/on-server.sh {{ recipe_name() }} "$@"`, so flags such as `--require-rollouts` travel
to the server; `check-policies` in `[group('check')]` with the body
`scripts/policies/check-policies.sh`, added to `check`'s dependencies. Entry scripts live at
`scripts/policies/<recipe>.sh`, as the repository's `AGENTS.md` and the earlier layers
(`scripts/foundation/`, `scripts/openchoreo/`) do, and their tests at
`tests/policies/<recipe>.bats`, mirroring them as bootstrap's script-test rule asks; `check-tests`
runs every bats file recursively. Scripts use `set -euo pipefail`, are shellcheck-clean and use
`scripts/lib/` for the cluster guard, versions and PASS/FAIL rows. YAML is block style and
yamllint-clean. Every apply of a repository file, other than the dry-run replays, uses
`--server-side --field-manager=policy-guardrails`.

| Recipe | Group | Script | Behaviour |
|---|---|---|---|
| `check-policies` | check | `scripts/policies/check-policies.sh` | Offline. Pins check (the keys of D1 present and well formed), tool check (`gator --version` reports `v${GATEKEEPER_VERSION#v}`; `yq` v4 and `jq` present), layout rules (`check-layout.sh`), `gator verify policies/...`, cross-policy check over top-level examples only (`gator test -f <every template and constraint> -f policies/_fixtures/namespaces.yaml -f <example> -o json </dev/null`, read with `jq '[(. // [])[].constraint.metadata.name] \| unique'`), README catalogue check; a render check: the chart rendered with the values file and the D1 image values runs every image by the pinned `tag@digest` and no mutating webhook. |
| `install-gatekeeper` | server | `scripts/policies/install-gatekeeper.sh [--force-upgrade]` | Steps below. |
| `apply-policies` | server | `scripts/policies/apply-policies.sh` | Steps below. Prints a table. |
| `verify-policies` | server | `scripts/policies/verify-policies.sh [--require-rollouts]` | Live checks, PASS/FAIL/SKIP rows through `scripts/lib/report.sh`, exit 1 on any FAIL (below). |
| `list-violations` | server | `scripts/policies/list-violations.sh` | Per constraint: enforcement action, `totalViolations`, last audit time, then each violation as `kind namespace/name: message`. |

`install-gatekeeper.sh` steps:

1. `load_versions`; fetch the chart archive into the cache when missing and verify it with
   `sha256sum -c`; on a mismatch delete the file and die, before any cluster call.
2. `require_cluster`.
3. Skip Helm only when `--force-upgrade` is absent **and** `helm get metadata gatekeeper -n
   gatekeeper-system -o json` reports `status: deployed` and the pinned chart `version` (Helm 4's
   `helm status -o json` no longer carries the chart) **and** `helm get values -o json` equals the
   expected values (values file plus
   the image values of D1). A release left `failed` is always upgraded. A release whose latest
   revision is `pending-*` is recovered first, because Helm 4.3 refuses to upgrade it ("another
   operation (install/upgrade/rollback) is in progress", checked on the server): the server lock
   rules out a live operation, so the script rolls back to the last deployed revision, or, when
   no revision was ever deployed (`pending-install`), uninstalls the release; the CRDs, and with
   them the templates and constraints, stay (the chart ships them in `crds/`).
4. Otherwise run the D1 `helm upgrade --install`; then `kubectl rollout status` on both
   deployments (300 s).
5. Wait up to 120 s until the EndpointSlices of Service `gatekeeper-webhook-service` list two
   ready endpoints, so the next layer's objects are evaluated rather than let through by the
   open failure policy.
6. `kubectl label namespace gatekeeper-system admission.gatekeeper.sh/ignore=no-self-managing
   --overwrite` on every run, so a first install that failed after creating the namespace, and
   every later upgrade, ends labelled (allowed because the chart passes
   `--exempt-namespace=gatekeeper-system`).
7. Server-side apply `platform/gatekeeper/config.yaml`.
8. Assert with `kubectl get validatingwebhookconfiguration
   gatekeeper-validating-webhook-configuration -o jsonpath='{.webhooks[*].failurePolicy}'`
   (and `timeoutSeconds`) that both webhooks are `Ignore` with 3 s, and that no Gatekeeper
   MutatingWebhookConfiguration exists.

`apply-policies.sh` steps:

1. Phase 1: server-side apply every `policies/*/template.yaml`. For each template, wait up to
   90 s until `status.created == true` **and** `status.byPod` has an entry for every running
   controller-manager pod (`gatekeeper.sh/operation=webhook`, recorded in S1) with
   `observedGeneration` equal to `metadata.generation` and no `errors`. Fail fast, printing
   `status.byPod[].errors`, as soon as an entry at the current generation has errors; an entry of
   an older generation that still holds the error of a template since fixed only means "not
   loaded yet". Then `kubectl wait
   --for=condition=Established crd/<template>.constraints.gatekeeper.sh --timeout=60s`.
   `created` alone is not enough: Gatekeeper sets it once any one pod (possibly the audit pod)
   has reported, and a webhook replica that has not loaded the template rejects its constraint.
2. Phase 2: server-side apply every `constraint.yaml`. When the apply fails with a message that
   the template was not found, or with HTTP 422 from the Gatekeeper webhook, retry up to five
   times with backoff (2, 4, 8, 16 s); any other error fails at once, naming the constraint.
   Then wait up to 120 s until `status.byPod` has one entry per running Gatekeeper pod
   (controller-manager and audit) and all are `enforced: true`.
3. The applies use `--server-side --field-manager=policy-guardrails` and never
   `--force-conflicts`. Keys in the data maps that another field manager owns (for example
   `capstone-golden-path`, D11) are kept; a key this manager owned and git no longer has is
   removed; a key both managers set to different values fails the run with the conflict, which
   names the field and the other manager.
4. Prune: delete templates with the component label that no longer exist in the repository.

`check-layout.sh <policies-dir>` enforces, and names the offending file on failure:

1. Folder contents (spec "One folder per policy"); `_fixtures/` is the only other folder;
   `examples/reviews/` is the only folder allowed inside `examples/`.
2. Template: `templates.gatekeeper.sh/v1`; one target with one `code[]` entry, `engine: Rego`,
   `source.version: "v1"`; no `targets[].rego`; `metadata.name` equals the lower-cased kind.
3. Constraint: kind equals the template's kind; name unique across folders; `deny`.
4. Kinds: the CVE, coverage, root and Rollout constraints list apps/Deployment and
   argoproj.io/Rollout; the root constraint also lists ""/Pod; the Rollout constraint also
   lists autoscaling/Scale, apps/ReplicaSet and ""/Pod.
5. Selectors: the CVE, coverage and root constraints have identical `namespaceSelector`s on
   `openchoreo.dev/environment` with `[staging, production]`; the Rollout constraint has
   `[production]`; `protect-cell-environment-labels` has no selector and matches only
   `openchoreo.dev/ProjectReleaseBinding`.
6. Suites: each example referenced exactly once; case name equals file name; allowed cases
   assert only `violations: no`; denied cases have at least one assertion with a non-empty
   `message`; namespaced cases list `../_fixtures/namespaces.yaml`.
7. Examples: every namespaced object sets `metadata.namespace` to a fixture namespace; an
   `AdmissionReview` sets `request.namespace` and `request.object.metadata.namespace` to the
   same fixture namespace.
8. `policies/README.md` mentions every constraint name.
9. Data keys: no `vulnerabilityData` key contains `@`; every `coverageData` key matches
   `^[0-9a-f]{7,40}$` and is quoted in the file.

`verify-policies.sh [--require-rollouts]` steps (check ids in backticks):

1. Cluster guard; record the start time. `gatekeeper-ready`: two webhook pods and one audit
   pod Ready. `policies-enforced`: every constraint enforced by every pod at its generation (the
   apply wait in check-only mode).
2. `webhooks-fail-open`: both validating webhooks `Ignore` with 3 s; no mutating webhook.
3. Sweep leftovers: delete, by name, those of the five test namespaces (step 5) that carry
   `oss-platform.dev/verify=policy-guardrails`, and log each one. Any other namespace with the
   label is logged and kept: the label finds the namespaces and the name list decides, so a label
   copied onto a real namespace (a cell, say) can never get it deleted.
4. `scope-env-labels`, `scope-cells-labelled` (D3), and `scope-ignore-label`: no namespace other
   than `gatekeeper-system` carries `admission.gatekeeper.sh/ignore`.
5. Create `guardrails-test-development`, `guardrails-test-staging`,
   `guardrails-test-production` (labelled `openchoreo.dev/environment` accordingly),
   `guardrails-test-unpoliced` and `oss-platform-guardrails-test` (labelled
   `openchoreo.dev/environment=production`; covered by the `Config` entry `oss-platform-*`),
   all labelled `oss-platform.dev/verify=policy-guardrails`; a `trap` on EXIT, INT and TERM
   deletes them, by name as in step 3.
6. `demo-required-labels`: server dry-run create of `gk-demo-unlabelled` (denied) and
   `gk-demo-labelled` (admitted). `schema-rejects-bad-parameter`: a server dry run of a copy of
   `enforce-vulnerability-scanning` with `maxHighCVEs: "three"` is rejected by the API server.
7. Replay every top-level example (not `examples/reviews/`): rewrite `metadata.namespace` from
   the fixture's labels (development, staging and production to their test namespace, the
   control-plane fixture to `default`, unlabelled to `guardrails-test-unpoliced`) with `yq`, then
   `kubectl create --dry-run=server -f -`: always a new object, because `kubectl apply` sends no
   request at all when a matching object already exists (seen live: a relabelled binding hid the
   denial of `cell-labels/denied-environment-label-override`), and admission runs before the
   existence check. Allowed: exit 0. Denied: non-zero, the output contains
   `[<own constraint>]` and no other constraint tag. One `example:<folder>/<file>` row per
   example, plus the named rows of D8; a passing named `deny-…` row is followed by Gatekeeper's
   denial lines, indented, each tagged `[<constraint>]`, as the capstone evidence. Examples of kind Rollout are `SKIP` when
   `crd/rollouts.argoproj.io` is absent, or `FAIL` with `--require-rollouts`.
8. `deny-scale-parked-deployment`: create the compliant `replicas: 0` Deployment for real in
   `guardrails-test-production`, then `kubectl scale --replicas=3 --dry-run=server` must be
   denied by `production-requires-argo-rollouts`.
9. `denial-event`: within 30 s of the replay, an Event with reason `FailedAdmission` in
   `guardrails-test-staging` names `enforce-falco-root-prevention` (from
   `root-prevention/denied-deployment-unset-uid`). `denial-logged`: the controller-manager logs
   since the start time hold a `denied admission` line naming that constraint.
10. `scope-system-namespace`: if `openchoreo-data-plane` exists, a server dry run of a
    privileged, unscanned, plain Deployment there is admitted. `scope-config-safety-net`: the
    same object is admitted in `oss-platform-guardrails-test`, whose production label would
    otherwise police it.
11. Delete the test namespaces, by name as in step 3, and wait (120 s).
12. `audit-clean`: wait up to 180 s until every constraint's `status.auditTimestamp` is after the
    start time; every `totalViolations` must be 0, otherwise the row names each constraint with
    its total and lists the reported violations as detail. A constraint list that cannot be read
    within the wait, or that is empty, fails: no audit seen is no proof.
13. Print the report. With `VERIFY_ROWS` set, `report.sh` also writes the rows for `just verify`.

Unit tests (`bats`, stubbed `helm`, `kubectl`, `gator` and `ssh` first on `PATH`):

| Test file | Proves |
|---|---|
| `policies/install-gatekeeper.bats` | exact helm arguments (local archive, `tag@digest` values); a checksum mismatch stops before any kubectl call; skip only when the release is `deployed` with the same chart and values; `failed` and `--force-upgrade` upgrade; a fake Helm that refuses to upgrade a pending release, as Helm 4.3 does: `pending-upgrade` and `pending-rollback` are rolled back to the last deployed revision, `pending-install` is uninstalled and installed again, a failed recovery names the command that repairs it; the ignore label and the webhook assertions run on every path |
| `policies/apply-policies.bats` | a template error is printed and no constraint is applied; an error left on an older generation is waited out; phase 1 waits for every webhook pod at the current generation; a template-not-found error is retried and then succeeds; five failures name the constraint; `--server-side --field-manager=policy-guardrails` without `--force-conflicts`; pruning touches only labelled templates missing from the repository |
| `policies/check-policies.bats` | a wrong gator version prints the installer hint; the cross-policy loop skips `examples/reviews/` |
| `policies/check-layout.bats` | one broken tree per rule and sub-rule (task 3.2), each a copy of `policies/` with one thing broken, made in the test's temporary folder |
| `policies/lib.bats` | chart pull and checksum, image values, namespace mapping, denial-tag parsing, the D8 id mapping, the reuse of `add-openchoreo-core`'s `stray_environment_namespaces` (a non-`dp-*` namespace such as `falco-system` with a production label is reported; a verify-labelled one is not) |
| `policies/verify-policies.bats` | from recorded JSON: Rollout rows `SKIP` without the CRD and `FAIL` with `--require-rollouts`; the trap and the sweep delete the five test namespaces by name and keep any other labelled namespace; `scope-ignore-label`, `webhooks-fail-open` (a `Fail` webhook, a mutating webhook) and `scope-cells-labelled` (a relabelled cell, an unlabelled `dp-*` namespace, input it cannot evaluate) fail and name the cause; `audit-clean` fails on any `totalViolations`, on no constraint and on an unreadable list; a passing named denial prints its tagged lines; through bootstrap's delegation (fake `ssh`) the remote command ends with `just verify-policies --require-rollouts` |
| `policies/list-violations.bats` | recorded constraint JSON gives the expected lines |

### D10. Helm values (`platform/gatekeeper/values.yaml`)

```yaml
replicas: 2                        # two webhook pods; PDB minAvailable 1 (chart default)
auditInterval: 60
auditMatchKindOnly: true           # audit only the kinds our constraints match
constraintViolationsLimit: 20
validatingWebhookFailurePolicy: Ignore
validatingWebhookCheckIgnoreFailurePolicy: Ignore   # chart default is Fail; see "Fail-open"
validatingWebhookTimeoutSeconds: 3
disableMutation: true              # no mutation policies, so no mutating webhook
logDenies: true
emitAdmissionEvents: true          # alpha; denials, dry runs included, become events
admissionEventsInvolvedNamespace: true
enableDeleteOperations: false
postInstall:
  labelNamespace:
    enabled: true                  # labels gatekeeper-system with admission.gatekeeper.sh/ignore
  probeWebhook:
    enabled: true                  # curl image pinned by digest (D1)
```

Image references are passed by the script from the versions file (D1), never written here.
Footprint: three pods at 100m CPU and 512 MiB each (requests = limits for memory).

- **Fail-open.** The chart installs two validating webhooks: `validation.gatekeeper.sh` for
  every object and `check-ignore-label.gatekeeper.sh` for Namespace writes. With the chart's
  `Fail` on the second, a full Gatekeeper outage on our single node (reboot, image pull,
  eviction) would block every namespace write in the cluster: OpenChoreo could not create or
  patch cells, the teams controller could not create namespaces, later layers'
  `helm --create-namespace` would fail, and `verify-policies` could not create its namespaces.
  So both are `Ignore`. During an outage everything is admitted; the audit (every 60 s) reports
  what slipped through once Gatekeeper is back, and `verify-policies` proves enforcement.
- **Accepted risk.** While the webhook is down, someone allowed to edit a namespace could add
  `admission.gatekeeper.sh/ignore` and take it out of the admission webhook's view. The audit
  still evaluates such a namespace, and `scope-ignore-label` names it. A tenant cannot leave a
  standing request for the label that lands at the next outage on its own: a binding asking for
  it in `namespaceLabels` is denied when it is written (`protect-cell-environment-labels`, D3),
  which does not depend on a race at render time.

### D11. Data supply and the workload contract

- **Lab path.** The maps in D7 are the record. To onboard an app, a pull request adds the
  scan entry and the coverage entry; `just check-policies` validates the files and `just
  apply-policies` publishes them. Keys:
  - CVE data: either the exact reference without a digest (`ghcr.io/u-ways/<app>:<tag>`), which
    judges that one release, or the repository (`ghcr.io/u-ways/<app>`), which applies to every
    tag without an exact entry. Never a digest (check-layout rule 9).
  - Coverage data: exactly the workload's `commit-sha` value, 7 to 40 lower-case hex
    characters, quoted. Applications should use the full 40-character SHA;
    `add-progressive-delivery`'s probe uses its 40-character content tag and the capstone app its
    40-character commit tag; `rollout-service` copies a 40-hex image tag into `commit-sha`.
- **Entries recorded live (documented exception).** `add-capstone-demo`'s `record-policy-data`
  server-side applies single keys with the field manager `capstone-golden-path`, because an
  unattended run cannot merge its own pull request. `apply-policies` keeps those keys (D9) and
  the README says so; reviewed entries still belong in git, and a re-created cluster loses the
  live-only ones until the golden path records them again.
- **Real-world path** (documented, not built). CI already produces an SBOM (syft), a
  vulnerability report (grype) and coverage. It would sign them as attestations bound to the
  image digest (cosign keyless with the GitHub OIDC token) and push them next to the image in
  GHCR. Admission would verify the signature and read the predicates through Gatekeeper's
  external data interface (for example the CNCF Ratify project), keyed by digest rather than by
  name. The commit would come from the image's provenance or its
  `org.opencontainers.image.revision` label instead of a free-form annotation. Thresholds stay
  in constraint parameters, deny-by-default stays, and exceptions become time-boxed entries.
- **Workload contract** (for `add-openchoreo-core`, `add-progressive-delivery`,
  `add-team-tenancy` and the template's `add-platform-integration`). Anything rendered into a
  staging or production cell:
  - carries `metadata.annotations.commit-sha` (7 to 40 lower-case hex, full SHA recommended) on
    the Deployment and on the Rollout, with an entry under the same key in `coverageData` at 80
    or more;
  - uses images whose exact reference or repository has scan data within the limits, or whose
    repository is listed in `allowedImages`;
  - sets a non-zero `runAsUser` on the pod or on every container, and no `privileged` (that is all
    the root check judges: `allowPrivilegeEscalation`, added capabilities, host namespaces and
    `hostPath` are outside it, so the platform's types set `allowPrivilegeEscalation: false` and
    drop all capabilities on their own, and Pod Security Admission `restricted` on the cells is
    the control that would enforce them);
  - in production, is a Rollout with `canary` or `blueGreen`, or a Deployment at `replicas: 0`
    referenced by such a Rollout through `workloadRef`, with ReplicaSets and Pods created only
    by those controllers (their `controller: true` owner reference);
  - lives in a cell whose namespace keeps the `openchoreo.dev/environment` label: no binding
    sets `openchoreo.dev/`, `admission.gatekeeper.sh/` or `oss-platform.dev/` keys in
    `namespaceLabels`, and every project type merges `${metadata.labels}` into the cell
    namespace.

### D12. Documentation and decision records

- `policies/README.md`: catalogue (D5 table, scope, messages), deviations, lab data and key
  rules, workload contract, data supply (both paths and the live-entry exception), known gaps
  (D4 and the fail-open window), how to add a policy.
- `docs/policy-guardrails.md`: operating guide (recipes and their flags, reading denials from
  OpenChoreo status, events and `list-violations`, introducing a policy with
  `enforcementAction: warn` first and switching to `deny` once the audit is clean, rollback) and
  a "Verified on" section that the spike and live tasks fill in. A skeleton with that section is
  created in task 1.3, before any task records into it.
- `docs/adr/NNN-scope-guardrails-by-environment-label.md` (next free number): D3, including the
  label protection, the live checks and the S3 fallback.
- `docs/adr/NNN-write-policies-in-rego-v1.md` (the number after it): D2, and the S2 fallback if
  it is taken.
- `docs/capstone.md`: the Proof cells of the Gatekeeper rows (`GRD-1` to `GRD-3`, `M8-3` to
  `M8-5`, `GAP-1`, `GAP-5`, `RUB-T2`) point to the policy folders and to `just verify-policies`
  check ids.
- `docs/masterplan.drawio`: the Gatekeeper cells say staging and production get CVE, coverage
  and non-root checks, production must be a Rollout, and development is not policed (task 6.3).

### D13. Contracts with other changes

| Change | Contract |
|---|---|
| `bootstrap-repository` | Recipes and scripts follow D2/D3/D16 there and `AGENTS.md` (`scripts/policies/<recipe>.sh`, `tests/policies/<name>.bats`); `gator` joins `TOOLS_CHECK`. |
| `add-platform-foundation` | C4: `kube-system` and `oss-platform-probe` carry no environment label and are in the `Config` list. C6: rows come from `report.sh`. |
| `add-openchoreo-core` | Cells carry `openchoreo.dev/environment`; the vendored default `ClusterProjectType` keeps `${metadata.labels}` in the merge. Its `namespaces` check uses `stray_environment_namespaces`, so namespaces labelled `oss-platform.dev/verify` are exempt from both layers' checks. |
| `add-team-tenancy` | `team-project` keeps `${metadata.labels}` in the merge; the controller's `namespaceLabels` keys stay outside the protected prefixes `openchoreo.dev/`, `admission.gatekeeper.sh/` and `oss-platform.dev/` (the team label comes from the typed `team` value); developers may write bindings, which is why the labels are protected. |
| `add-progressive-delivery` | Runs `just verify-policies --require-rollouts` once the Rollout CRD exists; registers the probe and Argo images under the D11 key rules; its ComponentType meets the workload contract. |
| `add-capstone-demo` | Check ids of D8/D9 (a superset of the 16 it registers) and the verify label `oss-platform.dev/verify=policy-guardrails`; CVE keys may be the exact reference (its form) or the repository, never a digest; coverage key equals the annotation; `apply-policies` keeps keys owned by `capstone-golden-path` (its spike S10, confirmed live in task 4.2); denials appear as `FailedAdmission` events in the workload namespace. |
| `add-runtime-security` | `falco-system` and `falco-test` carry no environment label; `falco-system` is also in the `Config` list. |

## Spikes (first tasks, on the server)

| Id | Question | Pass condition | Fallback |
|---|---|---|---|
| S1 | Does Helm 4.3 install chart 3.23.1 from the checked archive with digest-pinned images on k3s v1.36.6, with all hooks, and does a forced upgrade work? | Release deployed; 2 controller-manager and 1 audit pod Ready on the digest images; `gatekeeper-system` has the ignore label; both webhooks `Ignore`; `just install-gatekeeper --force-upgrade` creates one new revision, the pre-upgrade CRD hook succeeds and the pods come back Ready; pod labels for counting recorded | Disable `postInstall.probeWebhook` and drop the curl pins; if a hook still fails, render with `helm template` and apply server-side |
| S2 | Does the controller accept Rego v1 in `code[]` and the `additionalProperties` maps in the generated CRDs, and does server-side apply keep another manager's map keys? | All templates `created: true` without errors; constraints with D7 parameters accepted; a string `maxHighCVEs` rejected; a key applied with `--field-manager=guardrails-spike` survives a re-apply of the file by `policy-guardrails` | `x-kubernetes-preserve-unknown-fields: true` on the maps; legacy `rego:` with `import rego.v1`, which requires amending the "Rego v1 constraint templates" requirement, check-layout rule 2 and the Rego ADR before section 3. If foreign keys are dropped, state in D11 and in the "Field-managed policy data" requirement that `apply-policies` prunes them, and add a follow-up for `add-capstone-demo` to re-record after every apply (its S10 fallback) |
| S3 | Do staging and production cells carry `openchoreo.dev/environment`, nothing else does, and can a binding override it? | `kubectl get ns -L openchoreo.dev/environment` after one binding per environment shows only `dp-*` names; a scratch binding with `namespaceLabels: {openchoreo.dev/environment: none}` renders a cell without `staging` (the threat is real); a server dry run of the `cell-labels` examples in `default` against project `smoke` passes OpenChoreo's own admission | Hard-code `oss-platform.dev/environment: ${metadata.environmentName}` after the merge in the ClusterProjectType templates (`default`, owned by `add-openchoreo-core`; `team-project`, owned by `add-team-tenancy`), select on that label (selector blocks, fixtures and the ADR only) and add follow-up lines for both owners |
| S4 | Does `kubectl scale --dry-run=server` on a Deployment reach Gatekeeper as `Scale`? | Denied with the D6 message | Test with a real scale (denied, so no change). If Gatekeeper never sees it, remove the scale clause and its scenario from the spec delta, remove `deny-scale-parked-deployment` from D8/D9, and add a follow-up for `add-capstone-demo`'s registry |
| S5 | Do admission events appear in the workload namespace for a denied dry run? | A `FailedAdmission` event naming the constraint | Set `emitAdmissionEvents: false`; change the "Denials are visible" requirement to the controller log only, drop `denial-event`, and add a follow-up for `add-capstone-demo` to read denials from the controller-manager logs or OpenChoreo status |

## Risks / Trade-offs

- [OpenChoreo renames or drops the environment label in a later release] → Pinned to v1.3.3;
  `scope-cells-labelled` and `scope-env-labels` fail, and the S3 fallback is a selector change.
- [A binding or a project type removes the label from a cell] → Denied at admission by
  `protect-cell-environment-labels`; when admission was open or a project type left out
  `${metadata.labels}`, `scope-cells-labelled` names the cell.
- [Fail-open webhooks admit during an outage] → Audit every 60 s reports it; `verify-policies`
  and `just verify` prove enforcement; the install waits for webhook endpoints before the next
  layer; documented in `docs/policy-guardrails.md`.
- [The ignore label is added to a namespace during an outage] → Accepted (D10); the audit still
  evaluates the namespace and `scope-ignore-label` names it. A binding cannot request it
  (`protect-cell-environment-labels`, D3).
- [A namespace that merely carries the verify label] → `verify-policies` deletes only its own
  five namespaces, by name; any other labelled namespace is logged and kept.
- [Static data drifts from reality; a repository key approves every tag of an image] → Lab
  simplification stated in the README; exact-reference keys judge one release; real-world path
  keyed by digest.
- [Live-only data entries are lost on a fresh cluster] → Documented exception (D11); the golden
  path records them again.
- [Throwaway namespaces labelled like production could confuse OpenChoreo or another layer's
  check] → They have none of the release labels OpenChoreo tracks, live only during a run, carry
  the verify label that both scope checks exempt, and the next run sweeps them.
- [Existing non-compliant objects in staging or production when the policies arrive] →
  `audit-clean` fails and `list-violations` names them; fix them or move them before enabling.
- [Gatekeeper alpha features (admission events)] → S5 fallback.
- [Docker Hub pull limits] → Three images, pulled once per cluster, by digest.
- [gator semantics differ from the live webhook] → The live replay uses the same examples, so
  any difference shows up as a FAIL row.

## Migration Plan

1. Bring-up order: foundation → OpenChoreo core → `install-gatekeeper` → `apply-policies` →
   runtime security → observability → progressive delivery. Add both recipes to the bring-up
   recipe after OpenChoreo core; `install-gatekeeper` returns only once the webhook has ready
   endpoints.
2. `add-progressive-delivery` runs `just verify-policies --require-rollouts` once the Rollout CRD
   exists; `add-capstone-demo` registers the layer in `just verify`.
3. Rollback: set a constraint to `enforcementAction: warn` and re-apply (keeps audit), or delete
   its template (removes the CRD and constraint), or `helm uninstall gatekeeper -n
   gatekeeper-system` followed by `kubectl delete crd -l gatekeeper.sh/system=yes`.

## Open Questions

- Whether `development` should be policed in `warn` mode for early feedback. Deferrable: it is
  a selector and enforcement-action change that does not alter the requirements here.
