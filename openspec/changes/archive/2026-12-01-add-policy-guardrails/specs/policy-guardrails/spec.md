# Spec Delta: policy-guardrails

## Purpose

Admission-time guardrails for workloads that OpenChoreo deploys into its environments: vulnerable
images, untested commits, root containers and non-progressive production releases are rejected
before they reach the cluster, with a message that says what to fix, while the platform's own
system components stay out of scope and the scope itself cannot be switched off by the people it
polices.

## ADDED Requirements

### Requirement: Pinned Gatekeeper installation

The platform SHALL install OPA Gatekeeper v3.23.1 into the `gatekeeper-system` namespace with
`just install-gatekeeper`, from the upstream Helm chart archive whose sha256 is recorded in the
versions file, with every Gatekeeper image referenced as `tag@digest` from the versions file, two
webhook replicas and one audit pod. The recipe SHALL return only once the webhook Service has two
ready endpoints, and SHALL bring a release left `failed` or `pending-*` back to `deployed`.

#### Scenario: Fresh install

- **WHEN** `just install-gatekeeper` runs against a cluster without Gatekeeper
- **THEN** the Helm release `gatekeeper` at chart version 3.23.1 is deployed in `gatekeeper-system`
- **AND** two controller-manager pods and one audit pod are Ready and run
  `openpolicyagent/gatekeeper:v3.23.1@sha256:dfc6fc78753f5564303429c1c1fdfe611df17be224ab22c09ce9d2a73c468a8d`
- **AND** the EndpointSlices of Service `gatekeeper-webhook-service` list two ready endpoints

#### Scenario: Chart checksum mismatch

- **WHEN** the cached chart archive does not match `GATEKEEPER_CHART_SHA256`
- **THEN** `just install-gatekeeper` deletes the archive and exits non-zero before any cluster call

#### Scenario: Re-run is idempotent

- **WHEN** `just install-gatekeeper` runs a second time with no change to the values file or pins
- **THEN** it exits 0 and no new Helm revision is created

#### Scenario: Failed release is repaired

- **WHEN** the release is in the `failed` state with the same pins and values
- **THEN** `just install-gatekeeper` runs `helm upgrade` instead of skipping it

#### Scenario: Pending release is recovered

- **WHEN** the release's latest revision is `pending-upgrade` or `pending-rollback` after an interrupted run
- **THEN** `just install-gatekeeper` rolls the release back to its last deployed revision before it converges the release
- **AND** a release left `pending-install` with no deployed revision is uninstalled and installed again

#### Scenario: Forced upgrade

- **WHEN** `just install-gatekeeper --force-upgrade` runs on a deployed release
- **THEN** exactly one new Helm revision is created and all three Gatekeeper pods are Ready again

#### Scenario: Gatekeeper does not police itself

- **WHEN** an install or upgrade has finished, including one that follows an earlier failed install
- **THEN** the `gatekeeper-system` namespace carries the `admission.gatekeeper.sh/ignore` label

### Requirement: Fail-open admission webhooks

Every Gatekeeper validating webhook SHALL have `failurePolicy: Ignore` and `timeoutSeconds: 3`,
and no Gatekeeper mutating webhook SHALL be installed, so that a Gatekeeper outage never blocks
writes in the cluster. Because an outage could let someone add the ignore label to a namespace,
no namespace other than `gatekeeper-system` SHALL carry `admission.gatekeeper.sh/ignore`.

#### Scenario: Webhook configuration

- **WHEN** `just verify-policies` reads `gatekeeper-validating-webhook-configuration`
- **THEN** both `validation.gatekeeper.sh` and `check-ignore-label.gatekeeper.sh` report `failurePolicy: Ignore` and `timeoutSeconds: 3`
- **AND** no Gatekeeper MutatingWebhookConfiguration exists, otherwise `webhooks-fail-open` fails

#### Scenario: Namespace writes survive an outage

- **WHEN** both controller-manager pods are unavailable and a namespace is created
- **THEN** the namespace is created

#### Scenario: Stray ignore label is reported

- **WHEN** a namespace other than `gatekeeper-system` carries `admission.gatekeeper.sh/ignore`
- **THEN** `just verify-policies` fails `scope-ignore-label` and names the namespace

### Requirement: One folder per policy

Every policy SHALL live in its own folder under `policies/` that contains `template.yaml`,
`constraint.yaml`, a gator `suite.yaml` and an `examples/` folder with at least one
`allowed-*.yaml` and one `denied-*.yaml`; `examples/reviews/` MAY hold AdmissionReview cases.
Every example SHALL be referenced by exactly one suite case whose name equals the file name
without its extension.

#### Scenario: Missing file is reported

- **WHEN** a policy folder has no `suite.yaml` or no `denied-*.yaml` example
- **THEN** `just check-policies` exits non-zero and names the folder and the missing item

#### Scenario: Unreferenced example is reported

- **WHEN** an example file exists that no suite case references
- **THEN** `just check-policies` exits non-zero and names the file

#### Scenario: AdmissionReview namespace mismatch

- **WHEN** an AdmissionReview example's `request.namespace` differs from its `request.object.metadata.namespace` or is not a fixture namespace
- **THEN** `just check-policies` exits non-zero and names the file

### Requirement: Rego v1 constraint templates

Every ConstraintTemplate SHALL use `templates.gatekeeper.sh/v1` with a structural parameter
schema and exactly one policy source declared under `spec.targets[].code[]` with `engine: Rego`
and `source.version: "v1"`. The legacy `spec.targets[].rego` field MUST NOT be used.

#### Scenario: Legacy Rego field is rejected

- **WHEN** a template declares its policy in `spec.targets[].rego`
- **THEN** `just check-policies` exits non-zero and names the template

#### Scenario: Parameters are type-checked

- **WHEN** a `VulnerabilityScan` constraint sets `maxHighCVEs` to a string on the live cluster
- **THEN** the API server rejects the constraint because the parameter schema requires an integer

### Requirement: Scope by OpenChoreo environment

Workload policies SHALL select namespaces only through the label `openchoreo.dev/environment`:
the vulnerability, coverage and root policies match `staging` and `production`, and the Rollout
policy matches `production`. Namespaces without that label, including the OpenChoreo,
Gatekeeper, Argo Rollouts, Falco and monitoring namespaces, SHALL NOT be evaluated.

#### Scenario: Staging namespace is policed

- **WHEN** a Deployment running as root is submitted to a namespace labelled `openchoreo.dev/environment=staging`
- **THEN** it is denied by `enforce-falco-root-prevention`

#### Scenario: Development namespace is not policed

- **WHEN** the same Deployment is submitted to a namespace labelled `openchoreo.dev/environment=development`
- **THEN** it is admitted

#### Scenario: System namespace is not policed

- **WHEN** a Deployment with a privileged container and no scan data is submitted to a namespace without the environment label, such as `openchoreo-data-plane`
- **THEN** it is admitted

#### Scenario: Selectors stay consistent

- **WHEN** the namespace selectors of the vulnerability, coverage and root constraints differ from each other, or the Rollout constraint selects anything other than `production`
- **THEN** `just check-policies` exits non-zero and names the constraint

### Requirement: System-namespace safety net

A Gatekeeper `Config` SHALL exclude the platform's system namespaces by name from every
Gatekeeper process, so that they stay unpoliced even if one of them gains an environment label by
mistake, and the stray label SHALL still be reported.

#### Scenario: Config exclusion holds despite an environment label

- **WHEN** a namespace on the `Config` exclusion list, such as `falco-system` or the throwaway `oss-platform-guardrails-test`, carries `openchoreo.dev/environment=production` and a privileged, unscanned, plain Deployment is submitted to it
- **THEN** the Deployment is admitted
- **AND** unless the namespace carries the `oss-platform.dev/verify` label, `just verify-policies` fails `scope-env-labels` and names it

### Requirement: Cell environment labels are protected

The `ProtectedCellLabels` constraint `protect-cell-environment-labels` SHALL deny a
ProjectReleaseBinding whose `spec.environmentConfigs.namespaceLabels` contains a key under
`openchoreo.dev/`, `admission.gatekeeper.sh/` or `oss-platform.dev/`, in every namespace. Every
ProjectReleaseBinding's cell namespace SHALL carry `openchoreo.dev/environment` equal to the
binding's `spec.environment`.

#### Scenario: Environment label override is denied

- **WHEN** a ProjectReleaseBinding sets `namespaceLabels: {openchoreo.dev/environment: none}`
- **THEN** it is denied with a message that names the label and says to remove it from `spec.environmentConfigs.namespaceLabels`

#### Scenario: Ignore label request is denied

- **WHEN** a ProjectReleaseBinding sets `namespaceLabels: {admission.gatekeeper.sh/ignore: "yes"}`
- **THEN** it is denied when it is written, so the request can never land on the cell during a later Gatekeeper outage

#### Scenario: Platform label is denied

- **WHEN** a ProjectReleaseBinding sets `namespaceLabels: {oss-platform.dev/verify: policy-guardrails}`
- **THEN** it is denied with a message that names the label

#### Scenario: Other labels are allowed

- **WHEN** a ProjectReleaseBinding sets `namespaceLabels: {cost-centre: payments}`
- **THEN** it is admitted

#### Scenario: Unlabelled cell is reported

- **WHEN** a ProjectReleaseBinding's `status.namespace` lacks `openchoreo.dev/environment`, or carries a value other than its `spec.environment`, or a `dp-*` namespace has no environment label
- **THEN** `just verify-policies` fails `scope-cells-labelled` and names the binding or namespace

### Requirement: Deployments and Rollouts are both covered

The vulnerability, coverage and root policies SHALL evaluate `apps/Deployment` and
`argoproj.io/Rollout`, reading containers from `spec.template.spec`, and the root policy SHALL
also evaluate `Pod`. A Rollout that uses `spec.workloadRef` has no pod template and SHALL be
policed through the Deployment it references.

#### Scenario: Same verdict for both kinds

- **WHEN** a Deployment in staging and a Rollout in production carry the same pod template with image `httpd:2.4`
- **THEN** both are denied by `enforce-vulnerability-scanning` with the same messages

#### Scenario: Rollout with workloadRef

- **WHEN** a Rollout in production uses `spec.workloadRef` and defines a canary strategy
- **THEN** it raises no container-based violation
- **AND** a Deployment at `replicas: 0` in production whose pod template uses `httpd:2.4` is still denied by `enforce-vulnerability-scanning`

#### Scenario: Bare Pod is checked for root

- **WHEN** a Pod whose container sets `runAsUser: 0` is submitted to a staging namespace
- **THEN** it is denied by `enforce-falco-root-prevention`

#### Scenario: Workload constraint without Rollout is rejected

- **WHEN** the vulnerability, coverage, root or Rollout constraint does not list `argoproj.io/Rollout` in `match.kinds`
- **THEN** `just check-policies` exits non-zero and names the constraint

### Requirement: Vulnerability scan gate

The `VulnerabilityScan` constraint `enforce-vulnerability-scanning` SHALL deny a workload when
the image of any container or init container has more critical CVEs than `maxCriticalCVEs` (0),
more high CVEs than `maxHighCVEs` (3), or no scan data at all. Scan data SHALL be looked up by
the image reference without its digest first and by the repository (reference without tag or
digest) second. An image SHALL be exempt only when its repository equals an entry of
`allowedImages`.

#### Scenario: Vulnerable image is denied

- **WHEN** a workload uses `httpd:2.4`, recorded with 2 critical and 4 high CVEs
- **THEN** it is denied with `Image httpd:2.4 has 2 critical CVEs, exceeding maximum allowed (0)`
- **AND** with `Image httpd:2.4 has 4 high severity CVEs, exceeding maximum allowed (3)`

#### Scenario: Unscanned image is denied

- **WHEN** a workload uses `busybox:1.37`, which has no scan data
- **THEN** it is denied with `No vulnerability scan data found for image busybox:1.37. All images must be scanned before deployment.`

#### Scenario: Exact reference takes precedence

- **WHEN** scan data holds `registry.test:5000/guardrails/fixture` with no CVEs and `registry.test:5000/guardrails/fixture:9.9.9` with 1 critical CVE, and a workload uses `registry.test:5000/guardrails/fixture:9.9.9`
- **THEN** it is denied with `Image registry.test:5000/guardrails/fixture:9.9.9 has 1 critical CVEs, exceeding maximum allowed (0)`

#### Scenario: Exact reference key is enough

- **WHEN** scan data holds only `registry.test:5000/guardrails/pinned:3f9c2e1` within the limits and a workload uses that reference
- **THEN** it is admitted

#### Scenario: Repository key applies to every tag

- **WHEN** a workload uses `registry.test:5000/guardrails/fixture:1.0.0@sha256:<digest>` and scan data exists for `registry.test:5000/guardrails/fixture` within the limits but not for that tag
- **THEN** it is admitted

#### Scenario: Allowed repository is exempt

- **WHEN** a workload uses `registry.k8s.io/pause:3.10` and `allowedImages` contains `registry.k8s.io/pause`
- **THEN** it is admitted without scan data

#### Scenario: Other images in the same registry are not exempt

- **WHEN** a workload uses `registry.k8s.io/e2e-test-images/agnhost:2.53`, which has no scan data
- **THEN** it is denied with `No vulnerability scan data found for image registry.k8s.io/e2e-test-images/agnhost:2.53.`

#### Scenario: Init containers are checked

- **WHEN** a workload's init container uses `ubuntu:24.04`, recorded with 3 critical CVEs
- **THEN** it is denied with a message naming `ubuntu:24.04`

### Requirement: Code coverage gate

The `CodeCoverageSimple` constraint `enforce-code-coverage-simple` SHALL read the workload's
`commit-sha` annotation from its own metadata and deny it when the annotation is missing or
empty, when `coverageData` has no entry for the commit, or when the recorded coverage is below
`minimumCoverage` (80).

#### Scenario: Missing annotation is denied

- **WHEN** a Deployment or Rollout in a policed namespace has no `commit-sha` annotation
- **THEN** it is denied with `Missing required annotation: commit-sha`

#### Scenario: Unknown commit is denied

- **WHEN** the annotation is `deadbeef` and `coverageData` has no such key
- **THEN** it is denied with `No coverage data found for commit deadbeef`

#### Scenario: Low coverage is denied

- **WHEN** the annotation names a commit recorded at 72%
- **THEN** it is denied with `Code coverage 72% is below required minimum of 80% for commit <sha>`

#### Scenario: Coverage at the minimum is admitted

- **WHEN** the annotation names a commit recorded at exactly 80%
- **THEN** it is admitted

### Requirement: Root prevention

The `FalcoRootPrevention` constraint `enforce-falco-root-prevention` SHALL deny a Pod,
Deployment or Rollout when any container, init container or ephemeral container has an
effective `runAsUser` of 0 or none at all (the container's value wins over the pod's), or runs
privileged.

#### Scenario: Unset user counts as root

- **WHEN** neither the pod nor the container `app` sets `runAsUser`
- **THEN** it is denied with `Container app is configured to run as root (UID: -1). Falco security policy violation.`

#### Scenario: Container setting wins over the pod

- **WHEN** the pod sets `runAsUser: 0` and the container sets `runAsUser: 101`
- **THEN** it is admitted
- **AND** the reverse, pod `101` and container `0`, is denied with `(UID: 0)`

#### Scenario: Privileged container is denied

- **WHEN** container `app` sets `privileged: true` and a non-zero `runAsUser`, in a Pod in staging or in a Rollout in production
- **THEN** it is denied with `Container app is running in privileged mode. Falco security policy violation.`

#### Scenario: Root init container is denied

- **WHEN** a Deployment's pod runs as user 101 but its init container `init` sets `runAsUser: 0`
- **THEN** it is denied with `Container init is configured to run as root (UID: 0). Falco security policy violation.`

#### Scenario: Root ephemeral container is denied

- **WHEN** an update of the `pods/ephemeralcontainers` subresource adds container `debugger` with `runAsUser: 0` to a Pod in staging
- **THEN** `gator verify` reports it denied with `Container debugger is configured to run as root (UID: 0). Falco security policy violation.`

### Requirement: Production requires Argo Rollouts

The `K8sRequireArgoRollout` constraint `production-requires-argo-rollouts` SHALL, in production
namespaces, deny a Deployment whose `replicas` is not 0 (unset counts as 1), deny scaling a
Deployment above 0 through its scale subresource, deny a ReplicaSet that no Rollout or
Deployment controls, deny a Pod that no ReplicaSet, StatefulSet, DaemonSet or Job controls, and
deny a Rollout that defines neither `spec.strategy.canary` nor `spec.strategy.blueGreen`. Each
denial SHALL say how to fix it.

#### Scenario: Plain Deployment in production is denied

- **WHEN** a Deployment without `replicas` is submitted to a production namespace
- **THEN** it is denied with a message containing `production workloads must use an Argo Rollout (apiVersion: argoproj.io/v1alpha1, kind: Rollout) with a canary or blueGreen strategy`
- **AND** containing `set replicas: 0 and reference it from a Rollout via spec.workloadRef`

#### Scenario: Deployment at zero replicas is admitted

- **WHEN** an otherwise compliant Deployment with `replicas: 0` is submitted to a production namespace
- **THEN** it is admitted

#### Scenario: Scaling a parked Deployment is denied

- **WHEN** `kubectl scale --replicas=3` targets a `replicas: 0` Deployment in a production namespace
- **THEN** it is denied with a message containing `cannot be scaled to 3 replicas in production`

#### Scenario: Bare ReplicaSet in production is denied

- **WHEN** a ReplicaSet without an owner reference is submitted to a production namespace
- **THEN** it is denied with a message containing `Only ReplicaSets owned by a Rollout or a Deployment are admitted.`
- **AND** a ReplicaSet owned by a Rollout is admitted

#### Scenario: Bare Pod in production is denied

- **WHEN** an otherwise compliant Pod without an owner reference is submitted to a production namespace
- **THEN** it is denied with a message containing `Only Pods created by a controller are admitted.`
- **AND** a Pod owned by a ReplicaSet is admitted

#### Scenario: An owner that is not a controller of the right kind is not enough

- **WHEN** a Pod in a production namespace has an owner reference to a ConfigMap, or to a ReplicaSet without `controller: true`, or a ReplicaSet has a Rollout owner without `controller: true` or a `Deployment` owner of another API group
- **THEN** it is denied by `production-requires-argo-rollouts`, which counts only the owner reference with `controller: true` whose apiVersion and kind are `argoproj.io/v1alpha1` Rollout or `apps/v1` Deployment for a ReplicaSet, and `apps/v1` ReplicaSet, StatefulSet or DaemonSet or `batch/v1` Job for a Pod

#### Scenario: Rollout without a strategy is denied

- **WHEN** a Rollout without `spec.strategy.canary` or `spec.strategy.blueGreen` is submitted to a production namespace
- **THEN** it is denied with `Rollout <namespace>/<name> must define spec.strategy.canary or spec.strategy.blueGreen.`

#### Scenario: Progressive Rollout is admitted

- **WHEN** an otherwise compliant Rollout with a canary strategy is submitted to a production namespace
- **THEN** it is admitted

#### Scenario: Staging is not affected

- **WHEN** an otherwise compliant Deployment with two replicas is submitted to a staging namespace
- **THEN** it is admitted

### Requirement: Scoped required-labels demo

The `K8sRequiredLabels` constraint `ns-must-have-gk` SHALL require the label `admission` on
Namespaces whose names start with `gk-demo-` and SHALL NOT evaluate any other Namespace, so the
introductory demo can stay installed.

#### Scenario: Unlabelled demo namespace is denied

- **WHEN** Namespace `gk-demo-unlabelled` is created without labels
- **THEN** it is denied with `you must provide labels: {"admission"}`

#### Scenario: Labelled demo namespace is admitted

- **WHEN** Namespace `gk-demo-labelled` is created with label `admission`
- **THEN** it is admitted

#### Scenario: Other namespaces are untouched

- **WHEN** a Namespace whose name does not start with `gk-demo-` is created without labels
- **THEN** it is admitted

### Requirement: Deletions are never blocked

Every policy SHALL leave alone an object whose `metadata.deletionTimestamp` is set, so that the
controllers of an object that no longer complies can still remove their finalizers and the
deletion can finish.

#### Scenario: Finalizer removal on a relabelled binding

- **WHEN** a ProjectReleaseBinding that sets `openchoreo.dev/environment` in `namespaceLabels` is being deleted and an update removes its last finalizer
- **THEN** `protect-cell-environment-labels` admits the update and the binding is deleted

#### Scenario: Workload being deleted in the foreground

- **WHEN** a Deployment in a policed namespace that breaks the CVE, coverage, root or Rollout rule is being deleted and an update removes its `foregroundDeletion` finalizer
- **THEN** `gator verify` reports that update admitted by that policy

#### Scenario: Demo namespace being deleted

- **WHEN** an unlabelled `gk-demo-*` Namespace is being deleted and an update removes its last finalizer
- **THEN** `gator verify` reports that update admitted by `ns-must-have-gk`

### Requirement: Offline policy tests

`just check-policies` SHALL run without a cluster, using the pinned gator, and SHALL fail unless
every suite passes, every namespaced case lists the shared namespace fixtures as inventory,
every denied case asserts a message, every allowed top-level example passes all policies
together, and every denied top-level example is denied only by its own policy. `just check` and
CI SHALL run it.

#### Scenario: Regression is caught

- **WHEN** a template change lets a denied example through
- **THEN** `just check-policies` exits non-zero and names the suite and case

#### Scenario: Cross-policy isolation

- **WHEN** an allowed example in one policy folder violates another policy
- **THEN** `just check-policies` exits non-zero and names the example and the other constraint

#### Scenario: Review cases stay out of the cross-policy check

- **WHEN** `just check-policies` runs the cross-policy check
- **THEN** it skips every file under `examples/reviews/`, which `gator verify` has already run

#### Scenario: Missing inventory is rejected

- **WHEN** a case for a namespaced object omits the namespace fixtures
- **THEN** `just check-policies` exits non-zero, because gator would otherwise report the selector error as a violation and mask the real result

#### Scenario: Denied case without a message is rejected

- **WHEN** a denied case asserts violations without a `message`
- **THEN** `just check-policies` exits non-zero and names the case

#### Scenario: Wrong gator version

- **WHEN** gator is missing or reports a version other than the pin in the versions file
- **THEN** `just check-policies` exits non-zero and tells the user to run the tool installer

### Requirement: Ordered live apply

`just apply-policies` SHALL apply every ConstraintTemplate and wait until every running
controller-manager pod reports it without errors at its current generation and its constraint
CRD is Established. It SHALL then apply every Constraint, retrying up to five times when
Gatekeeper reports the template as not found, and wait until each Gatekeeper pod reports it as
enforced. It SHALL be idempotent and SHALL fail, naming the object, on a template error or a
timeout.

#### Scenario: Fresh apply

- **WHEN** `just apply-policies` runs after `just install-gatekeeper`
- **THEN** the six constraints exist, every Gatekeeper pod reports each as enforced, and it exits 0

#### Scenario: Re-run

- **WHEN** `just apply-policies` runs again with no file changes
- **THEN** it exits 0 and no template's or constraint's `metadata.generation` changes

#### Scenario: Broken template stops the apply

- **WHEN** a template fails to compile in Gatekeeper
- **THEN** `just apply-policies` exits non-zero, prints Gatekeeper's error for that template and applies no constraints

#### Scenario: A fixed template is not judged by its old error

- **WHEN** a template that failed to compile is fixed and applied again, and a pod still reports the old error at the previous generation
- **THEN** `just apply-policies` keeps waiting for that pod to report the current generation instead of failing with the old error

#### Scenario: A webhook pod has not loaded the template yet

- **WHEN** the audit pod has reported a template but one controller-manager pod has not
- **THEN** `just apply-policies` keeps waiting and applies no constraint until that pod has reported it

### Requirement: Field-managed policy data

Every write by `just apply-policies` SHALL be a server-side apply with the field manager
`policy-guardrails` and without `--force-conflicts`, so that data keys another field manager
recorded live are kept, and a key both managers set to different values fails the run with the
conflict.

#### Scenario: Live data keys of another manager are kept

- **WHEN** a key was added live to `vulnerabilityData` or `coverageData` by another field manager and `just apply-policies` runs again
- **THEN** that key is kept
- **AND** a key that `policy-guardrails` applied earlier and git no longer has is removed

### Requirement: Live denial verification

`just verify-policies` SHALL replay every allowed and denied top-level example against the live
cluster with server-side dry runs, in throwaway namespaces labelled like OpenChoreo development,
staging and production namespaces plus one unlabelled namespace, expect each allowed example
admitted and each denied example rejected by its own constraint, and delete the throwaway
namespaces on exit. Every throwaway namespace SHALL carry the label
`oss-platform.dev/verify=policy-guardrails`.

#### Scenario: The capstone denials

- **WHEN** `just verify-policies` runs on a cluster with the policies applied and the Rollout CRD installed
- **THEN** its report shows a vulnerable image, a missing `commit-sha`, a root container, a plain Deployment in production and a Rollout without a strategy each denied: a PASS row followed by Gatekeeper's denial lines, each tagged with the constraint name in square brackets

#### Scenario: Throwaway namespaces carry the verify label

- **WHEN** `just verify-policies` has created its throwaway namespaces
- **THEN** each of them carries `oss-platform.dev/verify=policy-guardrails`

#### Scenario: Nothing is left behind

- **WHEN** `just verify-policies` finishes, whether it passes, fails or is interrupted
- **THEN** none of its throwaway namespaces remains and no example object was persisted

#### Scenario: A label alone deletes nothing

- **WHEN** a namespace that is not one of the throwaway namespaces `just verify-policies` creates carries `oss-platform.dev/verify=policy-guardrails`
- **THEN** the run logs that namespace and does not delete it, because it deletes only its own namespaces, by name

#### Scenario: Rollout CRD not installed yet

- **WHEN** the `rollouts.argoproj.io` CRD is absent
- **THEN** the Rollout rows are reported as SKIP and the run passes
- **AND** `just verify-policies --require-rollouts`, from the workstation or on the server, reports them as FAIL and exits non-zero

### Requirement: Stable verification report

`just verify-policies` SHALL report one row per check with a stable id that later layers can
register, including at least the sixteen ids `add-capstone-demo` registers, plus one
`example:<folder>/<file>` row per replayed example, and SHALL never rename an id without
updating the layers that register it.

#### Scenario: Report ids are stable

- **WHEN** `just verify-policies` finishes
- **THEN** each of `deny-vulnerable-image-deployment`, `deny-vulnerable-image-rollout`, `deny-missing-commit-sha-deployment`, `deny-missing-commit-sha-rollout`, `deny-unknown-commit-sha`, `deny-root-container-deployment`, `deny-root-container-rollout`, `deny-root-pod`, `deny-plain-deployment-in-production`, `deny-rollout-without-strategy`, `deny-scale-parked-deployment`, `allow-replicas-zero-in-production`, `allow-deployment-outside-production`, `scope-env-labels`, `scope-system-namespace` and `audit-clean` appears exactly once in its report with PASS, FAIL or SKIP
- **AND** every replayed example has its own `example:<folder>/<file>` row

### Requirement: Denials are visible

Gatekeeper SHALL log every denial and SHALL raise it as an event in the namespace of the denied
object, naming the constraint, so that a developer who only sees OpenChoreo's status can find
the reason.

#### Scenario: Denial event in the workload namespace

- **WHEN** a Deployment that runs as root is submitted with a server-side dry run to a staging namespace
- **THEN** within 30 s an Event with reason `FailedAdmission` in that namespace names `enforce-falco-root-prevention`
- **AND** a controller-manager log line `denied admission` names the same constraint

### Requirement: Platform workloads comply

Every workload running in a policed namespace, including those the platform itself deploys,
SHALL comply with the policies: Gatekeeper audit SHALL report zero violations for every
constraint. Following platform-core's "Namespace and label contract", only OpenChoreo data-plane
namespaces (`dp-*`) SHALL carry an `openchoreo.dev/environment` label, apart from throwaway
namespaces labelled `oss-platform.dev/verify`, which every scope check ignores.

#### Scenario: Audit is clean

- **WHEN** `just verify-policies` waits for an audit run that started after its own start time
- **THEN** every constraint reports `totalViolations: 0`, otherwise it exits non-zero, naming each constraint with its total, and lists the violating objects
- **AND** a constraint list that cannot be read, or that holds no constraint, fails `audit-clean`

#### Scenario: Unexpected environment label

- **WHEN** a namespace whose name does not start with `dp-` and that has no `oss-platform.dev/verify` label carries `openchoreo.dev/environment`
- **THEN** `just verify-policies` fails `scope-env-labels` and names the namespace

#### Scenario: Another layer's throwaway namespace is ignored

- **WHEN** a namespace labelled `oss-platform.dev/verify=<another layer>` carries `openchoreo.dev/environment=production` during a run
- **THEN** `scope-env-labels` passes and `just verify-policies` does not delete that namespace

### Requirement: Violation listing

`just list-violations` SHALL print, for every constraint, its enforcement action,
`totalViolations` and last audit time, followed by one line per reported violation in the form
`<kind> <namespace>/<name>: <message>`.

#### Scenario: Audit finding is listed

- **WHEN** a root Pod runs in a namespace that is then labelled `openchoreo.dev/environment=staging`, and the next audit has run
- **THEN** `just list-violations` prints `enforce-falco-root-prevention` with `totalViolations` of at least 1 and a line `Pod <namespace>/<name>: Container <name> is configured to run as root ...`

### Requirement: Scan and coverage data supply

In the lab, scan data SHALL live in the parameters of `enforce-vulnerability-scanning` and
coverage data in `enforce-code-coverage-simple`. Reviewed entries SHALL change by pull request
and reach the cluster with `just apply-policies`; entries recorded live by another field manager,
such as the capstone's golden path, are a documented lab exception. `policies/README.md` SHALL
document the key rules, the workload contract and the real-world path.

#### Scenario: Onboarding an application

- **WHEN** scan data for an application's image and coverage data for its commit are added and `just apply-policies` runs
- **THEN** a compliant workload for that image and commit is admitted to staging

#### Scenario: Catalogue stays complete

- **WHEN** `policies/README.md` does not mention every constraint name defined under `policies/`
- **THEN** `just check-policies` exits non-zero and names the missing constraint

### Requirement: Scan and coverage data keys

Scan data SHALL be keyed by the image reference without its digest or by the repository, never
by a digest. Coverage data SHALL be keyed by the exact `commit-sha` value, 7 to 40 lower-case hex
characters, quoted in the file; applications should use the full 40-character SHA.

#### Scenario: Malformed coverage key is rejected

- **WHEN** a `coverageData` key is not 7 to 40 lower-case hex characters, or is not quoted in `constraint.yaml`
- **THEN** `just check-policies` exits non-zero and names the key

#### Scenario: Digest scan key is rejected

- **WHEN** a `vulnerabilityData` key contains `@`
- **THEN** `just check-policies` exits non-zero and names the key
