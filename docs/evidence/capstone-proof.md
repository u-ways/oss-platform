# Capstone proof

Written by `just record-evidence` from the latest complete `just prove-capstone` run; do not edit by
hand. `just verify` re-reports these rows in its `evidence` layer while the proof is recent.

- Started: 2026-12-02T18:06:05Z
- Commit: `5955b22`
- Duration: 1h00m36s
- Result: PASS

## Versions

| Key | Version |
| --- | --- |
| `OPENCHOREO_VERSION` | 1.3.3 |
| `ARGO_ROLLOUTS_VERSION` | 1.10.2 |
| `GATEKEEPER_VERSION` | 3.23.1 |
| `FALCO_VERSION` | 0.45.2 |
| `GRAFANA_VERSION` | 13.3.2 |
| `THUNDERID_CHART_VERSION` | 1.0.1 |
| `KUBECTL_VERSION` | 1.36.6 |
| `JUST_VERSION` | 1.59.0 |

## Phases

| Phase | Status | Duration |
| --- | --- | --- |
| rebuild:delete-cluster | PASS | 8s |
| rebuild:create-platform | PASS | 25m34s |
| rebuild:apply-drill | PASS | 31s |
| rebuild:apply-releases | PASS | 12s |
| rebuild:login | PASS | 2s |
| platform-verify | PASS | 6m01s |
| golden-path-run | PASS | 11m20s |
| team-lifecycle | PASS | 9m38s |
| drill | PASS | 4m25s |
| verify | PASS | 2m37s |

## Golden-path stages

| Stage | Status | Duration | Evidence |
| --- | --- | --- | --- |
| `golden-path-run.preflight` | PASS | 5s | automation login in a run-private home; u-ways/osp-smoke-api exists |
| `golden-path-run.create` | PASS | 55s | osp app create: component created, workload created, development waited 49s; head bd2d2ba8ab9a |
| `golden-path-run.image` | PASS | 0s | ghcr.io/u-ways/osp-smoke-api:bd2d2ba8ab9a pullable anonymously |
| `golden-path-run.ci-green` | PASS | 1s | https://github.com/u-ways/osp-smoke-api/actions/runs/46935311241: success, Security / Result and Publish succeeded |
| `golden-path-run.registered` | PASS | 2s | team-payments/osp-smoke-api: deployment/rollout-service, port 8080, owner team-payments, identity settings present |
| `golden-path-run.development` | PASS | 30s | OIDC_AUDIENCE=oss-platform-automation set on osp-smoke-api-development; osp-smoke-api-development Ready on osp-smoke-api-6fdfb8fcd (bd2d2ba8ab9a); /health buildSha matches; /greetings/capstone 401 without and 200 with a token |
| `golden-path-run.policy-data` | PASS | 9s | 0 critical, 0 fixable high (18 unfixed not counted), coverage 96.2% under ghcr.io/u-ways/osp-smoke-api (commit bd2d2ba8ab9a5ba4f6f28c9a71eccc2b0425e5b8); admitted by a production dry run |
| `golden-path-run.staging` | PASS | 31s | OIDC_AUDIENCE=oss-platform-automation set on osp-smoke-api-staging; osp-smoke-api-staging Ready on osp-smoke-api-6fdfb8fcd, the development release |
| `golden-path-run.production` | PASS | 17s | record already carries OIDC_AUDIENCE; release-canary osp-smoke-api-6fdfb8fcd; Rollout osp-smoke-api-production-954f6636 Healthy 4/4 |
| `golden-path-run.release-commit` | PASS | 2s | 0.1.1 → 0.1.2 (.project-version, docs/api/openapi.json) in commit c515bbd90da6, signed by GitHub |
| `golden-path-run.create-2` | PASS | 7m36s | osp app create: CI image waited 6m52s, workload updated, development waited 38s; head c515bbd90da6 |
| `golden-path-run.image-2` | PASS | 0s | ghcr.io/u-ways/osp-smoke-api:c515bbd90da6 pullable anonymously |
| `golden-path-run.development-2` | PASS | 4s | development already carries OIDC_AUDIENCE; osp-smoke-api-development Ready on osp-smoke-api-796979fd89 (c515bbd90da6); /health buildSha matches; /greetings/capstone 401 without and 200 with a token |
| `golden-path-run.policy-data-2` | PASS | 9s | 0 critical, 0 fixable high (18 unfixed not counted), coverage 96.2% under ghcr.io/u-ways/osp-smoke-api (commit c515bbd90da60f870fb310b3e4a933014a309955); admitted by a production dry run |
| `golden-path-run.staging-2` | PASS | 29s | staging already carries OIDC_AUDIENCE; osp-smoke-api-staging Ready on osp-smoke-api-796979fd89, the development release |
| `golden-path-run.production-canary` | PASS | 22s | dp-team-payments-payments-production-307c1492/osp-smoke-api-production-954f6636 paused at step 1: 1 canary (75cd5dc64d) and 3 stable pods Ready, AnalysisRun Running; no denial event, audit 0 violations |

## Rubric

| Line | Points | Status |
| --- | --- | --- |
| Components running (RUB-T1) | 15 | PASS  |
| Security policies (RUB-T2) | 10 | PASS  |
| API and CLI (RUB-T3) | 10 | PASS  |
| Operator (reconciliation) (RUB-T4) | 10 | PASS  |
| User interface (RUB-T5) | 5 | PASS  |
| End-to-end workflow (RUB-I1) | 15 | PASS  |
| Components connected (RUB-I2) | 10 | PASS  |
| State consistent across interfaces (RUB-I3) | 5 | PASS  |
| Explains the architecture (RUB-U1) | 10 | MANUAL (docs.matrix-current PASS, docs.masterplan-current PASS, docs.adr-present PASS) |
| Answers questions on design decisions (RUB-U2) | 10 | MANUAL (docs.retrospective-evidence PASS, docs.demo-script-consistent PASS) |

## Checks

| Check | Status | Duration | Detail |
| --- | --- | --- | --- |
| `golden-path-run.preflight` | PASS | 5s | automation login in a run-private home; u-ways/osp-smoke-api exists |
| `golden-path-run.create` | PASS | 55s | osp app create: component created, workload created, development waited 49s; head bd2d2ba8ab9a |
| `golden-path-run.image` | PASS | 0s | ghcr.io/u-ways/osp-smoke-api:bd2d2ba8ab9a pullable anonymously |
| `golden-path-run.ci-green` | PASS | 1s | https://github.com/u-ways/osp-smoke-api/actions/runs/46935311241: success, Security / Result and Publish succeeded |
| `golden-path-run.registered` | PASS | 2s | team-payments/osp-smoke-api: deployment/rollout-service, port 8080, owner team-payments, identity settings present |
| `golden-path-run.development` | PASS | 30s | OIDC_AUDIENCE=oss-platform-automation set on osp-smoke-api-development; osp-smoke-api-development Ready on osp-smoke-api-6fdfb8fcd (bd2d2ba8ab9a); /health buildSha matches; /greetings/capstone 401 without and 200 with a token |
| `golden-path-run.policy-data` | PASS | 9s | 0 critical, 0 fixable high (18 unfixed not counted), coverage 96.2% under ghcr.io/u-ways/osp-smoke-api (commit bd2d2ba8ab9a5ba4f6f28c9a71eccc2b0425e5b8); admitted by a production dry run |
| `golden-path-run.staging` | PASS | 31s | OIDC_AUDIENCE=oss-platform-automation set on osp-smoke-api-staging; osp-smoke-api-staging Ready on osp-smoke-api-6fdfb8fcd, the development release |
| `golden-path-run.production` | PASS | 17s | record already carries OIDC_AUDIENCE; release-canary osp-smoke-api-6fdfb8fcd; Rollout osp-smoke-api-production-954f6636 Healthy 4/4 |
| `golden-path-run.release-commit` | PASS | 2s | 0.1.1 → 0.1.2 (.project-version, docs/api/openapi.json) in commit c515bbd90da6, signed by GitHub |
| `golden-path-run.create-2` | PASS | 7m36s | osp app create: CI image waited 6m52s, workload updated, development waited 38s; head c515bbd90da6 |
| `golden-path-run.image-2` | PASS | 0s | ghcr.io/u-ways/osp-smoke-api:c515bbd90da6 pullable anonymously |
| `golden-path-run.development-2` | PASS | 4s | development already carries OIDC_AUDIENCE; osp-smoke-api-development Ready on osp-smoke-api-796979fd89 (c515bbd90da6); /health buildSha matches; /greetings/capstone 401 without and 200 with a token |
| `golden-path-run.policy-data-2` | PASS | 9s | 0 critical, 0 fixable high (18 unfixed not counted), coverage 96.2% under ghcr.io/u-ways/osp-smoke-api (commit c515bbd90da60f870fb310b3e4a933014a309955); admitted by a production dry run |
| `golden-path-run.staging-2` | PASS | 29s | staging already carries OIDC_AUDIENCE; osp-smoke-api-staging Ready on osp-smoke-api-796979fd89, the development release |
| `golden-path-run.production-canary` | PASS | 22s | dp-team-payments-payments-production-307c1492/osp-smoke-api-production-954f6636 paused at step 1: 1 canary (75cd5dc64d) and 3 stable pods Ready, AnalysisRun Running; no denial event, audit 0 violations |
| `team-lifecycle.team-appears-30s` | PASS | 4s |  |
| `team-lifecycle.cells-ready-120s` | PASS | 0s |  |
| `team-lifecycle.project-bindings-30s` | PASS | 9s |  |
| `team-lifecycle.drift-repaired` | PASS | 1m03s |  |
| `team-lifecycle.binding-tamper-reverted` | PASS | 10s |  |
| `team-lifecycle.quota-follows` | PASS | 10s |  |
| `team-lifecycle.limitrange-defaults` | PASS | 0s |  |
| `team-lifecycle.cell-isolation` | PASS | 9s |  |
| `team-lifecycle.scrape-allowed` | PASS | 1m08s |  |
| `team-lifecycle.admission-denials` | PASS | 0s |  |
| `team-lifecycle.delete-guard-allows-marked` | PASS | 0s |  |
| `team-lifecycle.project-limit` | PASS | 3s |  |
| `team-lifecycle.component-limit` | PASS | 10s |  |
| `team-lifecycle.held-with-components` | PASS | 41s |  |
| `team-lifecycle.team-disappears-30s` | PASS | 30s |  |
| `team-lifecycle.removal-rate-limited` | PASS | 33s |  |
| `team-lifecycle.mass-removal-blocked` | PASS | 42s |  |
| `team-lifecycle.mass-removal-approved` | PASS | 31s |  |
| `team-lifecycle.source-outage-stop` | PASS | 1m21s |  |
| `team-lifecycle.idp-outage-isolated` | PASS | 1m42s |  |
| `team-lifecycle.lifecycle-logged` | PASS | 0s |  |
| `team-lifecycle.seeded-untouched` | PASS | 0s |  |
| `team-lifecycle.single-writer` | PASS | 13s |  |
| `team-lifecycle.cleanup` | PASS | 6s |  |
| `drill.pause-at-first-step` | PASS | 0s | already paused at step 1 (canary 75cd5dc64d, stable 6586f4f88b) |
| `drill.split-measured` | PASS | 0s | 51 of 200 /health answers from the canary c515bbd90da6 (26%) |
| `drill.promote-completes` | PASS | 1m38s | Healthy with 4 pods on 75cd5dc64d 98s after promote |
| `drill.abort-returns-to-stable` | PASS | 44s | bound osp-smoke-api-6fdfb8fcd, aborted while paused: 40/40 answers from the stable release; re-bound osp-smoke-api-796979fd89, Healthy with no new canary |
| `drill.auto-abort-on-errors` | PASS | 1m55s | AnalysisRun osp-smoke-api-production-954f6636-68d44d8bbb-5 Failed and the Rollout aborted 88s after the canary started, with no abort command; load {200: 763, 500: 109, 503: 4}; Healthy on 75cd5dc64d |
| `drill.reset-healthy` | PASS | 6s | Healthy on osp-smoke-api-796979fd89 (releases/), overrides as at the start, releases/ unchanged |
| `access.(layer)` | PASS | 17s |  |
| `osp-cli.(layer)` | PASS | 2s |  |
| `golden-path.repo-owned` | PASS | 1s | u-ways/osp-smoke-api: from the template, topics oss-platform-app and team-payments, owner group:default/payments |
| `golden-path.ci-green` | PASS | 1s | CI.yml c515bbd90da6 success, Security / Result success |
| `golden-path.image-published` | PASS | 0s | ghcr.io/u-ways/osp-smoke-api:c515bbd90da6… |
| `golden-path.registered` | PASS | 1s | team-payments/osp-smoke-api: deployment/rollout-service, port 8080, OIDC_ISSUER, OIDC_AUDIENCE, OIDC_JWKS_URL set |
| `golden-path.development-current` | PASS | 0s | osp-smoke-api-development Ready on c515bbd90da6, the latest green CI.yml run (https://github.com/u-ways/osp-smoke-api/actions/runs/46943038345) |
| `golden-path.promoted` | PASS | 0s | staging osp-smoke-api-796979fd89, production osp-smoke-api-796979fd89 = releases/ |
| `golden-path.owner-consistent` | PASS | 1s | team payments in the repository, OpenChoreo and osp app list |
| `golden-path.teams-consistent` | PASS | 1s | 3 teams in osp team list and OpenChoreo: catalogue, payments, platform |
| `golden-path.portal-shows-app` | MANUAL | 0s | the portal's catalogue needs a browser sign-in (spike S8): open http://openchoreo.localhost:8180, Catalog → osp-smoke-api, owner team-payments |
| `docs.matrix-current` | PASS | 0s | docs/capstone.md matches verify/catalogue.toml |
| `docs.demo-script-consistent` | PASS | 0s | 11 steps, 600 s |
| `docs.retrospective-evidence` | PASS | 0s | every claim links its evidence; three next steps and six questions answered |
| `docs.masterplan-current` | PASS | 0s | 4 pages, stamp matches |
| `docs.adr-present` | PASS | 0s | docs/adr/016-prove-the-platform-with-verify-and-prove.md |
| `platform-foundation.tools` | PASS | 1s |  |
| `platform-foundation.cluster-shape` | PASS | 0s |  |
| `platform-foundation.node-version` | PASS | 0s |  |
| `platform-foundation.node-image` | PASS | 0s |  |
| `platform-foundation.kubeconfig` | PASS | 0s |  |
| `platform-foundation.loopback-ports` | PASS | 0s |  |
| `platform-foundation.traefik-absent` | PASS | 0s |  |
| `platform-foundation.addons` | PASS | 1s |  |
| `platform-foundation.machine-id` | PASS | 0s |  |
| `platform-foundation.no-registry` | PASS | 0s |  |
| `platform-foundation.ghcr-pull` | PASS | 0s |  |
| `platform-foundation.host-path` | PASS | 0s |  |
| `platform-foundation.non-loopback-refused` | PASS | 0s |  |
| `platform-foundation.hairpin-dns` | PASS | 0s |  |
| `platform-foundation.hairpin` | PASS | 1s |  |
| `platform-foundation.docker-gateway-closed` | PASS | 6s |  |
| `platform-foundation.secret-helper` | PASS | 1s |  |
| `platform-core.releases` | PASS | 0s |  |
| `platform-core.pods` | PASS | 1s |  |
| `platform-core.planes` | PASS | 0s |  |
| `platform-core.defaults` | PASS | 1s |  |
| `platform-core.credentials` | PASS | 4s |  |
| `platform-core.secrets` | PASS | 12s |  |
| `platform-core.identity` | PASS | 2s |  |
| `platform-core.portal` | PASS | 0s |  |
| `platform-core.api` | PASS | 1s |  |
| `platform-core.occ` | PASS | 1s |  |
| `platform-core.mcp` | PASS | 0s |  |
| `platform-core.namespaces` | PASS | 1s |  |
| `platform-core.smoke` | PASS | 16s |  |
| `platform-core.footprint` | PASS | 0s |  |
| `team-tenancy.controller-ready` | PASS | 0s |  |
| `team-tenancy.controller-hardened` | PASS | 0s |  |
| `team-tenancy.action-log` | PASS | 0s |  |
| `team-tenancy.teams-in-sync` | PASS | 0s |  |
| `team-tenancy.namespace-marks` | PASS | 0s |  |
| `team-tenancy.scaffolding` | PASS | 0s |  |
| `team-tenancy.cells-ready` | PASS | 0s |  |
| `team-tenancy.cell-labels` | PASS | 0s |  |
| `team-tenancy.cell-quota` | PASS | 0s |  |
| `team-tenancy.cell-limits` | PASS | 0s |  |
| `team-tenancy.cell-netpol` | PASS | 0s |  |
| `team-tenancy.team-objects-quota` | PASS | 0s |  |
| `team-tenancy.agent-quota-rbac` | PASS | 0s |  |
| `team-tenancy.access-bindings` | PASS | 0s |  |
| `team-tenancy.groups-in-sync` | PASS | 0s |  |
| `team-tenancy.portal-groups` | SKIP | 0s | the portal does not sync ThunderID groups: the v1.3.3 chart sets no THUNDER_BASE_URL, ThunderID 1.0.1 needs a system token the module can only take as a static value, and its group list carries no members (spike 1.9) |
| `team-tenancy.idp-credentials-current` | PASS | 0s |  |
| `team-tenancy.authz-allow` | PASS | 0s |  |
| `team-tenancy.authz-deny` | PASS | 0s |  |
| `team-tenancy.delete-guard` | PASS | 0s |  |
| `team-tenancy.scope-guard` | PASS | 0s |  |
| `team-tenancy.project-type-guard` | PASS | 0s |  |
| `team-tenancy.least-privilege` | PASS | 0s |  |
| `team-tenancy.unchanged` | PASS | 0s |  |
| `policy-guardrails.gatekeeper-ready` | PASS | 0s |  |
| `policy-guardrails.policies-enforced` | PASS | 1s |  |
| `policy-guardrails.webhooks-fail-open` | PASS | 0s |  |
| `policy-guardrails.scope-env-labels` | PASS | 0s |  |
| `policy-guardrails.scope-cells-labelled` | PASS | 0s |  |
| `policy-guardrails.scope-ignore-label` | PASS | 0s |  |
| `policy-guardrails.demo-required-labels` | PASS | 0s |  |
| `policy-guardrails.schema-rejects-bad-parameter` | PASS | 0s |  |
| `policy-guardrails.deny-vulnerable-image-deployment` | PASS | 0s |  |
| `policy-guardrails.deny-vulnerable-image-rollout` | PASS | 0s |  |
| `policy-guardrails.deny-missing-commit-sha-deployment` | PASS | 0s |  |
| `policy-guardrails.deny-missing-commit-sha-rollout` | PASS | 0s |  |
| `policy-guardrails.deny-unknown-commit-sha` | PASS | 0s |  |
| `policy-guardrails.deny-root-container-deployment` | PASS | 0s |  |
| `policy-guardrails.deny-root-container-rollout` | PASS | 0s |  |
| `policy-guardrails.deny-root-pod` | PASS | 0s |  |
| `policy-guardrails.deny-plain-deployment-in-production` | PASS | 0s |  |
| `policy-guardrails.deny-rollout-without-strategy` | PASS | 0s |  |
| `policy-guardrails.deny-replicaset-in-production` | PASS | 0s |  |
| `policy-guardrails.deny-bare-pod-in-production` | PASS | 0s |  |
| `policy-guardrails.deny-cell-label-override` | PASS | 0s |  |
| `policy-guardrails.allow-replicas-zero-in-production` | PASS | 0s |  |
| `policy-guardrails.allow-deployment-outside-production` | PASS | 0s |  |
| `policy-guardrails.deny-scale-parked-deployment` | PASS | 0s |  |
| `policy-guardrails.denial-event` | PASS | 0s |  |
| `policy-guardrails.denial-logged` | PASS | 0s |  |
| `policy-guardrails.scope-system-namespace` | PASS | 0s |  |
| `policy-guardrails.scope-config-safety-net` | PASS | 0s |  |
| `policy-guardrails.audit-clean` | PASS | 1s |  |
| `policy-guardrails.example:cell-labels/allowed-free-form-label.yaml` | PASS | 0s |  |
| `policy-guardrails.example:cell-labels/allowed-no-namespace-labels.yaml` | PASS | 0s |  |
| `policy-guardrails.example:cell-labels/denied-environment-label-override.yaml` | PASS | 0s |  |
| `policy-guardrails.example:cell-labels/denied-ignore-label.yaml` | PASS | 0s |  |
| `policy-guardrails.example:cell-labels/denied-other-openchoreo-label.yaml` | PASS | 0s |  |
| `policy-guardrails.example:cell-labels/denied-platform-label.yaml` | PASS | 0s |  |
| `policy-guardrails.example:code-coverage/allowed-boundary.yaml` | PASS | 0s |  |
| `policy-guardrails.example:code-coverage/allowed-deployment.yaml` | PASS | 0s |  |
| `policy-guardrails.example:code-coverage/allowed-rollout.yaml` | PASS | 0s |  |
| `policy-guardrails.example:code-coverage/allowed-unpoliced-namespace.yaml` | PASS | 0s |  |
| `policy-guardrails.example:code-coverage/denied-deployment-low-coverage.yaml` | PASS | 0s |  |
| `policy-guardrails.example:code-coverage/denied-deployment-missing-sha.yaml` | PASS | 0s |  |
| `policy-guardrails.example:code-coverage/denied-deployment-unknown-sha.yaml` | PASS | 0s |  |
| `policy-guardrails.example:code-coverage/denied-rollout-low-coverage.yaml` | PASS | 0s |  |
| `policy-guardrails.example:code-coverage/denied-rollout-missing-sha.yaml` | PASS | 0s |  |
| `policy-guardrails.example:code-coverage/denied-rollout-unknown-sha.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/allowed-deployment-replicas-zero.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/allowed-deployment-staging.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/allowed-deployment-system.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/allowed-pod-owned-by-replicaset.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/allowed-replicaset-owned-by-rollout.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/allowed-rollout-blue-green.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/allowed-rollout-canary.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/allowed-rollout-workload-ref.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/denied-bare-pod-in-production.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/denied-deployment-in-production.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/denied-pod-non-controller-owner.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/denied-pod-owned-by-configmap.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/denied-replicaset-in-production.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/denied-replicaset-non-controller-owner.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/denied-replicaset-owner-of-another-group.yaml` | PASS | 0s |  |
| `policy-guardrails.example:require-rollout/denied-rollout-no-strategy.yaml` | PASS | 0s |  |
| `policy-guardrails.example:required-labels/allowed-labelled.yaml` | PASS | 0s |  |
| `policy-guardrails.example:required-labels/allowed-out-of-scope.yaml` | PASS | 0s |  |
| `policy-guardrails.example:required-labels/denied-unlabelled.yaml` | PASS | 0s |  |
| `policy-guardrails.example:root-prevention/allowed-container-overrides-pod.yaml` | PASS | 0s |  |
| `policy-guardrails.example:root-prevention/allowed-deployment.yaml` | PASS | 0s |  |
| `policy-guardrails.example:root-prevention/allowed-pod.yaml` | PASS | 0s |  |
| `policy-guardrails.example:root-prevention/allowed-rollout.yaml` | PASS | 0s |  |
| `policy-guardrails.example:root-prevention/allowed-unpoliced-namespace.yaml` | PASS | 0s |  |
| `policy-guardrails.example:root-prevention/denied-container-overrides-to-root.yaml` | PASS | 0s |  |
| `policy-guardrails.example:root-prevention/denied-deployment-unset-uid.yaml` | PASS | 0s |  |
| `policy-guardrails.example:root-prevention/denied-init-container-root.yaml` | PASS | 0s |  |
| `policy-guardrails.example:root-prevention/denied-pod-privileged.yaml` | PASS | 0s |  |
| `policy-guardrails.example:root-prevention/denied-pod-root.yaml` | PASS | 0s |  |
| `policy-guardrails.example:root-prevention/denied-rollout-privileged.yaml` | PASS | 0s |  |
| `policy-guardrails.example:root-prevention/denied-rollout-root.yaml` | PASS | 0s |  |
| `policy-guardrails.example:vulnerability-scan/allowed-deployment.yaml` | PASS | 0s |  |
| `policy-guardrails.example:vulnerability-scan/allowed-digest-and-port.yaml` | PASS | 0s |  |
| `policy-guardrails.example:vulnerability-scan/allowed-exact-reference-key.yaml` | PASS | 0s |  |
| `policy-guardrails.example:vulnerability-scan/allowed-registry-exception.yaml` | PASS | 0s |  |
| `policy-guardrails.example:vulnerability-scan/allowed-rollout-workload-ref.yaml` | PASS | 0s |  |
| `policy-guardrails.example:vulnerability-scan/allowed-rollout.yaml` | PASS | 0s |  |
| `policy-guardrails.example:vulnerability-scan/allowed-unpoliced-namespace.yaml` | PASS | 0s |  |
| `policy-guardrails.example:vulnerability-scan/denied-deployment-unscanned.yaml` | PASS | 0s |  |
| `policy-guardrails.example:vulnerability-scan/denied-deployment-vulnerable.yaml` | PASS | 0s |  |
| `policy-guardrails.example:vulnerability-scan/denied-exact-reference-overrides-repository.yaml` | PASS | 0s |  |
| `policy-guardrails.example:vulnerability-scan/denied-init-container.yaml` | PASS | 0s |  |
| `policy-guardrails.example:vulnerability-scan/denied-parked-deployment-vulnerable.yaml` | PASS | 0s |  |
| `policy-guardrails.example:vulnerability-scan/denied-registry-not-exempt.yaml` | PASS | 0s |  |
| `policy-guardrails.example:vulnerability-scan/denied-rollout-unscanned.yaml` | PASS | 0s |  |
| `policy-guardrails.example:vulnerability-scan/denied-rollout-vulnerable.yaml` | PASS | 0s |  |
| `runtime-security.falco-ready` | PASS | 0s |  |
| `runtime-security.falco-driver` | PASS | 0s |  |
| `runtime-security.rules-loaded` | PASS | 0s |  |
| `runtime-security.sidekick-ping` | PASS | 0s |  |
| `runtime-security.no-exposure` | PASS | 0s |  |
| `runtime-security.system-namespaces-covered` | PASS | 0s |  |
| `runtime-security.guardrails-admit` | PASS | 0s |  |
| `runtime-security.guardrails-audit-clean` | PASS | 0s |  |
| `runtime-security.noise-budget` | PASS | 0s |  |
| `runtime-security.detect-shell-and-root` | PASS | 3s |  |
| `runtime-security.no-shell-alert-without-tty` | PASS | 0s |  |
| `runtime-security.sidekick-counted` | PASS | 0s |  |
| `runtime-security.sidekick-isolated` | PASS | 0s |  |
| `runtime-security.exempt-system-namespace` | PASS | 2s |  |
| `runtime-security.exempt-node-process` | PASS | 2s |  |
| `runtime-security.forwarding` | PASS | 5s |  |
| `observability.module-release` | PASS | 0s |  |
| `observability.single-operator` | PASS | 1s |  |
| `observability.crds` | PASS | 1s |  |
| `observability.workloads-ready` | PASS | 0s |  |
| `observability.memory-limits` | PASS | 0s |  |
| `observability.grafana-health` | PASS | 0s |  |
| `observability.grafana-login` | PASS | 0s |  |
| `observability.datasource` | PASS | 1s |  |
| `observability.dashboards` | PASS | 0s |  |
| `observability.dashboard-queries` | PASS | 1s |  |
| `observability.adapter` | PASS | 0s |  |
| `observability.objects-and-exposure` | PASS | 1s |  |
| `observability.promql-platform` | PASS | 0s |  |
| `observability.guardrail-fit` | PASS | 1s |  |
| `observability.guardrail-audit` | PASS | 0s |  |
| `promql-production.(layer)` | PASS | 0s |  |
| `promql-production.production-namespaces` | PASS | 0s |  |
| `promql-production.production-pods-running` | PASS | 0s |  |
| `promql-production.production-rollouts` | PASS | 0s |  |
| `promql-production.production-canary-rollouts` | PASS | 0s |  |
| `promql-rollouts.(layer)` | PASS | 0s |  |
| `promql-rollouts.argo-rollouts-up` | PASS | 0s |  |
| `promql-rollouts.rollout-info-own-namespace` | PASS | 0s |  |
| `progressive-delivery.rollouts-crds` | PASS | 1s |  |
| `progressive-delivery.controller-available` | PASS | 0s |  |
| `progressive-delivery.dashboard-available` | PASS | 0s |  |
| `progressive-delivery.plugin-version` | PASS | 0s |  |
| `progressive-delivery.dashboard-api` | PASS | 0s |  |
| `progressive-delivery.dashboard-read-only` | PASS | 1s |  |
| `progressive-delivery.dashboard-ingress-policy` | PASS | 0s |  |
| `progressive-delivery.analysis-template` | PASS | 0s |  |
| `progressive-delivery.pod-monitor` | PASS | 0s |  |
| `progressive-delivery.component-type` | PASS | 0s |  |
| `progressive-delivery.agent-rbac` | PASS | 0s |  |
| `progressive-delivery.rollouts-metrics` | PASS | 0s |  |
| `progressive-delivery.production-rollouts-healthy` | PASS | 0s |  |
| `capstone.platform-pods-ready` | PASS | 0s | 49 pods Ready in 14 namespaces |
| `capstone.analysis-wiring` | PASS | 0s | http://openchoreo-observability-prometheus.openchoreo-observability-plane.svc.cluster.local:9091; success-rate of osp-smoke-api = 1 |
| `capstone.production-rollout` | PASS | 0s | dp-team-payments-payments-production-307c1492/osp-smoke-api-production-954f6636 Healthy, commit-sha c515bbd90da6, workloadRef osp-smoke-api-production-954f6636 (replicas 0) |
| `capstone.production-endpoint` | PASS | 0s | http://production-team-payments.openchoreoapis.localhost:19080/osp-smoke-api-http/health: UP, version 0.1.2, buildSha c515bbd90da6 = osp-smoke-api-796979fd89 |
| `capstone.rejects-anonymous` | PASS | 0s | 401 without a token on 1 secured route(s): /greetings/capstone |
| `capstone.rejects-forged-token` | PASS | 0s | forged RS256 token (iss http://thunder.openchoreo.localhost:8180, throwaway key) refused with 401 |
| `capstone.accepts-platform-token` | PASS | 0s | GET /greetings/capstone with a oss-platform-automation token: 200 |
| `capstone.app-request-series` | PASS | 0s | 3 series in dp-team-payments-payments-production-307c1492, each with rollouts_pod_template_hash |
| `capstone.dashboard-lists-rollout` | PASS | 0s | dp-team-payments-payments-production-307c1492/osp-smoke-api-production-954f6636: Healthy, strategy Canary |
| `capstone.grafana-shows-rollout` | PASS | 0s | 4 running pods = 4 ready replicas; rollout_info strategy canary |
| `capstone.image-tags` | PASS | 0s | ghcr.io/u-ways/osp-smoke-api: 4 commit tags, versions 0.1.0, 0.1.1, 0.1.2 |
| `runner.no-residue` | PASS | 0s |  |
