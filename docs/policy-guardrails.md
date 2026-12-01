# Policy guardrails

OPA Gatekeeper v3.23.1 admission policies for the workloads that OpenChoreo deploys into its
`staging` and `production` environments (OpenSpec change `add-policy-guardrails`). What each
policy denies, its scope, the data it reads and the workload contract are described in
[`policies/README.md`](../policies/README.md); why the scope follows the environment label and
why the policies are Rego v1 is in [ADR 008](adr/008-scope-guardrails-by-environment-label.md)
and [ADR 009](adr/009-write-policies-in-rego-v1.md).

| Path | Holds |
| --- | --- |
| [`platform/gatekeeper/values.yaml`](../platform/gatekeeper/values.yaml) | Helm values: two webhook pods, one audit pod, fail-open webhooks, no mutation, denials logged and raised as Events |
| [`platform/gatekeeper/config.yaml`](../platform/gatekeeper/config.yaml) | the Gatekeeper `Config`: system namespaces excluded from every Gatekeeper process |
| [`policies/`](../policies/) | one folder per policy: template, constraint, gator suite and examples |
| `versions.env` (`# --- policy-guardrails ---`) | the chart repository and checksum, and every image digest |

## Recipes

| Recipe | Runs | Does |
| --- | --- | --- |
| `just install-gatekeeper [--force-upgrade]` | server | Pulls the chart into `~/.cache/oss-platform/charts/`, checks its SHA-256 before any cluster call, and installs or converges release `gatekeeper` with every image pinned by `tag@digest`. Helm is skipped when the release is `deployed` with the same chart and values; `--force-upgrade` always runs it. A release that an interrupted run left `pending-*` is recovered first: rolled back to its last deployed revision, or uninstalled when a first install never completed (the CRDs, templates and constraints stay). Returns once the webhook Service has two ready endpoints, then labels `gatekeeper-system` with the ignore label, applies the `Config` and checks that both webhooks fail open. |
| `just apply-policies` | server | Applies every template, waits until both webhook pods have loaded each one at its current generation and its CRD is Established, then applies every constraint (retrying while Gatekeeper does not know its template yet) and waits until every pod enforces it. Deletes templates of this layer that left `policies/`. Prints a summary table. |
| `just verify-policies [--require-rollouts]` | server | The live proof, one PASS, FAIL or SKIP row per check (ids in `scripts/policies/verify-policies.sh`): Gatekeeper and webhook state, the scope checks, a server dry run of every example in throwaway namespaces labelled like OpenChoreo's environments, the capstone's named denials (each PASS row followed by Gatekeeper's tagged denial lines), the parked-Deployment scale, the denial Event and log line, the system-namespace and `Config` safety nets, and a clean audit. Rollout rows are SKIP while the Rollout CRD is absent, FAIL with `--require-rollouts`. It deletes only its own five namespaces, by name; another namespace that carries its verify label is logged and kept. |
| `just list-violations` | server | Per constraint: enforcement action, `totalViolations` and last audit time, then each violation as `<kind> <namespace>/<name>: <message>`. |
| `just check-policies` | anywhere, part of `just check` | Offline: the pins, the layout rules, every gator suite, the cross-policy isolation of every example, and the chart rendered with every image pinned by digest. |

`just create-platform` runs `install-gatekeeper` and `apply-policies` straight after the
OpenChoreo core, so a fresh platform comes up with the guardrails in force.

## Reading a denial

A denied request fails with Gatekeeper's message, each line tagged with the constraint:

```text
Error from server (Forbidden): admission webhook "validation.gatekeeper.sh" denied the request:
[enforce-vulnerability-scanning] Image httpd:2.4 has 2 critical CVEs, exceeding maximum allowed (0)
```

When OpenChoreo applies a workload, the denial surfaces in three more places:

- **OpenChoreo status.** The ProjectReleaseBinding or the component's release binding reports
  that its resources are not ready; `occ` and the portal show that status.
- **Events in the workload's namespace.** Every denial, server dry runs included, becomes an
  Event with reason `FailedAdmission` whose message names the constraint:
  `kubectl -n <cell namespace> get events --field-selector reason=FailedAdmission` (through
  `just run-kubectl` from the workstation).
- **The controller-manager log**, one JSON line per denial with `denied admission` and
  `"constraint_name"`.

Objects that were admitted before a policy existed, or while Gatekeeper was down, are reported
by the audit every 60 seconds: `just list-violations` lists them.

## Introducing or changing a policy

1. Write it as `policies/README.md` ("Adding a policy") describes and keep `just check` green.
2. On your branch, set its constraint to `enforcementAction: warn` and run
   `just apply-policies`: the delegated recipe syncs the working tree, so no commit is needed.
   Denials become warnings, and the audit still reports. (`just check-policies` accepts only
   `deny`, so a `warn` constraint never reaches the main branch.)
3. Wait for an audit and run `just list-violations`. Fix or move every workload it names.
4. Set `enforcementAction: deny` again, run `just apply-policies` and `just verify-policies`,
   and open the pull request.

Tightening a policy never evicts running workloads: their next update is denied, and the audit
lists them until then.

## Rollback

- **One policy:** set its constraint to `enforcementAction: warn` and run `just apply-policies`
  (the audit keeps reporting), or delete its folder and run `just apply-policies`, which prunes
  the template and with it the CRD and the constraint.
- **Everything:** `helm uninstall gatekeeper -n gatekeeper-system`, then
  `kubectl delete crd -l gatekeeper.sh/system=yes`, and drop the two steps from
  `scripts/openchoreo/create-platform.sh`.

## Fail-open window and the ignore label

Both validating webhooks (`validation.gatekeeper.sh` and `check-ignore-label.gatekeeper.sh`)
use `failurePolicy: Ignore` with a 3-second timeout. On this single-node cluster a full
Gatekeeper outage (a reboot, an image pull, an eviction) would otherwise block every write that
the webhooks see, including OpenChoreo creating and patching cells and later layers creating
namespaces. The price is a window in which everything is admitted:

- `install-gatekeeper` returns only once both webhook endpoints are ready, so a bring-up never
  races the policies.
- The audit reports, every 60 seconds once Gatekeeper is back, what got through.
- `verify-policies` proves enforcement and the scope: `scope-cells-labelled` names a cell that
  lost its environment label while admission was open, and `scope-ignore-label` names any
  namespace other than `gatekeeper-system` that gained `admission.gatekeeper.sh/ignore`
  (the accepted risk: during an outage someone allowed to edit a namespace could add that label
  and take the namespace out of the webhook's view; the audit still evaluates it).
- A tenant cannot leave that request standing for the next outage: a ProjectReleaseBinding
  that asks for the ignore label, or any label under `openchoreo.dev/` or `oss-platform.dev/`,
  in `namespaceLabels` is denied when it is written (`protect-cell-environment-labels`).

An object that is being deleted is never judged again, so that its controllers can remove
their finalizers even when it no longer complies (see the 2026-12-01 record below).

## Verified on

Records of the live runs on the server, newest last.

### 2026-12-01: installation (spike S1)

On the server (k3s `v1.36.6-k3s1`, Helm 4.3.2), `just install-gatekeeper` ran three times:

- First run: release `gatekeeper` revision 1 deployed from the cached archive whose SHA-256
  matched `GATEKEEPER_CHART_SHA256`. Two controller-manager pods and one audit pod Ready, all on
  `openpolicyagent/gatekeeper:v3.23.1@sha256:dfc6fc78…c468a8d`. `gatekeeper-system` carries
  `admission.gatekeeper.sh/ignore=no-self-managing`; `validation.gatekeeper.sh` and
  `check-ignore-label.gatekeeper.sh` are both `Ignore` with 3 s; no Gatekeeper
  MutatingWebhookConfiguration; the EndpointSlice of `gatekeeper-webhook-service` lists two
  ready endpoints; the `Config` named `config` is applied.
- Second run: "release gatekeeper is deployed with the pinned chart and values; helm
  skipped", and `helm history` still shows only revision 1.
- `just install-gatekeeper --force-upgrade`: exactly one new revision (2, "Upgrade complete");
  the pre-upgrade Job `gatekeeper-update-crds-hook` completed and the three pods stayed Ready.
- Pod labels used to count pods: controller-manager pods carry
  `gatekeeper.sh/operation=webhook`, the audit pod `gatekeeper.sh/operation=audit`. Each
  template's and constraint's `status.byPod` lists all three pods by name.
- Footprint after install: about 40 MiB working set per pod (requests 100m CPU and 512 MiB).

No fallback was needed.

### 2026-12-01: live spikes S2, S4, S5 and S3

From a scratch directory outside the repository, with the `vulnerabilityscan` and
`k8srequireargorollout` templates and their constraints:

- S2: both templates reported `status.created: true` with every `status.byPod` entry (the
  audit pod and both webhook pods) at `observedGeneration: 1` and no errors; both constraint
  CRDs became Established; the constraint with the `vulnerabilityData` map was accepted and
  enforced on all three pods. A server dry run with `maxHighCVEs: "three"` was rejected
  (`.spec.parameters.maxHighCVEs: expected numeric (int or float), got string`). A key applied
  with `--field-manager=guardrails-spike` survived a re-apply of the constraint file with
  `--field-manager=policy-guardrails`. Rego v1 in `code[]` works; no fallback needed.
- S4: in a namespace labelled `openchoreo.dev/environment=production`, `kubectl scale
  deployment/api --replicas=3 --dry-run=server` on a compliant `replicas: 0` Deployment was
  denied with `[production-requires-argo-rollouts] Deployment …/api cannot be scaled to 3
  replicas in production: scale the Argo Rollout that references it via spec.workloadRef
  instead.` A real scale was denied the same way and the Deployment stayed at 0.
- S5: the denied dry runs raised `FailedAdmission` Events in the workload's namespace whose
  message names `Constraint: production-requires-argo-rollouts` (one for the Deployment, one
  for the `Scale`), and the controller-manager logged `denied admission: …` with
  `"constraint_name":"production-requires-argo-rollouts"`.
- S3: only `dp-*` cells carry `staging` or `production`
  (`dp-default-default-staging-1362f732`, `dp-default-default-production-86697425`). A scratch
  binding `smoke-staging` with `namespaceLabels: {openchoreo.dev/environment: none}` rendered
  `dp-default-smoke-staging-80dc4d8c` labelled `none`, so the override is real; after the
  binding was deleted the cell was gone. Server dry runs of the four `cell-labels` examples in
  `default` passed OpenChoreo's own admission.

The scratch templates, constraints, binding and namespace were deleted afterwards.

### 2026-12-01: ordered apply (task 4.2)

`just apply-policies` ran three times on the server. Every run applied the six templates, waited
until both webhook pods reported each one at its generation and its CRD was Established, then
applied the six constraints without needing a retry, and printed:

```text
POLICY               TEMPLATE                 CONSTRAINT                           ACTION  ENFORCED  GENERATION
cell-labels          protectedcelllabels      protect-cell-environment-labels      deny    3/3       1/1
code-coverage        codecoveragesimple       enforce-code-coverage-simple         deny    3/3       1/1
require-rollout      k8srequireargorollout    production-requires-argo-rollouts    deny    3/3       1/1
required-labels      k8srequiredlabels        ns-must-have-gk                      deny    3/3       1/1
root-prevention      falcorootprevention      enforce-falco-root-prevention        deny    3/3       1/1
vulnerability-scan   vulnerabilityscan        enforce-vulnerability-scanning       deny    3/3       1/1
```

The second run left every template's and constraint's `metadata.generation` at 1. A
`coverageData` key server-side applied with `--field-manager=capstone-golden-path` (generation
2) was still there after the third run, which did not change the generation again; applying
the constraint as `capstone-golden-path` without the key then removed it (generation 3).

### 2026-12-01: live verification (tasks 5.3 to 5.5)

`just verify-policies` on the server, with the six policies applied and no Rollout CRD:

```text
PASS gatekeeper-ready
PASS policies-enforced
PASS webhooks-fail-open
PASS scope-env-labels
PASS scope-cells-labelled
PASS scope-ignore-label
PASS demo-required-labels
PASS schema-rejects-bad-parameter
… one example:<policy>/<file> row per top-level example (56): 41 PASS, 15 SKIP (kind Rollout)
PASS deny-vulnerable-image-deployment
SKIP deny-vulnerable-image-rollout: the Rollout CRD (rollouts.argoproj.io) is not installed yet
PASS deny-missing-commit-sha-deployment
SKIP deny-missing-commit-sha-rollout: the Rollout CRD (rollouts.argoproj.io) is not installed yet
PASS deny-unknown-commit-sha
PASS deny-root-container-deployment
SKIP deny-root-container-rollout: the Rollout CRD (rollouts.argoproj.io) is not installed yet
PASS deny-root-pod
PASS deny-plain-deployment-in-production
SKIP deny-rollout-without-strategy: the Rollout CRD (rollouts.argoproj.io) is not installed yet
PASS deny-replicaset-in-production
PASS deny-bare-pod-in-production
PASS deny-cell-label-override
PASS allow-replicas-zero-in-production
PASS allow-deployment-outside-production
PASS deny-scale-parked-deployment
PASS denial-event
PASS denial-logged
PASS scope-system-namespace
PASS scope-config-safety-net
PASS audit-clean
66 passed, 0 failed, 19 skipped
```

Every id of the spec's "Stable verification report" appears exactly once, and
`kubectl get ns -l oss-platform.dev/verify=policy-guardrails` is empty afterwards. As an extra
check outside the tasks, the upstream v1.10.2 Rollout CRD was applied on its own for one run of
`just verify-policies --require-rollouts`: all 85 rows passed, including every Rollout example
and the four Rollout ids; the CRD was deleted again (`add-progressive-delivery` installs it).

Failure paths:

- `just verify-policies --require-rollouts`, typed on the workstation, delegated with the flag
  and exited 1: the 15 Rollout examples and the four Rollout ids were FAIL with "the Rollout
  CRD (rollouts.argoproj.io) is not installed, and --require-rollouts was given".
- A run sent SIGINT to its whole process group (as Ctrl+C does) right after it had created its
  five test namespaces exited 130, and no namespace labelled
  `oss-platform.dev/verify=policy-guardrails` was left.
- A hand-made namespace `guardrails-leftover` labelled
  `oss-platform.dev/verify=policy-guardrails` was swept and logged by the next run ("sweeping
  namespace guardrails-leftover left by an earlier run"). (Superseded by task 7.4: the sweep
  now deletes only the five test namespaces, by name, and keeps any other labelled namespace;
  see the review follow-ups below.) In the same run a namespace
  `guardrails-other-layer` labelled `oss-platform.dev/verify=other-layer` and
  `openchoreo.dev/environment=production` passed `scope-env-labels` and was not deleted.
- With `gatekeeper-controller-manager` scaled to 0, `kubectl create namespace` succeeded, and so
  did a ProjectReleaseBinding `smoke-staging` with `namespaceLabels:
  {openchoreo.dev/environment: none}`, which rendered `dp-default-smoke-staging-80dc4d8c`
  labelled `none`. After scaling back to 2, `just verify-policies` failed `scope-cells-labelled`
  ("the cell dp-default-smoke-staging-80dc4d8c of binding default/smoke-staging carries
  openchoreo.dev/environment=none, not staging") and `audit-clean` (the binding, under
  `protect-cell-environment-labels`).
- **Finding:** deleting that binding then hung. OpenChoreo's controller removes its finalizer
  with an update, and Gatekeeper denied the update because the object still broke
  `protect-cell-environment-labels` (a `FailedAdmission` Event in `default`). The same would
  happen to any non-compliant object with a finalizer, such as a Deployment deleted in the
  foreground. Every template now leaves objects that are being deleted alone (a
  `metadata.deletionTimestamp` guard, with an `examples/reviews/allowed-update-while-deleting`
  case per policy); after `just apply-policies` rolled the templates to generation 2, the
  binding and its cell were gone within seconds.
- A namespace `guardrails-scratch` with a Pod running as UID 0, labelled
  `openchoreo.dev/environment=staging` afterwards: after the next audit `just list-violations`
  printed

  ```text
  enforce-falco-root-prevention (FalcoRootPrevention): deny, totalViolations 1, last audit 2026-12-01T17:31:54Z
    Pod guardrails-scratch/root: Container app is configured to run as root (UID: 0). Falco security policy violation.
  ```

  and `just verify-policies` failed `audit-clean`, naming the Pod. With the namespace deleted,
  the next run passed again (66 passed, 0 failed, 19 skipped), which also closed the outage
  check above. (Corrected after review: this record first said that only `audit-clean` failed,
  which the script cannot produce. `guardrails-scratch` is outside `dp-*` and carries no verify
  label, so `scope-env-labels` fails too; the re-run under task 7.5 below shows both rows.)

### 2026-12-01: bring-up (task 6.4)

`just create-platform`, with `install-gatekeeper` and `apply-policies` appended after the
OpenChoreo core, exited 0 on the running cluster: every OpenChoreo phase converged with the
policies in force, Gatekeeper was current ("helm skipped"), and the six constraints were
enforced on all three pods. `just verify-policies` then reported 66 passed, 0 failed and 19
skipped (the Rollout rows).

### 2026-12-01: review follow-ups (task 7.5)

- **Helm and pending releases.** A throwaway release in a scratch namespace, with its upgrade
  (or first install) killed with SIGKILL while Helm 4.3.2 waited, was left `pending-upgrade`
  (or `pending-install`). `helm upgrade --install` then failed with "another operation
  (install/upgrade/rollback) is in progress" in both cases. For `pending-upgrade`,
  `helm rollback <release> 1` succeeded and the next upgrade deployed. For `pending-install`,
  `helm rollback` failed ("release has no 0 version"), and `helm uninstall` followed by an
  install deployed. The scratch namespaces were deleted. `install-gatekeeper` now takes those
  two paths itself; on the deployed release it still skipped Helm.
- **Ordered apply.** `just apply-policies` rolled `protectedcelllabels` and
  `k8srequireargorollout` to generation 3 (and the `protect-cell-environment-labels` constraint
  to 2), and every constraint was enforced on all three pods.
- **A key dropped from git is removed; another manager's key is kept.** A key was applied with
  `--field-manager=capstone-golden-path` (`coverageData` keys `a1b2…`, `b2c3…`, `c3d4…` and
  `d4e5…`, generation 4). With `c3d4…` deleted from `policies/code-coverage/constraint.yaml` in
  the working tree, `just apply-policies` left `a1b2…`, `b2c3…` and `d4e5…` (generation 5).
  The managed fields showed `policy-guardrails` owning `a1b2…` and `b2c3…` and
  `capstone-golden-path` owning `d4e5…`. With the file restored, the next apply brought
  `c3d4…` back (generation 6). Applying as `capstone-golden-path` with an empty map then removed
  `d4e5…` (generation 7).
- **Run A.** Before it, `guardrails-test-staging` and `guardrails-leftover` were created by hand,
  both labelled `oss-platform.dev/verify=policy-guardrails`. `just verify-policies` logged "not
  deleting namespace guardrails-leftover: it carries oss-platform.dev/verify=policy-guardrails
  but is not one of this layer's test namespaces" and "sweeping namespace
  guardrails-test-staging left by an earlier run". It replayed all 62 top-level examples (47
  PASS and 15 SKIP of kind Rollout). These included `cell-labels/denied-ignore-label`,
  `cell-labels/denied-platform-label`, `cell-labels/allowed-free-form-label` and the four new
  owner-reference denials of `require-rollout`. It ended with 72 passed, 0 failed and 19
  skipped. Afterwards only `guardrails-leftover` carried the label, and it was deleted by hand.
  The named denials now show their evidence, for example:

  ```text
  PASS deny-vulnerable-image-deployment
      [enforce-vulnerability-scanning] Image httpd:2.4 has 2 critical CVEs, exceeding maximum allowed (0)
      [enforce-vulnerability-scanning] Image httpd:2.4 has 4 high severity CVEs, exceeding maximum allowed (3)
  PASS deny-missing-commit-sha-deployment
      [enforce-code-coverage-simple] Missing required annotation: commit-sha
  PASS deny-root-container-deployment
      [enforce-falco-root-prevention] Container app is configured to run as root (UID: -1). Falco security policy violation.
  PASS deny-plain-deployment-in-production
      [production-requires-argo-rollouts] Deployment guardrails-test-production/api is not allowed: production workloads must use an Argo Rollout (apiVersion: argoproj.io/v1alpha1, kind: Rollout) with a canary or blueGreen strategy. To keep the Deployment, set replicas: 0 and reference it from a Rollout via spec.workloadRef.
  ```

- **Run B.** A namespace `guardrails-scratch` held a Pod `root` (`busybox:1.37`,
  `runAsUser: 0`) and was then labelled `openchoreo.dev/environment=staging`.
  `just verify-policies` exited 1 with exactly two failures:

  ```text
  FAIL scope-env-labels: namespaces outside dp-* carry openchoreo.dev/environment: guardrails-scratch
  FAIL audit-clean: audit violations: enforce-falco-root-prevention (1)
      enforce-falco-root-prevention: Pod guardrails-scratch/root: Container app is configured to run as root (UID: 0). Falco security policy violation.
  70 passed, 2 failed, 19 skipped
  ```

  `just list-violations` printed `enforce-falco-root-prevention (FalcoRootPrevention): deny,
  totalViolations 1, last audit 2026-12-01T19:02:54Z` and `Pod guardrails-scratch/root:
  Container app is configured to run as root (UID: 0). …`; every other constraint had 0.
- **Run C.** With `guardrails-scratch` deleted: 72 passed, 0 failed, 19 skipped, and no
  namespace carried the verify label afterwards.
