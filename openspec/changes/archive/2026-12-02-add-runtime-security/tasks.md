# Tasks

Every task ends with `just check` green and one focused, signed Conventional Commit. Server tasks run
on the server against the `oss-platform` cluster built by the earlier changes. Use the `server` recipe
group's delegation when working from the workstation. Paths and recipe names are the ones in
`design.md` (D13), as confirmed by task 1.1.

## 1. Alignment and spikes (resolve unknowns before building)

- [x] 1.1 Re-read the final designs of bootstrap-repository, add-platform-foundation,
  add-openchoreo-core, add-policy-guardrails, add-observability, add-team-tenancy and
  add-capstone-demo. Confirm every row of the design's "Interfaces we use" table, in particular:
  - `check-justfile`'s final rules: the exact server-recipe body, whether a second group is
    allowed, and whether it requires a `tests/<recipe>.bats` file at the top level;
  - that `on-server.sh` resolves `scripts/<recipe>.sh` (else the single `scripts/*/<recipe>.sh`),
    and that `check-tests` runs `bats --recursive tests`;
  - whether layer recipes live in `just/<layer>.just` imported by the root `justfile`;
  - `versions.env` keys, and that `helm` 4.3.2 (core) and `yq` (bootstrap) are in the tool groups;
  - `require_cluster`, the exact line format of `report.sh`, its `skip_check` and its
    `VERIFY_ROWS` row format (both from add-platform-foundation);
  - the k3d node labels, and the bring-up recipe `create-platform` (add-openchoreo-core) with the
    position of `apply-policies`;
  - the exclusions in `platform/gatekeeper/config.yaml` and the `systemNamespaces` in
    `platform/openchoreo/namespaces.yaml`, and that no workflow plane is installed;
  - the namespaces `monitoring`, `oss-platform-probe`, `oss-platform-teams` and `argo-rollouts`,
    which the foundation's `ensure_namespace` marks `app.kubernetes.io/managed-by=oss-platform`, and the label other layers put on
    throwaway namespaces (`oss-platform.dev/verify`);
  - whether the guardrails still scope by `openchoreo.dev/environment`, and the `gk-demo-*` scope
    of `ns-must-have-gk`;
  - observability's `promql.sh query --via apiserver` output format, the Grafana loader's
    namespaces and `grafana_folder` annotation, and the result of its NetworkPolicy spike 1.4;
  - the check IDs that add-capstone-demo's design expects from this layer, and
    `verify/masterplan-labels.txt` (a later change: record differences there, do not wait for it);
  - that the foundation's port registry has no Falcosidekick UI row.

  Update the table, and any name in this change that differs. Verify that
  `openspec validate add-runtime-security --strict --no-interactive` passes.
  Done 2026-12-02: the table in design.md records each confirmation and difference (recipes are
  `scripts/runtime-security/<recipe>.sh` with no top-level entry scripts; a second group is allowed;
  `create-platform` already held `install-observability` and `install-progressive-delivery`).
- [x] 1.2 Spike: prove the modern eBPF driver inside the k3d node. Install chart 9.2.2 from the
  checksum-verified archive into a scratch release. Set `driver.kind=modern_ebpf` and
  `falcosidekick.enabled=true`, and load one temporary custom rule at WARNING:
  `spawned_process and proc.name=id`, with output
  `%k8s.ns.name %k8s.pod.name %container.id %container.type`. Run `kubectl exec <scratch pod> -- id`
  in a scratch namespace. Accept only if all of these hold:
  - the log shows `Falco version: 0.45.2` and `Opening 'syscall' source with modern BPF probe`;
  - `k8s.ns.name` equals the scratch namespace and `k8s.pod.name` equals the scratch pod;
  - `container.id` equals the first 12 characters of the pod's
    `status.containerStatuses[0].containerID` (without the `containerd://` prefix).

  Record `container.type` and the cgroup driver k3s uses in the node. If a check fails, retry with
  `driver.modernEbpf.disableIterators=true`, then with chart 9.2.1, then with the metacollector
  (design D6). If all fail, park the change with the logs as evidence (see the design's Risks
  section). Record the outcome in design D2 and D6. Keep the scratch release for 1.3 and 1.4, then
  uninstall it and delete the scratch namespace.
  Done: all three held on chart 9.2.2 with no fallback; `container.type` `containerd`; k3s uses the
  cgroupfs driver (design D2, D6).
- [x] 1.3 Spike: find out how node-level processes resolve. With a temporary rule from 1.2, capture:
  - `docker exec k3d-oss-platform-server-0 id`;
  - a process started by k3s or containerd themselves, for example the CNI and runc calls while a
    scratch pod starts (temporary rule on `proc.pname` in `k3s`, `containerd` and
    `containerd-shim-runc-v2`);
  - `kubectl exec <pod> -- id`, for comparison.

  Record `container.id`, `container.type` and whether `k8s.ns.name exists` for each. Adjust the
  `oss_platform_pod_container` macro, and record the `container.id` that `exempt-node-process`
  expects. If node execs resolve as `host`, apply the positive-control fallback in design D9. If
  k3s or containerd processes resolve as `host`, record in design D5 that their stable alerts are
  accepted and outside the noise budget.
  Done: node execs and k3s/containerd children resolve with the node container's Docker ID, no
  type and no namespace (not `host`); no positive-control fallback was needed (design D5, D9).
- [x] 1.4 Spike: get a terminal shell without a human. `script` (util-linux 2.41.3) is already
  confirmed on the server. Confirm that
  `script -qec "kubectl exec -it -n <scratch ns> <pod> -- sh -c 'exit 0'" /dev/null` raises an
  alert from a temporary rule using `shell_procs and proc.tty != 0 and container_entrypoint`, and
  that `kubectl exec <pod> -- sh -c 'exit 0'` without `-it` does not. If the first does not, try
  Python `pty.spawn`. If neither works, drop `container_entrypoint` from the shell rule and widen
  the spec wording to match. Record the result in design D9.
  Done: `script` gave the shell a TTY and `container_entrypoint` held; `pty.spawn` was not needed.
- [x] 1.5 Spike: capture the platform's noise. Use the D4 settings (`priority: warning`,
  `rule_matching: all`) and the stable ruleset only. Collect alerts in two conditions:
  - with the platform idle for 15 minutes;
  - while one OpenChoreo sample component deploys.

  Use `kubectl logs ... | jq` on the server. Summarise the counts by rule, namespace, process name
  and container type into a "Tuning evidence" table in `docs/runtime-security.md`, with no host
  names, IPs or user names. List the tuning entries that task 3.3 must add, and note any alert from
  a k3s or containerd process.
  Done: 14 minutes idle plus a sample component deploy (`just verify-openchoreo smoke`) raised no
  alert; a `cat /etc/shadow` positive control did. Nothing for task 3.3 (docs "Tuning evidence").
- [x] 1.6 Spike: validate the rules offline. On a host with Docker, run
  `falco -V <stable falco_rules.yaml> -V <draft rules>` in the pinned Falco image, and confirm
  that the fields from the bundled container plugin (`k8s.ns.name`, `container.*`) resolve. If
  they do not:
  - Make `lint-falco-rules` validate inside the running Falco pod instead
    (`kubectl exec ds/falco -c falco -- falco -c /etc/falco/falco.yaml -V ...`).
  - Keep a structural YAML check and the `oss_platform_` identifier check offline.

  Record the method in design D13.
  Done: validation in the pinned image works with its bundled container plugin 0.7.6 (design D13).
- [x] 1.7 Spike: pin the falcoctl artefacts. Confirm whether falcoctl 0.14.3, run by the chart's
  init container, accepts `ghcr.io/falcosecurity/rules/falco-rules:5.2.0@sha256:…` and the
  container plugin by digest. Re-resolve both manifest digests. Pull the rules artefact once with
  an OCI client and check that its `falco_rules.yaml` hashes to `FALCO_RULES_FILE_SHA256`. Record
  the container plugin version that the init container installs, which must equal the pin. Record
  the outcome in design D1 and D3: digest pins in `versions.env`, or tag pins with signature
  verification as the stated control.
  Done: digest pins accepted and signatures verified; the layer's `falco_rules.yaml` matches
  `FALCO_RULES_FILE_SHA256`; falcoctl installs container 0.7.6 (design D1, D3).

## 2. Pins, check wiring and namespace

- [x] 2.1 Add the D1 pins to `versions.env`, as settled by 1.7. Add
  `tests/runtime-security/pins.bats`, asserting that the chart version, the chart sha256, the
  rules and plugin references and every image digest appear only in `versions.env`. The test scans
  code and configuration and skips `openspec/` and `docs/`; fixtures use fake version strings.
  Verify that it passes, and that it fails if a digest is copied into `values.yaml`.
- [x] 2.2 Confirm that `helm` 4.3.2 (add-openchoreo-core) and `yq` (bootstrap) are in `TOOLS_CHECK`,
  and that `helm` is in `TOOLS_SERVER`. Add only what is missing, using bootstrap's key format.
  Add `yq` to `TOOLS_SERVER` if it is absent, reusing `YQ_VERSION` and `YQ_SHA256_LINUX_AMD64`.
  Verify that `just install-tools` and `just setup-server` report the pinned versions.
  Done: both were already in both groups, so nothing was added.
- [x] 2.3 Add `scripts/check-runtime-security.sh` and the `check-runtime-security` recipe (group
  `check`), and add it to `check`'s dependencies. It runs `bats tests/runtime-security` and
  `python3 -m unittest discover -s tests/runtime-security -p 'test_*.py'`; the lint joins in 3.2.
  Verify that `just check` runs both suites, and that a deliberately failing bats case and a
  deliberately failing unittest case each make it fail.
  As built the script is `scripts/runtime-security/check-runtime-security.sh` (checks pins, lint,
  unittest, bats); `check-runtime-security.bats` proves a failing case of each suite fails it.
- [x] 2.4 Add `platform/runtime-security/namespace.yaml` with the D10 labels, and add
  `tests/runtime-security/namespaces.bats`. The bats test asserts that:
  - the manifest and the test namespace definition in
    `scripts/runtime-security/runtime_check.py` have no `openchoreo.dev/environment` key;
  - `falco-system` is in `platform/gatekeeper/config.yaml`'s exclusions and `falco-test` is not.

  Verify that the test passes and fails when either is broken. On the server, verify that
  `kubectl apply --dry-run=server -f platform/runtime-security/namespace.yaml` is admitted with
  the guardrails enforcing.

## 3. Platform rules

- [x] 3.1 Write `platform/runtime-security/falco/rules/oss-platform-rules.yaml` as in D5. It
  holds:
  - the system-namespace list, by exact name, with a comment telling later layers to add theirs;
  - the exemption macros, using the outcome of 1.3, and the `never_true` build-plane hook;
  - both WARNING rules and the self-test marker rule;
  - the `oss_platform_expected_root_process` hook.

  Every exemption carries a comment giving its reason. Verify with `just lint-falco-rules` once
  3.2 exists; until then, with the 1.6 command.
- [x] 3.2 Write `scripts/runtime-security/lint-rules.sh`, the entry script
  `scripts/lint-falco-rules.sh` and the `lint-falco-rules *args` recipe (group `check`), and call
  the lint from `check-runtime-security.sh`. The lint script:
  - downloads the pinned stable rules file to `~/.cache/oss-platform/falco/`;
  - checks the file's sha256 against `FALCO_RULES_FILE_SHA256`;
  - validates the stable file and then ours with the pinned Falco image (the method chosen in 1.6);
  - fails when an `oss_platform_` identifier used in a condition is not defined in the file;
  - exits non-zero on any error.

  Add `fixtures/broken-rules.yaml` (undefined macro), `fixtures/unknown-list-rules.yaml`
  (undefined `oss_platform_` list) and `tests/runtime-security/lint.bats`. Verify that
  `just lint-falco-rules` passes, and that each fixture fails and names the macro or identifier.
  As built: `scripts/runtime-security/lint-falco-rules.sh`, with no entry script (design D13), tested
  by `tests/runtime-security/lint-falco-rules.bats`.
- [x] 3.3 Add the tuning entries listed by 1.5, and only those. Tune through each stable rule's
  hook macro, or through `override: condition: append` when the rule's condition is a plain `and`
  chain. Each entry gets a comment citing its evidence row. Verify that `just lint-falco-rules`
  passes.
  Done: the capture listed no entries, so none were added. Live runs then showed runc's exec
  helper raising a second root alert per exec; it is exempted by its exact shape
  (`oss_platform_runc_exec_init`, design D5) and the spec says so.
- [x] 3.4 Extend `namespaces.bats` with the coverage test. Read the Falco list with
  `yq -o=json`, then fail and name the namespace when an entry in `platform/gatekeeper/config.yaml`'s
  exclusions or in `platform/openchoreo/namespaces.yaml`'s `systemNamespaces` is not covered.
  Expand a wildcard exclusion (`kube-*`, `openchoreo-*`) against the k3s default namespaces and
  the namespaces named in `namespaces.yaml`. Verify that the test passes, and that it fails when
  `monitoring` is removed from the Falco list.
- [x] 3.5 Write the "What is detected", "Exemptions and why" and "Course mapping" sections of
  `docs/runtime-security.md`. Cover:
  - both rules, their outputs and the self-test marker rule;
  - the blind spot that each exemption creates, and why the list holds exact names only;
  - that a compromise of `falco-system` equals root on the server (D2);
  - why prevention covers only staging and production, so that detection carries the
    `development` environment and fail-open windows;
  - the priority floor and `rule_matching: all`, with the tuning evidence table from 1.5;
  - the course-to-platform rule mapping table from D14.

  Verify that every rule and macro name in the doc matches the rules file. A bats assertion in
  `namespaces.bats` greps the doc for both rule names and both course rule names.

## 4. Installation

- [x] 4.1 Write `platform/runtime-security/falco/values.yaml` as in D13. It must contain no version
  or digest. Write `scripts/runtime-security/lib.sh` (pinned Helm arguments, chart fetch and
  verification) and `scripts/runtime-security/render.sh`, which passes `--skip-tests` to every
  render. Add `tests/runtime-security/render.bats` (`helm template` piped to `yq`), asserting on
  the base render:
  - one Falcosidekick replica;
  - no UI or Redis objects;
  - only `ClusterIP` services;
  - `json_output: true`, `priority: warning`, `rule_matching: all`;
  - no falcoctl follow container;
  - every image reference in `tag@sha256:` form;
  - no object with a `helm.sh/hook: test` annotation;
  - a `checksum/rules` pod annotation that changes when a copy of the rules file is changed;
  - no ServiceMonitor, PrometheusRule or dashboard ConfigMap.

  Record the name of the chart's custom-rules ConfigMap (`falco-rules`) in design D9. Verify that
  the test passes in `just check`.
- [x] 4.2 Write the preflight part of `scripts/runtime-security/install.sh` (`set -euo pipefail`,
  shellcheck clean, sourcing `scripts/lib/`). In order, before any cluster call:
  1. `helm version` must report `HELM_VERSION`.
  2. The BTF check in the node container labelled `k3d.cluster=oss-platform` and
     `k3d.role=server`.
  3. `helm pull` into `~/.cache/oss-platform/charts/` if the archive is missing, then the sha256
     check.

  Add `tests/runtime-security/install.bats`, with stubbed `docker`, `helm` and `kubectl`. It
  proves that a wrong helm version, a checksum mismatch and missing BTF each exit non-zero with the
  spec's message, without calling `kubectl` or `helm upgrade`. Verify the bats suite.
  As built the BTF check runs first, then the helm version, then the chart, so missing BTF stops
  before any Helm call, as the spec requires. The script is `scripts/runtime-security/install-falco.sh`,
  tested by `tests/runtime-security/install-falco.bats`.
- [x] 4.3 Complete `install.sh`: apply the namespace, `helm upgrade --install` with the `lib.sh`
  arguments, `kubectl rollout status`, then wait for
  `oss-platform-rules.yaml | schema validation: ok` in the new pod's log. Add the entry script
  `scripts/install-falco.sh` and the `install-falco *args` recipe with bootstrap's server body. Add
  `tests/runtime-security/entry-scripts.bats`, covering this entry script. Verify on the server that
  a fresh install is ready within 300 seconds, and that `just check` (`check-justfile`) passes.
  Done: a re-install with the images already on the node was ready in 24 seconds; task 8.4 gives
  the cold bring-up. As built: `install-falco.sh` itself, with no entry script and no
  `entry-scripts.bats`; `tests/runtime-security/install-falco.bats` covers it.
- [x] 4.4 Add `platform/runtime-security/networkpolicy-falcosidekick.yaml` (D7), applied by
  `install.sh` before Helm. Verify on the server:
  - Falcosidekick `/ping` through the API server proxy still returns `pong`, and the pod stays
    Ready;
  - Falco's alerts still reach Falcosidekick (its counter rises after one `kubectl exec <pod> -- id`
    in a scratch root pod);
  - `wget -T 3` from a scratch pod in another namespace to port 2801 fails.

  If the proxy or probes fail, apply the `ipBlock` fallback from D7 and record it.
  Done: `pong` through the proxy with the policy; the counter rose; `wget -T 3` from a scratch pod
  failed in 1.1 seconds and answered `pong` with the policy deleted. No `ipBlock` was needed.
  As built: applied by `scripts/runtime-security/install-falco.sh`, with `networkpolicy-falco.yaml`
  (task 9.4).
- [x] 4.5 Prove idempotency and the rules roll-out on the server:
  - Run `just install-falco` twice. The Falco pod's name and start time must not change.
  - Edit a comment in the rules file and re-run. The pods must be replaced, and the command must
    return only after the rules-loaded log line.
- [x] 4.6 Add `scripts/runtime-security/uninstall.sh`, the entry script
  `scripts/uninstall-falco.sh` and the `uninstall-falco *args` recipe, and extend
  `entry-scripts.bats`. Append `install-falco` to the bring-up recipe `create-platform` after
  `apply-policies` (add-observability later appends `install-observability` and a second
  `install-falco`, which switches forwarding on). Verify that one bring-up from an empty
  cluster on the server ends with Falco ready, and that `just uninstall-falco` removes the release
  and the namespace.
  As built `create-platform` already ran `install-observability`, so this change inserts both
  `install-falco` steps (after `apply-policies` and after `install-observability`). The script is
  `scripts/runtime-security/uninstall-falco.sh`, with no entry script, tested by
  `tests/runtime-security/uninstall-falco.bats`.
  Done live: the task 8.4 bring-up ended with Falco ready; `just uninstall-falco` removed the
  release and `falco-system`, and a reinstall was ready in 22 seconds.
- [x] 4.7 Write the "Install, upgrade and remove" and "Troubleshooting" sections of
  `docs/runtime-security.md`:
  - BTF missing;
  - `ghcr.io` unreachable (the D3 fallback);
  - rules that fail to load;
  - event-drop messages;
  - using `-c falco` with `kubectl logs`, and log rotation;
  - host-wide visibility;
  - why no port is published for Falcosidekick.

  Verify that every command in the doc runs as written on the server.

## 5. Alert retrieval

- [x] 5.1 Write `scripts/runtime-security/falco_alerts.py` as in D8. It uses the standard library
  only, has type hints, and takes `--namespace`, `--rule`, `--pid`, `--scope pods|all` and
  `--format tsv|json`. Add `tests/runtime-security/test_falco_alerts.py` (`unittest`, with a
  `sys.path` insert of `scripts/runtime-security`) and the D13 fixtures. The tests cover:
  - oldest-first ordering;
  - the namespace and PID filters;
  - hiding alerts without Kubernetes metadata by default;
  - a missing command line printed as `-`;
  - plain-text and rules-loading lines ignored;
  - empty input giving empty output and exit 0.

  Verify that the tests pass in `just check`.
- [x] 5.2 Add `scripts/runtime-security/show-alerts.sh` (positional `[since] [namespace] [scope]`,
  defaults applied inside), the entry script `scripts/show-alerts.sh` and the `show-alerts *args`
  recipe, and extend `entry-scripts.bats`. Verify on the server, after one `kubectl exec <pod> -- id`
  in a scratch root pod:
  - The line appears with time, priority, rule, `ns/pod` and command line.
  - A filter on another namespace prints nothing and exits 0.
  - `just show-alerts 15m <scratch ns>` run from the workstation, through delegation, prints the
    same output.

  As built: `scripts/runtime-security/show-alerts.sh` itself, with no entry script, tested by
  `tests/runtime-security/show-alerts.bats`.
- [x] 5.3 Write the "Reading alerts" section of `docs/runtime-security.md`. Cover `show-alerts`, the
  raw JSON fields, how far back logs reach, and `/ping` and `/metrics` through the API server proxy.
  Verify that the documented commands run as written.

## 6. Live test, verification and demo

- [x] 6.1 Write `scripts/runtime-security/runtime_check.py test`, the entry script
  `scripts/test-runtime-detection.sh` and its recipe, as in D9 (run ID, probe pod
  `falco-probe-<run id>`, markers, PID matching). It uses an injectable command runner, so that pure
  logic is unit tested in `tests/runtime-security/test_runtime_check.py`. The unit tests cover:
  - the policed-namespace preflight failure;
  - parsing of the Prometheus text format and the per-pod sum;
  - PID matching for `detect-shell-and-root` and `no-shell-alert-without-tty`, including a shell
    alert on the wrong PID;
  - poll timeouts;
  - cleanup when an exception is raised.

  Verify on the server:
  - The test passes in under 3 minutes, twice in a row.
  - Stopping Falcosidekick (scale to 0) makes `sidekick-counted` fail on the next run, which proves
    the check does not pass on an earlier run's counter. Scale it back.
  - Interrupting the test with Ctrl+C while it polls leaves no `falco-test` namespace.

  As built: `scripts/runtime-security/test-runtime-detection.sh`, with no entry script, tested by
  `tests/runtime-security/test-runtime-detection.bats`.
- [x] 6.2 Add the `verify` subcommand with every D9 check, the entry script
  `scripts/verify-runtime-security.sh` and its recipe. Lines use `report.sh`'s format, and rows go
  to `VERIFY_ROWS` when it is set. The noise budget reads the system-namespace list with
  `yq -o=json` from the rules file. Extend the unit tests with:
  - report-format parity against `report.sh` output for the same results;
  - one `VERIFY_ROWS` row per check ID, with valid JSON;
  - the system-namespace reader against the committed rules file.

  Verify on the server that every check passes and that `forwarding` is `SKIP` when no Prometheus
  exists. Do not edit `verify/layers.toml`: add-capstone-demo registers the layer.
  As built: `scripts/runtime-security/verify-runtime-security.sh`, with no entry script, tested by
  `tests/runtime-security/verify-runtime-security.bats`. `forwarding` passed live (a Prometheus
  exists, so its SKIP paths never ran live). Its SKIP and FAIL paths are proven by
  `VerifyChecksTest` in `test_runtime_check.py`, which drives the real `Session.forwarding` through
  `run_checks` against a fake cluster: no ServiceMonitor (or no CRD) gives `SKIP` with exit 0, no
  Prometheus Service gives `SKIP`, and a live test that did not run gives `FAIL` (task 9.6).
- [x] 6.3 Prove that the exemption checks catch real regressions. Locally, without committing:
  - Remove `falco-system` from the rules list and re-install: `exempt-system-namespace` must fail
    because a platform alert fired.
  - Disable the self-test rule and re-install: both exemption checks must fail because the marker
    was not observed.

  Restore the file, re-install, and confirm both checks pass again.
- [x] 6.4 Prove the admission and exposure checks on the server: `guardrails-admit`,
  `guardrails-audit-clean` (run after the audit interval has passed), `no-exposure`,
  `sidekick-isolated` and `system-namespaces-covered` must pass.
  `kubectl get events -n falco-system --field-selector reason=FailedCreate` must return nothing.
  Then create a scratch namespace labelled `app.kubernetes.io/managed-by=oss-platform` (the mark the foundation's `ensure_namespace` sets) and confirm
  `system-namespaces-covered` fails and names it. Delete it.
- [x] 6.5 Prove the noise budget. After the platform has been idle for 10 minutes, `noise-budget`
  must pass and print its window. Document in `docs/runtime-security.md` how to read a failing
  budget and add a tuning entry.
  Done: after ten idle minutes `noise-budget` passed over the full 600-second window (03:14:09 to
  03:24:09 UTC on 2026-12-02) with no alert at all.
- [x] 6.6 Add the `demo` subcommand, the entry script `scripts/start-falco-demo.sh` and its recipe,
  and extend `entry-scripts.bats`. Verify unattended from the workstation with
  `printf 'whoami\nexit\n' | script -qec 'just start-falco-demo' /dev/null`: both rule alerts are
  printed for the demo pod, and `falco-test` is gone afterwards. Verify that
  `just start-falco-demo < /dev/null` exits non-zero with the "needs a terminal" message. Write the
  "Demo" section of `docs/runtime-security.md` with both commands.
  As built: `scripts/runtime-security/start-falco-demo.sh`, with no entry script, tested by
  `tests/runtime-security/start-falco-demo.bats`.

## 7. Optional forwarding

- [x] 7.1 Write `platform/runtime-security/falco/values-forwarding.yaml` and add
  `--forwarding auto|on|off` to `install.sh`, as in D11. Extend `render.bats`:
  - with the overlay and `--api-versions monitoring.coreos.com/v1`: a ServiceMonitor, a
    PrometheusRule, and a dashboard ConfigMap labelled `grafana_dashboard: "1"` with the
    annotation `grafana_folder: Security`;
  - with the overlay but without `--api-versions`: no ServiceMonitor (the capability gate);
  - without the overlay: none of them.

  Extend `install.bats` so that `--forwarding on` with no CRDs stops before `helm upgrade` and
  names the CRD. Verify that both suites pass.
  As built: the mode is in `scripts/runtime-security/install-falco.sh`, and the cases are in
  `tests/runtime-security/install-falco.bats`.
- [x] 7.2 Verify the modes live on the server:
  - `auto` with no Prometheus Operator CRDs prints the note and creates no forwarding objects.
  - `on` with no CRDs exits non-zero, names the CRD, and leaves the Helm revision unchanged.
  - `off` creates none of the objects.
  Done live: `off` removed the three objects, `on` and `auto` (CRDs present) created them, with
  no Falco restart. `auto` without the CRDs ran live in the task 8.4 bring-up (the first
  `install-falco`, before `install-observability`, printed the note and installed no overlay).
  Not run live: `on` without the CRDs, because the observability stack's CRDs must not be
  deleted; `install.bats` covers it.
- [x] 7.3 Prove forwarding end to end, only if a Prometheus Operator stack from add-observability
  already exists on the server: run `just install-falco` and then `just verify-runtime-security`;
  `forwarding` must pass. Otherwise confirm that `forwarding` reports `SKIP` with its reason, and
  leave the end-to-end proof to the follow-up below. Install no metrics stack and delete no CRD.
  Done: `forwarding` passed through `promql.sh query --via apiserver`.
- [x] 7.4 Write the "Forwarding to observability" section of `docs/runtime-security.md`. Cover the
  modes, the objects created, the dashboard folder, the bring-up order, the query path through the
  observability layer, the selector-label hook, and the incidental OpenSearch log path. Verify that
  the documented commands run as written.

## 8. Decision record, docs and integration

- [x] 8.1 Write `docs/adr/NNN-detect-runtime-threats-with-falco-modern-ebpf.md` with the next free
  number, titled "ADR NNN: Detect runtime threats with Falco on the modern eBPF probe", from
  bootstrap's `000-template.md`. One `## Reasons for …` section with one
  `| Alternative | Reason not chosen |` table: kmod, `auto`, the operator chart and no runtime
  detection. Include the course mapping, Owner and Deciders `u-ways`, and a public source for every
  claim. Keep it under 100 lines and add it to the ADR index. Verify that `just check` (including
  the ADR index check) passes.
  Done as ADR 012.
- [x] 8.2 Draw `docs/runtime-security.drawio` with one page, "Alert path", as in D14: syscalls →
  Falco (modern eBPF, in the k3d node) → stdout JSON → `show-alerts`; Falco → Falcosidekick →
  `/metrics` → ServiceMonitor → Prometheus and Grafana; the NetworkPolicy; the exemption boundary
  between system namespaces, team namespaces and `falco-test`. Export it on the workstation with
  `just export-diagrams`, so `docs/runtime-security-alert-path.png` sits next to the source, and
  link both from `docs/runtime-security.md`. Verify that `just check` (`check-docs`) passes and that
  the diagram uses the labels `falco-system`, `Falco (modern eBPF)`, `Falcosidekick` and
  `falco-test`.
- [x] 8.3 Update the repository docs: the README Layout row (`platform/runtime-security/`,
  `scripts/runtime-security/`), the README Roadmap row for add-runtime-security (Delivered), and the
  Proof cells of rows `GRD-4` and `AREA-2` (Falco half) in `docs/capstone.md`
  (`just verify-runtime-security`, check `detect-shell-and-root`; no status column). Verify with `just check` (`check-docs`).
  The Roadmap row keeps Planned: `check-docs` ties Done to the archive folder, so the archiving
  pull request flips it.
- [x] 8.4 Run an integration check on the server from an empty cluster:
  1. The bring-up sequence, then `just verify-runtime-security`: every check passes, except
     `forwarding`, which shows `SKIP` unless a Prometheus Operator stack is present.
  2. `just check`.
  3. `openspec validate add-runtime-security --strict --no-interactive`.
  4. The out-of-repository scrub check, `python3 -I <scrub checker> .`, with no hits.

  Paste the summarised `PASS` lines into the PR's Test section.
  Done 2026-12-02: `create-platform` from an empty cluster exited 0 in 24 minutes, then
  `verify-runtime-security` passed 16 of 16 (`forwarding` PASS, the observability stack being
  part of the bring-up); `just check`, the strict validation and the scrub check were clean.

## 9. Review follow-ups (pull request #14)

- [x] 9.1 Re-running `install-falco` on a long-lived pod: record the Falco pod UIDs before
  `helm upgrade`; an unchanged pod passes without its log when it carries the template's
  annotations, is Ready and the rules ConfigMap equals the repository file; a new pod's log is read
  into a variable, never piped into `grep -q` under `pipefail` (design D12). `install-falco.bats`
  covers an unchanged pod with no start-up line, a ConfigMap that differs, an unready pod, and a new
  pod with 2 MB of log after the line (which fails with the old pipe).
  Done live: a second `just install-falco` printed "unchanged" for the same pod and start time.
- [x] 9.2 Roll the pods when only `FALCO_RULES_REF` or `FALCO_CONTAINER_PLUGIN_REF` changes: the
  `oss-platform.dev/artifacts` pod annotation (sha256 of both references, design D12), required by
  `install-falco` and `rules-loaded`; `render.bats` proves a changed reference changes it.
- [x] 9.3 `falco-ready` fails only on a crash: a restart whose reason is `Unknown`,
  `ContainerStatusUnknown` (the runtime lost the container, as after a node restart) or `Completed`
  is printed, not failed. The young-log checks and the noise window use the `falco` container's
  `startedAt`, where its log begins. Unit tests model a node restart (reason `Unknown`, exit 255);
  a real node restart was not run, because the cluster is changed only through recipes and none
  restarts it while it is healthy.
- [x] 9.4 `networkpolicy-falco.yaml` (`falco-ingress`): no pod reaches Falco's webserver on 8765;
  `sidekick-isolated` also checks it. Done live: `falco-driver` passed through the API server pod
  proxy with the policy; from a scratch pod `/versions` was refused with the policy and answered
  without it; `just install-falco` restored it.
- [x] 9.5 Falcosidekick runs non-root with `RuntimeDefault` seccomp, no privilege escalation, no
  capabilities and a read-only root file system (`render.bats`). Done live: the pod was Ready and
  `sidekick-ping`, `sidekick-counted` and `sidekick-isolated` passed.
- [x] 9.6 Unit tests that call the real verify checks against a fake cluster: `forwarding`'s SKIP and
  FAIL paths, `rules-loaded` on a pod older than an hour (no log read; a ConfigMap that differs
  fails), the shortened noise window, restarts, and `FailedCreate` events.
- [x] 9.7 `guardrails-admit` also fails, naming each event, when `falco-system` holds a
  `FailedCreate` event (the spec's "Install with guardrails enforcing").
- [x] 9.8 The runc exemption also requires `proc.pexepath = /bin/runc`, measured live (the k3s
  image's runc), because a workload can rename a forked child to `runc` without an exec;
  `namespaces.bats` keeps the term. Done live: no root alert for runc's helper during the live test.
- [x] 9.9 Alert fields are printed through `falco_alerts.printable`, so a control character from a
  command line shows as an escape in `show-alerts`, the demo and the verify lines.
- [x] 9.10 The spec's noise-budget scenario states the shortened window; `render.bats` checks that
  the port registry has no Falco row; ADR 012 links a public source for each claim; the bats files
  are named after their recipes (`install-falco.bats`, `lint-falco-rules.bats`, `show-alerts.bats`,
  `uninstall-falco.bats`, `start-falco-demo.bats`, `test-runtime-detection.bats`,
  `verify-runtime-security.bats`).

## Workflow follow-up

- Open the PR with the What/Why/How/Test template, and squash-merge it once CI is green.
- Archive the change with `openspec archive add-runtime-security -y` in the same PR before merge, so
  `openspec/specs/runtime-security/spec.md` is created.
- add-observability: keep `monitoring` in the Falco system-namespace list (already added here),
  re-run `install-falco` once after `install-observability` on clusters where Falco came first, and
  make `runtime-security.forwarding` pass through its `promql.sh` query contract. If its Prometheus
  pod labels change, update the Prometheus peer in `networkpolicy-falcosidekick.yaml` in the same
  change.
- add-capstone-demo: register the layer as `rows`, extend its declared check IDs to the full D9
  list, add the D14 labels to `verify/masterplan-labels.txt`, and call `just verify-runtime-security`
  and `just start-falco-demo` for the "Falco watches" proof and the live demo step.
- Any later layer that adds a platform namespace adds it to the Falco list in the same change;
  `namespaces.bats` and `system-namespaces-covered` fail otherwise.
