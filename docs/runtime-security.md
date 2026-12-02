# Runtime security

Runtime threat detection on the platform's cluster (OpenSpec change `add-runtime-security`):
Falco on the modern eBPF probe watches every process the server's kernel starts, two platform
rules report shells and root processes in team workloads, Falcosidekick counts the alerts for the
observability stack, and an unattended live test proves all of it on every run. Admission
guardrails only see what a manifest declares; this layer sees what a running container does.
Why Falco on the modern eBPF probe is in
[ADR 012](adr/012-detect-runtime-threats-with-falco-modern-ebpf.md).

![The alert path: from a syscall to show-alerts and Grafana, and the exemption boundary](runtime-security-alert-path.png)

The diagram's source is [`runtime-security.drawio`](runtime-security.drawio); change it in draw.io
and run `just export-diagrams`.

| Path | Holds |
| --- | --- |
| [`platform/runtime-security/namespace.yaml`](../platform/runtime-security/namespace.yaml) | `falco-system`, privileged for Pod Security, without the environment label |
| [`platform/runtime-security/networkpolicy-falcosidekick.yaml`](../platform/runtime-security/networkpolicy-falcosidekick.yaml) | `falcosidekick-ingress`: only Falco and the platform Prometheus reach Falcosidekick |
| [`platform/runtime-security/networkpolicy-falco.yaml`](../platform/runtime-security/networkpolicy-falco.yaml) | `falco-ingress`: no pod reaches the Falco pods (only the node does) |
| [`platform/runtime-security/falco/values.yaml`](../platform/runtime-security/falco/values.yaml) | the chart settings (no versions) |
| [`platform/runtime-security/falco/values-forwarding.yaml`](../platform/runtime-security/falco/values-forwarding.yaml) | the forwarding overlay: ServiceMonitor, PrometheusRule, dashboard |
| [`platform/runtime-security/falco/rules/oss-platform-rules.yaml`](../platform/runtime-security/falco/rules/oss-platform-rules.yaml) | the platform rules, the system-namespace list and every exemption |
| [`scripts/runtime-security/`](../scripts/runtime-security/) | the recipes, `falco_alerts.py` (the alert reader) and `runtime_check.py` (the live test, verification and demo) |
| [`tests/runtime-security/`](../tests/runtime-security/) | bats and `unittest` suites with fixtures |
| `versions.env` (`# --- runtime-security ---`) | the chart and its checksum, image digests, the ruleset and container plugin references, the stable rules file and the test image |

## Recipes

| Recipe | Runs | What it does |
| --- | --- | --- |
| `just install-falco [--forwarding auto\|on\|off]` | server | Checks kernel BTF in the k3d node, the pinned helm and the chart checksum before any cluster call, applies the namespace and both NetworkPolicies, upgrades or installs the release, and returns once the Falco pod has the platform rules loaded. Running it again changes no pod. |
| `just uninstall-falco` | server | Removes the release, then `falco-test` (if a test was interrupted) and `falco-system`. |
| `just show-alerts [since] [namespace] [scope]` | server | Prints recent alerts, oldest first (see [Reading alerts](#reading-alerts)). |
| `just test-runtime-detection` | server | The unattended live detection test (see [Live test and verification](#live-test-and-verification)). |
| `just verify-runtime-security` | server | Every check of the layer, one PASS, FAIL or SKIP line per stable check ID. |
| `just start-falco-demo` | server, needs a terminal | A root shell Falco watches, then its alerts (see [Demo](#demo)). |
| `just lint-falco-rules [file]` | anywhere with Docker | Validates a rules file offline after the pinned stable ruleset, in the pinned Falco image. |
| `just check-runtime-security` | anywhere with Docker, part of `just check` | The offline checks: pins, the rules lint, the unit tests and the bats tests. |

`just create-platform` runs `install-falco` after `apply-policies`, and once more after
`install-observability`, so the second run's `auto` forwarding finds the monitoring CRDs.

## What is detected

Falco runs as one privileged DaemonSet pod in `falco-system`. The k3d node is a privileged Docker
container, so the pod shares the server's kernel and sees every syscall on the server: pods, the
node's own processes, other Docker containers and host processes. The rules file loads after the
pinned stable ruleset (`falco-rules` 5.2.0) and adds:

| Rule | Fires when | Priority |
| --- | --- | --- |
| `Interactive shell in workload container` | a shell (`sh`, `bash`, …) starts directly through the container runtime with a terminal attached (`kubectl exec -it`), in a team workload container | WARNING |
| `Root process in workload container` | any process starts as UID 0 in a team workload container | WARNING |
| `Platform self-test marker` | a command carrying `oss-platform-selftest-` runs in any container: the live checks' positive control | WARNING |

A team workload container is a pod container (it has a Kubernetes namespace, macro
`oss_platform_pod_container`) outside the platform's system namespaces (macro
`oss_platform_workload`). Both platform rules print the namespace, pod, container name and ID,
image, user, UID, process name, PID, parent and command line, so the alert reader and the live
checks never depend on Falco's default output fields. A root shell with a terminal raises both
rules for the same PID: `rule_matching: all` lets one event raise every rule it matches.

A shell spawned inside a workload with a pseudo-terminal of its own (Python's `pty`, for example)
is a different behaviour and is not claimed: the shell rule keeps the stable macro
`container_entrypoint`, which holds for processes the runtime starts (`kubectl exec`).

**Prevention and detection.** The guardrails police only `staging` and `production` (they select
the label `openchoreo.dev/environment`). The `development` environment and every other namespace
are left to detection, and so is any namespace while the Gatekeeper webhook is down, because it
fails open. A root container in a team's development cell runs, and Falco reports every process it
starts.

**`rule_matching: all` and the priority floor.** Falco evaluates every rule for every event, so
no rule shadows another: in the course's lab, `first` matching hid the root rule behind the shell
rule. `priority: warning` keeps Falco from loading the stable NOTICE and INFO rules at all, which
on this platform are mostly noise: "Contact K8S API Server From Container", for example, fires for
every controller, and the course's "Terminal shell in container" is NOTICE. The stable WARNING and
CRITICAL rules stay: container escape, fileless execution, drop-and-execute, sensitive file reads
and more.

## Exemptions and why

Each exemption is a blind spot, so each is narrow, named in the rules file with its reason, and
listed here.

| Exemption | Macro | Why | Blind spot |
| --- | --- | --- | --- |
| The platform's system namespaces, by exact name | `oss_platform_system_namespace` over the list `oss_platform_system_namespaces` | no team workload runs there, and their controllers start root processes by design | an attacker inside a system namespace raises no platform alert. The namespaces are platform-owned and outside team access |
| Containers without Kubernetes metadata | `oss_platform_pod_container` (required by both rules) | `docker exec` processes in the k3d node container, and the processes k3s and containerd start themselves (runc, containerd-shim, CNI calls), resolve with the node container's Docker ID and no namespace | a process in the node container itself; the stable rules still watch it |
| runc's exec helper | `oss_platform_runc_exec_init` | for every `kubectl exec` into a root container, runc re-executes itself inside the container (`proc.name` `6`, command line `6 init`, parent `runc` started from `/bin/runc`, the k3s image's runc) before it starts the requested command; without this, each exec raised a second root alert for runc. The parent's executable path is required as well as its name, because a workload can rename a forked child to `runc` without an exec | a root process run as `<anything> init` by a parent started from `/bin/runc`. Inside a workload such a parent exists only if the workload executes a file at `/bin/runc`, which as root raises the root alert itself; the residue is a non-root `/bin/runc` that starts a set-user-ID binary as `<binary> init` |
| A future build plane | `oss_platform_build_namespace` (`never_true` today) | no workflow plane is installed ([ADR 007](adr/007-install-openchoreo-without-the-workflow-plane.md)) | none today |
| Reviewed root processes | `oss_platform_expected_root_process` (`never_true` today) | the hook for a future, reviewed exception; extend it with `override: condition: replace` and add a row here | none today |

The system-namespace list holds exact names only: `kube-system`, `kube-public`,
`kube-node-lease`, `gatekeeper-system`, `falco-system`, `oss-platform-system`, `cert-manager`,
`external-secrets`, `openbao`, `thunder`, `openchoreo-control-plane`, `openchoreo-data-plane`,
`openchoreo-observability-plane`, `oss-platform-probe`, `oss-platform-teams`, `monitoring` and
`argo-rollouts`. A prefix such as `openchoreo-` would let anyone who may create a namespace hide a
workload by choosing a matching name. Deriving "system" from the absence of the environment label
would exempt hand-made namespaces such as `falco-test`, exactly where detection is needed.

A layer that adds a platform namespace adds it to the list in the same change. Two checks fail
otherwise, naming the namespace:

- offline, `tests/runtime-security/namespaces.bats`: every namespace that the guardrails'
  [`config.yaml`](../platform/gatekeeper/config.yaml) excludes (wildcards expanded against k3s's
  namespaces and the contract's) and every `systemNamespaces` entry of
  [`namespaces.yaml`](../platform/openchoreo/namespaces.yaml) must be in the list;
- live, `system-namespaces-covered`: every namespace that the live Gatekeeper `Config` excludes or
  that carries `app.kubernetes.io/managed-by=oss-platform` (the mark the foundation's
  `ensure_namespace` sets) must be in the list. `falco-test`, namespaces labelled
  `oss-platform.dev/verify` and environment namespaces are skipped.

**`falco-system` is root on the server.** The Falco pod is privileged and runs as root inside the
privileged k3d node, because the eBPF probe needs it (least-privileged mode was never verified
inside a nested container). Anyone who controls a pod in `falco-system`, or can change the Falco
DaemonSet, controls the server as root. The namespace stays platform-owned: the guardrails'
Gatekeeper `Config` excludes it, it never carries the environment label, and no team role reaches
it.

### Tuning evidence

The stable ruleset was run alone, with `priority: warning` and `rule_matching: all`, before the
platform rules were written (spike 1.5, 2026-12-02), on the platform with OpenChoreo, the
guardrails, observability and progressive delivery installed:

| Condition | Window | Alerts | By rule, namespace, process and container type |
| --- | --- | --- | --- |
| Idle | 14 minutes | 0 | none |
| One OpenChoreo sample component deployed and removed (`just verify-openchoreo smoke`) | 1 minute | 0 | none |
| Positive control: `cat /etc/shadow` as root in a scratch pod | one exec | 1 | `Read sensitive file untrusted`, the scratch namespace, `cat`, containerd |

No stable rule fired for a platform namespace, for the k3d node or for a k3s or containerd
process, so the rules file holds no stable-rule tuning. The only exemption added from live
evidence is runc's exec helper, which concerns the platform's own root rule.

To tune a stable rule: read the failing `noise-budget` line or `just show-alerts 30m <namespace>`,
then add an entry under "Tuning of stable WARNING+ rules" in the rules file, through the rule's
hook macro (`known_drop_and_execute_activities`, `user_known_read_sensitive_files_activities`, …)
or, when its condition is a plain chain of `and` clauses, with
`override: {condition: append}` and `and not oss_platform_system_namespace`. Cite the evidence (rule,
namespace, process) in a comment, run `just lint-falco-rules`, then `just install-falco`. Disable a
rule through `falco.rules` only as a last resort, with the reason recorded here.

## Course mapping

The course's expected output names upstream rules. This platform replaces them:

| Course rule | Platform rule | Why |
| --- | --- | --- |
| Terminal shell in container | Interactive shell in workload container | NOTICE upstream, so below the floor, and not scoped to team namespaces |
| Container Running as Root | Root process in workload container | Not scoped to team namespaces; its CRITICAL sibling was shadowed under `first` matching |

The course's interactive `kubectl run -it` test is `just start-falco-demo` here, and its
unattended equivalent is `just test-runtime-detection`.

## Install, upgrade and remove

```sh
just install-falco                    # forwarding auto: on once the observability CRDs exist
just install-falco --forwarding off   # never forward
just verify-runtime-security
```

- **Pins.** Chart `falco` 9.2.2 (Falco 0.45.2) with its Falcosidekick subchart (image 2.35.1), all
  from `versions.env`. The archive is checked against `FALCO_CHART_SHA256` before any cluster
  call; images are pinned as `tag@digest`. falcoctl's init container installs the stable ruleset
  and the container plugin 0.7.6 by digest and verifies their signatures; there is no follow
  sidecar, so rules never change between installs. The OCI layer's `falco_rules.yaml` is
  byte-identical to the file at the git tag `falco-rules-5.2.0` that the offline lint validates.
- **Idempotency.** Re-running with unchanged inputs creates a Helm revision but keeps the Falco pod
  (same name and start time). The recipe records the pod's UID before `helm upgrade`, and judges an
  unchanged pod without its log, which a long-lived pod may have rotated away: it passes when it
  carries the template's annotations, is Ready, and ConfigMap `falco-rules` equals the repository
  file. A change to the rules file changes the chart's `checksum/rules` pod annotation, so the pod
  is replaced, and the recipe returns only after the new pod logs
  `/etc/falco/rules.d/oss-platform-rules.yaml | schema validation: ok`.
- **Upgrade.** Change the pins in `versions.env` together (chart version and checksum, then the
  image digests), run `just check`, then `just install-falco`. The ruleset and container plugin
  references (`FALCO_RULES_REF`, `FALCO_CONTAINER_PLUGIN_REF`) may move on their own: falco-rules
  releases separately. The chart keeps them only in the `falco-falcoctl` ConfigMap, which no chart
  checksum covers, so `install-falco` sets the pod annotation `oss-platform.dev/artifacts` to the
  sha256 of both: a new reference replaces the pod, and its init container installs the new
  ruleset. Bump `FALCO_RULES_FILE_URL` and `FALCO_RULES_FILE_SHA256` with `FALCO_RULES_REF`, so the
  offline lint validates the same file. `rules-loaded` fails while a pod still carries the old
  annotation.
- **Rollback.** After a bad upgrade, `helm rollback falco -n falco-system` returns to the previous
  revision on the server (a fresh install has none to return to).
- **Remove.** `just uninstall-falco`. The chart and rules caches under `~/.cache/oss-platform/`
  stay, and are safe to delete.

## Reading alerts

Falco's JSON stdout is the alert store: Falcosidekick cannot list past alerts.

```sh
just show-alerts                     # the last 10 minutes, pods only
just show-alerts 15m falco-test      # one namespace
just show-alerts 1h - all            # every namespace, plus the node's and the host's alerts
```

Each line is tab-separated: time, priority, rule, `<namespace>/<pod>` and the command line (`-`
for a missing value), oldest first. A command line is chosen by whoever runs the process, so every
character that is not printable is shown as an escape (`\x1b`, `\u202e`): an alert can never
erase or rewrite lines on your terminal. The demo and the verify lines do the same. Scope `pods` (the default) hides alerts without Kubernetes
metadata; `all` shows them as `-/-`. A window or filter that matches nothing prints nothing and
exits 0. From a workstation the recipe runs on the server through the usual delegation.

The raw alerts are JSON objects with `time`, `rule`, `priority`, `output`, `tags` and
`output_fields`; the fields used everywhere are `k8s.ns.name`, `k8s.pod.name`, `container.id`
(12 characters), `proc.pid`, `proc.name`, `proc.cmdline` and `user.uid`. On the server:

```sh
kubectl -n falco-system logs ds/falco -c falco --since=10m | grep '^{' | jq -c '{rule, f: .output_fields}'
```

**How far back.** The kubelet keeps one 10 MiB log file per container and `kubectl logs` reads
only the current one, and a replaced pod (a rules change, an upgrade) starts a new log. For history,
use the counters below or the OpenSearch logs module of the observability plane.

**Falcosidekick** has no port on the host and no UI. Its health and counters are read through the
Kubernetes API server's service proxy, with no port-forward:

```sh
kubectl get --raw /api/v1/namespaces/falco-system/services/falco-falcosidekick:http/proxy/ping
kubectl get --raw /api/v1/namespaces/falco-system/services/falco-falcosidekick:http/proxy/metrics | grep falco_events_total
```

`falcosecurity_falcosidekick_falco_events_total` counts alerts by `rule`, `priority`,
`k8s_ns_name` and `k8s_pod_name`, in Falcosidekick's memory (a restart clears it).

## Live test and verification

`just test-runtime-detection` needs nobody at a terminal. Every run draws a run ID; its probe pod
is `falco-probe-<run id>` and every marker is `oss-platform-selftest-<run id>-<step>`, so no check
can pass on an earlier run's alerts or counters.

1. Preflight: `falco-ready`, `rules-loaded`, `sidekick-ping`. A failure stops the run before
   anything is created.
2. A fresh `falco-test` namespace (labelled `app.kubernetes.io/part-of: oss-platform`, never with
   the environment label), and a server-side dry run of the root probe pod: if admission denies
   it, the run fails with "runtime test needs an unpoliced namespace".
3. A root busybox pod (`FALCO_TEST_IMAGE`), then `kubectl exec … id`, a marked shell without a
   terminal (`sh -c 'true <marker a>'`) and a marked shell with one, given a pseudo-terminal by
   util-linux `script`: `script -qec "kubectl exec -it … sh -c 'true <marker b>'" /dev/null`.
4. Within 60 seconds the alerts must match by PID and container ID: `detect-shell-and-root` (a
   root alert for `id`; for marker b a shell alert and a root alert for `sh`, both with the
   marker's PID) and `no-shell-alert-without-tty` (for marker a a root alert, and no shell alert,
   with its PID).
5. `sidekick-counted`: this pod's series in Falcosidekick's `/metrics` sum to at least 2.
6. `sidekick-isolated`: from the probe pod, `wget -T 3` to Falcosidekick's ClusterIP (port 2801)
   and to the Falco pod's IP (port 8765, `/versions`) both fail.
7. `falco-test` is deleted, also after a failure or Ctrl+C.

`just verify-runtime-security` prints one line per check, in this order:

| Check ID | Checks |
| --- | --- |
| `falco-ready` | the DaemonSet is ready and the `falco` container did not crash in the last hour (a restart after a node restart is printed, not failed: see [Troubleshooting](#troubleshooting)); prints `kubectl top` |
| `falco-driver` | `/versions` through the API server's pod proxy reports the pinned Falco and container plugin; `falco.yaml` has `engine.kind: modern_ebpf`; a `falco` container that started less than an hour ago logged the modern BPF probe |
| `rules-loaded` | every pod carries the DaemonSet template's `checksum/rules` and `oss-platform.dev/artifacts`, is Ready, and the cluster's `oss-platform-rules.yaml` equals the repository's; a young `falco` container logged the schema validation |
| `sidekick-ping` | Falcosidekick `/ping` answers `pong` |
| `no-exposure` | every Service in `falco-system` is ClusterIP; no UI or Redis workload (offline, `render.bats` also checks that the port registry has no Falco row) |
| `system-namespaces-covered` | see [Exemptions and why](#exemptions-and-why) |
| `guardrails-admit` | a Pod built from the DaemonSet template is admitted in `falco-system` (server-side dry run), and `falco-system` holds no `FailedCreate` event (each is named) |
| `guardrails-audit-clean` | no Gatekeeper audit violation in `falco-system` (SKIP without Gatekeeper) |
| `noise-budget` | no alert but the self-test marker from a system namespace in the last 10 minutes, or since the newest `falco` container started (its log begins there) if that is shorter; the window is printed |
| `detect-shell-and-root`, `no-shell-alert-without-tty`, `sidekick-counted`, `sidekick-isolated` | the live test above (`sidekick-isolated` covers Falco's webserver too) |
| `exempt-system-namespace` | `id` and a marked shell with a terminal in the `falco` container: the marker arrives with namespace `falco-system` and the Falco container's ID, and no platform rule fires in `falco-system` |
| `exempt-node-process` | `docker exec <k3d server node> sh -c 'true <marker d>'`: the marker arrives with the node container's Docker ID and no namespace, and no platform rule fires for its PID |
| `forwarding` | `sum(falcosecurity_falcosidekick_falco_events_total{k8s_pod_name="<this run's pod>"})` is above zero in the platform Prometheus within 120 seconds; SKIP when forwarding is off or there is no Prometheus |

The check IDs are a stable interface. With `VERIFY_ROWS=<file>` set on the server, each check
also appends one JSON row (`{"v":1,"check":…,"status":…,"seconds":…,"detail":…}`) for the
aggregate verify.

**A failing noise budget** prints each offending alert as a `show-alerts` line. Read the rule,
namespace and process, decide whether the behaviour is expected platform behaviour, and add a
tuning entry as described in [Tuning evidence](#tuning-evidence).

## Demo

```sh
just start-falco-demo
```

It starts a fresh root pod `falco-demo-<run id>` in `falco-test` and attaches a shell to your
terminal. Run `whoami`, then `exit`: the recipe prints that pod's alerts in the `show-alerts` format
(at least one `Interactive shell in workload container` and one `Root process in workload
container`) and deletes `falco-test`. Without a terminal it stops at once and points to
`just test-runtime-detection`. To run it unattended, give it a pseudo-terminal:

```sh
printf 'whoami\nexit\n' | script -qec 'just start-falco-demo' /dev/null
```

## Forwarding to observability

`just install-falco` takes `--forwarding auto|on|off` (an argument, because delegation passes
arguments and no environment).

- **auto** (the default) adds [`values-forwarding.yaml`](../platform/runtime-security/falco/values-forwarding.yaml)
  once both CRDs `servicemonitors.monitoring.coreos.com` and `prometheusrules.monitoring.coreos.com`
  exist, and otherwise prints that forwarding is off until the observability stack is installed.
- **on** fails before changing the release, naming the missing CRD.
- **off** never adds the overlay; a release that had it loses its objects.

The overlay creates, in `falco-system`: the ServiceMonitor `falco-falcosidekick` (30 s interval),
the PrometheusRule `falco-falcosidekick` (the chart's per-priority alert-rate rules) and the
ConfigMap `falcosidekick-grafana-dashboard`, labelled `grafana_dashboard: "1"` and annotated
`grafana_folder: Security`. The observability layer's Prometheus selects every monitor and rule,
and its Grafana loader watches `falco-system`, so the dashboard "Falcosidekick" appears in the
folder Security. If that Prometheus ever needs a selector label, add it to the overlay
(`serviceMonitor.additionalLabels`). The NetworkPolicy already admits the platform Prometheus pods.

**Bring-up order.** `just create-platform` installs Falco after the policies and again after
`install-observability`. On a cluster where Falco came first, run `just install-falco` once after
`just install-observability`.

**The query path** is the observability layer's contract: on the server,

```sh
scripts/observability/promql.sh query --via apiserver 'sum by (rule) (falcosecurity_falcosidekick_falco_events_total)'
```

**Logs.** OpenChoreo's OpenSearch logs module, where it runs, ships every container's stdout, Falco's
JSON alerts included; this layer adds nothing for it.

## Troubleshooting

- **BTF missing.** `just install-falco` stops with "/sys/kernel/btf/vmlinux is not readable in the
  k3d node container": the kernel lacks `CONFIG_DEBUG_INFO_BTF=y`. `just verify-host` warns about
  it too. The platform does not fall back to the kernel-module driver (ADR 012).
- **`ghcr.io` unreachable.** The `falcoctl-artifact-install` init container cannot fetch the
  ruleset or the plugin, and the pod stays in `Init`. Read it with
  `kubectl -n falco-system logs ds/falco -c falcoctl-artifact-install`. The fallback (design D3):
  turn both falcoctl containers off and use the ruleset and plugin bundled in the Falco image; the
  0.45.2 image bundles the same `falco_rules.yaml` and container plugin 0.7.6, but its ruleset then
  follows the image.
- **Rules that fail to load.** Run `just lint-falco-rules`; on the server, `kubectl -n falco-system
  logs ds/falco -c falco | grep -A20 'Loading rules'` shows Falco's own error.
- **Event drops.** Falco logs `Falco internal: syscall event drop` with counts; find them with
  `kubectl -n falco-system logs ds/falco -c falco | grep -i drop`. The pod has no CPU limit, so
  throttling is not a cause. On this server Falco used about 30m CPU and 125 MiB when idle, and
  about 240m during a live test.
- **After a node restart.** `just create-cluster` after a reboot stops and starts the k3d node, and
  so does a `docker restart` of it: every container restarts, Falco's included. Kubernetes reports
  the old `falco` container as terminated with reason `Unknown` (exit code 255), so `falco-ready`
  prints the restart in its detail and passes; only another reason (`Error`, `OOMKilled`, …) within
  the hour fails it. The `falco` container's log starts again, so `noise-budget` reads only since
  it started (the window it prints is shorter than 600 seconds for the first ten minutes), and
  `falco-driver` and `rules-loaded` read the start-up lines from the new log.
- **TOCTOU warnings at start-up.** Lines such as `failure while attaching TOCTOU mitigation program
  for 'connect' system call` are expected on this kernel: detection continues; only the mitigation
  of a time-of-check race is off. `libpman: disabled BPF iterators` is expected too: the pod is not
  in the host PID namespace.
- **Falcosidekick down.** Falco's outputs share one queue: when Falcosidekick does not answer,
  Falco logs `"http" output timeout, all output channels are blocked`, and alerts stop on stdout
  too until it is back. `sidekick-ping` and `sidekick-counted` fail. Restart it with
  `kubectl -n falco-system rollout restart deployment/falco-falcosidekick`.
- **`kubectl logs` without `-c falco`** prints a "Defaulted container" notice first; always pass
  `-c falco`. See [How far back](#reading-alerts) for log rotation.
- **Host-wide visibility.** Falco sees every process on the server, not only the cluster's. The
  platform rules need pod metadata, so they never fire for host processes; stable rules may, and
  `just show-alerts … all` shows those. Such alerts are outside the noise budget, which counts only
  the system namespaces.
- **No port for Falcosidekick.** Nothing in this layer is published on the host or tunnelled: the
  port registry has no Falcosidekick row, the UI is off (it needs Redis and a volume, and its
  default login is `admin/admin`), and `/ping` and `/metrics` are read through the API server proxy.
  Its `/` and `/test` routes accept unauthenticated POSTs, which is why the NetworkPolicy admits only
  Falco and the platform Prometheus; the node itself (kubelet probes, the API server proxy) is
  admitted by k3s's network policy controller without a rule. Falcosidekick runs non-root with a
  read-only root file system, no capabilities and the runtime's seccomp profile. Falco's own
  webserver (port 8765, whose `/versions` names every version) is closed to every pod by
  `falco-ingress`; the node still reaches it.

## Offline checks

`just check-runtime-security` (part of `just check` and CI) runs:

- `pins`: the layer's keys in `versions.env` are present and well formed, and `helm` and `yq` are
  in both tool groups; `pins.bats` proves no pin appears outside `versions.env` (code and
  configuration; `openspec/` and `docs/` excluded);
- `lint`: `just lint-falco-rules` on the platform rules: the stable rules file downloaded from its
  git tag and checked against `FALCO_RULES_FILE_SHA256`, any `oss_platform_` name used in a
  condition but not defined in the file (Falco reads an unknown name inside `in (…)` as a literal),
  then `falco -V <stable> -V <ours>` in the pinned image, whose bundled container plugin resolves
  the `container.*` and `k8s.*` fields;
- `unittest`: the alert reader against committed fixtures (control characters escaped), the live
  checks' logic (PID matching, Prometheus text parsing, poll time-outs, clean-up, report-format
  parity with `scripts/lib/report.sh`, `VERIFY_ROWS` rows, the system-namespace reader), and the
  verify checks themselves against a fake cluster: `forwarding`'s SKIP paths, `rules-loaded` on a
  pod older than an hour, the shortened noise window, restarts after a node restart, and
  `FailedCreate` events;
- `bats`: the render (one Falcosidekick, no UI, ClusterIP only, every image `tag@sha256`, no Helm
  test hook, the `checksum/rules` and `oss-platform.dev/artifacts` roll-outs, Falcosidekick's
  security context, both NetworkPolicies, no port registry row, the forwarding objects and their
  capability gate), `install-falco` with stubbed tools (preflight, an unchanged pod judged without
  its log, a new pod under a long log), the namespaces and their coverage, the runc exemption's
  executable path, and one file per recipe script.

## Footprint

One Falco pod (requests 100m CPU and 512 MiB, limit 1 GiB memory, no CPU limit) and one
Falcosidekick pod (10m and 32 MiB, limit 128 MiB). The pods pull from Docker Hub, and the Falco
pod's init container pulls the ruleset and the plugin from `ghcr.io` at every start.

## Verified on

### 2026-12-02: spikes and live verification

On the server (Ubuntu 26.04.1, kernel 7.0.0-38, k3s v1.36.6 with the cgroupfs driver), with the
whole platform installed:

- **Modern eBPF in k3d (spike 1.2).** Falco logged `Falco version: 0.45.2` and `Opening 'syscall'
  source with modern BPF probe`. `kubectl exec <pod> -- id` resolved with the pod's namespace and
  name, `container.type` `containerd`, and `container.id` equal to the first 12 characters of the
  pod's `containerID`.
- **Node processes (spike 1.3).** `docker exec` in `k3d-oss-platform-server-0`, and runc,
  containerd-shim and CNI processes started by k3s and containerd, resolved with the node
  container's Docker ID, no `container.type` and no namespace; host processes resolved as `host`.
  No fallback was needed.
- **A terminal without a human (spike 1.4).** `script -qec "kubectl exec -it … sh -c '…'"
  /dev/null` gave the shell a TTY and `container_entrypoint` held (parent `containerd-shim`); the
  same command without `-it` had no TTY.
- **Offline validation (spike 1.6).** `falco -V` in the pinned image validates against the bundled
  container plugin 0.7.6; an undefined macro fails with `LOAD_ERR_VALIDATE`.
- **Digest pins (spike 1.7).** falcoctl 0.14.3 accepted both references as `name:tag@digest`,
  verified their signatures and installed `container-0.7.6`; `/versions` reports
  `plugin_versions.container` `0.7.6`.
- `just install-falco`: ready in 24 seconds (images already on the node); twice more with the
  same pod and start time; after a comment change in the rules the pod was replaced and the
  recipe returned after the new pod's schema line.
- `just verify-runtime-security`: 16 passed. `just test-runtime-detection`: 7 passed, twice, in
  14 and 8 seconds. With Falcosidekick scaled to 0, `sidekick-ping` and `sidekick-counted` failed.
  Interrupted with SIGINT during the run, it left no `falco-test`.
- Regressions caught: with `falco-system` removed from the list, `system-namespaces-covered` and
  `exempt-system-namespace` failed (a platform rule fired in `falco-system`); with the self-test
  rule disabled, every marker-based check failed with "Falco did not observe the marker". A scratch
  namespace labelled `app.kubernetes.io/managed-by=oss-platform` failed `system-namespaces-covered`
  by name.
- NetworkPolicy: from a scratch pod, `wget -T 3` to Falcosidekick failed in 1.1 seconds
  (connection refused); with the policy deleted it answered `pong`; restored, it failed again.
- Forwarding: `off`, `on` and `auto` created and removed the ServiceMonitor, PrometheusRule and
  dashboard ConfigMap without restarting Falco; the dashboard "Falcosidekick" showed in Grafana's
  folder Security, `forwarding` passed, and `just verify-observability` (15 passed) and
  `just verify-policies` (91 passed) stayed green.
- `just uninstall-falco` removed the release, `falco-system` and nothing else; `just install-falco`
  then reinstalled it in 22 seconds. The commands in this guide were run as written.

### 2026-12-02: review follow-ups (task 9)

- **runc's helper, measured.** A temporary rule showed every helper as `proc.name` `6`,
  `proc.args` `init`, `proc.exepath` `/runc`, `proc.pname` `runc` and `proc.pexepath` `/bin/runc`;
  with the path term in the macro, the live test raised root alerts for `id`, both marked shells and
  `wget`, and none for the helper.
- `just install-falco` replaced the pod once (new rules macro and the artefacts annotation) in 29
  seconds; run again, it printed `falco-lxx9c: unchanged (template annotations, Ready, and the rules
  ConfigMap equals the repository file)` with the same pod UID and start time, without reading the
  log.
- `falco-ingress`: `falco-driver` passed through the API server pod proxy; from a scratch pod,
  `wget` to the Falco pod's `:8765/versions` was refused with the policy and returned the versions
  JSON without it; `just install-falco` put it back.
- `just test-runtime-detection`: 7 passed (15 seconds); `sidekick-isolated` reported both
  `:2801/ping` and `:8765/versions` refused after about 1.1 seconds. `just verify-runtime-security`:
  16 passed, with the hardened Falcosidekick, `guardrails-admit` reporting no `FailedCreate`
  event and `noise-budget` reading from the new `falco` container's start.

### 2026-12-02: bring-up from an empty cluster (task 8.4)

`just delete-cluster`, then `just create-platform` exited 0 in 24 minutes. Its first
`install-falco` ran before the observability stack and printed "forwarding is off until the
observability stack is installed (missing CRD servicemonitors.monitoring.coreos.com)"; the second,
after `install-observability`, turned forwarding on and kept the same Falco pod. Then
`just verify-runtime-security`: 16 passed, 0 failed, with the Gatekeeper audit after the install
(`guardrails-audit-clean`) and no alert from a platform namespace since the pod started
(`noise-budget`, 378 seconds). After a reinstall and ten idle minutes, `noise-budget` passed over the
full 600-second window with no alert at all, and the other 15 checks passed again.
