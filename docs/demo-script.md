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

Use the usual workstation checkout for the main demo and a dedicated worktree for the
[team walkthrough](#team-walkthrough). Reports in `.evidence/` belong to each checkout.

1. Run `just open-tunnels` in its own terminal (portal, API, applications, observer,
   Grafana, Rollouts). The full demo uses the installed CLI. On a new workstation,
   [install it](osp-cli.md#install) with `just install-osp` and check the
   [logins](osp-cli.md#before-you-begin), including `just login-occ`. Check
   `just run-demo verify` in the main checkout. For a fresh complete report, run
   `just verify` while production is still Healthy, before the reset.
2. Run `just prepare-demo`. It resets production to the start state (`just run-demo-step reset`), checks
   the demo app's policy data, checks that the portal, Grafana, the Rollouts dashboard and the
   application gateway answer through their tunnels, runs the fast verify layers that accept the
   paused start state (`docs`, `evidence`, `capstone`) and prints the cue card. A failed
   tunnel check names `just open-tunnels <row>`. These checks leave the complete report
   and the separate Teams preflight to the presenter.
3. Browser tabs: the portal at <http://openchoreo.localhost:8180> (signed in), Grafana at
   <http://localhost:3000> (dashboard "Platform / Workload pods", environment production, and
   "Argo Rollouts"), the Rollouts dashboard at <http://localhost:3100/rollouts> (the production
   namespace of team payments), and `docs/evidence/capstone-proof.md` (or the latest
   `.evidence/capstone/*-prove/report.md`) for fallbacks.
4. A terminal that is a real TTY for the `falco` step.
5. Prepare the [team walkthrough](#team-walkthrough) in separate terminals. Finish its
   preflight before starting the clock. Have a redacted successful rehearsal to hand if one
   exists. Leave the live step unproven without permission and access to the lab.

## Script

| Step | Budget (s) | Command | Show | Fallback |
| --- | --- | --- | --- | --- |
| `overview` | 20 | `just run-demo overview` | Terminal: the planes in one screen, then the masterplan's page 2 | — |
| `verify` | 15 | `just run-demo verify` | Terminal: the rubric and `RESULT: PASS` line of the newest complete `just verify` | Open the report it names, or the committed evidence |
| `denials` | 20 | `just run-demo denials` | Terminal: three denials in production, each message naming the fix | The `policy-guardrails.deny-*` rows of `docs/evidence/capstone-proof.md` |
| `falco` | 30 | `just run-demo falco` | Terminal: a root shell in a watched pod, `id`, `exit`, then the shell and root alerts | `just show-alerts 15m falco-test` |
| `teams` | 135 | `just run-demo teams` | Create Demo Orbit in Teams, inspect the API, CLI, controller and cells, confirm deletion and show cleanup | State what is pending. Show the last successful portal recording if available. Finish cleanup separately. |
| `golden-path` | 25 | `just run-demo golden-path` | Terminal and portal: the repository from the template, its CI, `osp app list` with team payments | The `golden-path-run.*` rows of the evidence |
| `canary` | 25 | `just run-demo canary` | Rollouts dashboard: paused at 25%; terminal: about one in four answers from the canary | `just get-rollout osp-smoke-api team-payments` |
| `promote` | 115 | `just run-demo promote` | Rollouts dashboard: 50%, 75%, then Healthy; Grafana: pods by ReplicaSet | `just promote-rollout osp-smoke-api team-payments --full` |
| `abort` | 60 | `just run-demo abort` | Rollouts dashboard: a new canary, the abort, every pod back on stable | `just abort-rollout osp-smoke-api team-payments` |
| `auto-abort` | 135 | `just run-demo auto-abort` | Start it first, then Grafana's pods-by-ReplicaSet panel and the AnalysisRun failing on the dashboard | The `drill.auto-abort-on-errors` row of the evidence |
| `wrap-up` | 20 | `just run-demo wrap-up` | Terminal: next steps; then the retrospective | — |

## Team walkthrough

The Teams view opens from the signed-in portal in a separate tab. The workstation
observer reads the API through `osp` and never submits a change. The presenter checks
navigation and visual agreement. Exclude the pairing terminal and credentials from
recordings.

To practise [without publishing](team-tenancy.md#live-preview), start
`just serve-teams` in review mode. Follow the portal link, pair and preview Demo
Orbit. In another terminal in the same checkout, compare the diff with
`just run-osp team create demo-orbit --display-name "Demo Orbit" --codeowner u-ways --dry-run`.
Choose **Cancel** in the browser and refresh to check that the team is still absent.
Save the observer commands below for a full authorised run.

### Before the clock

[ADR 017](adr/017-limit-team-publication-to-one-reviewed-lab-rehearsal.md) covers only
[Demo Orbit](../platform/team-tenancy/demo-orbit.yaml). For each session, get the lab
owner's permission for that target, the exact addition and its removal. Check the
[deployed portal and controller](team-tenancy.md#open-teams). Keep other publishers,
`just test-team-tenancy` and `just prove-capstone` out of this window.

Create a dedicated clean worktree at the reviewed revision of `origin/main`.

```sh
git fetch origin main
git worktree add --detach ../oss-platform-team-demo origin/main
cd ../oss-platform-team-demo
unset OSP_PLATFORM_DIR
just install-tools
```

Use this worktree with `OSP_PLATFORM_DIR` unset in all three Teams terminals. A new
worktree has no local `.env`. Check `OSS_PLATFORM_SERVER` and `OSS_PLATFORM_REMOTE_DIR`
against the [workstation settings](../.env.example) before connecting. Keep those
settings on the workstation. Run `just inspect-team-state` and compare `target` with
the authorised lab's `kube-system` UID. Stop on a mismatch or if `demo-orbit` is occupied.

Check the [workstation tools and logins](osp-cli.md#before-you-begin), including the
owner's GitHub login, `just install-desk-tools` and `just login-occ`. Reuse the full
demo's `just open-tunnels` session, or start `just open-portal` for a standalone
rehearsal. Open the tunnel before signing in and keep just one session on these ports.

A few minutes before the show, start `just serve-teams --lab <authorised-UID>` in
a private terminal. In another, start `just run-demo teams` and wait at the prompt
after `osp doctor` and `just verify-teams`. Keep the companion running. The one-time
code expires in five minutes. If preflight runs long, follow the portal link and
pair privately during preparation. Keep the paired tab open for the 30-minute session.

### On the clock

1. Press Enter. From <http://openchoreo.localhost:8180> follow **Create → Import to
   Catalog → Support → Teams**. Leave the import form blank. The
   [catalogue graph](http://openchoreo.localhost:8180/catalog-graph) also has
   **Support → Teams**. Pair privately with the one-time code or return to the tab
   you paired earlier. Compare the original teams in **Teams API response**, the table
   and `just run-osp team list --live --format json`.
2. Choose **Create team**. Enter `demo-orbit`, `Demo Orbit` and `u-ways`. Preview
   the single file, then submit. Show `teams/demo-orbit.yaml`, the changed source
   hash, the namespace creation log and `just show-team-status --json`.
3. Match `team-demo-orbit` in OpenChoreo, Kubernetes and the CLI. The observer shows
   the UID, `oss-platform.dev/team=demo-orbit` and
   `app.kubernetes.io/managed-by=oss-platform-teams`. From publication allow 30 s
   for the namespace, project, access and group and 120 s for the three Ready cells.
4. Wait for **Ready** and the observer's deletion cue. Choose **Delete**, check the
   namespace, type `demo-orbit`, preview and confirm. From publication allow 30 s
   for revocation and deletion to start.
   **Deleting** remains pending. Allow another 180 s for the namespace and observed
   cells to disappear.
5. Refresh the table and API, repeat the live list and use **Back to OpenChoreo**.
   Confirm absence in the namespace picker. Show the restored hash and the controller
   pass after deletion. Let the observer finish the clean worktree, resource identity
   and `just verify-teams` checks even if the presentation has moved on.

At 135 s report any pending stage and use the last successful portal recording if
available. A timeout leaves cleanup outstanding. Keep the session open, inspect
`just show-team-status --json` and follow the [team guide](team-tenancy.md#team-journey).
Report actual completion separately. Never use a stale full snapshot for recovery.

### CLI rehearsal

After full cleanup, stop the companion. Start `just serve-teams --lab <authorised-UID>`
again for a fresh authorised session on the **same lab target** in the same clean
worktree. Pair the browser again.
Run `just run-demo teams cli` as the observer. In a third
terminal, submit the following commands at the matching cues. Compare the paired portal
table, API response and CLI at each stage. Check that the new namespace UID differs.

```sh
just run-osp team create demo-orbit --display-name "Demo Orbit" --codeowner u-ways
just run-osp team list --live --format json
# Wait for Ready and the deletion cue.
just run-osp team delete demo-orbit --confirm demo-orbit
```

Keep the redacted `.evidence/capstone/*-teams-portal/` and `*-teams-cli/` reports.
From this worktree, `just verify evidence` reads the latest report for each client.
The [operator guide](capstone-demo.md#the-evidence-layer-any) explains the manual
browser check. Live timings for these two rehearsals remain unproven.

## Notes

- `just run-demo` with no step lists the steps. `reset` is untimed: it brings production back to
  the start state after a rehearsal.
- The `falco` step keeps the presenter's terminal attached, so the delegated shell has a TTY and
  the interactive-shell rule fires; type `id` and `exit`.
- Splits follow replica counts (four pods), so "about one in four" is approximate.
- The 135 s team slot uses spare time from the earlier rehearsal, mainly from the
  overview, verification, denials, golden path and canary views. The 2026-12-02
  rehearsal took 4m54s for all eleven commands, with a label repair in the former
  `teams` slot. The ten-minute budget
  also allows time to narrate and show the dashboards. Falco reported both the interactive shell
  and the root process. Measured command times were `overview` 0.1s, `verify` 0.1s, `denials` 1.4s, `falco` 15.3s, `teams` 11.7s, `golden-path` 2.5s, `canary` 1.9s, `promote` 99.3s, `abort` 45.7s, `auto-abort` 116.2s, `wrap-up` 0.2s.
