# Policy guardrails

OPA Gatekeeper admission policies for the workloads that OpenChoreo deploys into its `staging`
and `production` environments (OpenSpec change `add-policy-guardrails`). The policies themselves,
their scope and the data they read are described in `policies/README.md`.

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
