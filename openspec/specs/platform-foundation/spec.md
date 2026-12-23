# platform-foundation Specification

## Purpose

Provides the server-side substrate that every other oss-platform layer runs on: the cluster's
pinned server tools, one loopback-only k3d cluster with its kubeconfig, a port registry with
workstation tunnels, an in-cluster hairpin to the published gateways, generated secrets, and the
layer's own offline checks, health check and teardown.

## Requirements

### Requirement: Foundation pins live in versions.env

Every version and SHA-256 that this layer downloads or runs SHALL live in `versions.env`. That
covers the server tools, the k3s node image, k3d's load balancer and tools images, and the probe
image. Versions SHALL be bare (`5.9.0`, not `v5.9.0`), and checksum keys SHALL use the suffix
that bootstrap's installer looks up on the platform (`_SHA256_LINUX_AMD64` on Linux x86-64).
Foundation scripts, manifests and the k3d config MUST NOT carry their own version literals.

#### Scenario: Pins are complete and well formed

- **WHEN** `just check` runs
- **THEN** it fails if any foundation pin is missing from `versions.env`, if a foundation
  version carries a leading `v`, if any image pin lacks an `@sha256:` digest, if any SHA-256
  value is not 64 lower-case hexadecimal characters, or if any key ends in `_LINUX_X86_64`

#### Scenario: k3d's helper images come from versions.env

- **WHEN** `just create-cluster` runs k3d
- **THEN** k3d's load balancer and tools images are the `K3D_PROXY_IMAGE` and `K3D_TOOLS_IMAGE`
  pins, each a `repo:tag@sha256:` reference whose tag equals `K3D_VERSION`, and `just check`
  fails if either tag differs from `K3D_VERSION`

#### Scenario: The node image comes from versions.env

- **WHEN** `just check` reads the k3d config
- **THEN** it fails unless the node image is the `${K3S_IMAGE}` reference and no other `$`
  expansion appears

### Requirement: Server tools for the cluster

The server tool group in `versions.env` SHALL include k3d, kubectl, helm, kubectl-argo-rollouts,
gator and occ, so that `just setup-server` installs each one at its pinned version and checksum
without sudo, as an executable file. kubectl-argo-rollouts, gator and occ MUST take their versions
from `ARGO_ROLLOUTS_VERSION`, `GATEKEEPER_VERSION` and `OPENCHOREO_VERSION` through
`<TOOL>_VERSION_KEY` lines. kubectl MUST have the same Kubernetes minor version as the node
image.

#### Scenario: Tools after server set-up

- **WHEN** `just setup-server` has run on the server
- **THEN** k3d, kubectl, helm, kubectl-argo-rollouts, gator and occ resolve from the pinned tool
  directory with mode 0755
- **AND** each tool's version command reports the version pinned in `versions.env`

#### Scenario: Installer keys match versions.env

- **WHEN** `just check` asks the installer which version variable and checksum key each server
  tool uses on this platform
- **THEN** it fails if any of those keys is missing from `versions.env`

#### Scenario: One version per CLI and controller

- **WHEN** `just check` inspects `versions.env` and the installer's keys
- **THEN** it fails if kubectl-argo-rollouts, gator or occ reads a version variable other than
  `ARGO_ROLLOUTS_VERSION`, `GATEKEEPER_VERSION` or `OPENCHOREO_VERSION`, or if an `OCC_VERSION`,
  `GATOR_VERSION` or `KUBECTL_ARGO_ROLLOUTS_VERSION` key exists

#### Scenario: kubectl drifts from the node

- **WHEN** `KUBECTL_VERSION` has a different minor version from the `K3S_IMAGE` tag
- **THEN** `just check` fails and names both versions

#### Scenario: Archive member with an unusual mode

- **WHEN** the installer unpacks a member that the archive records with mode 0777
- **THEN** the installed file has mode 0755

### Requirement: Foundation recipes follow the repository's recipe rules

Every foundation recipe in the `server` group SHALL have `[positional-arguments]`, exactly the
delegation body `@scripts/on-server.sh {{ recipe_name() }} "$@"`, and an executable
`scripts/foundation/<recipe>.sh`. `just check` SHALL include the offline recipe
`check-foundation`.

#### Scenario: Server recipe shape

- **WHEN** `just check-lint` runs bootstrap's justfile check
- **THEN** every foundation server recipe passes it, and `scripts/on-server.sh <recipe>` finds
  `scripts/foundation/<recipe>.sh` for each one

#### Scenario: Offline checks in the gate

- **WHEN** `just check` runs
- **THEN** it runs `check-foundation` and fails when any foundation check fails

### Requirement: Workstation and info recipe groups

Recipes in the `workstation` group SHALL run only on the workstation. Recipes in the `info` group
SHALL run anywhere and SHALL be read-only, apart from `show-ports --update-docs`, which
regenerates the generated block in `docs/access.md`.

#### Scenario: show-ports only reads by default

- **WHEN** `just show-ports` runs with no option or with `--markdown`
- **THEN** it prints the registry and changes no file

#### Scenario: Regenerating the access docs

- **WHEN** `just show-ports --update-docs` runs
- **THEN** only the block between the markers in `docs/access.md` changes, and the file keeps its
  mode

### Requirement: Host preflight

`just verify-host` SHALL check the server's prerequisites for the cluster and exit non-zero when
any of them fails, naming each failed check. Checks that later layers depend on, but that do not
block cluster creation, SHALL be reported as warnings. `just setup-server` SHALL print the same
checks at the end of its readiness report.

#### Scenario: A host port is taken by something else

- **GIVEN** something other than the `oss-platform` cluster listens on a port in the registry
- **WHEN** `just verify-host` runs
- **THEN** it fails and names the port, and names the container or process holding it when the
  user can see it

#### Scenario: Docker older than 28

- **WHEN** the Docker server is older than 28.0, where other hosts on the same network segment
  can reach ports published on `127.0.0.1`
- **THEN** `just verify-host` fails, names the version and says why

#### Scenario: A healthy server

- **WHEN** Docker 28 or later is reachable, the pinned k3d, kubectl and helm are installed,
  inotify allows at least 512 instances and 524288 watches, and every registry port is free or
  held by `oss-platform`
- **THEN** `just verify-host` exits 0 and prints one PASS line per check

#### Scenario: An unpinned tool version

- **WHEN** the kubectl or helm on the recipe `PATH` reports a version other than the pin
- **THEN** `just verify-host` fails, names the tool and both versions, and tells the operator to
  run `just setup-server`

#### Scenario: Missing kernel BTF is only a warning

- **WHEN** `/sys/kernel/btf/vmlinux` is absent
- **THEN** `just verify-host` prints a warning that names the runtime-security layer and still exits 0

### Requirement: Single-node cluster creation

`just create-cluster` SHALL create a k3d cluster named `oss-platform` with one server node, no
agent nodes, the pinned k3s image and Traefik disabled. It SHALL return only when the node is
Ready, CoreDNS, the local-path provisioner and metrics-server are available, and the metrics API
lists the node.

#### Scenario: Create from nothing

- **GIVEN** no cluster named `oss-platform` exists
- **WHEN** `just create-cluster` runs on the server, or from the workstation through delegation
- **THEN** `k3d cluster list` shows `oss-platform` with 1 server and 0 agents
- **AND** the node is Ready and reports the Kubernetes version of the pinned k3s image
- **AND** `kubectl top node` returns metrics for the node as soon as the recipe returns, which is
  at most 2 minutes after metrics-server is available

#### Scenario: Traefik is absent

- **WHEN** the cluster has been created
- **THEN** there is no Traefik HelmChart, Deployment, Service or IngressClass in the cluster

#### Scenario: Leftover network from an interrupted create

- **GIVEN** no `oss-platform` cluster exists, but a Docker network named `k3d-oss-platform` with
  label `app=k3d` and no attached containers does
- **WHEN** `just create-cluster` runs
- **THEN** it removes that network before it creates the cluster, so `just delete-cluster` later
  removes the cluster's network as well

### Requirement: Cluster creation is idempotent

`just create-cluster` SHALL succeed without changes when a healthy `oss-platform` cluster already
exists, SHALL start a stopped one, and MUST refuse to reuse a cluster whose node image digest
differs from the digest in `K3S_IMAGE`.

#### Scenario: Cluster already exists

- **GIVEN** a healthy `oss-platform` cluster created from the current pins
- **WHEN** `just create-cluster` runs again
- **THEN** it exits 0 without recreating the cluster, restarting CoreDNS or changing any workload
  in it

#### Scenario: Stopped cluster

- **GIVEN** the `oss-platform` cluster was stopped with `k3d cluster stop`
- **WHEN** `just create-cluster` runs
- **THEN** it starts the existing cluster, waits until the node is Ready, and exits 0

#### Scenario: Node restarted outside k3d

- **GIVEN** the server node container was restarted by Docker rather than by k3d, so the CoreDNS
  `NodeHosts` entries lack `host.k3d.internal`, `k3d-oss-platform-serverlb` or
  `k3d-oss-platform-server-0`
- **WHEN** `just create-cluster` runs
- **THEN** it restarts the cluster through k3d, `NodeHosts` lists all three again, and it exits 0

#### Scenario: Only the node's own entry came back

- **GIVEN** the node restarted outside k3d long enough ago that k3s has put back only the line for
  `k3d-oss-platform-server-0`
- **WHEN** `just create-cluster` runs
- **THEN** it still restarts the cluster through k3d, because `host.k3d.internal` and the load
  balancer are missing, and exits 0 with all three entries in `NodeHosts`

#### Scenario: Stale node image

- **GIVEN** an `oss-platform` cluster whose server node runs an image with a different digest
- **WHEN** `just create-cluster` runs
- **THEN** it exits non-zero, names both images, tells the operator to run `just delete-cluster`
  first, and leaves the cluster untouched

### Requirement: Loopback-only host ports

Every host port the cluster publishes, including the Kubernetes API on 6550, SHALL be bound to
`127.0.0.1` only, so that no platform port can be reached from another machine even if the host
firewall is turned off.

#### Scenario: Docker publishes on loopback only

- **WHEN** the published ports of every container labelled with the `oss-platform` cluster are
  listed
- **THEN** every binding has host address `127.0.0.1`, and none uses `0.0.0.0` or `::`

#### Scenario: A non-loopback address is refused

- **GIVEN** a workload is listening behind a registry port
- **WHEN** a client on the server connects to that port on one of the server's non-loopback
  addresses
- **THEN** the connection is refused or times out, while the same request to `127.0.0.1` succeeds

### Requirement: Port registry is the single source of host ports

The port registry SHALL list every host port mapping with its name, server port, node port, kind,
workstation port, default flag, owner, URL and check URL. The k3d config MUST publish exactly the
registry's mappings, each bound to `127.0.0.1`. Every reserved NodePort MUST lie in the static
NodePort band 30000-30085, every `nodePort` in the repository's platform manifests MUST equal a
registry row, and every row's owner MUST name this change or an existing OpenSpec change.

#### Scenario: Config and registry drift

- **WHEN** the k3d config publishes a port that is not in the registry, or a registry row is
  missing from the k3d config
- **THEN** `just check` fails and names the port

#### Scenario: Duplicate ports

- **WHEN** two registry rows share a server port, or two rows share a workstation port other than
  `-`
- **THEN** `just check` fails and names both rows

#### Scenario: NodePort outside the static band

- **WHEN** a `nodeport` row has a node port above 30085
- **THEN** `just check` fails and names the row

#### Scenario: A manifest uses an unregistered NodePort

- **WHEN** a YAML file under `platform/` sets a `nodePort` that no `nodeport` row has
- **THEN** `just check` fails and names the file and the port

#### Scenario: Unknown owner

- **WHEN** a row's owner is neither `add-platform-foundation` nor the id of a change under
  `openspec/changes/` or its archive
- **THEN** `just check` fails and names the row

### Requirement: Workstation ports avoid reserved ports

Workstation ports in the registry MUST NOT be one of the reserved workstation ports: 8080, 8085,
18080, 18888, 2222, 4317, 4318, 3333 and 631. The reserved list SHALL be overridable through the
environment variable `OSS_WORKSTATION_RESERVED_PORTS` for other workstations.

#### Scenario: A reserved port is used

- **WHEN** a registry row uses workstation port 8080
- **THEN** `just check` fails and names the row and the reserved port

#### Scenario: Another workstation's reserved list

- **GIVEN** `OSS_WORKSTATION_RESERVED_PORTS` lists 3000
- **WHEN** `just check` runs
- **THEN** it fails and names the `grafana` row

### Requirement: Same port end to end for the OpenChoreo gateways

The port registry SHALL reserve port 8180 for the OpenChoreo control-plane gateway. The
control-plane, data-plane and observability-plane gateway rows SHALL each use one number for the
workstation, the server's loopback and the cluster's load balancer, so that URLs baked into OAuth
redirects and API base URLs work unchanged from both machines.

#### Scenario: Gateway rows are symmetric

- **WHEN** `just check` reads the registry rows `openchoreo`, `apps` and `observer`
- **THEN** each uses the same number for its server, node and workstation ports
- **AND** the `openchoreo` row uses 8180, and no registry row uses 8080

### Requirement: No OpenChoreo URL on port 8080

No tracked file outside `openspec/` and `docs/adr/` SHALL contain a URL on `localhost:8080`,
which includes `openchoreo.localhost:8080` and `openchoreoapis.localhost:8080`, so that no
change configures OpenChoreo on the workstation's reserved port.

#### Scenario: An OpenChoreo URL on 8080

- **WHEN** a tracked file outside `openspec/` and `docs/adr/` contains
  `http://api.openchoreo.localhost:8080`
- **THEN** `just check` fails and names the file and line

### Requirement: In-cluster hairpin to published gateways

A pod whose client resolves names through cluster DNS SHALL reach every symmetric registry row
(server port equal to node port) through a name under `openchoreo.localhost` or
`openchoreoapis.localhost` on the row's port, even though the host ports listen on loopback only.
Those names SHALL resolve in the cluster to the IP of the k3d server node.

#### Scenario: Pod reaches a published port by host name

- **GIVEN** the probe serves HTTP behind registry port 30000
- **WHEN** busybox `wget` in the probe pod requests
  `http://probe.openchoreo.localhost:30000/healthz` and
  `http://probe.openchoreoapis.localhost:30000/healthz`
- **THEN** both requests succeed with HTTP 200
- **AND** `getent hosts` in the pod returns the IP of `k3d-oss-platform-server-0` for both names

#### Scenario: The Docker host gateway path is closed

- **WHEN** busybox `wget` in the probe pod requests `http://host.k3d.internal:30000/healthz`
- **THEN** the request fails, which confirms that the hairpin cannot rely on the Docker host
  gateway

### Requirement: Hairpin targets are symmetric rows only

Every registry row whose URL host is under `openchoreo.localhost` or `openchoreoapis.localhost`
MUST be symmetric. Asymmetric rows SHALL be reached in the cluster through their Service DNS name
and port, never through the hairpin.

#### Scenario: Hairpin rows must be symmetric

- **WHEN** a registry row whose URL host is under `openchoreo.localhost` or
  `openchoreoapis.localhost` has a node port different from its server port
- **THEN** `just check` fails and names the row

### Requirement: Node prepared for node-level log collection

After creation the cluster node SHALL have a non-empty `/etc/machine-id` that stays the same when
the node container restarts, so that log collectors installed by later layers can identify the
node.

#### Scenario: Machine ID present and stable

- **WHEN** the cluster has been created and its node container is restarted
- **THEN** `/etc/machine-id` in the node is non-empty and has the same value before and after the
  restart

### Requirement: Dedicated kubeconfig

Cluster creation SHALL write a kubeconfig at
`${XDG_STATE_HOME:-~/.local/state}/oss-platform/kubeconfig` with mode 0600, exactly one context
`k3d-oss-platform` set as current, and server `https://127.0.0.1:6550`. It MUST NOT modify
`~/.kube/config`.

#### Scenario: Kubeconfig after creation

- **WHEN** `just create-cluster` completes
- **THEN** the dedicated kubeconfig exists with mode 0600, current context `k3d-oss-platform` and
  server `https://127.0.0.1:6550`
- **AND** `~/.kube/config` has the same content as before the recipe ran

#### Scenario: Kubeconfig after deletion

- **WHEN** `just delete-cluster` completes
- **THEN** the dedicated kubeconfig is gone and `~/.kube/config` has the same content as before
  the recipe ran

### Requirement: Recipes target only the platform cluster

Every recipe and script that talks to Kubernetes SHALL use the dedicated kubeconfig and the
context `k3d-oss-platform`, whatever the caller's `KUBECONFIG` and `HELM_KUBECONTEXT` are. It
MUST stop before making any change when the API behind that kubeconfig is unreachable or is not
the `oss-platform` cluster.

#### Scenario: The caller points at another cluster

- **GIVEN** the caller exported `KUBECONFIG` for another file and `HELM_KUBECONTEXT` for another
  context
- **WHEN** a foundation script runs with fake kubectl and helm commands that record their
  environment
- **THEN** every recorded call saw the dedicated kubeconfig path and the context
  `k3d-oss-platform`

#### Scenario: No cluster yet

- **GIVEN** the `oss-platform` cluster does not exist
- **WHEN** a recipe that applies resources runs
- **THEN** it exits non-zero before applying anything and tells the operator to run
  `just create-cluster`

### Requirement: Kubernetes access from the workstation goes through the server

The workstation SHALL NOT receive a kubeconfig or a tunnel to the Kubernetes API.
`just run-kubectl <args>` SHALL run kubectl on the server against the platform cluster, pass the
arguments through unchanged, and return kubectl's output and exit code.

#### Scenario: Read the cluster from the workstation

- **WHEN** `just run-kubectl get nodes -o name` runs on the workstation
- **THEN** it prints the `oss-platform` node name and exits 0
- **AND** no kubeconfig for `oss-platform` exists on the workstation afterwards

#### Scenario: kubectl errors propagate

- **WHEN** `just run-kubectl get pod does-not-exist` runs on the workstation
- **THEN** it prints kubectl's NotFound error and exits with kubectl's non-zero exit code

### Requirement: Images come from public registries

The foundation SHALL NOT create an image registry, a registry mirror or a pull-through cache.
Workloads SHALL pull images from their public upstream registries, with the sole
portal exception of the explicit lab preview below. Application images SHALL be
pulled anonymously from GHCR without image pull secrets. Adding a registry or cache
requires a new change that modifies this requirement.

#### Scenario: No registry objects

- **WHEN** the cluster has been created
- **THEN** no registry container is labelled with the `oss-platform` cluster and the node has no
  registry mirror configuration

#### Scenario: Anonymous GHCR pull

- **WHEN** the probe Deployment, whose image is a public GHCR image pinned by digest, is applied
  without image pull secrets
- **THEN** its pod becomes Ready

#### Scenario: Rehearse the enhanced portal

- **WHEN** an operator explicitly previews a tested portal build on the lab cluster
- **THEN** the platform MAY relay that exact image through the delegated connection
  and import it into the single node after verifying its identity
- **AND** this requires no registry, credentials or permanent chart override and
  leaves the public image as the stock installation and rollback target

### Requirement: Generated secrets never overwrite

The secret helper SHALL create the target namespace first when it is missing, SHALL create the
Secret only when it does not exist yet, and MUST NOT change a Secret that already exists.

#### Scenario: Namespace missing

- **GIVEN** the namespace does not exist
- **WHEN** the helper is asked for a Secret in it
- **THEN** the namespace is created first and then the Secret, both labelled
  `app.kubernetes.io/managed-by=oss-platform`

#### Scenario: Secret already exists

- **GIVEN** the Secret exists
- **WHEN** the helper runs again for it, with or without different keys
- **THEN** the Secret's data and resourceVersion are unchanged and the helper reports it as kept

### Requirement: Generated secret values stay private

A generated value SHALL be at least 32 characters long and contain upper-case letters,
lower-case letters, digits and at least one of `-` or `_`. Values SHALL reach Kubernetes only
through standard input, and MUST NOT appear in process arguments, recipe output, temporary files
or any file in the repository. The helper SHALL need only bash, coreutils and the pinned kubectl.

#### Scenario: Values never in argv or output

- **WHEN** the helper creates a Secret with a fake kubectl that records its arguments and
  standard input
- **THEN** the generated value appears only in the recorded standard input, never in the recorded
  arguments or in the helper's output

#### Scenario: Value strength

- **WHEN** the helper generates 100 values
- **THEN** each has at least 32 characters and all four character classes

#### Scenario: Unsafe literal rejected

- **WHEN** the helper is given a literal value with a character outside `[A-Za-z0-9._@-]`
- **THEN** it exits non-zero without echoing the value and creates nothing

### Requirement: Workstation tunnels

`just open-tunnels [names...]` SHALL open one ssh session from the workstation with one local
forward per selected UI, from `127.0.0.1:<port>` on the workstation to `127.0.0.1:<same port>` on
the server. With no names it SHALL use the registry's default set. It SHALL run no remote command
on the server, and no other recipe or script SHALL open an ssh forward.

#### Scenario: Default set

- **WHEN** `just open-tunnels` runs on the workstation
- **THEN** it prints each selected UI's name and URL and forwards every registry row marked as a
  default tunnel

#### Scenario: Closing the tunnels

- **WHEN** the operator presses Ctrl+C
- **THEN** every forward is closed and no tunnel-related process is left on the workstation or the
  server

#### Scenario: Run on the server by mistake

- **WHEN** `just open-tunnels` runs on the server
- **THEN** it exits non-zero and explains that tunnels are opened from the workstation

#### Scenario: A UI that is not installed yet

- **GIVEN** nothing listens behind the `grafana` row on the server
- **WHEN** `just open-tunnels --check grafana` runs on the workstation
- **THEN** it reports `grafana` as not installed and exits 0

#### Scenario: A second ssh forward appears

- **WHEN** a recipe or script other than `scripts/foundation/open-tunnels.sh` runs `ssh` with `-L`,
  whether the flag sits on the same line, in an array, on a continued line or in a copy of
  `open-tunnels.sh`, or sets a `LocalForward` option
- **THEN** `just check` fails and names the file

### Requirement: Tunnels fail fast on port conflicts

`just open-tunnels` MUST refuse a reserved workstation port, and MUST exit non-zero naming the
port when any selected workstation port is already in use. It MUST NOT leave a partial set of
forwards open.

#### Scenario: A workstation port is busy

- **GIVEN** another process listens on workstation port 3000
- **WHEN** `just open-tunnels grafana` runs
- **THEN** it exits non-zero, names port 3000, and opens no forward

### Requirement: Foundation health check

`just verify-foundation` SHALL run every check of this layer against the live cluster, print one
PASS or FAIL line per check, and exit non-zero when any check fails. It SHALL remove every object
it created, also after a failure or an interrupt.

#### Scenario: Healthy foundation

- **WHEN** `just verify-foundation` runs against a cluster created from the current pins
- **THEN** it reports PASS for the tools, the cluster shape, the node version and image, the
  kubeconfig, the loopback-only ports, the absence of Traefik, the add-ons, the hairpin DNS
  answer, the hairpin, the anonymous GHCR pull, the machine ID and the secret helper, and exits 0

#### Scenario: A port is published on all interfaces

- **GIVEN** a cluster port is published on `0.0.0.0`
- **WHEN** `just verify-foundation` runs
- **THEN** the loopback check reports FAIL with the port, and the recipe exits non-zero

#### Scenario: Clean-up after a failure

- **WHEN** any check fails or the run is interrupted
- **THEN** the probe namespace and its objects are deleted before the recipe exits

### Requirement: Verification rows for the aggregate verify

The shared report helper `scripts/lib/report.sh` SHALL offer a SKIP status that never fails a run.
When `VERIFY_ROWS` names a file, it SHALL append one JSON line per check with the fields `v` (1),
`check`, `status` (`pass`, `fail`, `warn` or `skip`), `seconds` and `detail`; otherwise it SHALL
write no file. Every later `verify-<layer>` MUST report through it or write the same rows.

#### Scenario: Two checks with rows requested

- **WHEN** a script records one passing and one skipped check through the helper with `VERIFY_ROWS` set
- **THEN** the file holds exactly two valid JSON lines with `"v":1`, the two check names and the statuses `pass` and `skip`
- **AND** the run's exit status is 0

#### Scenario: Rows not requested

- **WHEN** `just verify-foundation` runs without `VERIFY_ROWS`
- **THEN** no row file is written and every printed line has the same format as before

### Requirement: Tunnel path verification

`just verify-tunnels` SHALL prove the workstation path end to end. It SHALL deploy the probe on
the server, fetch the probe's health endpoint through a tunnel from the workstation, and then
close the tunnel and delete the probe, also after a failure.

#### Scenario: Probe through a tunnel

- **WHEN** `just verify-tunnels` runs on the workstation
- **THEN** `http://127.0.0.1:30000/healthz` on the workstation returns HTTP 200 through the tunnel
- **AND** afterwards the probe namespace is gone and nothing listens on workstation port 30000

### Requirement: Cluster deletion

`just delete-cluster` SHALL delete the `oss-platform` cluster with its containers, network and
image volume, remove the dedicated kubeconfig, and succeed when the cluster does not exist. It
MUST touch only containers and volumes labelled `k3d.cluster=oss-platform` and the network named
exactly `k3d-oss-platform` that carries the label `app=k3d`, and MUST NOT remove that network
while any container is attached to it.

#### Scenario: Delete an existing cluster

- **WHEN** `just delete-cluster` runs
- **THEN** no container or volume labelled with the `oss-platform` cluster remains, no network
  named `k3d-oss-platform` remains, no registry port is listening, and the dedicated kubeconfig
  is gone

#### Scenario: Nothing to delete

- **GIVEN** the cluster does not exist
- **WHEN** `just delete-cluster` runs
- **THEN** it exits 0 and reports that there was nothing to delete

#### Scenario: Leftover network without a cluster

- **GIVEN** no `oss-platform` cluster exists, but the network `k3d-oss-platform` with label
  `app=k3d` and no attached containers does
- **WHEN** `just delete-cluster` runs
- **THEN** the network is removed and the recipe reports PASS for it

#### Scenario: Other clusters and networks are untouched

- **GIVEN** another k3d or kind cluster exists on the server, or a network such as
  `k3d-oss-platform-sentinel` with label `app=k3d`
- **WHEN** `just delete-cluster` runs
- **THEN** that cluster or network still exists afterwards

### Requirement: Full teardown leaves nothing behind

`just destroy-foundation` SHALL remove everything this layer created on the server: the
cluster, its files in the state directory and the images pulled for the pinned k3s and k3d
versions, and SHALL then check and report that none of them remain. It MUST keep the server
lock that `repository-workflow` keeps in the same directory, because the running recipe holds
it.

#### Scenario: Destroy and prove it

- **WHEN** `just destroy-foundation` runs
- **THEN** it reports PASS for: no `oss-platform` cluster objects, no listener on any registry
  port, no foundation file left in the state directory, and no pinned k3s or k3d images
- **AND** the state directory holds at most the server lock
- **AND** it lists the foundation tools as kept and says that `--tools` removes them

#### Scenario: Rebuild after destroy

- **WHEN** `just setup-server`, `just create-cluster` and `just verify-foundation` run after
  `just destroy-foundation --tools`
- **THEN** the layer is rebuilt from scratch and every check passes

### Requirement: Teardown can remove the foundation tools

With `--tools`, `just destroy-foundation` SHALL also remove the six foundation tools from the
tool store and their links, removing a `~/.local/bin` entry only when it is a symlink into the
tool store, and MUST NOT remove just.

#### Scenario: Destroy including the tools

- **GIVEN** `~/.local/bin/kubectl` is a regular file the installer did not create
- **WHEN** `just destroy-foundation --tools` runs
- **THEN** the store directories and links of k3d, kubectl, helm, kubectl-argo-rollouts, gator
  and occ are gone, just is still installed, and `~/.local/bin/kubectl` is unchanged and
  reported as kept

### Requirement: Ports and access are documented from the registry

`just show-ports` SHALL print the registry as a table with each UI's workstation URL. The access
documentation SHALL contain the same table, and `just check` MUST fail when the two differ.

#### Scenario: Documentation drift

- **WHEN** a registry row changes and `docs/access.md` is not regenerated
- **THEN** `just check` fails and prints `just show-ports --update-docs`, the command that
  regenerates the table
