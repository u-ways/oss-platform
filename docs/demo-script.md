# Ten-minute demo script

The live demonstration of the capstone: eleven timed steps, each one `just run-demo <step>` from
the workstation, with what to point at and a fallback when a live step misbehaves. The budgets add
up to 600 seconds; questions follow the ten minutes. `just check` fails when a step here is not a
`just run-demo` step, a live step has no fallback, or the budgets exceed 600 seconds.

The demo starts from a known state that `just prepare-demo` sets up: the demo app's production
Rollout paused at its first canary step, with the release recorded in `releases/` as the canary
over the previous release (while the app has a single release, a canary of that release marked
with `FAULT_EVERY=1000000`), so `promote` ends on the recorded release. The architecture and the map of capstone items are in
[`docs/capstone.md`](capstone.md); the operator guide is [`docs/capstone-demo.md`](capstone-demo.md).

## Prepare (T-30 minutes)

1. `just open-tunnels` in its own terminal (portal, API, applications, observer, Grafana, Rollouts).
2. `just prepare-demo`: resets production to the start state (`just run-demo-step reset`), checks
   the demo app's policy data, checks that the portal, Grafana, the Rollouts dashboard and the
   application gateway answer through their tunnels, runs the fast verify layers that accept the
   paused start state (`docs`, `evidence`, `capstone`) and prints the cue card. It exits 1 and names `just open-tunnels <row>` for anything not ready.
3. Browser tabs: the portal at <http://openchoreo.localhost:8180> (signed in), Grafana at
   <http://localhost:3000> (dashboard "Platform / Workload pods", environment production, and
   "Argo Rollouts"), the Rollouts dashboard at <http://localhost:3100/rollouts> (the production
   namespace of team payments), and `docs/evidence/capstone-proof.md` (or the latest
   `.evidence/capstone/*-prove/report.md`) for fallbacks.
4. A terminal that is a real TTY for the `falco` step.

## Script

| Step | Budget (s) | Command | Show | Fallback |
| --- | --- | --- | --- | --- |
| `overview` | 30 | `just run-demo overview` | Terminal: the planes in one screen, then the masterplan's page 2 | — |
| `verify` | 25 | `just run-demo verify` | Terminal: the rubric and `RESULT: PASS` line of the newest complete `just verify` | Open the report it names, or the committed evidence |
| `denials` | 40 | `just run-demo denials` | Terminal: three denials in production, each message naming the fix | The `policy-guardrails.deny-*` rows of `docs/evidence/capstone-proof.md` |
| `falco` | 35 | `just run-demo falco` | Terminal: a root shell in a watched pod, `id`, `exit`, then the shell and root alerts | `just show-alerts 15m falco-test` |
| `teams` | 35 | `just run-demo teams` | Terminal: the label stripped from `team-catalogue` and restored, with the seconds it took | The `team-lifecycle.*` rows of the evidence |
| `golden-path` | 45 | `just run-demo golden-path` | Terminal and portal: the repository from the template, its CI, `osp app list` with team payments | The `golden-path-run.*` rows of the evidence |
| `canary` | 45 | `just run-demo canary` | Rollouts dashboard: paused at 25%; terminal: about one in four answers from the canary | `just get-rollout osp-smoke-api team-payments` |
| `promote` | 115 | `just run-demo promote` | Rollouts dashboard: 50%, 75%, then Healthy; Grafana: pods by ReplicaSet | `just promote-rollout osp-smoke-api team-payments --full` |
| `abort` | 60 | `just run-demo abort` | Rollouts dashboard: a new canary, the abort, every pod back on stable | `just abort-rollout osp-smoke-api team-payments` |
| `auto-abort` | 140 | `just run-demo auto-abort` | Start it first, then Grafana's pods-by-ReplicaSet panel and the AnalysisRun failing on the dashboard | The `drill.auto-abort-on-errors` row of the evidence |
| `wrap-up` | 30 | `just run-demo wrap-up` | Terminal: next steps; then the retrospective | — |

## Notes

- `just run-demo` with no step lists the steps. `reset` is untimed: it brings production back to
  the start state after a rehearsal.
- The `falco` step keeps the presenter's terminal attached, so the delegated shell has a TTY and
  the interactive-shell rule fires; type `id` and `exit`.
- Splits follow replica counts (four pods), so "about one in four" is approximate.
- The 2026-12-02 rehearsal took 4m54s for all eleven commands. The ten-minute budget
  also allows time to narrate and show the dashboards. Falco reported both the interactive shell
  and the root process. Measured command times were `overview` 0.1s, `verify` 0.1s, `denials` 1.4s, `falco` 15.3s, `teams` 11.7s, `golden-path` 2.5s, `canary` 1.9s, `promote` 99.3s, `abort` 45.7s, `auto-abort` 116.2s, `wrap-up` 0.2s.
