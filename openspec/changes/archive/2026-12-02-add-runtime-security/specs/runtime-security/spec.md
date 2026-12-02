# Spec Delta: runtime-security

## Purpose

Detects suspicious behaviour inside running containers on the platform's cluster, such as an interactive
shell or a process running as root, which admission control cannot see. It also makes those alerts easy
to read, test and forward to the observability stack.

## ADDED Requirements

### Requirement: Pinned and verified installation

The platform SHALL install the runtime sensor (Falco) and its alert router (Falcosidekick) only from
versions pinned in the repository's single versions file. This covers the chart version and the
chart archive sha256, plus the image digests, the ruleset reference and the container plugin
reference. The install MUST stop before it changes the cluster if the downloaded chart archive does
not match its pinned sha256.

#### Scenario: Install on a fresh cluster

- **WHEN** an operator runs `just install-falco` on a cluster where the guardrails are already installed
- **THEN** the Falco DaemonSet in namespace `falco-system` reports every desired pod ready within 300 seconds
- **AND** the new pod's log shows the pinned Falco version and that the syscall source opened with the modern BPF probe

#### Scenario: Chart archive does not match its checksum

- **WHEN** the downloaded chart archive's sha256 differs from the value in the versions file
- **THEN** `just install-falco` exits non-zero and names the expected and actual checksums
- **AND** no Helm release, namespace or other object is created or changed

#### Scenario: Pins live in one place

- **WHEN** a reviewer searches the repository's code and configuration (everything outside `openspec/` and `docs/`) for the Falco chart version, chart sha256, image digests, ruleset reference and container plugin reference
- **THEN** each value is defined only in the versions file, and every other file reads it from there

### Requirement: Kernel prerequisite check

Before it installs anything, the platform SHALL check that the kernel exposes BTF type information
(`/sys/kernel/btf/vmlinux`) inside the cluster's node container. If it does not, the platform MUST
refuse to install and explain why, because the modern eBPF driver cannot run without BTF and the
kernel-module driver is not used on this platform.

#### Scenario: BTF available

- **WHEN** `just install-falco` runs and `/sys/kernel/btf/vmlinux` is readable inside the k3d server node container
- **THEN** the check passes silently and installation continues

#### Scenario: BTF missing

- **WHEN** `/sys/kernel/btf/vmlinux` is not readable inside the node container
- **THEN** `just install-falco` exits non-zero before any Kubernetes API or Helm call
- **AND** the message names the missing file and states that a kernel built with BTF is required

### Requirement: Idempotent installation and deterministic rule roll-out

Running the install again with unchanged inputs SHALL leave the running sensor untouched. Any change
to the platform rules file, or to the pinned ruleset or container plugin reference, MUST restart the
sensor pods, so the new rules are guaranteed to be loaded when the install command returns.

#### Scenario: Re-run with no changes

- **WHEN** `just install-falco` runs twice in a row with the same repository contents
- **THEN** the second run succeeds, and the Falco pod's name and start time are unchanged
- **AND** the second run does not depend on the unchanged pod's start-up log lines, however long the pod has run

#### Scenario: Ruleset or plugin reference changed

- **WHEN** only the pinned ruleset reference or the container plugin reference changes in the versions file
- **THEN** the Falco DaemonSet's pod template changes, so `just install-falco` replaces the Falco pods

#### Scenario: Rules file changed

- **WHEN** the platform rules file changes and `just install-falco` runs
- **THEN** the Falco pods are replaced, and the command returns only after the new pod logs that the platform rules file passed schema validation

#### Scenario: Running rules match the repository

- **WHEN** `just verify-runtime-security` runs on a platform whose Falco pod is older than the kubelet's log retention
- **THEN** the rules check passes only if the running pod carries the current DaemonSet template's rules and artefact annotations and the platform rules held by the cluster equal the repository file, without relying on start-up log lines

### Requirement: Alerts reach the alert router without exposing it

Every alert the sensor raises SHALL be delivered to Falcosidekick. Falcosidekick MUST be reachable only
inside the cluster: it has no NodePort, no LoadBalancer and no Ingress, and its web UI is not
installed. Inside the cluster, it MUST accept connections only from the Falco pods, the platform's
Prometheus pods and the node itself. Operators reach its health and metrics endpoints through the
Kubernetes API server proxy.

#### Scenario: Health check through the API server proxy

- **WHEN** an operator runs the runtime-security verification
- **THEN** a GET of Falcosidekick's `/ping` through the Kubernetes API server service proxy returns `pong`

#### Scenario: No external exposure

- **WHEN** the services in `falco-system` are listed
- **THEN** every service has type `ClusterIP`, there is no Falcosidekick UI deployment or Redis workload, and the port registry has no Falcosidekick row

#### Scenario: A workload cannot reach Falcosidekick

- **WHEN** a pod in namespace `falco-test` opens an HTTP connection to the Falcosidekick service on port 2801
- **THEN** the connection fails within 3 seconds

#### Scenario: Alert delivery is counted for this run

- **WHEN** the live detection test raises alerts for its probe pod, whose name is new in every run
- **THEN** within 60 seconds Falcosidekick's metric `falcosecurity_falcosidekick_falco_events_total` has series with `k8s_pod_name` equal to that pod's name whose values sum to at least 2

### Requirement: Falco's webserver is reached only from the node

The Falco pods SHALL accept no connection from other pods. Their embedded webserver reports the
exact version of every component, so only the node (kubelet probes and the Kubernetes API server
pod proxy) reaches it.

#### Scenario: A workload cannot reach Falco's webserver

- **WHEN** a pod in namespace `falco-test` opens an HTTP connection to the Falco pod's IP on port 8765
- **THEN** the connection fails within 3 seconds, while `/versions` through the Kubernetes API server pod proxy still answers

### Requirement: Detect interactive shells in workload containers

The platform SHALL raise an alert named "Interactive shell in workload container", at priority
WARNING or higher. It fires when a shell is started directly in a container through the container
runtime (for example `kubectl exec -it`) with a terminal attached, in a namespace that is not a
platform system namespace. The alert MUST include the namespace, pod, container, container ID, image,
user, process ID and command line.

#### Scenario: kubectl exec with a terminal into a workload pod

- **WHEN** an operator runs `kubectl exec -it` with `sh` into a pod in a non-system namespace
- **THEN** within 30 seconds Falco emits a JSON alert with rule "Interactive shell in workload container"
- **AND** its output fields include `k8s.ns.name`, `k8s.pod.name`, `container.name`, `container.id`, `container.image.repository`, `user.name`, `proc.pid` and `proc.cmdline`

#### Scenario: Shell without a terminal is not an interactive shell

- **WHEN** `kubectl exec <pod> -- sh -c '<command>'` runs a shell without a terminal in a workload pod
- **THEN** Falco observes that shell (the platform self-test alert for its marker arrives)
- **AND** no "Interactive shell in workload container" alert is raised with that shell's process ID

### Requirement: Detect root processes in workload containers

The platform SHALL raise an alert named "Root process in workload container", at priority WARNING or
higher. It fires whenever a process starts with UID 0 inside a container of a namespace that is not a
platform system namespace, except the container runtime's own exec helper (see Platform exemptions).
The alert MUST include the namespace, pod, container, container ID, image, UID, process name, process
ID and command line.

#### Scenario: Root process in an unpoliced namespace

- **WHEN** `id` is executed in a busybox container that runs as root in namespace `falco-test`
- **THEN** within 30 seconds Falco emits a JSON alert with rule "Root process in workload container" whose output fields include `user.uid` equal to 0, `proc.name` equal to `id` and `k8s.ns.name` equal to `falco-test`

#### Scenario: Both rules fire for one root shell

- **WHEN** a root shell with a terminal starts in a workload container through `kubectl exec -it`
- **THEN** an "Interactive shell in workload container" alert and a "Root process in workload container" alert are raised with the same `proc.pid`, and the root alert's `proc.name` is `sh`, because no rule shadows another

### Requirement: Platform exemptions

The platform rules SHALL ignore three sources of noise: processes in the platform's system
namespaces, listed in the rules file by exact name (never by prefix or pattern); processes in
containers without Kubernetes metadata, such as `docker exec` in the k3d node container; and
runc's exec helper (`6 init`, parent `runc` started from the node's runc binary), which runc runs
in the container before every `kubectl exec` command. The rules file MUST give each reason.

#### Scenario: Root exec in a system namespace

- **WHEN** `id` and a marked shell are executed as root inside the Falco container in namespace `falco-system`
- **THEN** the self-test alert for the marker arrives with `k8s.ns.name` equal to `falco-system`
- **AND** no "Root process in workload container" alert is raised for either process

#### Scenario: Interactive shell in a system namespace

- **WHEN** a marked shell with a terminal starts inside the Falco container in namespace `falco-system`
- **THEN** the self-test alert for the marker arrives, and no "Interactive shell in workload container" alert is raised with that shell's process ID

#### Scenario: One root alert per exec

- **WHEN** `kubectl exec <pod> -- id` runs in a workload container that runs as root
- **THEN** a "Root process in workload container" alert is raised for `id`, and none for runc's exec helper

#### Scenario: A renamed parent does not earn the runc exemption

- **WHEN** a root process in a workload container renames a forked child to `runc` without an exec and runs `<payload> init` from it
- **THEN** the root rule still fires, because the exemption also requires the parent's executable path to be the node's runc binary, which a process name cannot change

#### Scenario: Node-level process in the k3d node container

- **WHEN** a marked shell is executed with `docker exec` in the k3d server node container
- **THEN** the self-test alert for the marker arrives, and neither platform rule raises an alert with that process ID

### Requirement: System-namespace list coverage

The system-namespace list SHALL cover every namespace that the admission guardrails' Gatekeeper
`Config` excludes and every system namespace in OpenChoreo's namespace contract, unless the rules
file documents a deliberate gap. Offline and live checks MUST fail and name any uncovered namespace.

#### Scenario: System-namespace list covers the platform's namespaces

- **WHEN** `just check` runs
- **THEN** it fails if a namespace in the guardrails' `platform/gatekeeper/config.yaml` exclusions or in `platform/openchoreo/namespaces.yaml` `systemNamespaces` is missing from the Falco list, and names the namespace

#### Scenario: Uncovered platform namespace on the live cluster

- **WHEN** `just verify-runtime-security` runs and a namespace exists that the live Gatekeeper `Config` excludes, or that is labelled `app.kubernetes.io/managed-by=oss-platform` (the mark the foundation's `ensure_namespace` sets), but is not in the Falco list (ignoring `falco-test`, namespaces labelled `oss-platform.dev/verify` and namespaces labelled `openchoreo.dev/environment`)
- **THEN** the check `system-namespaces-covered` fails and names the namespace

### Requirement: Noise budget for platform namespaces

When the platform is idle, the sensor SHALL raise no alerts from the system namespaces, other than
the platform self-test marker. A stable upstream rule that fires there MUST be tuned with the
platform exemptions, or disabled with a documented reason. Alerts MUST NOT simply be dropped
downstream.

#### Scenario: Idle window before the live test

- **WHEN** `just verify-runtime-security` runs on a platform that has been up for at least 10 minutes
- **THEN** the Falco log for the 10 minutes before the check, or since the newest Falco container started if that is later, contains no alert, other than "Platform self-test marker", whose `k8s.ns.name` is in the system-namespace list read from the rules file
- **AND** the check prints the window it read
- **AND** if it does contain one, the command fails and prints each offending alert on one line

### Requirement: Offline rule validation

`just check` SHALL validate the platform rules file without a cluster. It loads the file after the
pinned stable ruleset, in the pinned Falco image. Any syntax error, unknown field or unknown macro
MUST fail the check. A name that starts with `oss_platform_` and is used in a condition but not
defined as a list or macro in the file MUST also fail it.

#### Scenario: Valid rules

- **WHEN** `just check` runs on an unchanged repository
- **THEN** the rules validation step reports the platform rules file as valid and exits zero

#### Scenario: Broken rule

- **WHEN** a rule condition in the platform rules file references an undefined macro
- **THEN** `just check` fails and the output names the file and the undefined macro

#### Scenario: Undefined platform list

- **WHEN** a condition in the platform rules file uses `oss_platform_` followed by a name that the file does not define
- **THEN** `just lint-falco-rules` fails and names the undefined identifier

### Requirement: Alert retrieval command

The platform SHALL provide `just show-alerts` to print recent alerts, one line each, oldest first. Each
line has the time, priority, rule, namespace/pod and command line. It takes positional arguments: a
time window (default 10 minutes), an optional namespace filter and a scope. By default it shows only
alerts that carry Kubernetes metadata; scope `all` includes node and host alerts.

#### Scenario: Recent alerts for a namespace

- **WHEN** an operator runs `just show-alerts 15m falco-test` after the live test
- **THEN** each printed line contains a timestamp, the priority, the rule name, `falco-test/<pod>` and the command line, and no line belongs to another namespace

#### Scenario: No alerts in the window

- **WHEN** no alert matches the window and filter
- **THEN** the command prints nothing to standard output and exits zero

#### Scenario: Control characters in an alert

- **WHEN** an alert's command line or another field holds a control character, such as a terminal escape sequence
- **THEN** `just show-alerts`, the demo and the verification print it as a visible escape (for example `\x1b`), never as the raw character

#### Scenario: Formatter is tested offline

- **WHEN** `just check` runs
- **THEN** the alert formatter is run against committed fixture alerts (including one without Kubernetes metadata, one with a missing command line and a non-JSON log line), and its output matches the committed expected output exactly

### Requirement: Live detection test in an unpoliced namespace

The platform SHALL provide `just test-runtime-detection`, which runs without a person at a terminal.
It triggers both platform rules in the throwaway namespace `falco-test`, which the admission
guardrails do not police, using a probe pod whose name is new in every run. It passes only if the
expected alerts for that pod appear in the Falco output and in Falcosidekick's metrics.

#### Scenario: Detection succeeds

- **WHEN** `just test-runtime-detection` runs on a healthy platform
- **THEN** it creates `falco-test`, starts a root busybox pod from a digest-pinned image, runs `id`, a marked shell without a terminal and a marked shell through a pseudo-terminal, and exits zero only after the alerts required by the rule scenarios above are found for that pod within 60 seconds

#### Scenario: Test namespace is policed

- **WHEN** a server-side dry run of the root test pod in `falco-test` is denied by admission
- **THEN** the test exits non-zero before it creates any pod, with a message that the runtime test needs an unpoliced namespace

#### Scenario: Cleanup on success or failure

- **WHEN** the test finishes, fails or is interrupted
- **THEN** namespace `falco-test` is deleted, and a later run starts from a clean namespace

### Requirement: Exemptions are proven live

The runtime-security verification SHALL prove the exemptions on the running platform with positive
controls. It runs marked commands in a system namespace (a root process and a shell with a terminal)
and in the k3d node container. A check passes only if Falco reported the marker with the expected
namespace and container ID, and neither platform rule raised an alert for those processes.

#### Scenario: Exemption checks pass

- **WHEN** `just verify-runtime-security` runs
- **THEN** `exempt-system-namespace` and `exempt-node-process` pass only if each marker's self-test alert arrived within 60 seconds with the expected namespace and container ID, and no platform-rule alert carries those process IDs

#### Scenario: Missed event is not a pass

- **WHEN** the self-test alert for a marker does not arrive within 60 seconds
- **THEN** the exemption check fails and says that Falco did not observe the marker

### Requirement: Layer verification report

`just verify-runtime-security` SHALL print one line per check, in the platform's shared verify line
format, using a stable set of check IDs. It MUST exit non-zero on any failure.

#### Scenario: Stable check IDs

- **WHEN** `just verify-runtime-security` runs
- **THEN** it reports exactly these check IDs, in this order: `falco-ready`, `falco-driver`, `rules-loaded`, `sidekick-ping`, `no-exposure`, `system-namespaces-covered`, `guardrails-admit`, `guardrails-audit-clean`, `noise-budget`, `detect-shell-and-root`, `no-shell-alert-without-tty`, `sidekick-counted`, `sidekick-isolated`, `exempt-system-namespace`, `exempt-node-process` and `forwarding`

#### Scenario: Rows for the aggregate verify

- **WHEN** `just verify-runtime-security` runs with `VERIFY_ROWS` set to a file path
- **THEN** each check also appends one JSON line `{"v":1,"check":"<id>","status":"pass|fail|skip","seconds":<number>,"detail":"…"}` to that file, and every check ID from the list above appears exactly once

### Requirement: Interactive demonstration

The platform SHALL provide `just start-falco-demo` for a live walkthrough. It opens an interactive
root shell in a fresh pod in `falco-test`. When the shell exits, it prints that pod's alerts with the
same format as `just show-alerts`, then deletes the namespace.

#### Scenario: Demo shell

- **WHEN** an operator runs `just start-falco-demo` from a terminal, runs `whoami`, then exits the shell
- **THEN** the recipe prints at least one "Interactive shell in workload container" alert and one "Root process in workload container" alert for the demo pod
- **AND** namespace `falco-test` no longer exists when the recipe returns

#### Scenario: No terminal

- **WHEN** `just start-falco-demo` runs with standard input that is not a terminal
- **THEN** it exits non-zero before creating any object and points to `just test-runtime-detection` for unattended runs

### Requirement: Admission guardrails compatibility

The runtime-security components SHALL run in `falco-system`, outside the admission guardrails'
scope, so no guardrail constraint denies a Falco or Falcosidekick object or reports one as a
violation. `falco-system` and `falco-test` MUST NOT carry the OpenChoreo environment label that
the guardrails select on. This change MUST NOT alter any guardrail constraint or its scope.

#### Scenario: Namespaces carry no environment label

- **WHEN** `just check` inspects the `falco-system` manifest and the test namespace definition
- **THEN** neither contains the label key `openchoreo.dev/environment`, and the check fails if one is added

#### Scenario: Install with guardrails enforcing

- **WHEN** Falco is installed after the guardrail constraints are in enforce mode
- **THEN** the DaemonSet and the Falcosidekick Deployment become ready, and there are no `FailedCreate` events in `falco-system`

#### Scenario: Audit reports nothing for falco-system

- **WHEN** the Gatekeeper audit has run at least once since the install
- **THEN** the total number of constraint violations whose namespace is `falco-system` is zero

#### Scenario: Falco pod spec is admitted in its namespace

- **WHEN** a Pod built from the Falco DaemonSet's pod template is submitted to `falco-system` as a server-side dry run
- **THEN** admission accepts it

### Requirement: Gatekeeper Config exclusions are kept

`falco-system` SHALL stay in the guardrails' Gatekeeper `Config` exclusions, and `falco-test` MUST
NOT be added to them, so the test namespace stays unpoliced only because it has no environment
label. This change MUST NOT edit the `Config`.

#### Scenario: Gatekeeper Config entries

- **WHEN** `just check` inspects `platform/gatekeeper/config.yaml`
- **THEN** `falco-system` is in its excluded namespaces and `falco-test` is not, and the check fails otherwise

### Requirement: Optional forwarding to the observability stack

The platform SHALL forward alert metrics to the observability stack in mode `auto` (the default), `on`
or `off`, chosen by an argument to `just install-falco`. Forwarding creates a ServiceMonitor for
Falcosidekick, a PrometheusRule for alert rates and a Grafana dashboard ConfigMap that follows the
observability layer's dashboard contract. Mode `auto` enables forwarding only when the Prometheus
Operator CRDs exist. This change MUST NOT install a metrics stack of its own.

#### Scenario: Auto with no observability stack

- **WHEN** `just install-falco` runs in mode `auto` and the ServiceMonitor CRD does not exist
- **THEN** the install succeeds without forwarding objects and prints that forwarding is off until the observability stack is installed

#### Scenario: Auto after the observability stack exists

- **WHEN** `just install-falco` runs in mode `auto` and the ServiceMonitor and PrometheusRule CRDs exist
- **THEN** a ServiceMonitor and a PrometheusRule for Falcosidekick exist in `falco-system`, and a dashboard ConfigMap labelled `grafana_dashboard: "1"` with the annotation `grafana_folder: Security`
- **AND** after the live test, the platform Prometheus, queried through the observability layer's query command, returns a value above zero for `sum(falcosecurity_falcosidekick_falco_events_total{k8s_pod_name="<this run's probe pod>"})` within 120 seconds

#### Scenario: Forced on without the CRDs

- **WHEN** the forwarding mode is `on` and the ServiceMonitor CRD does not exist
- **THEN** `just install-falco` exits non-zero before changing the release and names the missing CRD

#### Scenario: Off

- **WHEN** the forwarding mode is `off`
- **THEN** no ServiceMonitor, PrometheusRule or dashboard ConfigMap for Falcosidekick exists in `falco-system`, even if the CRDs exist

#### Scenario: No Prometheus to query

- **WHEN** `just verify-runtime-security` runs and forwarding is off or no platform Prometheus exists
- **THEN** the `forwarding` check reports `SKIP` with the reason, and does not fail the run
