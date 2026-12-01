# Tasks

Every task ends with `just check` green. The tests that prove a task's scenarios land in the same
task. Tasks marked "live" also need a run on the server (`OSS_PLATFORM_SERVER=u-server`) against
the k3d cluster `oss-platform`. Section numbers such as D10 point to `design.md`.

## 1. Spikes and interfaces (on the real server, before any recipe)

- [x] 1.1 Confirm the names in the design's Context table against the merged code of the earlier
  changes, and update the design if one differs:
  - how `scripts/on-server.sh` resolves a layer's script (layer folder or top level, D16);
  - `scripts/lib/report.sh`'s `skip_check` and `VERIFY_ROWS` rows (add-platform-foundation);
  - the name of the bring-up recipe;
  - that `add-progressive-delivery` and `add-runtime-security` made the edits listed in the
    proposal ("Required edits in other changes").

  Verify with `openspec validate add-observability --strict`.
- [x] 1.2 Spike, live: `helm pull` both charts at the pinned versions with the pinned Helm 4.3.2,
  and run `sha256sum` on the archives. Verify that they match `916446da…3d56858` and
  `1b6922e3…77b38f62`. If they differ, record the archive digests that `helm pull` produces and
  why, and keep the sha256 check on the archive file.
- [x] 1.3 Spike, live: confirm the registry's `grafana` row (3000, 30030, 3000) and that k3d
  publishes it on `127.0.0.1` only, with `curl -s 127.0.0.1:3000` against a throwaway NodePort
  probe on 30030, and that the registry has no `prometheus` or `alertmanager` row.
- [x] 1.4 Spike, live: install the module with the D2 overlay, then make sure the core's
  observability-plane NetworkPolicy is present (from `add-openchoreo-core`, or a temporary copy)
  and apply `allow-prometheus-api`. Verify each of these:
  - a query through the API server service proxy succeeds;
  - the adapter stays Ready;
  - `up{endpoint="reloader-web"}` is 1;
  - a throwaway Grafana in `monitoring` reports its data source as healthy;
  - creating and deleting a throwaway PrometheusRule succeeds (the API server reaches the
    operator's admission webhook).

  If node-originated traffic is dropped, apply the `ipBlock` fallbacks (design, Risks) and record
  them in D9.
- [x] 1.5 Spike, live: the Grafana chart 14.6.1 (Grafana 13.3.2) with the D4 values. Verify each of these:
  - the loader starts while `falco-system` does not exist, with no 403 restarts;
  - `grafana_folder` creates folders;
  - the start-up logs show no plugin downloads (`plugins.preinstall_disabled`);
  - the distroless image starts with a read-only root filesystem;
  - one instant query through `/api/datasources/proxy/uid/prometheus/api/v1/query` with the
    generated credentials returns `success` (if not, switch D10 to `POST /api/ds/query`);
  - five logins with a wrong password for `admin` make the correct password fail with 401, and
    deleting the pod clears the lockout.

  Record any value key that has to change, and Grafana's idle working set for D14.
- [x] 1.6 Spike, live: deploy one sample component through OpenChoreo to `development` (production
  admits only Rollouts, which `add-progressive-delivery` brings). Verify that the data-plane
  namespace carries `openchoreo.dev/environment` and that `kube_namespace_labels` exposes it as
  `label_openchoreo_dev_environment`. Record whether pods also carry the label. If namespaces lack
  it, switch the `production` checks and the dashboard variable to the pod label, and update the
  design.
- [x] 1.7 Spike, live:
  - Install the module with upstream defaults, as OpenChoreo's upstream script would.
  - Run the overlay upgrade. Verify that `helm list -A` shows one release at revision 2, and that
    Prometheus kept its PVC.
  - Record the labels of every running pod of the layer and confirm that the D11 layer
    selectors match all of them and no pod of another layer.
  - Record the operator-default config-reloader resources and the idle working set of every
    container in D14. If the operator uses more than 70% of 60Mi, raise its limit.

## 2. Pins, tools and the offline check

- [x] 2.1 Add the D13 keys to `versions.env`, promtool to `TOOLS_CHECK` and its row to the
  `install-tools.sh` table. Verify with `just install-tools` (checksum verified, second run
  downloads nothing) and the versions lint in `just check`.
- [x] 2.2 Write `scripts/observability/lib.sh`: constants (namespaces, release names, Prometheus
  URL, the D11 layer selectors), port-registry lookup by column name, `fetch_charts` (`helm pull`
  into `~/.cache/oss-platform/charts/`, then `sha256sum -c`), `render_module` and
  `render_grafana` (bare-hex `image.sha`). Add `tests/observability/lib.bats` for the registry
  lookup, a missing row, a checksum mismatch that exits before any further command, and the
  stripped digest prefix.
- [x] 2.3 Write `scripts/observability/check-observability.sh` with D12 item 1 (pins, one promtool
  pin) and item 11 (`bats tests/observability`, failing on zero tests), reporting through
  `report.sh`. Add the recipe `check-observability` to `just check`. Add
  `tests/observability/check-observability.bats` (calling the script with `--no-bats`) with
  fixtures for a malformed digest, a second promtool pin and an empty test directory. Verify that
  each fixture fails with its named check and that the real tree passes.

## 3. Metrics backend

- [x] 3.1 Write `platform/observability/metrics-values.yaml` (D2) and D12 items 2 and 3 (chart
  fetch, module render assertions including the allowlist superset, the namespace label keys, no
  NodePort Service and the pod template label). Add fixtures for a non-empty PodMonitor selector,
  a dropped upstream allowlist entry and a missing memory limit. Verify that each fixture fails
  and the real tree passes.
- [x] 3.2 Add `platform/observability/guard-patterns.txt` and D12 item 9 (single-stack guard), with
  fixture files that reference `kube-prometheus-stack` in a `.sh` and a `.py` file outside the
  layer's folders. Verify that the fixtures fail and name the file, and that the real tree passes.
- [x] 3.3 Write `scripts/observability/install-observability.sh` steps 1 to 4 (D15) and the server
  recipe `install-observability`. Add `tests/observability/install-observability.bats`, with
  stubbed helm and kubectl, for: a checksum mismatch exits before any `helm upgrade`; the steps
  and waits run in order with their timeouts; a missing StatefulSet fails after the 5-minute poll
  and is named; no secret value in the output. Live: the install leaves both StatefulSets rolled
  out, the PVCs `Bound` and the CRDs established, and on the spike 1.7 cluster it upgrades the
  existing release in place.
- [x] 3.4 Write ADR `docs/adr/NNN-reuse-openchoreo-metrics-module.md` (decision D1, the D3
  ownership, the alternatives) and add it to the ADR index. Start `docs/observability.md` with
  "Metrics backend": the Prometheus URL and proxy path, monitor conventions (no `release` label,
  `app.kubernetes.io/managed-by: oss-platform`, `honorLabels` only for exporters that report other
  namespaces), retention and storage. Verify that `just check-lint` passes (ADR index, links).

## 4. PromQL checks and runner

- [x] 4.1 Write `platform/observability/promql-checks.yaml` (D10) and the schema part of D12 item
  8. Add fixtures for a duplicate name, a bad `expect`, an undefined `{{param}}` and a missing set.
  Verify that each fixture fails and that the real file passes.
- [x] 4.2 Write `scripts/observability/promql.sh` (`query`, `check`, `list`; transports `grafana`
  and `apiserver`; set-level polling; `OBS_WINDOW`; required parameters) and
  `tests/observability/promql.bats`, with stubbed curl and kubectl and recorded API responses in
  `fixtures/`, for: PASS; a value outside the expectation; no data, an ambiguous result and NaN; a
  failing set that ends within its window plus one interval; an unknown set (exit 2, sets listed);
  a missing `team` parameter (exit 2, named); `name=value` arguments taking precedence over
  `OBS_PARAM_<NAME>`; a parse error from `query` (exit 1); parameter
  substitution and unsafe values; no credentials in any recorded argument.
- [x] 4.3 Add the promtool part of D12 item 8: the generated rules file of every check query, and
  the generator that turns `tests/observability/promql/cases.yaml` into a promtool test file with
  the shipped expressions. Add the check cases (production pods, staging ignored, 4 running pods,
  canary Rollout, Rollout without `honorLabels`, no production namespace, team namespace,
  `scrape-targets-down`). Verify that `just check` runs them and that a deliberately broken query
  in a fixture fails.
- [x] 4.4 Write `verify-promql.sh` and `query-prometheus.sh` with their bats files, and the server
  recipes `verify-promql set *params` and `query-prometheus expr` (the latter with positional arguments).
  Live, with `PROMQL_VIA=apiserver`:
  - `just query-prometheus 'count by (namespace) (kube_pod_info)'` prints one line per namespace
    and exits 0;
  - `just query-prometheus 'sum(('` exits 1 with the parse error;
  - `just verify-promql platform` passes every check except `grafana-scraped` (Grafana arrives in
    section 6);
  - `just verify-promql nope` exits 2.
- [x] 4.5 Add "PromQL checks" to `docs/observability.md`: the file format, the sets, parameters,
  the transports, how later layers add a set, and a cookbook of the platform queries. Verify that
  `just check-lint` passes and that every recipe named in the doc exists.

## 5. Network access and exposure

- [x] 5.1 Write `networkpolicy-prometheus-api.yaml` and `scrape-access-networkpolicy.yaml` (D9).
  Write `scripts/observability/render-manifests.sh` (every applied object under
  `platform/observability/`; later tasks add their files) with
  `tests/observability/render-manifests.bats`, and install step 5 (D15). Add D12 item 5, with
  fixtures for a wrong pod selector, an extra source namespace and a scrape-access policy without
  the `openchoreo.dev/component` selector. Verify that the fixtures fail and the real files pass.
  Live: after `just install-observability`, on the server (environment variables do not travel
  through delegation), `PROMQL_VIA=apiserver just verify-promql platform`
  still passes the backend checks, and the adapter stays Ready.
- [x] 5.2 Add the registry check to `check-observability`: no `prometheus` or `alertmanager` row
  and no row for port 9090, 9091 or 9093, with a fixture that adds a `prometheus` row. Regenerate
  `docs/access.md` with `just show-ports --markdown` once the `grafana` row's `check` URL is
  confirmed. Verify that the fixture fails, the real tree passes, and the foundation's static test
  still passes.
- [x] 5.3 Add "Access" and "Scrape access" to `docs/observability.md`: Grafana Explore and
  `just query-prometheus` instead of a Prometheus UI; when to apply the template, why it never
  isolates a pod, that `add-progressive-delivery`'s component type renders it, and that team cells
  render the same canonical policy from `add-team-tenancy`'s project type. Verify that `just check-lint` passes.

## 6. Grafana

- [x] 6.1 Write `clusterrole-dashboard-reader.yaml` and `grafana-values.yaml` (D4), and add D12
  item 4 (the Grafana render assertions). Add fixtures for a NodePort that differs from the
  registry, a role that grants `secrets`, a missing image digest, a digest passed with its
  `sha256:` prefix, persistence switched on, a loader without a memory limit and an Ingress.
  Verify that the fixtures fail and the real tree passes.
- [x] 6.2 Add install steps 6 and 7 (D15), `show-grafana-password.sh` (`secret_value`) with its bats
  file, the server recipe `show-grafana-password` and the workstation recipe `open-grafana`
  (`just open-tunnels grafana`). Extend `install-observability.bats` so the password never appears
  in the output or in arguments. Live:
  - on the workstation, `just open-grafana` and `curl -s localhost:3000/api/health` report database
    ok and version 13.3.2;
  - anonymous `/api/search` gets 401, and the generated password gets 200 from `/api/user`;
  - `just verify-promql platform` (Grafana transport) passes every check, including
    `grafana-scraped`.
- [x] 6.3 Add "Grafana" to `docs/observability.md`: how to open it, the password, the login lockout
  and its remedy, no persistence and why, and the read-only data source. Verify that
  `just check-lint` passes.

## 7. Dashboards

- [x] 7.1 Write `dashboards/workload-pods.json` (D7: four variables, nine panels, `schemaVersion`
  41) and its ConfigMap rendering (label `grafana_dashboard: "1"`, annotation `grafana_folder:
  Platform`). Add D12 item 7 for our dashboard (valid JSON, datasource variable, `$namespace` in
  every target). Its expressions join the promtool syntax check. Add the panel cases to
  `cases.yaml`: production-only series, Running pods equal to `production-pods-running`, two
  ReplicaSets for a canary, and the Namespaces panel for one team. Verify with `just check`. Live:
  the dashboard opens in folder Platform, and with environment `development` it lists only the
  spike 1.6 namespace.
- [x] 7.2 Write `scripts/observability/update-rollouts-dashboard.sh`, its bats file (stubbed curl:
  prints the sha256, refuses a non-tag version) and its recipe. Vendor
  `dashboards/argo-rollouts.json` at `ARGO_ROLLOUTS_VERSION`. Add the `NOTICE` entry and
  `LICENSES/Apache-2.0.txt`. Add D12 item 7 for the Argo file (sha256 pin, NOTICE with the
  version, licence file), with fixtures for an edited file and a missing NOTICE. Verify that the
  fixtures fail and the real tree passes.
- [x] 7.3 Live: both dashboards are in Grafana (`osp-workload-pods` in Platform, `9zNpieqik` in
  Delivery). Add "Dashboards" to `docs/observability.md`: the ConfigMap contract (label, folder
  annotation, the two namespaces) and how to add one. Verify that `just check-lint` passes.

## 8. Argo Rollouts monitoring

- [x] 8.1 Write `servicemonitor-argo-rollouts.yaml` (D8), D12 item 6, and D12 item 10 (ownership
  guard). Add fixtures for a missing `honorLabels`, a wrong selector, a second ServiceMonitor for
  `argo-rollouts-metrics` elsewhere and a second JSON file with uid `9zNpieqik`. Verify that the
  fixtures fail and name the file, and that the real tree passes. Live: `just install-observability`
  succeeds while `argo-rollouts` does not exist, and the ServiceMonitor is in `monitoring`.
- [x] 8.2 Record the hand-off in `docs/observability.md` and in the Proof cell of row `M8-9` of
  `docs/capstone.md`: the
  `rollouts` and `production` sets are proved offline here (tasks 4.3 and 7.1), and live by
  `add-progressive-delivery`'s drill and `add-capstone-demo`'s `grafana-production-pods` and
  `rollouts-metrics` checks, which run `just verify-promql rollouts` and
  `just verify-promql production`. Verify that `just check-lint` passes and that the promtool cases
  for both sets run in `just check`.

## 9. Verification, live tests and removal

- [x] 9.1 Write `scripts/observability/verify-observability.sh` with D11 items 1 to 5, 11 and 12
  and the recipe `verify-observability`, reporting through the foundation's `report.sh`
  (`check`, `skip_check`, `VERIFY_ROWS` rows). Add `tests/observability/verify-observability.bats` (stubbed kubectl and helm)
  for PASS and FAIL of each item, including a Service of the module made NodePort and a CRD
  annotation compared without the `v`. Live: the items pass on a healthy cluster.
- [x] 9.2 Add D11 items 6 to 10 (Grafana health, login without a wrong password, data source,
  dashboards, dashboard query lint). Extend the bats file: no recorded curl call carries a password
  other than the Secret's; the lint's interval, millisecond and second substitutions; a Loki target
  is skipped; a FAIL line names the dashboard, panel and ConfigMap namespace. Live: the items pass.
- [x] 9.3 Add D11 items 13 to 15 (PromQL with fallback, guardrail fit, Gatekeeper audit). Extend the
  bats file: the fallback when health or login fails; a root pod without the layer's labels is
  ignored; SKIP without the Gatekeeper API. Live:
  - on a healthy cluster the command exits 0;
  - with `kubectl scale deploy/grafana -n monitoring --replicas=0` it prints FAIL for the Grafana
    items and for `grafana-scraped`, PASS for every other `platform` check through the API server
    transport, and exits 1;
  - scale Grafana back and re-verify.
- [x] 9.4 Write `scripts/observability/test-observability.sh` and the recipe `test-observability`
  with the trap clean-up and D11 steps 1 to 3 (default password once, provisioned dashboard
  refused, loader self-test) and step 8 (restart). Add its bats file for the step order (the
  `admin:admin` request comes before the restart, exactly once) and the clean-up on failure. Live:
  it passes, and afterwards neither `obs-selftest` nor the dashboard `obs-selftest` exists.
- [x] 9.5 Add D11 steps 4 to 6 (unlabelled PodMonitor and scrape access with
  `scrape-targets-down`, refusal from another namespace, team visibility), using `PROBE_IMAGE`.
  Live: `just test-observability` passes and cleans up.
- [x] 9.6 Add D11 step 7 (idempotency over the layer's long-running pods). Extend the bats file so a
  restarted pod outside the layer selectors does not fail the step. Live: it passes.
- [x] 9.7 Write `scripts/observability/uninstall-observability.sh` and the recipe
  `uninstall-observability` (D15). Add its bats file for the refusal while a
  ClusterObservabilityPlane exists and no `--force` is given, PVCs kept without `--purge-data`, and
  PVCs deleted with it. Live: `just uninstall-observability --force` (needed because
  `add-openchoreo-core` always creates the ClusterObservabilityPlane; documented in
  `docs/observability.md`), confirm the Prometheus PVC still exists, then
  `just install-observability` and `just verify-observability` are green again with the PVC
  reused.
- [x] 9.8 Live: with the full platform up and idle, record the per-container working set in the
  D14 table, in a footprint section of `docs/observability.md`. Verify that `stack-memory-gib` is
  below 3 and that `just check-lint` passes.

## 10. Platform integration

- [x] 10.1 Append `install-observability` to the bring-up recipe `create-platform`. As built,
  `add-runtime-security` has not landed, so it follows `apply-policies`, and a comment marks where
  `add-runtime-security` inserts `install-falco` before it and again after it (D16); that change
  proves Falco's dashboard in Grafana and `just query-prometheus 'up{namespace="falco-system"}'`.
  The aggregate `just verify` and its layer registry belong to `add-capstone-demo`, which registers
  this layer with the D11 check names. Live: a bring-up from an empty cluster followed by
  `just verify-observability` reports every check green.
- [x] 10.2 Confirm `monitoring` is in `oss_platform_system_namespaces`. As built,
  `platform/runtime-security/falco/rules/oss-platform-rules.yaml` does not exist yet:
  `add-runtime-security`'s design lists `monitoring` in that list (its D5), and its own tasks prove
  it with `just check` and its live verification. Verify that the design says so.
- [x] 10.3 Update `README.md` (the layout entries for `platform/observability/` and
  `scripts/observability/`, and the roadmap status) and `docs/capstone.md`. In the capstone
  document, the Proof cell of row `M8-9` (Grafana shows the production pods and `rollout_info`)
  names the dashboard, `just verify-promql production`, the ServiceMonitor, uid `9zNpieqik` and
  `just verify-promql rollouts`; the Grafana half of `AREA-1` names `just verify-observability`;
  the team-onboarding check `just verify-promql teams` joins `AREA-3`.
  Verify that `just check-lint` passes.
- [x] 10.4 In `docs/masterplan.drawio` page 2 ("Platform by plane"), relabel the observability
  boxes to "Prometheus (OpenChoreo metrics module, openchoreo-observability-plane)" and "Grafana
  (monitoring, dashboards as code)", and mark Prometheus and Alertmanager as not published. Run
  `just export-diagrams` and commit the PNG. Verify that both labels appear in the exported page
  and that `just check-lint` passes.
- [x] 10.5 Final gate: `just check` is green, `openspec validate add-observability --strict`
  passes, the repository scrub check reports no hits, and `just verify-observability` and
  `just test-observability` are green on the server.

## 11. Review follow-ups

- [x] 11.1 Isolate Grafana for ingress: `networkpolicy-grafana.yaml` (D9) admits only the platform
  Prometheus and addresses outside k3s's pod network, on TCP 3000, and joins the rendered
  manifests. Add it to D12 item 5 (with fixtures for a policy that admits pods and a non-default
  cluster CIDR), to `objects-and-exposure`, and to the self-test's other-namespace step, which now
  also probes Grafana. Live: the tunnel, the API server proxy, the probes after a restart and the
  Prometheus scrape still work, and a pod in `obs-selftest` cannot reach Grafana.
- [x] 11.2 Make the loader self-test sequential (D11 step 3) and add step 9, the self-test target
  gone after the namespace is deleted. Make the fake cluster's throwaway objects behave like a real
  cluster's, so every self-test step passes offline, and add one failing case per step, including
  a replaced or restarted layer pod for the idempotency step.
- [x] 11.3 `objects-and-exposure` lists Ingresses, HTTPRoutes and LoadBalancer Services in
  `monitoring` one kind at a time and reports a failed lookup; the Grafana-down test expects
  `grafana-scraped` to fail through the API server; the install's reconcile and StatefulSet waits
  share one 5-minute deadline and name the StatefulSet; `check-observability` ties
  `PROMTOOL_VERSION` to the rendered Prometheus; the PromQL runner judges each polling round
  against one elapsed time. Verify with `just check`, and live with `just verify-observability`
  and `just test-observability`.

## Workflow follow-up

- Archive the change in the implementation pull request once CI is green
  (`openspec archive add-observability -y`), as the repository's archive guidance requires.
- After archive, confirm that `openspec/specs/observability/spec.md` exists and that
  `openspec validate --all --strict` passes.
