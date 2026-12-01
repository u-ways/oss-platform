# Proposal: add the platform foundation

## Why

Every later layer of oss-platform (OpenChoreo, guardrails, Falco, observability, Argo Rollouts,
teams, the `osp` CLI and the capstone demo) needs one Kubernetes cluster on the server. That
cluster must be created, checked and thrown away with one command each, and reached safely from
the workstation. Today the server has docker and unpinned system copies of kubectl and helm, but
no k3d and no cluster. It has no sudo for automation, its Docker-published ports are firewalled
from the LAN, and the workstation reaches it only over ssh.

The earlier course lab showed what goes wrong without a foundation:

- a kubeconfig that pointed at `0.0.0.0`;
- UIs that could not be reached because only some ports were mapped;
- remote `kubectl port-forward` processes that died on every rollout or outlived their ssh
  session;
- unpinned tool and chart versions;
- well-known lab passwords.

OpenChoreo's own k3d guide assumes a laptop:

- it publishes its ports on all interfaces;
- it serves the console on port 8080, which is taken on our workstation;
- it lets pods reach those ports through `host.k3d.internal`, a path that stops working once the
  ports are bound to loopback only.

The foundation has to replace that path before OpenChoreo can be installed.

## What Changes

- **Server tools.** k3d 5.9.0, kubectl 1.36.6, helm 4.3.2, kubectl-argo-rollouts 1.10.2, gator
  3.23.1 and occ 1.3.3 (OpenChoreo's CLI) join the server tool group in `versions.env`, with
  bare versions and `_SHA256_LINUX_AMD64` checksum keys. The installer from
  `bootstrap-repository` (`just setup-server`) then installs them pinned, checksum-verified,
  executable and without sudo. The installer gains mode 0755 for installed files and a
  `--print-keys` mode. Each CLI that has a matching controller shares one version variable with it
  through bootstrap's `<TOOL>_VERSION_KEY` (for example `GATOR_VERSION_KEY=GATEKEEPER_VERSION`),
  so the two cannot drift. kubectl matches the
  node's Kubernetes version.
- **Cluster.** A single-node k3d cluster `oss-platform`: k3d 5.9.0 and k3s `v1.36.6-k3s1`, the
  Kubernetes minor that OpenChoreo v1.3.3's k3d guide uses, pinned by digest, with Traefik
  disabled. `just create-cluster` creates it and `just delete-cluster` removes it. Both recipes
  are idempotent, and both clean up a network left by an interrupted create.
- **Loopback-only ports.** The Kubernetes API (`127.0.0.1:6550`) and every other published port
  bind to `127.0.0.1`. One port registry, `platform/foundation/ports.tsv`, lists each port with
  its owner, workstation port, URL and health-check URL, and it binds every later change. Our
  NodePorts sit in Kubernetes' static NodePort band (30000-30085), which automatic allocation
  leaves alone. The OpenChoreo control-plane gateway moves from 8080 to **8180**, so the same
  port works on the server, in the cluster and on the workstation.
- **In-cluster hairpin.** A CoreDNS rewrite sends `*.openchoreo.localhost` and
  `*.openchoreoapis.localhost` to the k3d server node. Pods whose clients resolve names through
  cluster DNS then reach the gateways on the same host and port that browsers use, even though
  nothing listens on the Docker host gateway. Clients that answer `*.localhost` themselves
  (curl, browsers, Go 1.28 and later) use in-cluster Service URLs instead.
- **Kubeconfig.**
  - A dedicated kubeconfig, `${XDG_STATE_HOME:-~/.local/state}/oss-platform/kubeconfig`: mode
    0600, context `k3d-oss-platform`, server `https://127.0.0.1:6550`. Every Kubernetes-facing
    script uses it.
  - A cluster guard for later scripts.
  - `just run-kubectl` for kubectl from the workstation. The workstation never holds a
    kubeconfig, and the user's `~/.kube/config` is left alone.
- **No local registry.** There is no local or in-cluster image registry. Applications are built
  in GitHub CI and pulled anonymously from GHCR. Platform images come from their public
  upstream registries.
- **Generated secrets.** A bash helper, `ensure_secret`, creates the namespace first and
  generates strong random values. It never overwrites an existing Secret, and values never
  appear in argv, logs, temporary files or git.
- **Workstation access.** `just open-tunnels [names...]` opens one `ssh -L` forward per UI, from
  a fixed port on the workstation's `127.0.0.1` to the same port on the server's `127.0.0.1`.
  It refuses reserved workstation ports and runs no remote command on the server. It is the only
  place in the repository that opens an ssh forward. `just verify-tunnels` proves this path end
  to end with a probe workload.
- **Offline checks.** `just check-foundation`, part of `just check`, keeps the pins, the
  installer keys, the registry, the k3d config, the CoreDNS rewrite, the probe manifest, every
  `nodePort` in the repository, the access documentation and every OpenChoreo URL consistent.
- **Health and lifecycle.**
  - `just verify-host`: preflight checks before the cluster is created, also printed by
    `just setup-server`.
  - `just verify-foundation`: a PASS/FAIL table for the whole layer, using a throwaway probe
    pulled from GHCR.
  - `just destroy-foundation [--tools]`: removes everything this layer created, optionally its
    tools too, then proves that nothing is left.
- **Spikes first.** Before the recipes are written, spike tasks prove on the real server that:
  k3d works on Docker 29 with loopback ports; the hairpin works; the tunnel path works; teardown
  is clean.
- **Two ADRs.** One for loopback-only ports with same-port tunnels, one for pulling images from
  public registries with no local registry.

## Capabilities

### New Capabilities

- `platform-foundation`: the server-side substrate every other layer runs on. It covers the
  cluster's server tools, the k3d cluster lifecycle, loopback-only ports and the port registry,
  the in-cluster hairpin, kubeconfig handling, image sourcing, generated secrets, workstation
  tunnels, the layer's offline checks, its health check and its teardown.

### Modified Capabilities

None. `openspec/specs/` is empty. This change builds on the justfile, `versions.env`, the pinned
installer, `just check` and the workstation-to-server delegation that `bootstrap-repository`
introduces (capability `repository-workflow`). It adds rows, recipes, checks and helpers to them
and extends the installer within its existing requirements, but does not change those
requirements.

## Impact

- **New paths:**
  - `platform/foundation/`: the k3d config, the CoreDNS override, the port registry and the
    probe manifest.
  - `just/foundation.just` (the recipes, imported by the root `justfile`), and
    `scripts/foundation/<recipe>.sh` for each new recipe (bootstrap's delegation finds them
    there, and `scripts/<capability>/` is bootstrap's extension point), and
    `scripts/lib/{kube,ports}.sh`: shared shell helpers that later changes reuse, and two
    additions to bootstrap's `scripts/lib/report.sh` (a SKIP status and the `VERIFY_ROWS` JSON
    rows that every later `verify-<layer>` and the aggregate `just verify` use).
  - `tests/<path>.bats` mirroring each new script and library (`tests/foundation/` for the
    recipe scripts), plus fixtures under
    `tests/fixtures/foundation/`.
  - `docs/access.md`, `docs/platform-foundation.md` and two ADRs under `docs/adr/`.
- **Extended bootstrap files:** the `justfile` (the `import` line, the `workstation` and `info`
  groups, `check-foundation` in `check`), `versions.env` (a foundation block and `TOOLS_SERVER`),
  `scripts/install-tools.sh`, `scripts/setup-server.sh`, `scripts/lib/report.sh`,
  `tests/helpers.bash`, `tests/install-tools.bats`, `tests/lib/report.bats`, `AGENTS.md`, the
  README, `.env.example` and the `docs/capstone.md` rows this layer proves (`AREA-1`).
- **Server state** that this change creates and removes again: the state directory, the k3d
  containers, network and image volume for `oss-platform`, the pulled k3s and k3d images, and,
  with `--tools`, the six foundation tools.
- **Contracts that later changes must honour** (design C0-C7):
  - One definition of every shared pin, with bare versions and `_SHA256_LINUX_AMD64` keys.
  - Every change that configures an OpenChoreo URL uses 8180, never 8080. That includes
    `add-openchoreo-core`, `add-osp-cli`, `add-team-tenancy` and `add-capstone-demo`.
    `add-openchoreo-core` must not apply upstream's `coredns-custom.yaml` or the
    `host.k3d.internal:10082` registry mirror.
  - The port registry is binding. Grafana uses NodePort 30030 and the Rollouts dashboard 30031.
    Each layer adds its own `open-<ui>` recipe as a one-line call to `open-tunnels <name>`, and
    never its own `ssh -L` or k3d port edit.
  - Only symmetric registry rows are hairpin targets; other in-cluster calls use Service URLs.
  - Secrets are created through `ensure_secret`.
- **Dependencies:** `bootstrap-repository`. There is no change to the other two repositories.

### Out of scope

- Installing any OpenChoreo plane, Gatekeeper, Falco, Prometheus, Grafana or Argo Rollouts.
  Later changes do that; this change only reserves the ports they publish.
- Ports for the workflow plane, OpenSearch Dashboards, the OpenSearch API, Prometheus,
  Alertmanager and the Falcosidekick UI, because no change publishes them as UIs.
- Multi-node clusters, TLS on the local gateways, LAN or tailnet exposure, and DNS beyond
  `*.localhost`.
- Building images on the server, an image pull-through cache, and private registries. The
  pull-through cache is a recorded fallback that needs its own change.
- kubectl or helm on the workstation, arm64 tool downloads, and the server's system packages,
  sysctl or firewall. The inotify limits are already raised.

### Sources

- OpenChoreo v1.3 k3d guide and single-cluster config:
  <https://openchoreo.dev/docs/getting-started/try-it-out/on-k3d-locally/>,
  <https://github.com/openchoreo/openchoreo/tree/v1.3.3/install/k3d>
- k3d v5.9.0 release, config file and kubeconfig docs, and network labels:
  <https://github.com/k3d-io/k3d/releases/tag/v5.9.0>, <https://k3d.io/stable/usage/configfile/>,
  <https://github.com/k3d-io/k3d/blob/v5.9.0/pkg/runtimes/docker/network.go>
- k3s images: <https://hub.docker.com/r/rancher/k3s/tags>
- kubectl release binaries and checksums: <https://dl.k8s.io/release/v1.36.6/bin/linux/amd64/>
- Helm v4.3.2: <https://github.com/helm/helm/releases/tag/v4.3.2>
- GitHub release pages for Argo Rollouts v1.10.2, Gatekeeper v3.23.1 (gator) and OpenChoreo
  v1.3.3 (occ).
- NodePort static band (KEP-3668):
  <https://github.com/kubernetes/kubernetes/blob/v1.36.6/pkg/registry/core/service/portallocator/allocator.go>
- Go resolver change for `*.localhost`:
  <https://github.com/golang/go/commit/b691ca7a35b6f3d2f1f6a26d055e9ebe8fd133ad>
- RFC 6761, section 6.3 (`localhost` names): <https://www.rfc-editor.org/rfc/rfc6761#section-6.3>
- Docker Hub pull limits: <https://docs.docker.com/docker-hub/usage/>
