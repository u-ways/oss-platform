# Retrospective

What building this platform taught us, written from the real build (the OpenSpec changes in
[`openspec/changes/archive/`](../openspec/changes/archive/) and their pull requests). Every claim
under "Went well" and "Would change" links its evidence: a check that proves it, a file, an ADR or
a pull request. `just check` fails on a claim without one.

## Went well

- **Every guardrail holds against the platform's own components too.** OpenChoreo, Gatekeeper,
  Falco, Argo Rollouts and the teams controller run under the same policies as the apps, with zero
  audit violations: `policy-guardrails.audit-clean` and `policy-guardrails.scope-system-namespace`
  ([ADR 008](adr/008-scope-guardrails-by-environment-label.md)).
- **Production releases are gradual and reversible by default.** The golden-path component type
  renders production as a canary Rollout over a parked Deployment, so no team writes a Rollout:
  `capstone.production-rollout` ([ADR 011](adr/011-ship-production-as-a-canary-through-workloadref.md)).
- **A failing canary aborts on its own.** The `success-rate` analysis reads the only Prometheus and
  fails safe when a canary cannot be measured: `drill.auto-abort-on-errors`,
  `capstone.analysis-wiring` ([analysis template](../platform/progressive-delivery/analysis/success-rate.yaml)).
- **Teams reconcile from the cluster's state, not from memory.** A deleted namespace, a stripped
  label or a removed member comes back within 30 s, and an unusable source removes nothing:
  `team-lifecycle.drift-repaired`, `team-lifecycle.source-outage-stop`
  ([ADR 013](adr/013-reconcile-teams-with-a-small-in-cluster-controller.md)).
- **One command takes an app from nothing to development.** `osp app create` makes the repository
  from the template, records the owning team, registers the Component and waits for the first
  deployment: `golden-path-run.create` ([ADR 014](adr/014-register-apps-through-the-openchoreo-api-with-the-callers-own-login.md)).
- **Policies cover every workload kind the platform allows.** The CVE and coverage policies also
  judge Rollouts, so the "production runs Rollouts" mandate did not switch the older gates off:
  `policy-guardrails.deny-vulnerable-image-rollout` ([policies/](../policies/README.md)).
- **The proof cannot pass silently.** Each layer's declared checks must report, and the capstone
  map is generated from the same catalogue: `docs.matrix-current`
  ([ADR 016](adr/016-prove-the-platform-with-verify-and-prove.md)).

## Would change

- **Feed admission from the scanner, not from git.** The CVE and coverage data are maps in the
  constraint files, written per release by `just record-policy-data`; signed attestations checked
  at admission would remove the copy step ([policy data](../scripts/capstone-demo/policy_data.py)).
- **Register a resource server for each app in ThunderID.** Client-credentials tokens carry the
  client id as their audience, so the demo app's release bindings override `OIDC_AUDIENCE`
  (design D15 of `add-capstone-demo`); a per-app audience would let the Workload's own value stand
  ([settings](../verify/capstone.toml)).
- **Give app traffic its own least-privilege client.** Every request to the demo app (the capstone
  layer's token checks in each `just verify`, the golden path's endpoint checks and the drill's
  load) carries a token of the admin-bound automation client, and the app's `OIDC_AUDIENCE`
  override accepts that audience, so a compromised or logging tenant pod could replay an admin
  OpenChoreo API token for up to an hour. A ThunderID client with no role, used only to call apps,
  would remove that (`capstone.accepts-platform-token`).
- **Make every layer write rows.** `verify-promql` prints its own table, so the registry runs it as
  an `exit` layer and its checks share one status (`promql-production.production-pods-running`).
- **Pick base images with fewer unfixed findings.** The template's Debian base carries high CVEs
  with no fix released, which the admission count has to leave out
  ([counting rule](../scripts/capstone-demo/policy_data.py)).

## Next steps

- **GitOps for applications**: OpenChoreo with Flux CD, so promotion is a pull request and the
  `releases/` records become the desired state a controller applies, while operators keep owning
  the platform's scaffolding.
- **Admission data from scanner output**: signed scan and coverage attestations, keyed by image
  digest and checked at admission, replacing the static maps and the `record-policy-data` feed.
- **The OpenChoreo build plane**: source-to-image builds in OpenChoreo's workflow plane, replacing
  the split between GitHub Actions builds and anonymous GHCR pulls.
- **A least-privilege client for app traffic** (verify, the golden path and the drill), with its
  own audience on the app's bindings, and a ThunderID resource server per app (see above).
- **A traffic router** (Gateway API weights) so canary steps are exact rather than replica counts.

## Capstone questions

### Q1. Production must use Argo Rollouts: which older guarantees quietly stop working, and how is that fixed here?

The CVE and coverage policies of the course match only Deployments, so a Rollout would skip them.
Here every workload policy matches `argoproj.io/Rollout` too and reads its pod template, and
`just check-policies` fails on a workload constraint that does not; `just verify` proves the
Rollout denials live (`policy-guardrails.deny-vulnerable-image-rollout`,
`policy-guardrails.deny-missing-commit-sha-rollout`).

### Q2. Why does the policy allow a Deployment in production when it has `replicas: 0`?

It is the escape hatch for `workloadRef`: the Rollout takes its pod template from the parked
Deployment, which OpenChoreo keeps rendering. The platform uses it for every app, and the denial
message names it. A parked Deployment cannot be scaled back up (`deny-scale-parked-deployment`).

### Q3. With 4 replicas and no traffic router, what decides the canary split?

Replica counts: at the 25% step one pod of four runs the canary, so the Service sends it roughly a
quarter of new connections. The drill accepts 10–40% of 200 new-connection `/health` requests.
Exact weights need a traffic router.

### Q4. Why does a level-triggered controller repair drift that an edge-triggered one misses?

It compares the published team snapshot with the cluster's actual objects on every pass, so a
deleted namespace or a stripped label is a difference it repairs; the course operator compared
only with its own memory. It also stops when its source is missing, empty or invalid, instead of
reading that as "no teams" (`team-lifecycle.source-outage-stop`).

### Q5. An operator and a GitOps tool fight over the same objects. What is the answer here?

Give each object one owner. The teams controller owns team scaffolding (namespaces, projects,
bindings, groups, quotas); OpenChoreo owns what it renders from Components and release bindings;
`releases/` records production for people to review. GitOps for applications is a next step, and
would own the release bindings, never the scaffolding.

### Q6. Leadership wants the platform mandatory. What do we answer?

Mandate only the non-negotiable baseline (admission policies and progressive delivery in
production) and win the rest by being easier: `osp app create` gives a running app in development
from one command. New policies start with a dry run; the guardrails' scoping lets one be tried on
throwaway names first.

## Known limitations

- **CVE entries are copied by hand, one per release.** `just record-policy-data` writes each
  release's counts under its exact image, so a tag without a recorded scan (an older release a
  rollback re-binds before its entry exists) is denied; the copy from CI to git is still a manual,
  reviewed step (design D8).
- **Unfixed findings are not counted.** Admission counts every critical finding but only the high
  findings that have a fix, because the template's Debian base carries high findings with no fix
  released.
- **Replica-count traffic split.** Canary weights move in quarters and the split is approximate.
- **App traffic uses the admin-bound automation client.** The capstone layer (server), the golden
  path (whose token is held on the workstation and sent through the `apps` tunnel) and the drill
  (server) call the demo app with its tokens, and the demo app accepts them; tokens are redacted from
  every log and last an hour.
- **Portal Groups show ownership only.** The controller publishes [team names](team-tenancy.md#portal-team-owners)
  and ThunderID keeps membership. `team-tenancy.portal-groups` checks owner links in the live
  catalogue. A person still checks the app in the browser (`golden-path.portal-shows-app`).
- **Teams are created as code.** The [linked view and CLI](team-tenancy.md#team-journey)
  prepare one file for review. The timed exception is limited to an authorised lab rehearsal.
