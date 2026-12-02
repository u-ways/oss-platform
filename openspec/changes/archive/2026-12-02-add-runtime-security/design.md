# Design: add runtime security with Falco

## Context

See `proposal.md` for the motivation and `specs/runtime-security/spec.md` for the behaviour this
design has to deliver.

### Facts this design relies on

**Server.** We checked these on 2026-12-01 with read-only ssh:

- Ubuntu 26.04.1 LTS with kernel `7.0.0-38-generic`.
- Kernel config has `CONFIG_BPF_SYSCALL=y`, `CONFIG_DEBUG_INFO_BTF=y` and `CONFIG_BPF_LSM=y`.
- `/sys/kernel/btf/vmlinux` is present (7.07 MB, mode 0444). Kernel lockdown is `none`.
- Docker 29.9.2 uses cgroup v2 with the systemd driver and private cgroup namespaces.
- There are 16 vCPUs and 27 GiB of RAM. Automation has no sudo.
- `script` from util-linux 2.41.3 is at `/usr/bin/script`, and system Python is 3.14.4.
- The system `helm` is 4.3.0 and the system `yq` is 4.54.1. Neither is the pinned version, so the
  scripts rely on the pinned tools that come first on `PATH` (D13).

**Cluster.**

- add-platform-foundation creates the cluster: a single-server k3d cluster named
  `oss-platform`.
  - It runs k3d v5.9.0 and k3s `v1.36.6-k3s1`, with Traefik disabled.
  - Its kubeconfig is `~/.local/state/oss-platform/kubeconfig`, with context
    `k3d-oss-platform`.
  - Shell helpers live in `scripts/lib/`: `common.sh` (versions, logging), `kube.sh`
    (`require_cluster`) and `report.sh` (the `PASS`/`FAIL` lines every `verify-<layer>` prints).
- The k3d node is a privileged Docker container. A Falco pod inside it therefore shares the
  host kernel and sees every syscall on the server. That includes the node container's own
  processes (k3s, containerd, CNI plugins), other Docker containers, and host processes.
- k3s inside the node container uses the cgroupfs driver (`SystemdCgroup = false` in its
  containerd config; the node's PID 1 is in the cgroup `/init`). Spikes 1.2 and 1.3 measured, on
  2026-12-02, how the container plugin 0.7.6 resolves each kind of process:
  - pod processes: `container.type` `containerd`, `k8s.ns.name` and `k8s.pod.name` equal to the
    pod's, `container.id` equal to the first 12 characters of the pod's `containerID`;
  - processes that k3s and containerd start themselves (runc, containerd-shim, CNI calls) and
    `docker exec` processes in the node container: `container.id` equal to the node container's
    12-character Docker ID, no `container.type` (the plugin has no Docker socket in the node) and
    no `k8s.ns.name`. They do not resolve as `host`;
  - a pod sandbox's `pause` process: its own container ID, but no type and no namespace;
  - host processes outside any container: `container.id` `host`.
- The kubelet rotates container logs (k3s default: 10 MiB per file), and `kubectl logs` reads only
  the current file. On a long-running platform, Falco's start-up lines therefore disappear from
  `kubectl logs`.

**Guardrails.** As proposed by add-policy-guardrails:

- Gatekeeper v3.23.1, with a fail-open webhook.
- Workload policies are scoped with a `namespaceSelector` on the OpenChoreo label
  `openchoreo.dev/environment`. The values are `staging` and `production`, and only `production`
  for the Rollout rule. A namespace without that label is never evaluated.
- `platform/gatekeeper/config.yaml`, the Gatekeeper `Config`, also excludes the platform's system
  namespaces from every Gatekeeper process (`processes: ["*"]`): `kube-*`, `gatekeeper-system`,
  `openchoreo-*`, `cert-manager`, `external-secrets`, `thunder`, `openbao`, `argo-rollouts`,
  `falco-system` and `monitoring`. `falco-system` is therefore outside the guardrails for two
  reasons: it is unlabelled, and it is excluded by the `Config`.
- `falco-test` is unlabelled and is not in the `Config` list. It must stay that way: it is
  unpoliced only because it has no environment label, and a `Config` entry would add nothing.
- The `ns-must-have-gk` demo constraint only matches `gk-demo-*` namespaces.
- So prevention covers staging and production. The development environment and every other
  namespace are left to detection.

**OpenChoreo core.** As proposed by add-openchoreo-core:

- `platform/openchoreo/namespaces.yaml` is the namespace contract. Its `systemNamespaces` are
  `oss-platform-system`, `cert-manager`, `external-secrets`, `openbao`, `thunder`,
  `openchoreo-control-plane` (which also holds kgateway), `openchoreo-data-plane` and
  `openchoreo-observability-plane`. The file says runtime security reads this list.
- There is no workflow plane: no `openchoreo-workflow-plane` namespace, no Argo Workflows and no
  in-cluster registry. Applications are built by their own CI.
- Team workloads run in environment namespaces named `dp-<…>-<hash8>`, labelled
  `openchoreo.dev/environment`.

**Other platform namespaces.** add-platform-foundation creates `oss-platform-probe`;
add-observability creates `monitoring`; add-team-tenancy creates `oss-platform-teams`;
add-progressive-delivery creates `argo-rollouts`.

**Observability.** As proposed by add-observability:

- OpenChoreo's Prometheus metrics module bundles kube-prometheus-stack (92.11.0, as that change
  records). It is the platform's single metrics backend, with `serviceMonitorSelector: {}` and
  `ruleSelector: {}`.
- Prometheus is the Service `openchoreo-observability-prometheus` (port 9091) in
  `openchoreo-observability-plane`. Its pods are labelled `app.kubernetes.io/name: prometheus`
  and `operator.prometheus.io/name: openchoreo-observability`.
- `scripts/observability/promql.sh query [--via apiserver] EXPR` (recipe `query-prometheus`) is
  the canonical way to query it.
- Grafana's dashboard loader watches `monitoring` and `falco-system` for
  ConfigMaps labelled `grafana_dashboard: "1"`, and files each dashboard in the folder named by the
  annotation `grafana_folder`. Existing folders are single words (`Platform`, `Delivery`).
- It appends `install-observability` to the bring-up after `install-falco`, then runs
  `install-falco` again, so Falco's `auto` forwarding finds the CRDs on the second run.

**Earlier lab evidence.**

- Chart 9.2.1 (Falco 0.45.1) with `driver.kind=modern_ebpf` ran inside a kind node container on
  kernel 7.0. Its log said `Opening 'syscall' source with modern BPF probe`.
- The line `libpman: disabled BPF iterators (not running in the root PID namespace)` was harmless.
- Pitfalls we hit there:
  - kind's OCI hook produced noise. k3d has no such hook, so that evidence does not carry over.
  - `rule_matching: first` shadowed a rule.
  - `kubectl run -it` tests needed a person at a terminal.
  - `kubectl logs ds/falco` without `-c falco` printed a "Defaulted container" notice.
  - The `customRules` key needs its dot escaped in `--set-file`.

**Upstream.** We checked these on 2026-12-01 against public sources:

- **Chart `falco` 9.2.2** (released 2026-10-30):
  - appVersion `0.45.2`; archive sha256 `b8a1aa98…d3687d` (in the repository index, and
    recomputed on download).
  - Bundles subchart `falcosidekick` 0.14.1, which the parent chart overrides to image `2.35.1`.
  - Bundles `k8s-metacollector` 0.3.3 and `falco-talon` 0.4.2, both disabled by default.
  - Default falcoctl image is `0.14.3`. Default container plugin is
    `ghcr.io/falcosecurity/plugins/plugin/container:0.7.6`.
- **What the chart does with values:**
  - When `falcosidekick.enabled` is set, it forces `json_output: true` and points `http_output`
    at the Falcosidekick service.
  - It renders `.Values.falco` into `falco.yaml` verbatim, so any Falco setting can be passed
    through.
  - It puts `customRules` entries into the ConfigMap `falco-rules` (with `|-`, so the trailing
    newline is dropped) and mounts them at `/etc/falco/rules.d/`.
  - The pod template carries `checksum/config` and `checksum/rules` annotations, the sha256 of
    the rendered ConfigMaps. Any change to our rules therefore replaces the pods.
  - Since 9.2.0 it mounts the *directory* of each container-engine socket. The default CRI sockets
    include `/run/k3s/containerd/containerd.sock`.
  - It appends `collectors.containerEngine.pluginRef` to the falcoctl install refs.
  - It skips the driver loader for `modern_ebpf`, and offers `driver.modernEbpf.disableIterators`.
  - It uses image tags only in image strings. Labels use `appVersion`, so a `tag@digest` value is
    safe.
- **Falcosidekick subchart 0.14.1:**
  - `templates/servicemonitor.yaml` renders only when
    `.Capabilities.APIVersions.Has "monitoring.coreos.com/v1"`, so a plain `helm template` never
    emits it. The PrometheusRule needs both `prometheusRules.enabled` and
    `serviceMonitor.enabled`.
  - The dashboard ConfigMap is labelled `grafana_dashboard: "1"`. It carries a folder annotation
    only when `grafana.dashboards.configMaps.falcosidekick.folder` is set, and the annotation key
    defaults to `grafana_dashboard_folder` (`folderAnnotation`).
  - `templates/tests/test-connection.yaml` is a Helm test hook whose image is `curlimages/curl`
    with no tag or digest.
  - Pods are labelled `app.kubernetes.io/name: falcosidekick` and `app.kubernetes.io/instance: falco`.
- **Falco 0.45.2 image:** built on `wolfi-base` with `curl` and `jq` added, so `sh` (busybox) is
  present. The embedded webserver listens on 8765 and serves `/healthz`, `/versions` (a JSON
  object with `falco_version` and the engine and driver API versions) and a read-only `/reload`
  status.
- **Ruleset and engine:**
  - Stable ruleset `falco-rules` 5.2.0 was released 2026-09-07. Its OCI tag `5.2.0` exists on
    `ghcr.io/falcosecurity/rules/falco-rules`, with manifest digest `sha256:213c9bb2…1d66d0`
    (reported in review; re-resolved by spike 1.7).
  - Its `rules/falco_rules.yaml` at git tag `falco-rules-5.2.0` has sha256 `30a1a602…de73b865b`.
  - It requires engine version 0.57.0 or later and container plugin 0.4.0 or later. Falco 0.45.2
    ships engine 0.65.0.
  - Falco's `rules:` setting can enable or disable rules by name or tag after loading.
  - Rules files can change stable macros, lists and rules with
    `override: {condition: append|replace}`.
- **falcoctl 0.14.3:** its README documents full OCI references with a digest
  (`…/plugin/cloudtrail@sha256:…`) as immutable install references.
- **Falcosidekick 2.35.1:**
  - It serves `/`, `/ping`, `/healthz`, `/test` and `/metrics` on port 2801 (Service port name
    `http`). `/` and `/test` accept unauthenticated POSTs. It has no API that lists alerts.
  - It exports `falcosecurity_falcosidekick_falco_events_total` with the labels `hostname`,
    `rule`, `priority`, `priority_raw`, `source`, `k8s_ns_name` and `k8s_pod_name`. The counter
    lives in memory.

### Interfaces we use from earlier changes

These changes were authored in parallel. Task 1.1 confirmed each row on 2026-12-02 against the
merged code and the archived specs (bootstrap-repository, add-platform-foundation,
add-openchoreo-core, add-policy-guardrails, add-observability and add-progressive-delivery are
merged; add-team-tenancy and add-capstone-demo are still changes). Where the merged code differs
from the row, the row says so; the code wins.

| Interface | From | Used for |
|---|---|---|
| `versions.env`: `<TOOL>_VERSION` and `<TOOL>_SHA256_LINUX_AMD64` keys, groups `TOOLS_CHECK` and `TOOLS_SERVER` | bootstrap-repository | Every pin in D1. `yq` 4.54.3 is already in `TOOLS_CHECK` |
| Pinned `helm` 4.3.2 in both `TOOLS_CHECK` and `TOOLS_SERVER` | add-openchoreo-core | Render tests and installs (D13) |
| Server-recipe contract: `[group('server')]`, `[positional-arguments]`, body `@scripts/on-server.sh {{ recipe_name() }} "$@"`; `on-server.sh` resolves `scripts/<recipe>.sh`, else the single `scripts/*/<recipe>.sh`; enforced by `check-justfile`, which allows a second group (add-progressive-delivery uses one). Every `scripts/**/*.sh` needs `tests/<path>.bats` or a `# covers:` line (`check-lint script-tests`) | bootstrap-repository (D2, D3, D16) | Every server recipe (D13). As built: the implementations are `scripts/runtime-security/<recipe>.sh` themselves, like every sibling layer; there are no thin `scripts/<recipe>.sh` entry scripts |
| New offline checks are `check-<noun>` recipes added to `check`'s dependencies; `check-tests` runs `bats --recursive tests`, so `tests/runtime-security/` also runs there | bootstrap-repository (D9, D17) | `check-runtime-security` (D13) |
| Layer recipes in `just/<layer>.just`, imported by the root `justfile` | add-openchoreo-core, add-team-tenancy | `just/runtime-security.just` (D13) |
| `export-diagrams`: every page of `docs/*.drawio` to `docs/<base>-<page slug>.png` | bootstrap-repository | The alert-path diagram (D14) |
| README Layout and Roadmap rows, the Proof cells of rows `GRD-4` and `AREA-2` in `docs/capstone.md`, ADR index | bootstrap-repository (D15, D16) | Task 8.3 |
| Cluster `oss-platform`, its kubeconfig, `require_cluster` and `report.sh` in `scripts/lib/` | add-platform-foundation (C6) | Every kubectl, helm and docker call; the verify line format |
| k3d node labels `k3d.cluster=oss-platform` and `k3d.role=server` | add-platform-foundation | BTF check and the node-process check |
| No port registry row for a Falcosidekick UI (C5) | add-platform-foundation | Nothing is published here (D7) |
| `platform/openchoreo/namespaces.yaml` `systemNamespaces` | add-openchoreo-core (D12) | D5 list and its offline coverage test |
| `platform/gatekeeper/config.yaml` exclusion list (as merged: `kube-*`, `gatekeeper-system`, `openchoreo-*`, `cert-manager`, `external-secrets`, `thunder`, `openbao`, `oss-platform-*`, `argo-rollouts`, `falco-system`, `monitoring`); label scope on `openchoreo.dev/environment` (staging and production; `ns-must-have-gk` matches only `gk-demo-*`) | add-policy-guardrails (D3) | D5 coverage test; D10 |
| Bring-up recipe `create-platform` (add-openchoreo-core, `scripts/openchoreo/create-platform.sh`). As merged it runs `apply-policies`, `install-observability`, then `install-progressive-delivery`, with a comment reserving both Falco steps for this change | add-openchoreo-core, add-policy-guardrails, add-observability, add-progressive-delivery | D11 and the Migration Plan. As built: this change inserts `install-falco` after `apply-policies` and again after `install-observability`, before `install-progressive-delivery` |
| `promql.sh query --via apiserver` (output: one line `<labels JSON><TAB><value>` per series) / `just query-prometheus`; Grafana dashboard contract (`grafana_dashboard: "1"`, `grafana_folder`, the loader watches `monitoring` and `falco-system`); Prometheus pods labelled `app.kubernetes.io/name: prometheus`, `operator.prometheus.io/name: openchoreo-observability`; its NetworkPolicy spike proved that node traffic (kubelet probes, the API server proxy) passes kube-router without a rule | add-observability | D11 |
| `scripts/lib/report.sh`: `PASS <id>`, `FAIL <id>: <first line of the reason>`, `SKIP <id>: <reason>`, the summary `<n> passed, <n> failed[, <n> warned][, <n> skipped]`, a failed check's further lines indented on stderr, and the `VERIFY_ROWS` v1 row `{"v":1,"check":…,"status":…,"seconds":<integer>,"detail":…}` with an empty detail for a pass | add-platform-foundation (D11) | D9 output |
| Layer registry `verify/layers.toml` and `verify/masterplan-labels.txt` (a later change; it registers this layer). Its design lists 13 of this layer's IDs (no `system-namespaces-covered`, `no-shell-alert-without-tty` or `sidekick-isolated`) and `namespace:falco-test` as the sweep | add-capstone-demo (D1, D13) | D14 labels; add-capstone-demo extends its list to the 16 IDs (Workflow follow-up) |

## Goals / Non-Goals

**Goals:**

- Every run behaves the same way:
  - Pinned artefacts verified by checksum or digest.
  - No floating rule updates.
  - Rules are guaranteed loaded before tests run.
- Alerts are trustworthy:
  - Every rule scopes itself to team workloads.
  - Platform noise is removed at the source, based on evidence.
  - No rule shadows another.
  - Every live check proves its own run, never a stale counter or a missing event.
- Every behaviour in the spec can be proved by an unattended command: offline in `just check`,
  live in `just verify-runtime-security`.
- No new network exposure, and no default credentials.

**Non-Goals:**

- Tuning for multi-node clusters or other container runtimes. The design assumes one k3d server
  node.
- Replacing the admission guardrails. Runtime detection complements them and enforces nothing.
- Hardening Falco itself beyond what the chart offers (for example capability-only mode). This is
  recorded as a later option in D2.

## Decisions

### D1. Falco chart 9.2.2, pinned by checksum and digests

We use the upstream Helm chart at 9.2.2 (Falco 0.45.2). The archive is downloaded with `helm pull`
into `~/.cache/oss-platform/charts/`, outside the synced working tree, and checked with
`sha256sum -c` before any cluster call. Images are pinned as `tag@digest`.

- **Alternative: 9.2.1, the lab-verified version.** It was rejected as the default because 9.2.2
  is a patch release (refreshed CA store, OpenSSL 3.5.9, container plugin 0.7.6) on the same Falco
  minor. 9.2.1 is the fallback if spike 1.2 finds a regression.
- **Alternative: Falco's operator chart (`falco-operator`).** Rejected: it adds more moving parts,
  and the lab never verified it.
- **Alternative: rendering and committing raw manifests.** Rejected: we would lose upstream fixes
  for no gain.

**Pins.** All of these go in the versions file. Image digests are the multi-arch index digests
from Docker Hub, resolved on 2026-12-01.

| Key | Value |
|---|---|
| `FALCO_CHART_REPO` | `https://falcosecurity.github.io/charts` |
| `FALCO_CHART_VERSION` | `9.2.2` |
| `FALCO_CHART_SHA256` | `b8a1aa984c3d513ab1639be760e6a07a9eb203d4da77a45a1512d382b6d3687d` |
| `FALCO_VERSION` | `0.45.2` |
| `FALCO_IMAGE_DIGEST` | `sha256:1562a643953f938e02f47319b5214d93a235f11f646d60e9b8a516fd5a64698e` |
| `FALCOCTL_VERSION` | `0.14.3` |
| `FALCOCTL_IMAGE_DIGEST` | `sha256:2230fb4802aafe09455b58d38f8f1faedd8f09f042e9a18fffd397e63488c023` |
| `FALCOSIDEKICK_VERSION` | `2.35.1` |
| `FALCOSIDEKICK_IMAGE_DIGEST` | `sha256:a9bb60d2c7742febd912315ca1155839abc0199bf322c58d3adbb8b0849fadb9` |
| `FALCO_RULES_REF` | `ghcr.io/falcosecurity/rules/falco-rules:5.2.0@sha256:213c9bb201088fa23e7fe51e595ce52292ff55fa7a4d43b2628287f92b1d66d0` (tag only if spike 1.7 finds falcoctl rejects the digest) |
| `FALCO_RULES_FILE_URL` | `https://raw.githubusercontent.com/falcosecurity/rules/falco-rules-5.2.0/rules/falco_rules.yaml` |
| `FALCO_RULES_FILE_SHA256` | `30a1a60263ab97650c851011468da03b17fc0096a7cfa3b6686eba5de73b865b` |
| `FALCO_CONTAINER_PLUGIN_REF` | `ghcr.io/falcosecurity/plugins/plugin/container:0.7.6@sha256:b754131d80b2487aa1438087738d7ec096a70f29473cecd03cf14bfa8e29df1a` (the multi-arch index, resolved in spike 1.7) |
| `FALCO_TEST_IMAGE` | `docker.io/library/busybox:1.37.0@sha256:a7dbc319b1438115a207e11930dc4bb3e643dcb3ec0bdd694bb36cd8fad289ec` |

No new tool pin is added here: `helm` and `yq` come from earlier changes (D13).

### D2. `modern_ebpf` driver, privileged container

We set `driver.kind: modern_ebpf` and keep `driver.modernEbpf.leastPrivileged: false`. The modern
probe is CO-RE: it needs only kernel BTF, with no headers, no module and no driver-loader init
container. `install-falco` first runs `docker exec <k3d server node> test -r /sys/kernel/btf/vmlinux`
to enforce the kernel prerequisite.

- **Alternative: `kmod`.** Rejected. A privileged pod inside the privileged k3d node could load a
  module into the host kernel, so access is not the obstacle. The reasons are that the module
  must be built against host kernel headers that the server does not ship for automation, and
  that it would place out-of-tree code in the one kernel every service on the server shares.
- **Alternative: `auto`.** Rejected: it adds the driver loader and could choose kmod, so the choice
  would not be deterministic.
- **Alternative: legacy `ebpf`.** Rejected: chart 9.0 removed it.
- **Alternative: `leastPrivileged: true`** (only `BPF`, `PERFMON`, `SYS_RESOURCE` and `SYS_PTRACE`
  capabilities). Not verified inside a nested container. The gain is small, because the k3d node
  is itself a privileged container. This is left as a later hardening step.

**Outcome (spike 1.2, 2026-12-02).** Chart 9.2.2 with `modern_ebpf` ran in the k3d node on kernel
7.0.0-38: the log showed `Falco version: 0.45.2` and `Opening 'syscall' source with modern BPF
probe`, with `libpman: disabled BPF iterators (not running in the root PID namespace …)` and a few
`failure while attaching TOCTOU mitigation program` lines, both harmless (detection continues).
No variable from the fallback list (`disableIterators`, chart 9.2.1, the metacollector) was needed.

**Consequence.** The Falco pod is privileged inside a privileged node container on the host
kernel. Anyone who controls a pod in `falco-system`, or can change the Falco DaemonSet, controls
the server as root. `docs/runtime-security.md` states this, and the namespace stays
platform-owned.

### D3. Ruleset delivery: pinned falcoctl install, no follow

falcoctl installs `FALCO_RULES_REF` and the container plugin at pod start, and verifies their
signatures. We set `falcoctl.artifact.follow.enabled: false`, so rules never change between
installs. The Falco pod then runs one container (`falco`) plus the `falcoctl-artifact-install` init
container.

- Both references are pinned by digest. Spike 1.7 (2026-12-02) confirmed that falcoctl 0.14.3
  accepts `name:tag@sha256:…` (it pulls `name@sha256:…`), verifies both signatures, and installs
  `container-0.7.6`. The OCI layer's `falco_rules.yaml` hashes to `FALCO_RULES_FILE_SHA256`, the
  same file as the git tag the offline lint downloads, so the file the lint validates is the file
  the cluster loads. The pinned Falco 0.45.2 image bundles the same ruleset file and container
  plugin 0.7.6.
- The rules artefact's config declares only `engine_version_semver` 0.57.0; the plugin
  requirement (`container` 0.4.0) is inside the rules file. Falco's `/versions` reports the
  loaded plugin, and `falco-driver` checks it equals the pinned tag.
- The follow refs are pinned to the same reference although the follow sidecar is off, so the
  rendered falcoctl config holds no floating `falco-rules:5`.
- **Alternative: the chart default (`falco-rules:5` and a weekly follow sidecar).** Rejected: it
  brings silent rule changes and non-reproducible alerts.
- **Alternative: vendoring the 1,278-line stable ruleset into the repository.** Rejected: a large
  copied file to keep updated by hand.
- **Fallback: turn off both falcoctl containers and use the rules and plugin bundled in the Falco
  image.** The chart supports this since 9.2.0. Use it only if `ghcr.io` is unreachable from the
  cluster. It works offline, but the rules version then depends on the image.

### D4. Priority floor `warning`, `rule_matching: all`

We set `falco.priority: warning` and `falco.rule_matching: all`.

- The floor drops the stable NOTICE and INFO rules. On this platform those rules are mostly noise.
  For example, "Contact K8S API Server From Container" is written to fire for any unlisted
  container that talks to the API server, and every OpenChoreo, Gatekeeper and cert-manager
  controller does that. Falco does not even load rules below the floor, which saves CPU.
- `all` means one event can raise every rule it matches. This removes the shadowing we met in the
  lab. A root interactive shell raises both of our rules.

Our rules use priority WARNING, so they sit above the floor. These choices are recorded in
`docs/runtime-security.md`, not in the ADR (D14).

- **Alternative: floor `debug`, the default.** Rejected: hundreds of alerts at idle.
- **Alternative: `rule_matching: first`.** Rejected: the order of rules files silently decides
  which alert you see.
- **Alternative: disabling the whole stable ruleset.** Rejected: we would lose useful WARNING and
  CRITICAL coverage, such as container escape, fileless execution and drop-and-execute.
- **Cost:** `all` evaluates more rules per event. We record `kubectl top pod` for the Falco pod in
  the verify output (for information, not as a gate).

### D5. Our own rules, scoped to team workloads, with explicit exemptions

`platform/runtime-security/falco/rules/oss-platform-rules.yaml` is mounted as
`/etc/falco/rules.d/oss-platform-rules.yaml`. It loads after the stable file, so it can use the
stable macros (`spawned_process`, `container`, `shell_procs`, `container_entrypoint`,
`never_true`). Outline:

```yaml
- required_engine_version: 0.57.0
- required_plugin_versions:
    - name: container
      version: 0.4.0

# Platform-owned namespaces: no team workload ever runs here. Exact names only, never a
# prefix, so nobody can hide a workload by choosing a namespace name. A layer that adds a
# platform namespace adds it here; tests/runtime-security/namespaces.bats fails when a namespace
# in the guardrails' Config exclusions or OpenChoreo's namespaces.yaml is missing.
- list: oss_platform_system_namespaces
  items: [kube-system, kube-public, kube-node-lease, gatekeeper-system, falco-system,
          cert-manager, external-secrets, openbao, thunder, oss-platform-system,
          openchoreo-control-plane, openchoreo-data-plane, openchoreo-observability-plane,
          oss-platform-probe, oss-platform-teams, monitoring, argo-rollouts]
- macro: oss_platform_system_namespace
  condition: (k8s.ns.name in (oss_platform_system_namespaces))

# Reserved for a future build plane. add-openchoreo-core installs no workflow plane, so no
# namespace is exempt for builds today.
- macro: oss_platform_build_namespace
  condition: (never_true)

# Pod containers carry the namespace from their CRI labels. k3d node-level processes (docker
# exec, and what k3s and containerd start) resolve with the node's Docker ID and no namespace
# (spike 1.3), so this macro alone keeps them out.
- macro: oss_platform_pod_container
  condition: (container and k8s.ns.name exists)
- macro: oss_platform_workload
  condition: (oss_platform_pod_container and not oss_platform_system_namespace)

# runc's exec helper ("6 init", parent runc started from /bin/runc), seen live on 2026-12-02 for
# every kubectl exec into a root container (see below).
- macro: oss_platform_runc_exec_init
  condition: (proc.pname = runc and proc.args = init and proc.pexepath = /bin/runc)

# Hook for future, reviewed exceptions (extend with override: condition: replace).
- macro: oss_platform_expected_root_process
  condition: (never_true)

- rule: Interactive shell in workload container
  desc: >
    A shell started directly in a team workload container through the container runtime (for
    example kubectl exec -it) with a terminal attached.
  condition: >
    spawned_process and oss_platform_workload and shell_procs
    and proc.tty != 0 and container_entrypoint
  output: >
    Interactive shell in workload container (ns=%k8s.ns.name pod=%k8s.pod.name
    container=%container.name id=%container.id image=%container.image.repository:%container.image.tag
    user=%user.name uid=%user.uid shell=%proc.name pid=%proc.pid parent=%proc.pname
    cmdline=%proc.cmdline terminal=%proc.tty)
  priority: WARNING
  tags: [oss_platform, container, shell, mitre_execution, T1059]

- rule: Root process in workload container
  desc: A process started as UID 0 in a team workload container. Guardrails deny root in policed namespaces.
  condition: >
    spawned_process and oss_platform_workload and user.uid = 0
    and not oss_platform_runc_exec_init and not oss_platform_build_namespace
    and not oss_platform_expected_root_process
  output: >
    Root process in workload container (ns=%k8s.ns.name pod=%k8s.pod.name
    container=%container.name id=%container.id image=%container.image.repository:%container.image.tag
    user=%user.name uid=%user.uid proc=%proc.name pid=%proc.pid cmdline=%proc.cmdline parent=%proc.pname)
  priority: WARNING
  tags: [oss_platform, container, users, mitre_privilege_escalation]

# Positive control for the live checks (D9). Not namespace-scoped on purpose: it proves that
# Falco saw an exec and resolved its metadata, so "no platform alert" means "exempt", not
# "missed". Only commands carrying the marker match. Host processes (the kubectl and script
# that launch the marker) are not containers and never match.
- rule: Platform self-test marker
  desc: A command carrying the oss-platform self-test marker, run by the runtime-security checks.
  condition: >
    spawned_process and container and proc.cmdline contains "oss-platform-selftest-"
  output: >
    Platform self-test marker (ns=%k8s.ns.name pod=%k8s.pod.name id=%container.id
    type=%container.type user=%user.name uid=%user.uid proc=%proc.name pid=%proc.pid
    cmdline=%proc.cmdline terminal=%proc.tty)
  priority: WARNING
  tags: [oss_platform, selftest]

# Tuning of stable WARNING+ rules goes below. Add an entry only for an alert seen in the noise
# capture (task 1.5), and cite it in a comment (rule, namespace, process).
```

- We replace the upstream "Terminal shell in container" rule rather than tuning it. That rule is
  NOTICE, so the floor removes it anyway. It is also not scoped to namespaces.
- The shell rule keeps `container_entrypoint`: it detects shells started through the runtime,
  which is what `kubectl exec -it` does. A TTY shell spawned from inside a workload (for example
  through Python's `pty`) is a different behaviour and is not claimed by the spec. If spike 1.4
  shows the macro misses `kubectl exec -it` under k3s, the macro is dropped and the spec wording
  widens with it.
- We name our rules after what they mean on this platform. Their outputs carry the namespace, pod,
  container ID, PID and image explicitly, so Falcosidekick's labels, our formatter and the live
  test's matching never depend on suggested-output defaults.
- Where a stable rule offers a hook macro (`known_drop_and_execute_activities`,
  `user_known_read_sensitive_files_activities`, `user_known_stand_streams_redirect_activities`,
  …), tuning replaces that macro. No tuning is written in advance: the kind-era drop-and-execute
  noise came from kind's OCI hook, which k3d does not have. Task 3.3 adds entries only from the
  1.5 capture.
- Otherwise we use `override: condition: append` with `and not oss_platform_system_namespace`
  (plus, if a node process is the source, a narrow evidenced macro). Only use this for rules whose
  condition is a plain chain of `and` clauses, because appended text binds to the last `or`
  clause. As built there is no combined `oss_platform_exempt` macro: the 1.5 capture needed no
  stable-rule tuning, and Falco warns about an unused macro.
- **Host-level processes are not exempted wholesale.** Spike 1.3 showed that the processes k3s
  and containerd start resolve with the node container's Docker ID and no namespace (not `host`),
  so the platform rules already skip them through `oss_platform_pod_container`. Stable WARNING+
  alerts from node or host processes are accepted: they are shown by `show-alerts … all`, and
  they are outside the noise budget, which counts only the listed namespaces. The 1.5 capture
  (14 minutes idle and a sample component deploy, 2026-12-02) showed no stable alert at all, so
  task 3.3 added no tuning.
- **runc's exec helper (live evidence, 2026-12-02).** For every `kubectl exec` into a root
  container, runc re-executes itself inside the container before it starts the requested command:
  `proc.name` `6`, command line `6 init`, parent `runc`, UID 0, with the pod's namespace. The root
  rule reported it beside the real command, two alerts per exec. `oss_platform_runc_exec_init`
  exempts exactly that shape. The name and arguments alone are not enough: a root process in a
  workload can rename a forked child to `runc` with `prctl(PR_SET_NAME)`, which needs no exec, and
  run `<payload> init` from it. So the macro also requires the parent's executable path, measured
  live on 2026-12-02: `proc.pexepath` `/bin/runc` (the k3s image's runc; the helper itself shows
  `proc.exepath` `/runc`). A workload process gets that parent path only by executing a file at
  `/bin/runc`, and as root that exec raises the root alert itself. The blind spot that remains is
  a root `<anything> init` started by a non-root process that was itself started from `/bin/runc`
  inside the workload (through a set-user-ID binary). `namespaces.bats` keeps the path term in
  the macro.
- We disable a rule through `falco.rules` only as a last resort, with the reason recorded in
  `docs/runtime-security.md`.
- The offline lint (D13) fails when a name that starts with `oss_platform_` is used in a
  condition but not defined as a list or macro. Falco treats an unknown identifier inside
  `in (…)` as a literal string, so `falco -V` alone would not catch a misspelt list.

Alternatives considered:

- **Keep the course's rule names ("Terminal shell in container", "Container Running as Root").**
  Rejected: neither has namespace scoping, and the root rule's CRITICAL sibling was unreachable
  under `first` matching. The docs map the course names to ours (D14).
- **Prefixes such as `openchoreo-` or `oss-platform-`.** Rejected: anyone who may create a
  namespace could choose a matching name and hide from both rules. Exact names plus the coverage
  tests (offline and live) catch a forgotten namespace instead.
- **Exempt by image.** Rejected: brittle across upgrades. A namespace is what the platform
  actually owns.
- **Derive "system" from the absence of the OpenChoreo environment label.** Rejected: hand-made
  namespaces such as `falco-test` also lack that label, and those are exactly where detection is
  needed.

### D6. Pod metadata from CRI labels; no metacollector

`collectors.kubernetes.enabled: false`. The container plugin reads `k8s.ns.name` and
`k8s.pod.name` from the pod's CRI labels through `/run/k3s/containerd/containerd.sock`. That socket
is already in the chart's default socket list, and the chart mounts its directory. Its `create`
hook fetches metadata before a container's first process starts.

Because the k3d node's cgroup layout differs from the kind lab (Context), spike 1.2 required exact
values, not just present fields: `k8s.ns.name` and `k8s.pod.name` equal to the scratch pod's, and
`container.id` equal to the first 12 characters of its `status.containerStatuses[0].containerID`.
All three held on 2026-12-02 with chart 9.2.2 and `disableIterators` left at its default
(`container.type` `containerd`), so no fallback was taken. The live test also matches every
alert to the probe's container ID.

- **Alternative: `k8s-metacollector` with the `k8smeta` plugin.** Rejected: an extra Deployment and
  gRPC stream, only to get Deployment-level fields the rules do not use. It is the fallback if
  spike 1.2 shows CRI metadata is missing or wrong in k3d.

### D7. Falcosidekick: one replica, cluster-internal, no UI, ingress restricted

We set `falcosidekick.enabled: true`, `replicaCount: 1` (single node) and `webui.enabled: false`.
We configure no outputs; the Prometheus endpoint is always served.

- Operators reach `/ping` and `/metrics` through the API server service proxy:
  `kubectl get --raw /api/v1/namespaces/falco-system/services/falco-falcosidekick:http/proxy/ping`.
  This needs no port-forward, NodePort or tunnel.
- `/` and `/test` accept unauthenticated POSTs, so any pod could otherwise inject fake events with
  any namespace label. That would feed our counted checks and fire the chart's PrometheusRule
  alerts. `platform/runtime-security/networkpolicy-falcosidekick.yaml` therefore admits ingress to
  the Falcosidekick pods on TCP 2801 only from:
  - the Falco pods (`app.kubernetes.io/name: falco`, `app.kubernetes.io/instance: falco`) in
    `falco-system`;
  - the Prometheus pods (`app.kubernetes.io/name: prometheus`,
    `operator.prometheus.io/name: openchoreo-observability`) in `openchoreo-observability-plane`.

  API-server-proxy traffic and kubelet probes come from the node itself, which k3s's embedded
  kube-router accepts. Task 4.4 proved it on 2026-12-02: `/ping` through the proxy answered `pong`
  and the pod stayed Ready with the policy in place, so the `ipBlock` fallback was not needed. The
  live check `sidekick-isolated` shows that a pod in `falco-test` cannot reach port 2801 (kube-router
  rejects the connection, so it fails in about one second); with the policy deleted the same
  request answered `pong`. The policy also carries `app.kubernetes.io/managed-by: oss-platform`.
- The Falco pods get an ingress policy too, `platform/runtime-security/networkpolicy-falco.yaml`
  (`falco-ingress`), with no allow rule. Falco's embedded webserver listens on port 8765 of the pod
  address, and `/versions` names the exact Falco, engine and plugin versions, which helps an
  attacker tailor an evasion; no pod needs it, because Falco only sends. Kubelet probes and the API
  server pod proxy that `falco-driver` reads `/versions` through come from the node and still pass
  (verified on 2026-12-02 after review: `falco-driver` passed with the policy; from a scratch pod
  `/versions` was refused with it and answered without it). `sidekick-isolated` also checks it.
- Falcosidekick runs with the baseline every other platform component sets, through the chart's
  `falcosidekick.podSecurityContext` and `falcosidekick.securityContext`: non-root (the chart's UID
  1234), `RuntimeDefault` seccomp, no privilege escalation, every capability dropped and a
  read-only root file system. `falco-system` enforces Pod Security `privileged`, so nothing else
  would apply it.
- `helm test` is never run, and its hook is not rendered (D13).
- The foundation's port registry has no row for a Falcosidekick UI (its contract C5). The UI stays
  off and there is no `open-falcosidekick-ui` recipe. `no-exposure` asserts that no Service in
  `falco-system` is of type NodePort or LoadBalancer.
- **Alternative: the Falcosidekick UI.** Rejected: it needs Redis and a PVC (which the lab left
  behind), and its default login is `admin/admin`.
- **Alternative: NodePort plus an `ssh -L` tunnel.** Rejected: there is no UI to show, so it would
  only add a port.
- **Alternative: `kubectl port-forward`.** Rejected: it dies when the pod is replaced.

### D8. Alert retrieval from Falco's JSON output, formatted by one tested tool

Falcosidekick cannot list past alerts, so Falco's stdout is the source of truth.
`scripts/runtime-security/falco_alerts.py` is a Python module and CLI. It uses the standard
library only, has type hints, and runs on the server's system `python3`, the same way as the
capstone tools in `scripts/capstone-demo/`. Its job:

- Read the log lines from stdin.
- Keep only JSON objects that have `rule`, `priority`, `time` and `output_fields`. This skips
  Falco's plain-text log lines and its JSON rules-loading messages.
- Filter by namespace, rule, PID and whether Kubernetes metadata is present.
- Print either tab-separated lines (`time`, `priority`, `rule`, `ns/pod`, `cmdline`, oldest first)
  or JSON for other tools.

`just show-alerts [since] [namespace] [scope]` takes positional arguments, with the defaults `10m`,
empty (all namespaces) and `pods` applied inside `scripts/runtime-security/show-alerts.sh`. It
runs:

`kubectl logs -n falco-system -l app.kubernetes.io/name=falco -c falco --since=<since> --tail=-1 --max-log-requests=10 | python3 scripts/runtime-security/falco_alerts.py …`

With scope `all`, alerts from the node and the host are included too. The live test and the demo
import the same module. Log rotation (Context) bounds how far back `show-alerts` can see; the docs
say so.

- **Alternative: a `jq` shell function, as in the lab.** Rejected: hard to unit test, and it would
  be copied into three places. (The workstation and the server both have `jq`; that is not the
  reason.)
- **Alternative: Falcosidekick's Loki or OpenSearch output plus queries.** Rejected: retrieval
  would depend on the observability stack.

### D9. A live test that needs no terminal, with positive controls

`scripts/runtime-security/runtime_check.py` has three subcommands: `test`, `verify` and `demo`,
called by the recipe scripts of `test-runtime-detection`, `verify-runtime-security` and
`start-falco-demo`. Every run draws a 6-hex run ID. The probe pod is named `falco-probe-<run id>`,
and every marker is `oss-platform-selftest-<run id>-<step>`, so each assertion matches this run's
pod or marker and never a counter or alert left by an earlier run.

The `test` subcommand:

1. Preflight checks: `falco-ready`, `rules-loaded` and `sidekick-ping` (below).
2. Delete any leftover `falco-test` namespace, then create it. Its labels are
   `app.kubernetes.io/part-of: oss-platform` and
   `app.kubernetes.io/component: runtime-security-test`. Register cleanup with `try/finally` and a
   SIGINT/SIGTERM handler.
3. Run a server-side dry run of the root busybox pod. If admission denies it, fail with "runtime
   test needs an unpoliced namespace".
4. Record T0 (UTC, minus one second). Start `falco-probe-<run id>` (`FALCO_TEST_IMAGE`,
   `sleep 600`, `runAsUser: 0`) and wait for it to be Ready. Read its container ID.
5. `kubectl exec <pod> -- id`: a root process that is not a shell.
6. `kubectl exec <pod> -- sh -c 'true oss-platform-selftest-<run id>-a'`: a shell with no
   terminal.
7. A shell with a terminal and no human present:

   `script -qec "kubectl exec -it -n falco-test <pod> -- sh -c 'true oss-platform-selftest-<run id>-b'" /dev/null`

   `script` (util-linux) gives `kubectl` a pseudo-terminal, so the container shell gets a TTY. The
   fallback is Python's `pty.spawn`.
8. Poll `kubectl logs --since-time=T0` every 2 seconds, for up to 60 seconds, until these hold for
   `falco-test/<pod>`:
   - a "Root process in workload container" alert with `proc.name` `id` (step 5);
   - for marker `a`: the self-test alert, a root alert with the same `proc.pid`, and no shell alert
     with that PID (`no-shell-alert-without-tty`);
   - for marker `b`: the self-test alert, a shell alert with the same `proc.pid`, and a root alert
     with that PID and `proc.name` `sh` (`detect-shell-and-root`).
9. Poll Falcosidekick `/metrics` until the series with `k8s_pod_name="<pod>"` sum to at least 2
   (`sidekick-counted`). The pod name is new in every run, so a series left by an earlier run
   cannot satisfy this.
10. From the probe pod, `wget -T 3` to Falcosidekick's ClusterIP on port 2801 (`/ping`) and to the
    Falco pod's IP on port 8765 (`/versions`) must both fail (`sidekick-isolated`).
11. Delete the namespace (`--wait`, 120 seconds).

The `verify` subcommand runs the checks below in this order and exits non-zero on any `FAIL`. The
check IDs are a stable interface: add-capstone-demo's layer registry declares them.

| Check ID | What it checks |
|---|---|
| `falco-ready` | The DaemonSet is ready, and the `falco` container has not crashed in the last hour: a restart whose `lastState.terminated.finishedAt` is within the hour fails unless its reason is `Unknown` or `ContainerStatusUnknown` (the runtime lost the container, as after a node restart: `k3d cluster stop` and `start`, `docker restart` of the node, a reboot) or `Completed` (exit 0); such a restart is printed in the detail. The detail shows `kubectl top pod`. |
| `falco-driver` | `/versions`, read through the API server pod proxy (`/api/v1/namespaces/falco-system/pods/<pod>:8765/proxy/versions`), reports `falco_version` equal to `FALCO_VERSION`. The rendered `falco.yaml` in the chart's ConfigMap has `engine.kind: modern_ebpf`. If the `falco` container started less than an hour ago (`state.running.startedAt`, where its log begins), its log also shows the modern BPF line. |
| `rules-loaded` | The pod's `checksum/rules` and `oss-platform.dev/artifacts` annotations equal the DaemonSet template's (D12), and the `oss-platform-rules.yaml` key in ConfigMap `falco-rules` equals the repository file (trailing newline ignored). The pod is Ready, which Falco only reaches after loading every rules file. If the `falco` container started less than an hour ago, its log also shows the file passed schema validation. |
| `sidekick-ping` | Falcosidekick `/ping` through the API server service proxy returns `pong`. |
| `no-exposure` | Every Service in `falco-system` is `ClusterIP`; no UI or Redis. |
| `system-namespaces-covered` | Every live namespace matched by the guardrails `Config` exclusions, and every namespace labelled `app.kubernetes.io/managed-by=oss-platform` (the mark the foundation's `ensure_namespace` sets), is in the Falco list. Skipped: `falco-test`, namespaces labelled `oss-platform.dev/verify` (other layers' throwaway namespaces) and namespaces with `openchoreo.dev/environment`. |
| `guardrails-admit` | Regression guard: the DaemonSet's pod template is admitted in `falco-system` by a server-side dry run, and `falco-system` holds no `FailedCreate` event (each one is named). |
| `guardrails-audit-clean` | Regression guard: no constraint violations in `falco-system`. |
| `noise-budget` | Window: 10 minutes, or since the newest `falco` container started (its log begins there) if that is shorter. The window is printed. No alert whose `k8s.ns.name` is in the Falco list, other than "Platform self-test marker". |
| `detect-shell-and-root` | Steps 2 to 8 above, marker `b` and step 5. |
| `no-shell-alert-without-tty` | Step 8, marker `a`. |
| `sidekick-counted` | Step 9. |
| `sidekick-isolated` | Step 10: neither Falcosidekick nor Falco's webserver answers a workload pod. |
| `exempt-system-namespace` | `kubectl exec` of `id`, then the TTY command of step 7 with marker `c`, in the `falco` container in `falco-system`. Pass only if the self-test alert for marker `c` arrives with `k8s.ns.name` `falco-system` and the Falco container's ID, and neither platform rule fires for its PID or for `id`. |
| `exempt-node-process` | `docker exec <node> sh -c 'true oss-platform-selftest-<run id>-d'` in the k3d server node (labels `k3d.cluster=oss-platform`, `k3d.role=server`). Pass only if the self-test alert arrives with the `container.id` that spike 1.3 recorded for node execs, and neither platform rule fires for its PID. |
| `forwarding` | `SKIP` when forwarding is off or no Prometheus exists; otherwise the D11 query. |

The chart names its ConfigMaps after the release (task 4.1): `falco` holds `falco.yaml`, and
`falco-rules` holds the custom rules under the key `oss-platform-rules.yaml`.

The noise-budget check reads the system-namespace list from the rules file with
`yq -o=json`, so there is no second copy of the list. A unit test runs the same reader on the
committed rules file and checks that it returns the list the macro uses.

**Output.** Each check prints one line in the format of the foundation's `report.sh` (task 1.1
confirms the exact format and whether it has a skip status). A unit test compares the Python
output with `report.sh` output for the same results. When `VERIFY_ROWS` is set, each check also
appends a v1 row to that file:
`{"v":1,"check":"<id>","status":"pass|fail|skip","seconds":<integer>,"detail":"…"}`, byte for byte
as `report.sh` writes it (an empty detail for a pass; a pass's detail goes to stderr). So
add-capstone-demo can register the layer as `rows` without editing this layer's code.

**Positive control in the node.** Spike 1.3 showed that `docker exec` processes in the node resolve
with the node container's Docker ID (not `host`), so the self-test rule needs no extra clause, and
`exempt-node-process` expects the first 12 characters of `docker inspect -f '{{.Id}}'` of the
node container.

`start-falco-demo` creates a pod named `falco-demo-<run id>` the same way. It then runs
`kubectl exec -it … -- sh` attached to the operator's terminal. When the shell exits, it prints
that pod's alerts in the `show-alerts` format and deletes the namespace. If stdin is not a
terminal, it exits non-zero at once with "start-falco-demo needs a terminal; use
just test-runtime-detection for unattended runs". From the workstation, bootstrap's `on-server.sh`
adds `ssh -t` only when stdin and stdout are terminals. Task 6.6 therefore verifies it unattended
with `printf 'whoami\nexit\n' | script -qec 'just start-falco-demo' /dev/null`.

- **Alternative: `kubectl run -it`, as in the lab.** Rejected: it needs a human terminal.
- **Alternative: the `event-generator` chart.** Rejected: it fires dozens of unrelated rules from
  a large image, and our two rules still need targeted triggers.
- **Alternative: a non-root test pod in a policed namespace.** Rejected: it would need CVE scan
  data, a commit-sha annotation and more, only to show the shell rule.
- **Alternative: assert on the cumulative `k8s_ns_name="falco-test"` series.** Rejected: the
  counter lives in Falcosidekick's memory and Prometheus keeps the series, so after the first
  successful run the check would pass even with delivery broken.
- **Alternative: negative-only exemption checks.** Rejected: "no alert" also results when Falco
  misses the exec or fails to resolve metadata. The self-test marker turns each into a positive
  observation.

### D10. Admission compatibility by staying outside the guardrails' scope

`falco-system` passes admission for two independent reasons. It never carries the OpenChoreo
environment label that the constraints select on. And the guardrails' Gatekeeper `Config` already
lists it in the exclusions for every Gatekeeper process (add-policy-guardrails D3). This change
edits no constraint, no scope and no `Config` entry.

`falco-test` is unpoliced only because it has no environment label. It must not be added to the
`Config` list.

`platform/runtime-security/namespace.yaml` creates `falco-system`, so Helm runs without
`--create-namespace`. Its labels are:

- `app.kubernetes.io/part-of: oss-platform`
- `app.kubernetes.io/component: runtime-security`
- `pod-security.kubernetes.io/enforce: privileged`, plus the matching `audit` and `warn` labels
- `app.kubernetes.io/managed-by: oss-platform`, the mark the foundation's `ensure_namespace` puts on
  every platform namespace (added as built; `falco-system` is in the Falco list, so the live
  coverage check expects it)

Checks:

- **Offline** (`tests/runtime-security/namespaces.bats`):
  - neither `namespace.yaml` nor the test tool's namespace definition contains the key
    `openchoreo.dev/environment`;
  - `falco-system` stays in `platform/gatekeeper/config.yaml`'s exclusions, and `falco-test` does
    not appear there.
- **Live regression guards.** `guardrails-admit` submits a Pod built from the DaemonSet template to
  `falco-system` as a server-side dry run. `guardrails-audit-clean` sums the audit violations whose
  namespace is `falco-system` and expects zero. Both pass trivially today because of the `Config`
  exclusion; they exist to catch a change to it.
- **Live, in the test.** The live test's preflight dry run fails fast if `falco-test` ever becomes
  policed.

Detection matters most where prevention does not reach. That means the `development` environment,
which is unpoliced by design, and any namespace during a webhook outage, because the webhook fails
open. `docs/runtime-security.md` says so.

- **Alternative: Gatekeeper's `admission.gatekeeper.sh/ignore` namespace label.** Rejected: it
  needs a controller flag, and it would hide `falco-system` even from a future cluster-wide policy
  we might want.
- **Alternative: exempting by image.** Rejected: fragile, and it would let a same-named image
  through anywhere.

### D11. Optional forwarding to the observability stack

`install-falco` takes `--forwarding auto|on|off` (default `auto`). It is an argument, not an
environment variable, because bootstrap's delegation passes only arguments to the server.

- With `on`, or with `auto` when `crd/servicemonitors.monitoring.coreos.com` and
  `crd/prometheusrules.monitoring.coreos.com` both exist, the install adds
  `-f platform/runtime-security/falco/values-forwarding.yaml`. That file sets:
  - `falcosidekick.serviceMonitor.enabled: true` (scrape interval 30s);
  - `falcosidekick.prometheusRules.enabled: true` (the chart's per-priority rate alerts);
  - `falcosidekick.grafana.dashboards.enabled: true`, with
    `configMaps.falcosidekick.folder: Security` and `folderAnnotation: grafana_folder`. The
    ConfigMap is labelled `grafana_dashboard: "1"` in `falco-system`, which add-observability's
    loader already watches. A single-word folder matches the existing folders and keeps a space out
    of the sidecar's target-directory annotation.
- With `on` and a missing CRD, the install fails before Helm and names the CRD.
- With `auto` and missing CRDs, the install prints a note.
- **Bring-up order.** add-observability and add-progressive-delivery merged first, so this change
  inserts both Falco steps itself: `install-falco` after `apply-policies`, and again after
  `install-observability`, before `install-progressive-delivery`. On a fresh bring-up the second
  run's `auto` mode finds the CRDs. On a cluster where Falco was installed before the observability
  layer, `install-falco` is re-run once after `install-observability`. Switching forwarding on or
  off changes only Falcosidekick's objects, never the Falco pod.
- **The `forwarding` check** queries
  `sum(falcosecurity_falcosidekick_falco_events_total{k8s_pod_name="<this run's pod>"})` and needs a
  value above zero within 120 seconds. It uses `scripts/observability/promql.sh query --via apiserver`
  when that script exists; otherwise the same API server proxy path to
  `openchoreo-observability-prometheus:9091`. It reports `SKIP` when forwarding is off or neither
  exists. The pod name is new in every run, so the series cannot be stale. (`increase()` was
  rejected: a series that first appears at its final value gives an increase of zero.)
- OpenChoreo's Prometheus selects every ServiceMonitor and PrometheusRule. If that changes,
  add-observability adds the selector label to `values-forwarding.yaml`.
- Logs need no work here: if OpenChoreo's OpenSearch logs module runs Fluent Bit on every
  namespace except `kube-system`, it already ships Falco's JSON stdout.
- add-observability owns the metrics stack. This change installs no Prometheus and deletes no CRD.

Alternatives considered:

- **Falcosidekick's Loki output.** Rejected: there is no Loki in the planned stack.
- **Its OpenSearch output.** Rejected: it duplicates the Fluent Bit path and needs credentials.
- **Its OTLP output.** Rejected: no consumer for it is planned.
- **Discovering any Prometheus through `operated-prometheus=true`.** Rejected: add-observability
  defines one Prometheus and one query contract, so a second discovery path would drift.
- **Falco's own `/metrics` (with its drop counters).** A later addition, not needed for alert
  forwarding.

### D12. Deterministic rule roll-out

The chart's own `checksum/rules` pod annotation is the hash of the `falco-rules` ConfigMap, which
holds our rules, so any change to the rules replaces the pods. The render test asserts that the
annotation changes when the rules file changes.

The chart checksums nothing else that falcoctl reads: the ruleset and container plugin references
(`falcoctl.config.artifact.install.refs` and `collectors.containerEngine.pluginRef`) live only in
the `falco-falcoctl` ConfigMap, and the init container's arguments are just `artifact install`.
Bumping `FALCO_RULES_REF` alone (falco-rules releases on its own) would update that ConfigMap and
leave the pod, and its old ruleset, in place. So `rs_helm_args` adds one annotation of our own,
`oss-platform.dev/artifacts`, set to the sha256 of both references (a hash, not a pin): a new
reference changes the pod template and replaces the pods. The render test asserts that a changed
`FALCO_RULES_REF` changes it, and `rules-loaded` requires every pod to carry the template's value.

After `kubectl rollout status ds/falco`, `install-falco` finds the pod whose `checksum/rules` and
`oss-platform.dev/artifacts` equal the template's, and judges it by whether it was there before the
upgrade (its UID is recorded before `helm upgrade`):

- **A new pod** must log `/etc/falco/rules.d/oss-platform-rules.yaml | schema validation: ok`. It is
  minutes old, so log rotation cannot hide the line. The log is read whole into a variable and
  matched there: piping `kubectl logs` into `grep -q` under `pipefail` fails once a long log
  follows the line (grep exits at the match and the writer dies of SIGPIPE).
- **An unchanged pod** (a re-run with the same inputs) is never judged by its log, which may have
  rotated past the start-up lines or grown long: it passes when it is Ready and the cluster's
  `falco-rules` ConfigMap equals the repository file, the same evidence `rules-loaded` uses.

`verify` does not depend on start-up log lines either (D9). `watch_config_files` stays on, but
nothing depends on hot reload.

### D13. Files and recipes

The layout follows bootstrap's contract and the sibling layers:

- each recipe's implementation is `scripts/runtime-security/<recipe>.sh` itself, which
  `on-server.sh` resolves as the single `scripts/*/<recipe>.sh` (task 1.1; every sibling layer does
  the same, so there are no thin `scripts/<recipe>.sh` entry scripts);
- manifests and values under `platform/runtime-security/`;
- bash and standard-library Python under `scripts/runtime-security/`, reusing `scripts/lib/`;
- bats and `unittest` suites under `tests/runtime-security/`, run by `check-runtime-security`;
- nothing under `tools/`, which is bootstrap's uv project for check tooling.

```text
just/runtime-security.just            recipes, imported by the root justfile
platform/runtime-security/
  namespace.yaml                      falco-system with labels (D10)
  networkpolicy-falco.yaml            D7: no ingress to the Falco pods
  networkpolicy-falcosidekick.yaml    D7
  falco/values.yaml                   non-version settings (below)
  falco/values-forwarding.yaml        D11 overlay
  falco/rules/oss-platform-rules.yaml D5
scripts/runtime-security/
  lib.sh                              pinned helm arguments from versions.env, chart fetch and sha256,
                                      node container lookup, BTF and helm checks
  install-falco.sh                    set -euo pipefail, sources scripts/lib: preflight (BTF, helm
                                      version, chart sha256), forwarding mode, namespace, both
                                      NetworkPolicies, helm upgrade --install, rollout wait, rules
                                      wait (D12)
  uninstall-falco.sh                  helm uninstall --wait, delete falco-test and falco-system
  show-alerts.sh                      D8
  test-runtime-detection.sh           require_cluster, export versions.env, exec runtime_check.py test
  verify-runtime-security.sh          the same for verify
  start-falco-demo.sh                 the same for demo, after the terminal check
  render.sh                           helm template from the cached, verified chart (tests and review)
  lint-falco-rules.sh                 offline rules validation (below)
  check-runtime-security.sh           pins, lint, unittest and bats checks (report.sh lines)
  falco_alerts.py                     D8 formatter (module + CLI)
  runtime_check.py                    D9 test | verify | demo
tests/runtime-security/
  fixture.bash                        shared set-up: real chart and rules caches, fake pins
  check-runtime-security.bats         the pins check, failing unittest and bats cases
  install-falco.bats                  stubbed docker/helm/kubectl: checksum mismatch, missing BTF and
                                      wrong helm stop before any cluster call; --forwarding on without
                                      CRDs stops before helm; auto and off decide the overlay; a new
                                      pod's rules line under a long log; an unchanged pod without
                                      its log (D12)
  uninstall-falco.bats                the release and the namespaces go; nothing installed changes
                                      nothing
  show-alerts.bats                    reads the window and formats it; filters; escapes control
                                      characters; refuses bad arguments
  test-runtime-detection.bats         the recipe scripts hand over to runtime_check.py with the pins
  verify-runtime-security.bats        exported, refuse arguments and stop on a missing cluster
  start-falco-demo.bats               refuses to start without a terminal; hands over with one
  render.bats                         rendered manifests (task 4.1, 7.1), both NetworkPolicies, the
                                      artefacts annotation, no port registry row
  namespaces.bats                     no environment label; guardrails Config entries; namespace
                                      coverage against config.yaml and namespaces.yaml; the docs;
                                      the runc exemption's executable path
  lint-falco-rules.bats               broken fixtures fail with the expected message
  pins.bats                           pins appear only in versions.env (openspec/ and docs/ excluded)
  test_falco_alerts.py                parsing, filtering, ordering, formatting
  test_runtime_check.py               preflight failure, Prometheus text parsing, poll timeout,
                                      cleanup, PID matching, report-format parity, VERIFY_ROWS rows,
                                      system-namespace reader, and the verify checks themselves
                                      against a fake cluster (forwarding's SKIP paths, rules-loaded
                                      on an old pod, the noise window, restarts, FailedCreate)
  fixtures/broken-rules.yaml          references an undefined macro
  fixtures/unknown-list-rules.yaml    uses an undefined oss_platform_ list
  fixtures/falco-log.txt              mixed log: alerts, a no-metadata alert, missing cmdline,
                                      plain-text and JSON load lines; fake version strings only
  fixtures/expected-pods.tsv          expected output for the default scope
docs/runtime-security.md              how it works, exemptions, course mapping, reading alerts, demo,
                                      troubleshooting, forwarding
docs/runtime-security.drawio          alert path and exemption boundary (D14)
docs/runtime-security-alert-path.png  exported by just export-diagrams
docs/adr/012-detect-runtime-threats-with-falco-modern-ebpf.md
```
The Python test modules insert `scripts/runtime-security` into `sys.path` and run with
`python3 -m unittest discover -s tests/runtime-security -p 'test_*.py'`, as the capstone suites
do. No `__init__.py` is needed because the start directory is the top level.

**Check tools.** The render test needs `helm` and `yq` wherever `just check` runs.
`helm` 4.3.2 is in `TOOLS_SERVER` (add-platform-foundation) and `TOOLS_CHECK` (add-openchoreo-core),
and bootstrap pins `yq` 4.54.3, which add-openchoreo-core also puts in `TOOLS_SERVER`. The server
scripts call `yq` (the noise-budget reader); task 2.2 confirms it is in `TOOLS_SERVER` (adding it
only if it is missing), reusing bootstrap's `YQ_VERSION` and
`YQ_SHA256_LINUX_AMD64`. Task 2.2 found both `helm` and `yq` already in both groups, so this
change adds no tool pin of its own. `install-falco.sh` fails unless `helm version` reports
`HELM_VERSION`, with "run just setup-server".

**Offline lint** (`scripts/runtime-security/lint-falco-rules.sh [file]`, default our rules file):

1. Download the pinned stable rules file to `~/.cache/oss-platform/falco/` and check its sha256
   against `FALCO_RULES_FILE_SHA256`.
2. Fail when an identifier starting with `oss_platform_` appears in a condition but is not defined
   as a list or macro in the file (yq plus grep).
3. Run `falco -V <stable> -V <ours>` in the pinned Falco image (`docker run --network none`). Spike
   1.6 confirmed that the image's config already loads its bundled container plugin 0.7.6, so the
   `container.*` and `k8s.*` fields resolve and an undefined macro fails with `LOAD_ERR_VALIDATE`
   naming the file; no in-pod validation is needed.

**Render** (`scripts/runtime-security/render.sh [--forwarding]`) passes `--skip-tests` to every
render, so the untagged Helm test hook never appears. With `--forwarding` it also passes
`--api-versions monitoring.coreos.com/v1`, because the ServiceMonitor is gated on that capability.

`falco/values.yaml` contains only settings that are not versions:

- `driver.kind: modern_ebpf`
- `collectors.kubernetes.enabled: false`
- `falcoctl.artifact.follow.enabled: false`
- `falcosidekick`: `enabled: true`, `replicaCount: 1`, `webui.enabled: false`, requests of 10m
  CPU and 32Mi memory with a 128Mi memory limit, and the pod and container security contexts (D7)
- `resources`: requests of 100m CPU and 512Mi memory, a 1Gi memory limit and no CPU limit
  (throttling causes dropped events)
- the `falco` block:
  - `priority: warning`
  - `rule_matching: all`
  - `json_output: true`
  - `json_include_output_property: true`
  - `json_include_tags_property: true`
  - `stdout_output.enabled: true`
  - `syslog_output.enabled: false`
  - `log_syslog: false`
  - `file_output.enabled: false`
  - `append_output: [{suggested_output: true}]`

`lib.sh` builds the version arguments:

- `--set-string image.tag=$FALCO_VERSION@$FALCO_IMAGE_DIGEST`
- `--set-string falcoctl.image.tag=$FALCOCTL_VERSION@$FALCOCTL_IMAGE_DIGEST`
- `--set-string falcosidekick.image.tag=$FALCOSIDEKICK_VERSION@$FALCOSIDEKICK_IMAGE_DIGEST`
- `--set-json falcoctl.config.artifact.install.refs=["$FALCO_RULES_REF"]`
- `--set-json falcoctl.config.artifact.follow.refs=["$FALCO_RULES_REF"]` (unused, pinned anyway)
- `--set-string collectors.containerEngine.pluginRef=$FALCO_CONTAINER_PLUGIN_REF`
- `--set-file customRules.oss-platform-rules\.yaml=…`
- `--set-string podAnnotations.oss-platform\.dev/artifacts=<sha256 of both references>` (D12)

The authoritative wait is `kubectl rollout status`, because Helm 4.3 changed how `--wait` works.

**Recipes.** Every server recipe has `[group('server')]`, `[positional-arguments]`, the signature
`<name> *args:` and the body `@scripts/on-server.sh {{ recipe_name() }} "$@"`. Task 1.1 found that
`check-justfile` allows a second group, so every recipe of the layer but `check-runtime-security`
also carries `[group('runtime-security')]`.

| Recipe | Group | Implementation | Purpose |
|---|---|---|---|
| `install-falco *args` | server | `scripts/runtime-security/install-falco.sh "$@"` | Install or upgrade (idempotent). `--forwarding auto\|on\|off`. |
| `uninstall-falco *args` | server | `scripts/runtime-security/uninstall-falco.sh` | Remove the release and the namespace. |
| `show-alerts *args` | server | `scripts/runtime-security/show-alerts.sh "$@"` | D8; positional `[since] [namespace] [scope]`. |
| `test-runtime-detection *args` | server | `scripts/runtime-security/test-runtime-detection.sh`, then `runtime_check.py test` | D9 `test` |
| `verify-runtime-security *args` | server | `scripts/runtime-security/verify-runtime-security.sh`, then `runtime_check.py verify` | D9 `verify` |
| `start-falco-demo *args` | server, needs a TTY | `scripts/runtime-security/start-falco-demo.sh`, then `runtime_check.py demo` | D9 `demo` |
| `lint-falco-rules *args` | check | `scripts/runtime-security/lint-falco-rules.sh "$@"` | Offline lint; needs Docker. |
| `check-runtime-security` | check | `scripts/runtime-security/check-runtime-security.sh`: pins, the lint, the unittest command, `bats tests/runtime-security` | Added to `check`'s dependencies. |

This change does not edit `check-lint` or `check-tests`. Caches live under `~/.cache/oss-platform/`,
outside the synced tree, so a sync never deletes them.

### D14. Documentation, decision record and diagram

- **`docs/runtime-security.md`**: what is detected; exemptions and the blind spot each creates; the
  host-root warning from D2; the priority floor, rule matching and tuning evidence (D4, D5); a
  course mapping table; install, upgrade and remove; reading alerts; the demo; troubleshooting;
  forwarding. It states that no port is published for Falcosidekick.
- **Course mapping.** The course's expected output names upstream rules. The docs and the ADR map
  them:

  | Course rule | Platform rule | Why |
  |---|---|---|
  | Terminal shell in container | Interactive shell in workload container | NOTICE upstream (below the floor) and not scoped to team namespaces |
  | Container Running as Root | Root process in workload container | Not scoped to team namespaces; its CRITICAL sibling was shadowed under `first` matching |

- **ADR.** One decision, per bootstrap D15: `012-detect-runtime-threats-with-falco-modern-ebpf.md`,
  "ADR 012: Detect runtime threats with Falco on the modern eBPF probe". A single alternatives
  table covers kmod, `auto`, the operator chart and no runtime detection. Owner and Deciders are
  `u-ways`, and every claim links a public source. The floor, matching and exemption choices stay
  in `docs/runtime-security.md`.
- **Diagram.** `docs/runtime-security.drawio`, one page "Alert path": syscalls → Falco (modern
  eBPF, in the k3d node) → stdout JSON → `show-alerts`; Falco → Falcosidekick → `/metrics` →
  ServiceMonitor → Prometheus and Grafana; the exemption boundary between system namespaces and
  team namespaces, and `falco-test`. `just export-diagrams` writes the PNG next to the source.
- **Masterplan labels.** add-capstone-demo's `verify/masterplan-labels.txt` should require these
  labels for this layer: `falco-system`, `Falco (modern eBPF)`, `Falcosidekick`, `falco-test`.
- **Repository docs.** The README Layout row (`platform/runtime-security/`,
  `scripts/runtime-security/`), the README Roadmap row (Done in the archiving pull request), and the Proof cells of rows
  `GRD-4` and `AREA-2` in `docs/capstone.md` (`just verify-runtime-security`, check
  `detect-shell-and-root`).

## Risks / Trade-offs

- **The modern probe behaves differently in k3d than in kind.**
  - Mitigation: spike 1.2 proves it before any other work, with exact metadata values. Variables to
    try, in order: `driver.modernEbpf.disableIterators: true`, chart 9.2.1, then the metacollector
    (D6).
  - If all fail: park the change with the evidence and continue with the other layers. Everything
    else on the platform is independent of Falco.
- **Falco's pod is not in the host PID namespace.** Processes that existed before Falco started can
  lack parent details. Mitigation: tests only use processes started after Falco is ready, and new
  processes are tracked from their clone and execve events.
- **Falco sees the whole server**, including host processes and unrelated Docker containers.
  - Our rules require pod metadata. `show-alerts` hides alerts without it unless scope is `all`.
  - The `warning` floor keeps host noise low. Host-level stable alerts are accepted and outside the
    noise budget (D5).
  - `docs/runtime-security.md` states this.
- **`falco-system` is host root.** A compromise of the namespace or the DaemonSet is a compromise
  of the server (D2). Mitigation: the namespace is platform-owned, unpoliced only for Falco, and
  documented.
- **The exemptions are blind spots.** An attacker inside a system namespace evades the platform
  rules.
  - The list holds exact names only, so a new namespace cannot opt itself in by name.
  - System namespaces are platform-owned, and the guardrails never select them.
  - The exemption list is reviewed in `docs/runtime-security.md`.
- **A later layer adds a platform namespace but forgets the Falco list.** Its root processes then
  raise "Root process in workload container" alerts. Mitigation:
  - Offline: `namespaces.bats` fails when a namespace in the guardrails' `Config` or core's
    `namespaces.yaml` is missing.
  - Live: `system-namespaces-covered` fails for any uncovered namespace that the `Config` excludes
    or that is labelled `app.kubernetes.io/managed-by=oss-platform` (the mark the foundation's `ensure_namespace` sets).
- **Upstream artefacts are unreachable or rate-limited** (Docker Hub, ghcr.io). Mitigation: digests
  are pinned, and images are cached on the node after the first pull. D3 has a fallback for the
  ruleset.
- **A pseudo-terminal is unavailable on the server** (`script` missing). Mitigation: spike 1.4
  confirms `script`, with a fallback to Python's `pty.spawn`. If neither gives the shell a TTY, the
  shell rule drops `container_entrypoint` and the test uses `kubectl exec -t` through Python's
  `pty`.
- **A guardrail constraint denies namespace creation.** The required-labels demo constraint is
  scoped to `gk-demo-*`, so this should not happen. Task 1.1 confirms it, and the live test's
  preflight dry run would surface a change.
- **The noise budget becomes flaky after an OpenChoreo upgrade** that adds a new platform behaviour.
  Mitigation: the check prints every offending alert on one line, and tuning is a small reviewed
  edit to the rules file.
- **Falcosidekick's per-pod series grow with every run.** Each run adds a few series in
  Falcosidekick's memory and in Prometheus. At a handful of runs a day this is negligible; a
  Falcosidekick restart clears its copy.
- **Event drops under load.** On a 16-vCPU host with one node this is unlikely. The Falco pod has
  no CPU limit. `docs/runtime-security.md` shows how to find drop messages in the log.
- **Falcosidekick down blocks every Falco output** (found live, 2026-12-02). Falco's outputs share
  one queue: with Falcosidekick scaled to 0, Falco logged `"http" output timeout, all output
  channels are blocked` and stopped writing alerts to stdout too, until Falcosidekick was back.
  Mitigation: one Falcosidekick replica whose rolling update surges a new pod before the old one
  stops; `sidekick-ping` and `sidekick-counted` fail while it is down, and the docs show how to
  restart it. A second replica or an asynchronous output is a later option.

## Migration Plan

1. This change runs after add-policy-guardrails. On an existing cluster, run `just install-falco`
   and then `just verify-runtime-security`. No guardrail change is needed (D10).
2. The platform bring-up recipe `create-platform` calls `install-falco` after `apply-policies`
   and again after `install-observability` (both inserted by this change), so `auto` forwarding
   finds the CRDs. If Falco was installed before the observability layer, re-run
   `just install-falco` once after it.
3. Rollback:
   - To undo a bad upgrade, run `helm rollback falco -n falco-system`.
   - To remove the layer, run `just uninstall-falco`.
   - No state is stored outside the cluster except the chart and rules caches under
     `~/.cache/oss-platform/`. These are safe to delete.

## Open Questions

None. The dashboard question is settled by add-observability: its loader watches `falco-system`
and files dashboards by the `grafana_folder` annotation, which `values-forwarding.yaml` sets (D11).
