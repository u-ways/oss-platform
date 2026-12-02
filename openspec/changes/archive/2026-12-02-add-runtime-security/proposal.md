# Proposal: add runtime security with Falco

## Why

Admission guardrails only see what a manifest declares. They cannot see a shell
opened in a running container, or a process that runs as root where admission
did not look. The capstone asks for runtime detection beside the Gatekeeper
policies ("Falco watches"). The platform has nothing at runtime yet, and the
earlier lab build left gaps to close:

- The lab install was not pinned.
- Its rules were noisy, because of the node runtime's own hooks.
- The default "first match wins" setting hid one rule behind another.
- Its detection test needed a person at an interactive terminal.

This change adds runtime detection as a reproducible, tested platform layer,
straight after the admission guardrails land.

## What Changes

- Install Falco and Falcosidekick into the system namespace `falco-system`:
  - Falco Helm chart `falco` 9.2.2 (Falco 0.45.2), with its bundled
    Falcosidekick subchart (image 2.35.1).
  - Every pin is in the repository's single versions file.
  - The chart archive is checked against its sha256 before install.
  - Images are pinned by digest. The ruleset and container plugin artefacts
    are pinned by digest too, if a spike confirms falcoctl accepts it.
- Use the `modern_ebpf` driver inside the k3d node container. A kernel
  prerequisite check fails early when the kernel exposes no BTF.
- Load the pinned upstream stable ruleset (`falco-rules` 5.2.0) at a minimum
  priority of `warning`, with `rule_matching: all`. Add our own rules file:
  - "Interactive shell in workload container".
  - "Root process in workload container".
  - One list of platform system namespaces, by exact name, plus an exemption
    for k3d node-level processes and one for runc's exec helper (found live).
    The same exemptions are applied to any stable rule that produces noise on
    this platform, based on captured evidence only (the capture found none).
  - A "Platform self-test marker" rule that the live checks use as a positive
    control.
  - Offline and live checks fail when a platform namespace is missing from the
    list.
- Alert retrieval:
  - `just show-alerts` prints one line per alert from Falco's JSON output.
  - Falcosidekick's `/ping` and `/metrics` are read through the Kubernetes API
    server proxy, so no port is published or tunnelled.
  - A NetworkPolicy lets only Falco and the platform's Prometheus reach
    Falcosidekick, so no workload can inject fake alerts. A second one closes
    the Falco pods to every pod, so Falco's version endpoint stays private.
- A scripted, non-interactive live detection test (`just test-runtime-detection`):
  - It runs in a throwaway namespace, `falco-test`, that the guardrails do not
    police. Prevention leaves policed namespaces nothing to detect.
  - Its probe pod gets a new name in every run, so no check can pass on an
    earlier run's alerts or counters.
  - It also proves the exemptions with positive controls: in a system
    namespace, and for a node-level process.
- `just verify-runtime-security` prints one line per stable check ID, in the
  platform's shared format, and writes rows for the aggregate `just verify`.
- An interactive demo recipe (`just start-falco-demo`) for the capstone walkthrough.
- Optional forwarding into the observability stack:
  - Falcosidekick metrics go to Prometheus through a ServiceMonitor.
  - A PrometheusRule and a Grafana dashboard ConfigMap are added, following
    the observability layer's dashboard contract.
  - The mode is `auto`, `on` or `off`, passed as an argument to
    `just install-falco`. With `auto` (the default), forwarding switches on
    once the Prometheus Operator CRDs exist.
- Admission compatibility. The guardrails select namespaces by the OpenChoreo
  label `openchoreo.dev/environment`, and their Gatekeeper `Config` already
  excludes `falco-system`. `falco-system` and `falco-test` never carry the
  label, and `falco-test` is never added to the `Config`. Offline and live
  checks guard this, and no guardrail is changed.
- Offline checks in `just check`, through a new `check-runtime-security`
  recipe:
  - The rules are validated against the pinned stable ruleset with the pinned
    Falco image.
  - The rendered chart, the install preflight and the namespace coverage are
    tested with bats.
  - The alert formatter and the live-check logic are tested with `unittest`.
- Documentation: `docs/runtime-security.md` (with a course-to-platform rule
  mapping), an alert-path diagram in draw.io, and one ADR recording the
  decision to detect runtime threats with Falco on the modern eBPF probe.

## Capabilities

### New Capabilities

- `runtime-security`: runtime threat detection on the platform's cluster. It
  covers the pinned Falco install and its kernel prerequisite, the platform
  rules and their exemptions, alert delivery and retrieval, the live detection
  test and layer verification, compatibility with the admission guardrails, and
  optional forwarding of alerts to the observability stack.

### Modified Capabilities

None. `policy-guardrails` (change `add-policy-guardrails`) is consumed as it
is. Its label-based scope and its `Config` exclusions already leave
`falco-system` out, and `falco-test` is unlabelled.

## Out of scope

- Automated response to alerts (Falco Talon, killing or isolating pods).
- Kubernetes audit-log detection (the `k8saudit` plugin) and the
  `k8s-metacollector` component. Pod name and namespace come from container
  labels, which is enough here.
- The Falcosidekick UI. It needs Redis and a volume, and its default login is
  `admin/admin`. It stays off. The foundation's port registry has no row for it,
  and no `open-` recipe is added.
- Chat, paging or e-mail notification outputs.
- The `kmod` driver. It must be built against host kernel headers, and it
  would put out-of-tree code into the kernel every service on the server
  shares.
- Exemptions for an OpenChoreo build plane. The platform installs no workflow
  plane; a `never_true` hook is kept for a future one.
- The incubating and sandbox rulesets.
- Installing Prometheus, Grafana or OpenSearch. These are owned by
  `add-observability`. Here we only produce what they can consume.

## Impact

- New files:
  - `platform/runtime-security/` (namespace, NetworkPolicies, chart values,
    forwarding overlay, rules).
  - `scripts/runtime-security/` (one script per recipe, as the repository's
    recipe contract resolves them, plus the render and check scripts, the
    alert formatter and the live-check runner, in bash and standard-library
    Python).
  - `just/runtime-security.just`, imported by the root `justfile`.
  - `tests/runtime-security/` (bats and Python `unittest`, with fixtures).
  - `docs/runtime-security.md`, `docs/runtime-security.drawio` and its PNG,
    and one ADR.
- Edited files:
  - `versions.env` gains the Falco pins. It adds `yq` to the server tool group
    if no earlier change has; `helm` and `yq` are already pinned for checks.
  - The bring-up recipe `create-platform` runs `install-falco` after
    `apply-policies`, and again after `install-observability` so that the
    second run switches forwarding on (`add-observability` merged first, so
    this change inserts both steps).
  - `check` gains `check-runtime-security` as a dependency.
  - README Layout and Roadmap rows, the capstone map's M3 row, and the ADR
    index.
- Runtime footprint:
  - One Falco DaemonSet pod: 100m CPU and 512Mi requested, 1Gi limit.
  - One Falcosidekick pod.
  - The pods pull images from Docker Hub. At start, the Falco pod pulls the
    rules and plugin artefacts from `ghcr.io`.
- Security: the Falco pod is privileged and runs as root, because the eBPF
  driver needs it. Inside the privileged k3d node, a compromise of
  `falco-system` equals root on the server. That is why the namespace stays
  platform-owned and outside the admission guardrails' scope.
- Sources:
  - Falco chart changelog and values:
    <https://github.com/falcosecurity/charts/tree/master/charts/falco>.
  - Falcosidekick chart templates (ServiceMonitor capability gate, dashboard
    folder annotation):
    <https://github.com/falcosecurity/charts/tree/master/charts/falcosidekick>.
  - Falco configuration reference (`rule_matching`, `priority`, `rules`
    selection): <https://github.com/falcosecurity/falco/blob/master/falco.yaml>.
  - Falco container image and webserver routes:
    <https://github.com/falcosecurity/falco/tree/master/docker/falco>.
  - Overriding rules: <https://falco.org/docs/concepts/rules/overriding/>.
  - Stable ruleset: <https://github.com/falcosecurity/rules>.
  - falcoctl artefact references:
    <https://github.com/falcosecurity/falcoctl>.
  - Falcosidekick HTTP routes and Prometheus metrics:
    <https://github.com/falcosecurity/falcosidekick>.
  - OpenChoreo k3d guide:
    <https://openchoreo.dev/docs/getting-started/try-it-out/on-k3d-locally/>.
