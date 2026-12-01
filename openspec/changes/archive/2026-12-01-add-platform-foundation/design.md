# Design: add the platform foundation

## Context

See `proposal.md` for why. The constraints below shape the approach. Each fact was checked on
2026-12-01.

**Server.** It runs headless Ubuntu 26.04.1 on x86_64 (kernel 7.0, cgroup v2, BTF at
`/sys/kernel/btf/vmlinux`) with 16 vCPU, 27 GiB RAM and 870 GB free. It has Docker 29.9.2 (API
1.56, minimum API 1.40, userland proxy on, containerd image store
`io.containerd.snapshotter.v1`), rsync, curl, jq and python3. kubectl 1.37.1, helm 4.3.0 and
yq 4.54.1 are unpinned system packages; this change installs its own pinned kubectl and helm
(D7). The inotify limits are already 512 instances and 524288 watches. No sudo is used for
automation. The non-interactive ssh `PATH` does not include `~/.local/bin`. No listener holds any
port this change publishes; `verify-host` checks that again before every create.

**Workstation.** It has just 1.56, uv, docker and gh, but no kubectl or helm. It reaches the
server only over ssh, and these ports on it are reserved: 8080, 8085, 18080, 18888, 2222, 4317,
4318, 3333 and 631.

**bootstrap-repository** (capability `repository-workflow`) provides the pieces this change
builds on, and their rules bind this change:

- The root `justfile`, which imports capability recipe files `just/<capability>.just` (this
  change adds `just/foundation.just`). Recipe groups say where a recipe runs: `tools` and `check`
  anywhere, `server` on the server, `github` and `release` with a GitHub login, `docs` on the
  workstation.
- Server delegation. Every `server` recipe other than `sync-server` has `[positional-arguments]`
  and exactly the body `@scripts/on-server.sh {{ recipe_name() }} "$@"`. `on-server.sh` resolves
  `scripts/<recipe>.sh`, else the single `scripts/*/<recipe>.sh`, and fails if neither exists.
  `scripts/check-justfile.sh` enforces both rules in `just check-lint`. Following bootstrap's
  extension points (`scripts/<capability>/` with `tests/<capability>/`), this change keeps its
  entry scripts in `scripts/foundation/<recipe>.sh`, tested by `tests/foundation/<recipe>.bats`;
  shared helpers go to `scripts/lib/`.
- `versions.env`. A version is written as upstream tags it (a leading `v` is optional; the
  foundation's own keys are bare), and URL templates add a `v` where upstream tags need one.
  Checksums are `<TOOL>_SHA256_LINUX_AMD64` (the installer maps `uname -m` `x86_64` to `AMD64`),
  and a CLI shares its controller's version through `<TOOL>_VERSION_KEY`.
- `scripts/install-tools.sh`, with one table row per tool, which installs pinned,
  checksum-verified tools into `~/.local/share/oss-platform` with links in the checkout's
  `.tools/bin` and, for `setup-server`, in `~/.local/bin`. It already handles a plain-binary asset
  (yq). It never changes file modes.
- `scripts/lib/common.sh` (`ROOT`, `log`, `warn`, `die`, `require_cmd`, `load_versions [KEY…]`),
  `scripts/lib/report.sh` (`check`, `warn_check`, `report_exit`) and `scripts/lib/delegate.sh`
  (`server_host`, `run_here`, `take_server_lock`, `sync_rsync_args`).
- `just check` = `check-lint` + `check-tests` + any `check-<noun>` a later change adds.
  `check-tests` runs `bats --recursive tests`, and `check-lint` requires a test for every script:
  `tests/<path>.bats` mirroring `scripts/<path>.sh`, or a `# covers:` line. `tests/helpers.bash`
  puts fake commands first on `PATH` that log their argv to `calls.log` and behave as `FAKE_*`
  variables say.
- `check-docs` fails on any `just <recipe>` in `README.md`, `AGENTS.md` or `docs/*.md` that does
  not exist. ADRs are exempt because they are historical.
- D16, the contract for later changes. This change adds the cluster tools to `TOOLS_SERVER` and
  extends `setup-server.sh`'s readiness report.

**OpenChoreo v1.3.3.** The latest stable release, 2026-10-29. Its k3d guide (docs branch
`release-v1.3`, file `install/k3d/single-cluster/config.yaml`, identical at tag `v1.3.3`)
creates the cluster `openchoreo` like this:

- image `rancher/k3s:v1.36.1-k3s1`, API host port 6550, Traefik disabled, and two kubelet
  eviction arguments;
- load-balancer ports 8080/8443 (control plane), 19080/19443 (data plane), 30443 (`occ remote`),
  10081/10082 (Argo Workflows UI and registry), and 11080/11085/11081→5601/11082→9200
  (observability);
- all ports published on `0.0.0.0`, plus a `registries:` mirror for `host.k3d.internal:10082`.

Its `install/k3d/common/coredns-custom.yaml` rewrites `*.openchoreo.localhost` to
`host.k3d.internal`, the Docker host gateway. Fluent Bit also needs `/etc/machine-id` in the
node. `add-openchoreo-core` installs no workflow plane, no OpenSearch Dashboards and no OpenSearch
API port, so those upstream ports are not reserved here.

**What we verified in k3d v5.9.0's source:**

- the config file expands `$VAR` and `${VAR}` before parsing;
- `kubeAPI.host` defaults to `kubeAPI.hostIP`, so the kubeconfig gets `https://127.0.0.1:6550`;
- port specs go through Docker's `nat.ParsePortSpec`, which accepts `IP:host:container`;
- server nodes get static IPs from k3d's IPAM;
- at cluster start k3d writes `host.k3d.internal` and every network member, including
  `k3d-<name>-server-0` and `k3d-<name>-serverlb`, into CoreDNS `NodeHosts`;
- the node containers and the image volume carry `k3d.cluster=<name>`
  (`pkg/client/cluster.go`), but the cluster network carries only `app=k3d`
  (`pkg/runtimes/docker/network.go`). When the network already exists, k3d reuses it and marks
  the nodes `k3d.network.external=true`, after which `k3d cluster delete` leaves it behind;
- the kubeconfig writer uses client-go, which writes files with mode 0600;
- the docker client is v28.5.2 with API version negotiation.

**What we verified about name resolution:**

- curl answers `localhost` and every `*.localhost` name with loopback itself and never asks DNS.
  Inside a pod that means the pod's own loopback.
- The probe image (podinfo 6.17.0, amd64) is Alpine 3.24.3 with musl. Its `/usr/bin/wget` is
  busybox and `/usr/bin/getent` is present. musl's resolver has no `.localhost` special case,
  so both use cluster DNS.
- Go commit `b691ca7a35b6` (2026-09-16, "net: resolve localhost names to loopback in the Go
  resolver") makes the pure-Go resolver answer `*.localhost` with loopback after reading the
  hosts file. It is not in go1.27.4, so it is expected in Go 1.28. A hosts-file entry still wins.

**NodePort allocation.** Since Kubernetes 1.29, the NodePort range is split into a static band
and a dynamic band. `calculateRangeOffset` in v1.36.6
(`pkg/registry/core/service/portallocator/allocator.go`) gives `min(max(16, size/32), 128)`,
which is 86 for 30000-32767. Automatic allocation prefers 30086-32767, so ports 30000-30085 are
only taken by Services that ask for them.

## Goals / Non-Goals

**Goals:**

- One command each to check the host, create the cluster, verify the layer, delete the cluster
  and destroy everything. Every one of them is idempotent and safe to run from the workstation
  or on the server.
- One port registry that the k3d config, the tunnels, the documentation, later layers' manifests
  and the offline checks all read.
- The same URL works on the workstation, on the server and, for the gateways, inside a pod.
- Shared shell helpers in `scripts/lib/` for later changes: cluster guard, namespace and secret
  helpers, port registry parser and a PASS/FAIL report.

**Non-Goals:**

- No templating engine, Terraform, Helmfile or Python: bash, coreutils and the pinned tools.
- No resource limits on the k3d node. The whole server is the lab.
- No automatic recovery after a server reboot beyond Docker's restart policy (see Risks).

## Decisions

### D1. k3d 5.9.0 with k3s `v1.36.6-k3s1`, pinned by digest

We keep the same Kubernetes minor (1.36) as OpenChoreo v1.3.3's k3d config, but use the latest
patch release (`v1.36.6-k3s1`, 2026-11-03) to pick up fixes. The image is pinned by digest:
`docker.io/rancher/k3s:v1.36.6-k3s1@sha256:88d3fac10eb4a429d3c5275f4868fe4b13620f6bbca5bdb5dca0627ac76ae2a0`.
k3d 5.9.0 (2026-06-02) is the latest release and is newer than the guide's minimum of 5.8. The
pinned kubectl is 1.36.6, the same version as the node (D7).

**Alternatives:**

- Exactly `v1.36.1-k3s1`, the version upstream tested: it is missing five patch releases of
  fixes. It remains the fallback (digest
  `sha256:08fdebd14db9ab7d5ea821d5bfa95d02341a6ef886842fcc8d9dfd0e9fa9e0cd`) if
  `add-openchoreo-core` finds an incompatibility.
- k3s 1.37: OpenChoreo v1.3.3 has not been tried on it.
- kind: dropped by the user's decision. OpenChoreo's local guide targets k3d, whose built-in
  servicelb gives LoadBalancer Services real ports.

**Spike S1** confirms that k3d accepts a `tag@digest` image (it did, on 2026-12-01, so the
fallback below is not used). If it does not, the pin in
`versions.env` stays `tag@digest`. `create-cluster` then pulls `rancher/k3s@<digest>`, tags it
with the tag part, and passes the tag in `K3S_IMAGE`'s place for the `k3d cluster create` call
only. k3d uses a local image without pulling it again.

**Node image identity is compared by digest.** With the containerd image store, a container's
`.Image` is expected to be the image's index digest, so `create-cluster` and `verify-foundation`
compare it with the `@sha256:` part of `K3S_IMAGE`. If S1 shows otherwise, they fall back to
checking that `docker image inspect` of the container's image lists `rancher/k3s@<digest>` in
`RepoDigests`. Both work for the tag-only fallback, because the local tag points at the same
image. A string comparison of `.Config.Image` is not used. S1 showed `.Image` equal to the
index digest, so the primary comparison applies; the `RepoDigests` fallback stays for other
image stores.

**k3d's helper images are pinned by digest too.** k3d builds the references of its load
balancer (`ghcr.io/k3d-io/k3d-proxy`) and tools node (`ghcr.io/k3d-io/k3d-tools`) from its own
version, so by default they run by tag. The load balancer is the nginx that receives every
published port, the Kubernetes API included, and the tools node gets the Docker socket during
`cluster create`. `versions.env` therefore pins both as `K3D_PROXY_IMAGE` and `K3D_TOOLS_IMAGE`
(`repo:<K3D_VERSION>@sha256:<index digest>`), and `create-cluster` hands them to k3d through
`K3D_IMAGE_LOADBALANCER` and `K3D_IMAGE_TOOLS`, which the k3d 5.9.0 binary reads.
`verify-foundation` compares the load balancer's image with its pin in the same way as the
node's, and `check-foundation` fails when either tag differs from `K3D_VERSION`.

### D2. Loopback-only host ports, with the k3d config checked against a port registry

Every `ports:` entry in the k3d config is written `127.0.0.1:<server>:<node>`, and `kubeAPI`
uses `host`/`hostIP` `127.0.0.1` with `hostPort` `"6550"`. The ports are kept in
`platform/foundation/ports.tsv`. The k3d config is a static, readable file, and
`check-foundation` proves it publishes exactly the registry's rows.

**Alternatives:**

- Bind `0.0.0.0` and rely on the firewall: one misconfiguration exposes unauthenticated
  dashboards to the LAN, and the spec forbids it.
- Generate the k3d config from the registry: the config stops being readable in git, for little
  gain over a consistency check.
- Remote `kubectl port-forward` loops: they die on rollouts and leave processes behind, as the
  course lab showed.

Our UIs use **NodePort** Services: k3d maps a server port to the NodePort through `serverlb`.
Every reserved NodePort lies in the **static band 30000-30085**. Automatic allocation, which
OpenChoreo's gateways and every other LoadBalancer Service use, takes ports from the dynamic band
while it has room, so it does not claim a reserved port first. OpenChoreo keeps its upstream **LoadBalancer** gateways, which
k3s servicelb exposes as host ports on the node with the same number as the Service port. The
registry records both kinds.

**The registry is the single binding source.** A later change that owns a reserved row sets its
Service's `nodePort` from the row and adds an `open-<ui>` recipe that calls `open-tunnels`. It
does not renumber the row, edit the k3d config for it, or open its own ssh session.

### D3. The control-plane gateway port is 8180, and every OpenChoreo gateway uses the same port end to end

OpenChoreo puts `:8080` into the Backstage base URL, the API public URL, the ThunderID issuer and
redirect URIs, and the MCP resource identifiers. Port 8080 is reserved on the workstation, so a
tunnel cannot use it. Mapping workstation port 8180 to server port 8080 would break every OAuth
redirect, because the browser would be sent back to workstation port 8080. Using the same number
everywhere keeps every URL valid on both machines and inside pods.

The registry reserves 8180. `add-openchoreo-core` publishes the gateway there, and every other
change that configures an OpenChoreo URL (the `osp` CLI defaults, team tenancy, the capstone
documents) uses 8180 too. `check-foundation` fails on any `localhost:8080` in tracked files
outside `openspec/` and `docs/adr/`, which covers `openchoreo.localhost:8080` and
`openchoreoapis.localhost:8080`.

**Alternatives:**

- TLS on 8443 only: it needs certificates for `*.localhost` and is a bigger deviation from
  upstream.
- Port 80: it needs root on the workstation.

The data plane (19080) and the observability plane (11080) keep their upstream ports, which are
free on the workstation. The change cost lands in `add-openchoreo-core` (Contract C1). It amounts
to roughly twenty URL and port values across three values files.

### D4. In-cluster hairpin by CoreDNS rewrite to the k3d server node, for symmetric rows only

Pods reach the gateways through the same names as browsers. With loopback-only publishing, the
upstream rewrite target `host.k3d.internal` (the Docker gateway IP) has no listener. We rewrite to
`k3d-oss-platform-server-0` instead. That name is in `NodeHosts` and has a static IP, and
servicelb (LoadBalancer ports) and kube-proxy (NodePorts) listen on that node. The ConfigMap
`kube-system/coredns-custom`, key `oss-platform.override`, is owned by this change. It covers
`openchoreo.localhost`, where the console, API, ThunderID and observer live, and
`openchoreoapis.localhost`, where application routes live.

**Scope.** The hairpin works only for **symmetric rows**: rows whose server port equals their
node port (openchoreo, apps, observer, their reserved TLS rows, and the probe). On the node,
nothing listens on an asymmetric row's server port (Grafana's 3000 or the Rollouts dashboard's
3100), and those rows' browser URLs are `localhost:<port>`, which inside a pod is the pod itself.
In-cluster callers reach asymmetric rows through their Service DNS name and port.
`check-foundation` fails if a row whose URL host is under `openchoreo.localhost` or
`openchoreoapis.localhost` is not symmetric.

**Clients that bypass the hairpin.** The rewrite only helps clients that ask DNS. curl and
browsers answer `*.localhost` with loopback themselves, and so will Go programs built with Go
1.28 or later (Context). Such clients, in a pod, reach the pod's own loopback. So:

- live checks use busybox `wget` and `getent` in the probe, never curl;
- in-cluster server-to-server calls use in-cluster Service URLs where the caller hard-codes
  `*.localhost` handling;
- a Go 1.28 component that must call a gateway by its public name gets a pod `hostAliases`
  entry for that name (Go still reads the hosts file first), with the server node's IP read
  from `docker inspect` at install time because a recreated cluster may get another subnet, or
  it uses a Service URL. `add-openchoreo-core` re-checks this whenever it moves the OpenChoreo
  pin.

**Alternatives:**

- `k3d-oss-platform-serverlb`: its IP is dynamic and can change after a Docker restart. It is the
  first fallback.
- Per-host rewrites to in-cluster Service names: they couple the foundation to OpenChoreo's
  Service names. This is the second fallback, owned by `add-openchoreo-core`.
- Also publish on the Docker gateway IP: that IP is unknown until the network exists, and it
  re-opens a non-loopback listener.

**Spike S2** proves the primary path with `wget` and `getent`, checks that the DNS answer is the
server node's IP, records what curl does, and records which option is in use. On 2026-12-01 the
primary target worked, so no fallback is used.

**`NodeHosts` does not survive a restart outside k3d (S2 finding).** The rewrite target is
resolved by CoreDNS's `hosts` plugin from the `NodeHosts` key that k3d injects into the
`kube-system/coredns` ConfigMap. When the node container restarts without k3d (`docker restart`,
or Docker's restart policy after a server reboot), k3s re-applies its packaged CoreDNS manifest,
which has no `NodeHosts`. New CoreDNS pods then cannot mount their configuration, and the
hairpin names fail until k3s re-adds only the node's own line, about six minutes later.
`k3d cluster start` on a running cluster does not re-inject the entries, but `k3d cluster stop`
followed by `k3d cluster start` does. `create-cluster` therefore checks `NodeHosts` on every
run and, when any of the three entries k3d injects (`host.k3d.internal`, the load balancer and
the server node) is missing, restarts the cluster through k3d (D13). Checking the server node
alone is not enough, because the line k3s restores after six minutes is exactly that one.
`verify-foundation`'s hairpin checks name `just create-cluster` as the fix.

### D5. A dedicated kubeconfig; the workstation gets none

The k3d config sets `updateDefaultKubeconfig: false` and `switchCurrentContext: false`.
`create-cluster` writes `k3d kubeconfig get oss-platform` to
`${XDG_STATE_HOME:-$HOME/.local/state}/oss-platform/kubeconfig` with `umask 077`, then sets its
current context to `k3d-oss-platform`. `scripts/lib/kube.sh`, which only Kubernetes-facing
scripts source, exports `KUBECONFIG` to that file and `HELM_KUBECONTEXT=k3d-oss-platform`
unconditionally, so the caller's environment cannot redirect a recipe. Scripts that do not touch
Kubernetes are unaffected.

Spike S5 showed that `k3d cluster delete` rewrites the default kubeconfig ("Removing cluster
details from default kubeconfig") even when the cluster never wrote to it, and that k3d takes
that path from `KUBECONFIG`. Because `delete-cluster` sources `kube.sh`, k3d edits the dedicated
kubeconfig, which the recipe then removes, and `~/.kube/config` is never touched.

**Alternatives:**

- Merging into `~/.kube/config`: it changes the user's current context and mixes clusters.
- Exporting `KUBECONFIG` and letting k3d write it: k3d picks its target from the environment,
  which is implicit and easy to get wrong.
- Exporting the variables from `common.sh`: every bootstrap script (CI, the installer, the
  linters) would inherit them.

The workstation uses `just run-kubectl`, which is delegated. No kube API tunnel exists, and the
API port is not in the tunnel set.

### D6. No local image registry; applications from GHCR

Applications are built in GitHub CI and pushed to GHCR, and the cluster pulls them anonymously.
The cluster has no registry container, no `registries:` block and no in-cluster registry.
Anonymous Docker Hub pulls were measured on 2026-12-01 at `ratelimit-limit: 100;w=3600` (100
per hour per IP), which is enough for repeated rebuilds.

**Alternatives:**

- OpenChoreo's in-cluster registry with `host.k3d.internal:10082`: it serves only in-cluster
  builds, which we do not do, and the mirror cannot work with loopback binding.
- A k3d registry: there is nothing to push to it.
- A pull-through cache for docker.io: it adds a long-lived container and its lifecycle for no
  measured need. It is the **fallback** if pulls start failing with HTTP 429:
  `k3d registry create oss-platform-cache --proxy-remote-url https://registry-1.docker.io -v
  oss-platform-cache:/var/lib/registry`, plus `registries.use` and a `docker.io` mirror in the
  k3d config. Taking the fallback contradicts the requirement "Images come from public
  registries", so it needs a new OpenSpec change that modifies that requirement, and a new ADR.

### D7. Server tools through bootstrap's installer

The foundation adds six tools to `TOOLS_SERVER`, which becomes
`"just k3d kubectl helm kubectl-argo-rollouts gator occ"`. It does not write a second installer.
kubectl and helm are pinned here so that no recipe depends on the server's unpinned system
packages; the justfile and the delegated `PATH` already put the pinned tool directory first.

| Tool | Version variable | Release asset (linux x86-64), `${v}` = the variable | Member | SHA-256 | Version output (S4 confirms) |
|---|---|---|---|---|---|
| k3d | `K3D_VERSION=5.9.0` | `https://github.com/k3d-io/k3d/releases/download/v${v}/k3d-linux-amd64` (plain binary) | `k3d` | `06d8f25bc3a971c4eb29e0ff08429b180402db0f4dec838c9eac427e296800a0` | `k3d version` → `k3d version v5.9.0` |
| kubectl | `KUBECTL_VERSION=1.36.6` | `https://dl.k8s.io/release/v${v}/bin/linux/amd64/kubectl` (plain binary) | `kubectl` | `29818b6729dc9262b692307470d0558d027725e738be5dd47c760261868a2634` | `kubectl version --client` → `Client Version: v1.36.6` |
| helm | `HELM_VERSION=4.3.2` | `https://get.helm.sh/helm-v${v}-linux-amd64.tar.gz` | `linux-amd64/helm` | `d1c0278d46beab79582d7e50f5b3dc206944ba8e577cde618513fd07daa53983` | `helm version --short` → `v4.3.2+g…` |
| kubectl-argo-rollouts | `ARGO_ROLLOUTS_VERSION=1.10.2` (shared with `add-progressive-delivery`) | `https://github.com/argoproj/argo-rollouts/releases/download/v${v}/kubectl-argo-rollouts-linux-amd64` (plain binary) | `kubectl-argo-rollouts` | `355d62379d787a778f92903ce0b2fc1c1f4999d790d829370b6f1854a55f1cf9` | `kubectl-argo-rollouts version --short` |
| gator | `GATEKEEPER_VERSION=3.23.1` (shared with `add-policy-guardrails`) | `https://github.com/open-policy-agent/gatekeeper/releases/download/v${v}/gator-v${v}-linux-amd64.tar.gz` | `gator` | `c268d7b809c9fe59a110ab0bf7c296ab00b0b6c894c209cd15e94194590291bb` | `gator --version` |
| occ | `OPENCHOREO_VERSION=1.3.3` (shared with `add-openchoreo-core`) | `https://github.com/openchoreo/openchoreo/releases/download/v${v}/occ_v${v}_linux_amd64.tar.gz` | `occ` (archived with mode 0777) | `afff5b7be9fe50b3026e913f3b7f291725e4258e9c975b35bef8c03c84b7ac15` | `occ version` |

We checked every checksum on 2026-12-01 against the project's own published checksum file
(`checksums.txt`, `kubectl.sha256`, `helm-v4.3.2-linux-amd64.tar.gz.sha256sum`,
`argo-rollouts-checksums.txt`, `sha256sums.txt`) and, for GitHub assets, against GitHub's asset
digest.

**What bootstrap's installer gains** (task 2.1, each with a case in `tests/install-tools.bats`):

1. **Shared versions through bootstrap's `<TOOL>_VERSION_KEY`.** No new installer column:
   `versions.env` sets `KUBECTL_ARGO_ROLLOUTS_VERSION_KEY=ARGO_ROLLOUTS_VERSION`,
   `GATOR_VERSION_KEY=GATEKEEPER_VERSION` and `OCC_VERSION_KEY=OPENCHOREO_VERSION`, which
   bootstrap's installer and `check-versions` already understand. The store path uses that
   version. Task 2.1 adds a test that each of the three resolves through its key.
2. **Key mapping.** `<TOOL>` in a key is the tool name upper-cased with `-` mapped to `_`
   (bootstrap's rule), so kubectl-argo-rollouts looks up `KUBECTL_ARGO_ROLLOUTS_SHA256_LINUX_AMD64`.
3. **Executable mode.** Every installed member and plain binary is set to mode 0755, whatever
   mode the archive recorded.
4. **`--print-keys <tool>…`.** It prints `<tool> <version variable> <checksum key>` for this
   platform without downloading anything. `check-foundation` uses it to prove that every
   `TOOLS_SERVER` tool has exactly the keys the installer will look up.

**Alternative:** this change's own installer. It would duplicate bootstrap's checksum, receipt
and link logic and split the pins.

### D8. The generated-secret helper is create-only and stdin-only, in bash

`scripts/lib/kube.sh` provides three functions. They use bash, coreutils and the pinned kubectl
only.

- `ensure_namespace <ns>`: if the namespace is missing, create it with the label
  `app.kubernetes.io/managed-by=oss-platform` (a manifest piped into `kubectl create -f -`),
  then wait until it is Active. An existing namespace is not relabelled.
- `ensure_secret <ns> <name> <key>=<literal>|<key>=@random ...`:
  - It validates the namespace and name (DNS-1123), the keys (`[-._a-zA-Z0-9]+`) and the
    literals (`[A-Za-z0-9._@-]+`, for non-secret values such as user names). A rejected value is
    never echoed.
  - It calls `ensure_namespace`. If `kubectl get secret` finds the Secret, it reports `kept` and
    returns 0.
  - It generates each `@random` value: read 512 bytes from `/dev/urandom` with `head -c`, keep
    `[A-Za-z0-9_-]` with `LC_ALL=C tr -dc`, take the first 32 characters with a bash substring,
    and retry until upper case, lower case, a digit and `-` or `_` are all present. Reading a
    fixed amount first avoids a SIGPIPE under `pipefail`.
  - It writes the Secret manifest, with `stringData` and the managed-by label, using the
    `printf` builtin in a pipeline into `kubectl create -f -`. A builtin starts no process, so no
    value reaches any argv, and no here-document temporary file is written. Every value comes
    from a character class that needs no YAML escaping inside double quotes. Nothing is applied
    and nothing is overwritten. An `AlreadyExists` error from a race is reported as `kept`.
  - Its output is `created <ns>/<name>` or `kept <ns>/<name>`, never a value.
- `secret_value <ns> <name> <key>`: print one decoded value to stdout, for piping into another
  command. It never echoes the value anywhere else.

The 32-character `[A-Za-z0-9_-]` alphabet meets common complexity rules, including OpenSearch's
symbol requirement, without any shell-quoting risk.

**Alternatives:**

- `kubectl create secret --from-literal`: values in argv.
- `apply`: it overwrites.
- A `python3 -c` program: an unpinned interpreter that the rest of the layer does not need.
- ExternalSecrets/OpenBao: that is OpenChoreo's concern, and its seeds can be filled from these
  Secrets by `add-openchoreo-core`.

### D9. Tunnels: one ssh session with one `-L` per UI and no remote command

`scripts/foundation/open-tunnels.sh` builds the command
`ssh -N -T -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o ControlMaster=no -o ControlPath=none -L 127.0.0.1:P:127.0.0.1:P … "$OSS_PLATFORM_SERVER"`.

- `ControlMaster=no` and `ControlPath=none` stop a user's multiplexing set-up from keeping the
  forwards alive in a master connection after Ctrl+C.
- Before ssh starts, the script checks each workstation port:
  - it must not be in `OSS_WORKSTATION_RESERVED_PORTS`, which defaults to the reserved list and
    is documented in `.env.example`;
  - it must be free, tested with a bash `/dev/tcp` connect.

  The first failure aborts before any forward opens.
- The script refuses to run where the platform lives: when bootstrap's `run_here` holds (the
  server itself, a delegated run, CI, or `OSS_PLATFORM_SERVER` empty or `local`), or when an
  `oss-platform` k3d container runs on this machine.
- `--check NAME...` starts the session in the background and waits until each local port accepts
  connections (at most 15 s). It then fetches each row's `check` URL from the registry with curl
  and reports one line per row:
  - `PASS` for an HTTP 2xx or 3xx status;
  - `FAIL` for any other HTTP status;
  - `not installed` when the connection closes without an HTTP response, which is what happens
    when nothing listens behind the server port yet;
  - `not checked` for a row whose `check` column is `-`.

  It exits non-zero on any `FAIL`. `--strict` also turns `not installed` into `FAIL`;
  `verify-tunnels` uses it. On the workstation, curl resolving `*.localhost` to loopback is
  exactly right, because the forwards listen there.
- `--print` prints the ssh command without running it, for tests.

Later layers add `open-<ui>` recipes as one-line calls, for example
`open-portal: just open-tunnels openchoreo observer apps`, `open-grafana: just open-tunnels
grafana` and `open-rollouts: just open-tunnels rollouts`. `check-foundation` fails if any file
other than `scripts/foundation/open-tunnels.sh` runs ssh with `-L`.

**Alternatives:**

- One ssh process per UI: more processes to clean up.
- Remote `kubectl port-forward` loops: rejected in D2.
- `autossh`: another tool, and a dropped link is visible and easy to rerun.

### D10. Probe workload for live checks

`platform/foundation/probe.yaml` contains:

- the Namespace `oss-platform-probe`;
- a Deployment `probe` running `PROBE_IMAGE`
  (`ghcr.io/stefanprodan/podinfo:6.17.0@sha256:fa2f27c1a8561097e5144bfc0853eba6054d743b68b03de4cad4675616ddefb0`,
  Apache-2.0, served from GHCR, Alpine-based with busybox `wget` and `getent`) and args
  `./podinfo --port=9898`;
- a NodePort Service `probe` on port 9898 with `nodePort: 30000`, the registry's `probe` row.

The pod runs as UID/GID 65534 with `runAsNonRoot`, `allowPrivilegeEscalation: false`,
`readOnlyRootFilesystem: true`, all capabilities dropped and seccomp `RuntimeDefault`. It mounts
an `emptyDir` at `/data`, has readiness `/readyz` and liveness `/healthz`, and requests
10m/32Mi with limits 100m/64Mi.

The manifest holds the token `@@PROBE_IMAGE@@`, which `deploy-probe` replaces from
`versions.env`. `check-foundation` proves the token is present and no image literal exists. The
probe serves four purposes: it proves the anonymous GHCR pull, the host path, the hairpin and the
tunnel.

### D11. Shared shell library

Each file is short, passes ShellCheck and has a test file.

- `scripts/lib/common.sh` (bootstrap's) already has `warn`, `require_cmd` and
  `load_versions [KEY…]`; this change uses it unchanged.
- `scripts/lib/kube.sh`, sourced only by scripts that talk to the cluster:
  - the constants `CLUSTER_NAME=oss-platform`, `KUBE_CONTEXT=k3d-oss-platform`,
    `SERVER_NODE=k3d-oss-platform-server-0` and `OSS_STATE_DIR`, plus the forced `KUBECONFIG`
    and `HELM_KUBECONTEXT` exports (D5);
  - `require_cluster`: the kubeconfig exists, the context is right, `kubectl get --raw /readyz`
    returns `ok`, and the node name is `k3d-oss-platform-server-0`. Otherwise it fails with
    "run `just create-cluster`".
  - the namespace and secret helpers from D8;
  - `wait_for_deployments <ns> <name...>`, which first polls until the objects exist and then
    runs `kubectl wait`.
- `scripts/lib/tools.sh`: `pinned_tool_check <tool>`, which `verify-host` (three tools) and
  `verify-foundation` (six tools) share: the tool resolves into the store at its pinned version
  and its version command reports that version, otherwise it names both versions and
  "run `just setup-server`". It was added during implementation, so both checks match the
  version output from Spike S4 in one place.
- `scripts/lib/ports.sh`: the registry parser. It reads `ports.tsv` (skipping `#` lines), checks
  that every row has nine fields, and offers `ports_rows [kind…]`, `ports_field <name> <column>`
  and `ports_default_names`.
- `scripts/lib/report.sh` (bootstrap's `check`, `warn_check` and `report_exit`) gains two things
  that every later `verify-<layer>` relies on, so they exist before the first layer needs them:
  - `skip_check <name> <reason>`, which records SKIP and never fails the run;
  - verification rows: when `VERIFY_ROWS` names a file, `check`, `warn_check` and `skip_check`
    also append one JSON line
    `{"v":1,"check":"<name>","status":"pass|fail|warn|skip","seconds":<n>,"detail":"…"}`.
    With the variable unset nothing is written and the printed output is unchanged. Layers that
    report from Python (runtime security, team tenancy) write the same rows themselves.
    `add-capstone-demo`'s aggregate `just verify` reads them (and may add `manual`).
  - the rows belong to the script that was asked for them: a script that runs another script
    reporting through `report.sh` clears the variable for that call (`VERIFY_ROWS=''`), so
    nested checks never appear as rows (`verify-tunnels` runs `open-tunnels`,
    `destroy-foundation` runs `delete-cluster`, `create-cluster` and `setup-server` run
    `verify-host`);
  - `VERIFY_ROWS` does not travel with delegation (`on-server.sh` sends only the recipe and its
    arguments), so a `server` recipe writes rows only when it runs on the server, to a path
    there; `on-server.sh` warns when the variable is set on the workstation.
    `add-capstone-demo` collects server rows through its own server-side hop (its D3).

### D12. Recipes and groups

This change adds two groups and declares them in `AGENTS.md` and the README next to bootstrap's:

- `workstation`: runs on the workstation only; its scripts refuse to run where the platform
  lives (D9).
- `info`: recipes that print repository facts; they run anywhere. They are read-only, apart from
  `show-ports --update-docs`, which regenerates the generated block in `docs/access.md` (the fix
  that the `access-docs` check names), so the table and its regeneration stay in one recipe.

| Recipe | Group | Body | Script |
|---|---|---|---|
| `verify-host` | server | delegation one-liner | `scripts/foundation/verify-host.sh` |
| `create-cluster` | server | delegation one-liner | `scripts/foundation/create-cluster.sh` |
| `delete-cluster` | server | delegation one-liner | `scripts/foundation/delete-cluster.sh` |
| `destroy-foundation` | server | delegation one-liner | `scripts/foundation/destroy-foundation.sh [--tools]` |
| `verify-foundation` | server | delegation one-liner | `scripts/foundation/verify-foundation.sh` |
| `deploy-probe` | server | delegation one-liner | `scripts/foundation/deploy-probe.sh` |
| `delete-probe` | server | delegation one-liner | `scripts/foundation/delete-probe.sh` |
| `run-kubectl` | server | delegation one-liner | `scripts/foundation/run-kubectl.sh`: sources the libraries, calls `require_cluster`, then `exec kubectl "$@"` |
| `show-ports` | info | `scripts/foundation/show-ports.sh "$@"` | table, `--markdown`, or `--update-docs` to rewrite the block in `docs/access.md` |
| `open-tunnels` | workstation | `scripts/foundation/open-tunnels.sh "$@"` | D9 |
| `verify-tunnels` | workstation | `scripts/foundation/verify-tunnels.sh` | `on-server.sh deploy-probe`, `open-tunnels.sh --check --strict probe`, `on-server.sh delete-probe`, all under a trap |
| `check-foundation` | check | `scripts/foundation/check-foundation.sh` | D14; added to `check`'s dependencies |

Every `server` recipe has `[positional-arguments]` and exactly the body
`@scripts/on-server.sh {{ recipe_name() }} "$@"`, so bootstrap's `check-justfile.sh` accepts it
and `on-server.sh` finds `scripts/foundation/<recipe>.sh`. The recipes with arguments (`show-ports`,
`open-tunnels`) also have `[positional-arguments]`. The aggregate `verify` recipe (from
`add-capstone-demo`) calls `verify-foundation` first.

### D13. Create, delete and destroy flows

**`create-cluster`:**

1. Run `load_versions` with the foundation keys, then `scripts/foundation/verify-host.sh`.
2. If the cluster exists, compare the node image by digest (D1). On a mismatch, fail with both
   values and "run `just delete-cluster`". If the cluster is stopped, run
   `k3d cluster start oss-platform`. If no cluster exists, first run the leftover sweep from
   `delete-cluster` step 2, so k3d never adopts a stale network as external, then run
   `k3d cluster create --config platform/foundation/k3d-config.yaml` with `K3S_IMAGE` exported.
3. Write the kubeconfig as in D5.
4. Write the machine ID: `docker exec k3d-oss-platform-server-0 sh -c '[ -s /etc/machine-id ] || cat /proc/sys/kernel/random/uuid | tr -d - > /etc/machine-id'`.
5. Wait: run `kubectl wait --for=condition=Ready node --all --timeout=180s`. Then check that
   the `NodeHosts` key of `kube-system/coredns` lists `host.k3d.internal`,
   `k3d-oss-platform-serverlb` and `k3d-oss-platform-server-0` (D4). If any is missing, which
   happens after the node restarted outside k3d, run `k3d cluster stop oss-platform` and
   `k3d cluster start oss-platform` once so k3d re-injects the entries, wait for the node again,
   and fail naming the entries that are still missing. A healthy
   cluster only reads the ConfigMap. Then run
   `wait_for_deployments kube-system coredns local-path-provisioner metrics-server`, then poll
   `kubectl get --raw /apis/metrics.k8s.io/v1beta1/nodes` until it lists the node (at most
   120 s), so `kubectl top node` works as soon as the recipe returns.
6. Hairpin: if `kubectl diff -f platform/foundation/coredns-custom.yaml` reports a difference,
   apply it (field manager `oss-platform`), run `rollout restart deployment/coredns` and wait for
   the rollout status. A re-run with no change restarts nothing.
7. Print the context, the API URL, `just show-ports` and the next steps.

**`delete-cluster`:**

1. Run `k3d cluster delete oss-platform` if any container carries `k3d.cluster=oss-platform`.
   `KUBECONFIG` points at the dedicated kubeconfig (D5), so k3d's kubeconfig clean-up never
   reaches `~/.kube/config`.
2. Sweep leftovers, touching nothing else:
   - containers labelled `k3d.cluster=oss-platform` (`docker rm -f`);
   - the network named exactly `k3d-oss-platform` that carries `app=k3d`
     (`docker network ls --filter name=^k3d-oss-platform$ --filter label=app=k3d`), removed
     only when `docker network inspect` shows no attached containers, and otherwise reported as
     FAIL naming them;
   - volumes labelled `k3d.cluster=oss-platform`.
3. Remove the kubeconfig.
4. Prove that no labelled container or volume, no network of that name, no listener on any
   registry server port and no kubeconfig remains.

**`destroy-foundation [--tools]`:**

1. Run `delete-cluster`.
2. Images: `K3S_IMAGE`, `K3D_PROXY_IMAGE` and `K3D_TOOLS_IMAGE` (D1). Resolve each with
   `docker image inspect`. "No such
   image" counts as PASS. An image that any container, running or stopped, still uses is
   reported as kept with the container names. Otherwise remove every reference of the pinned
   repository that `docker image inspect` lists in `RepoTags` and `RepoDigests`
   (`docker rmi <repo:tag>` and `<repo@digest>`). Spike S5 showed that the k3s image, pulled
   by digest, has no tag, and that `<repo@digest>` removes it on the containerd image store.
3. Remove the foundation's files from `OSS_STATE_DIR` (the kubeconfig and anything else but
   `server.lock`), then the directory itself if it is empty. `server.lock` belongs to
   bootstrap's server lock (capability `repository-workflow`), which the running recipe holds;
   deleting it would let a second sync start while the destroy runs, so it stays.
4. Without `--tools`, list the six foundation tools as kept, with "rerun with `--tools` to
   remove them". With `--tools`, remove each tool's store directory
   `$OSS_PLATFORM_HOME/tools/<tool>/` and its links in the checkout's `.tools/bin` (where
   bootstrap's installer links them) and in `~/.local/bin`. A link is removed only when it is a
   symlink into `$OSS_PLATFORM_HOME`, so a regular file in `~/.local/bin` is kept and reported.
   just is bootstrap's and is never removed. `just setup-server` reinstalls the tools.
5. Print PASS/FAIL for each item.

### D14. Checks

**`verify-host`.** WARN lines do not fail the run.

| Check | Rule |
|---|---|
| docker | `docker info` works, server version ≥ 28: before Engine 28.0, hosts on the same network segment can reach ports published on `127.0.0.1`, which would break D2 |
| tools | k3d, kubectl and helm resolve from the pinned tool directory and report `K3D_VERSION`, `KUBECTL_VERSION` and `HELM_VERSION`; otherwise FAIL with "run `just setup-server`" |
| inotify | `max_user_instances` ≥ 512, `max_user_watches` ≥ 524288 |
| ports | each registry server port is free (`ss -ltnH`) or published by an `oss-platform` container; otherwise FAIL naming the Docker container that publishes it (`docker ps`) or the process, when visible |
| disk | FAIL below 20 GiB free on the Docker root, WARN below 50 GiB |
| memory | WARN below 16 GiB |
| btf | WARN if `/sys/kernel/btf/vmlinux` is missing (needed by `add-runtime-security`) |

`setup-server.sh` prints the same table at the end of its readiness report. A failing row is
shown with "run `just verify-host`" but does not change `setup-server`'s exit status.

**`verify-foundation`.** The probe is deleted and deployed afresh at the start, so a probe
Secret or a terminating namespace left by an earlier run's failed clean-up cannot skew the
checks, and it is deleted again by an `EXIT`/`INT` trap.

| Check | How |
|---|---|
| tools | all six foundation tools resolve from the pinned tool directory and report the pinned versions |
| cluster-shape | 1 server, 0 agents and 1 load balancer container carry `k3d.cluster=oss-platform`; the network `k3d-oss-platform` exists |
| node-version | the kubelet version equals the `K3S_IMAGE` tag with `-k3s1` changed to `+k3s1` |
| node-image | the server container's image matches the `K3S_IMAGE` digest, and the load balancer's the `K3D_PROXY_IMAGE` digest (D1) |
| kubeconfig | mode 0600, context `k3d-oss-platform`, server `https://127.0.0.1:6550`, `~/.kube/config` has no `oss-platform` entry |
| loopback-ports | every `HostIp` from `docker inspect` is `127.0.0.1`; the set of host ports equals the registry; no non-loopback listener on a registry port |
| traefik-absent | no Traefik HelmChart, Deployment, Service or IngressClass |
| addons | coredns, local-path-provisioner and metrics-server are Available; `local-path` is the default StorageClass; the metrics API lists the node |
| machine-id | 32 hex characters in the node |
| no-registry | no container with `k3d.role=registry`; no mirror in `/etc/rancher/k3s/registries.yaml` |
| ghcr-pull | the probe pod is Ready with no `imagePullSecrets` |
| host-path | `curl http://127.0.0.1:30000/healthz` returns 200 on the server |
| non-loopback-refused | the same URL on the first global IPv4 address of the server fails |
| hairpin-dns | `kubectl exec deploy/probe -- getent hosts probe.openchoreo.localhost` (and `probe.openchoreoapis.localhost`) returns the IP of `k3d-oss-platform-server-0` on the `k3d-oss-platform` network |
| hairpin | `kubectl exec deploy/probe -- wget -q -O- -T 5 http://probe.openchoreo.localhost:30000/healthz` and the same for `probe.openchoreoapis.localhost` succeed |
| docker-gateway-closed | `wget -q -O- -T 5 http://host.k3d.internal:30000/healthz` from the pod fails |
| secret-helper | `ensure_secret oss-platform-probe probe-secret password=@random` twice: created once, then kept with the same `resourceVersion` |

**`check-foundation`** (offline, part of `just check`, one PASS/FAIL line per check, exit 1 on
any FAIL). It reads only files in the repository and the output of
`install-tools.sh --print-keys`.

| Check | Rule |
|---|---|
| pins | every foundation key in C0 is present; the foundation's `_VERSION` values are bare `N.N.N`; image pins end in `@sha256:` and 64 hex characters; the tags of `K3D_PROXY_IMAGE` and `K3D_TOOLS_IMAGE` equal `K3D_VERSION`; every SHA-256 is 64 lower-case hex characters; no key ends in `_LINUX_X86_64` |
| installer-keys | for every `TOOLS_SERVER` tool, the version variable and checksum key printed by `--print-keys` exist in `versions.env`; kubectl-argo-rollouts, gator and occ name `ARGO_ROLLOUTS_VERSION`, `GATEKEEPER_VERSION` and `OPENCHOREO_VERSION`; no `OCC_VERSION`, `GATOR_VERSION` or `KUBECTL_ARGO_ROLLOUTS_VERSION` key exists |
| kubectl-skew | `KUBECTL_VERSION` has the same minor as the `K3S_IMAGE` tag |
| registry | nine fields per row; unique names and server ports; unique workstation ports, ignoring `-`; no reserved workstation port (`OSS_WORKSTATION_RESERVED_PORTS` overrides the list); NodePorts within 30000-30085; no column uses 8080 |
| gateway-rows | `openchoreo`, `apps` and `observer` use one number for server, node and workstation ports; `openchoreo` is 8180 |
| hairpin-rows | every row whose URL host is under `openchoreo.localhost` or `openchoreoapis.localhost` has server port = node port, and workstation port equal to both or `-` |
| owners | every row's owner is `add-platform-foundation` or a change in `openspec/changes/<owner>` or `openspec/changes/archive/*-<owner>` |
| k3d-config | every `ports` entry starts with `127.0.0.1:` and the set equals the registry's `loadbalancer` and `nodeport` rows; kubeAPI equals the `kube-api` row; `--disable=traefik` is present; no `registries` key; the image is `${K3S_IMAGE}` and no other `$` appears; `updateDefaultKubeconfig` and `switchCurrentContext` are false |
| coredns | the rewrite target is `k3d-oss-platform-server-0` and both domains are covered |
| probe | the image token is present, no image literal appears, and the NodePort equals the `probe` row |
| node-ports | every `nodePort` value in tracked YAML under `platform/` is the node port of a `nodeport` registry row |
| tunnels-only | no tracked file in `justfile`, `just/` or `scripts/` other than `scripts/foundation/open-tunnels.sh` has, on a non-comment line, `ssh` with `-L`, a `-L` flag whose value is a forward spec (wherever the arguments are built: an array, a continued line), or a `LocalForward`, `RemoteForward` or `DynamicForward` option |
| no-8080-urls | no tracked file outside `openspec/` and `docs/adr/` contains `localhost:8080` |
| access-docs | the block between `<!-- ports:start -->` and `<!-- ports:end -->` in `docs/access.md` equals `scripts/foundation/show-ports.sh --markdown`; on drift it prints `just show-ports --update-docs` |

### D15. Files

```
platform/foundation/
  k3d-config.yaml        k3d Simple config (below)
  coredns-custom.yaml    hairpin ConfigMap (below)
  ports.tsv              port registry (below)
  probe.yaml             probe Namespace, Deployment, Service (D10)
scripts/
  lib/kube.sh            cluster constants and exports, guard, namespace and secret helpers
  lib/ports.sh           registry parser
  lib/tools.sh           pinned tool check shared by verify-host and verify-foundation
  lib/report.sh          bootstrap's; gains skip_check and VERIFY_ROWS rows (D11)
  foundation/            one entry script per recipe (bootstrap's scripts/<capability>/):
    verify-host.sh  create-cluster.sh  delete-cluster.sh  destroy-foundation.sh
    verify-foundation.sh  deploy-probe.sh  delete-probe.sh  run-kubectl.sh
    show-ports.sh  open-tunnels.sh  verify-tunnels.sh  check-foundation.sh
  install-tools.sh       bootstrap's; gains D7's four features and six rows
  setup-server.sh        bootstrap's; its report gains the verify-host table
just/foundation.just     this change's recipes (D12), imported by the root justfile
tests/
  helpers.bash           bootstrap's; gains fake docker, k3d, kubectl, helm, ss and sysctl
  foundation/<script>.bats  one per script in scripts/foundation/
  lib/kube.bats  lib/ports.bats  lib/tools.bats  (new)  lib/report.bats  (bootstrap's; gains skip and row cases)
  install-tools.bats     bootstrap's; gains the D7 cases
  fixtures/foundation/   broken registries, k3d configs, versions files, manifests and docs
docs/access.md           ports table (generated block), tunnels, kubeconfig, run-kubectl
docs/platform-foundation.md  operator guide, spike results, hairpin clients, troubleshooting, reboot
docs/adr/NNN-bind-platform-ports-to-loopback.md
docs/adr/NNN-pull-images-from-public-registries.md   (NNN = the next free numbers after 003)
.env.example             gains a commented OSS_WORKSTATION_RESERVED_PORTS
AGENTS.md, README.md     gain the workstation and info groups
```

**`platform/foundation/k3d-config.yaml`:**

```yaml
# k3d cluster for oss-platform. Every host port binds 127.0.0.1 only and must match ports.tsv.
# k3d expands ${K3S_IMAGE} from versions.env (create-cluster exports it); no other $ is allowed.
apiVersion: k3d.io/v1alpha5
kind: Simple
metadata:
  name: oss-platform
servers: 1
agents: 0
image: ${K3S_IMAGE}
kubeAPI:
  host: "127.0.0.1"
  hostIP: "127.0.0.1"
  hostPort: "6550"
ports:
  - port: 127.0.0.1:8180:8180     # openchoreo
    nodeFilters: [loadbalancer]
  - port: 127.0.0.1:8443:8443     # openchoreo-tls (reserved)
    nodeFilters: [loadbalancer]
  - port: 127.0.0.1:19080:19080   # apps
    nodeFilters: [loadbalancer]
  - port: 127.0.0.1:19443:19443   # apps-tls (reserved)
    nodeFilters: [loadbalancer]
  - port: 127.0.0.1:11080:11080   # observer
    nodeFilters: [loadbalancer]
  - port: 127.0.0.1:11085:11085   # observer-tls (reserved)
    nodeFilters: [loadbalancer]
  - port: 127.0.0.1:3000:30030    # grafana
    nodeFilters: [loadbalancer]
  - port: 127.0.0.1:3100:30031    # rollouts
    nodeFilters: [loadbalancer]
  - port: 127.0.0.1:30000:30000   # probe
    nodeFilters: [loadbalancer]
options:
  k3d:
    wait: true
    timeout: "180s"
  k3s:
    extraArgs:
      - arg: "--disable=traefik"
        nodeFilters: ["server:*"]
      - arg: "--kubelet-arg=eviction-hard=imagefs.available<1%,nodefs.available<1%"
        nodeFilters: ["server:*"]
      - arg: "--kubelet-arg=eviction-minimum-reclaim=imagefs.available=1%,nodefs.available=1%"
        nodeFilters: ["server:*"]
  kubeconfig:
    updateDefaultKubeconfig: false
    switchCurrentContext: false
```

Left out on purpose: upstream's `--tls-san=host.k3d.internal` and the `occ remote` port 30443
(multi-cluster and remote development, which we do not use); the registry port 10082 and the
`registries:` block (D6); the Argo Workflows port 10081 and the OpenSearch ports 11081 and 11082
(`add-openchoreo-core` installs neither the workflow plane nor those endpoints).

**`platform/foundation/coredns-custom.yaml`:**

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: coredns-custom
  namespace: kube-system
  labels:
    app.kubernetes.io/part-of: oss-platform
    app.kubernetes.io/managed-by: oss-platform
data:
  oss-platform.override: |
    rewrite stop {
      name regex (.+\.)?openchoreo\.localhost k3d-oss-platform-server-0
      answer auto
    }
    rewrite stop {
      name regex (.+\.)?openchoreoapis\.localhost k3d-oss-platform-server-0
      answer auto
    }
```

**`platform/foundation/ports.tsv`** is tab-separated. Lines starting with `#` are comments. The
`kind` column is `kube-api`, `loadbalancer` or `nodeport`. In the `workstation` column, `-` means
"not tunnelled"; in the `check` column, `-` means "not checked". The owning change fills in a
row's `check` URL when it installs the UI.

| name | server | node | kind | workstation | default | owner | url | check |
|---|---|---|---|---|---|---|---|---|
| kube-api | 6550 | 6443 | kube-api | - | no | add-platform-foundation | https://127.0.0.1:6550 | - |
| openchoreo | 8180 | 8180 | loadbalancer | 8180 | yes | add-openchoreo-core | http://openchoreo.localhost:8180 | - |
| openchoreo-tls | 8443 | 8443 | loadbalancer | - | no | add-openchoreo-core | https://openchoreo.localhost:8443 | - |
| apps | 19080 | 19080 | loadbalancer | 19080 | yes | add-openchoreo-core | http://*.openchoreoapis.localhost:19080 | - |
| apps-tls | 19443 | 19443 | loadbalancer | - | no | add-openchoreo-core | https://*.openchoreoapis.localhost:19443 | - |
| observer | 11080 | 11080 | loadbalancer | 11080 | yes | add-openchoreo-core | http://observer.openchoreo.localhost:11080 | - |
| observer-tls | 11085 | 11085 | loadbalancer | - | no | add-openchoreo-core | https://observer.openchoreo.localhost:11085 | - |
| grafana | 3000 | 30030 | nodeport | 3000 | yes | add-observability | http://localhost:3000 | http://localhost:3000/api/health |
| rollouts | 3100 | 30031 | nodeport | 3100 | yes | add-progressive-delivery | http://localhost:3100/rollouts | http://localhost:3100/rollouts/ |
| probe | 30000 | 30000 | nodeport | 30000 | no | add-platform-foundation | http://127.0.0.1:30000/healthz | http://127.0.0.1:30000/healthz |

The workstation ports of the NodePort UIs equal each application's own HTTP port (Grafana 3000,
Argo Rollouts dashboard 3100), so each application's default root URL stays correct. All ten
server ports were free on the server and the workstation on 2026-12-01.

**`versions.env` foundation block.** The key names are what bootstrap's installer looks up on
Linux x86-64. The values are binding.

```sh
# --- platform-foundation ---
# Versions are bare; URL templates and image tags add the leading v where upstream needs it.
K3D_VERSION=5.9.0
K3D_SHA256_LINUX_AMD64=06d8f25bc3a971c4eb29e0ff08429b180402db0f4dec838c9eac427e296800a0
# k3d's helper images (the load balancer and the tools node), tagged with K3D_VERSION.
K3D_PROXY_IMAGE=ghcr.io/k3d-io/k3d-proxy:5.9.0@sha256:7be40abfeb6ac9a81d0d4157a7cbf3aacc68a64a1780ca2efb160f1aea915177
K3D_TOOLS_IMAGE=ghcr.io/k3d-io/k3d-tools:5.9.0@sha256:c57abce697e66feeb826922718738fe186b47779312d49d4e51e6fb9b8a6f34d
# kubectl matches the Kubernetes version of K3S_IMAGE.
KUBECTL_VERSION=1.36.6
KUBECTL_SHA256_LINUX_AMD64=29818b6729dc9262b692307470d0558d027725e738be5dd47c760261868a2634
HELM_VERSION=4.3.2
HELM_SHA256_LINUX_AMD64=d1c0278d46beab79582d7e50f5b3dc206944ba8e577cde618513fd07daa53983
K3S_IMAGE=docker.io/rancher/k3s:v1.36.6-k3s1@sha256:88d3fac10eb4a429d3c5275f4868fe4b13620f6bbca5bdb5dca0627ac76ae2a0
PROBE_IMAGE=ghcr.io/stefanprodan/podinfo:6.17.0@sha256:fa2f27c1a8561097e5144bfc0853eba6054d743b68b03de4cad4675616ddefb0
# Shared with the layer that installs the matching controller or charts.
ARGO_ROLLOUTS_VERSION=1.10.2
KUBECTL_ARGO_ROLLOUTS_VERSION_KEY=ARGO_ROLLOUTS_VERSION
KUBECTL_ARGO_ROLLOUTS_SHA256_LINUX_AMD64=355d62379d787a778f92903ce0b2fc1c1f4999d790d829370b6f1854a55f1cf9
GATEKEEPER_VERSION=3.23.1
GATOR_VERSION_KEY=GATEKEEPER_VERSION
GATOR_SHA256_LINUX_AMD64=c268d7b809c9fe59a110ab0bf7c296ab00b0b6c894c209cd15e94194590291bb
OPENCHOREO_VERSION=1.3.3
OCC_VERSION_KEY=OPENCHOREO_VERSION
OCC_SHA256_LINUX_AMD64=afff5b7be9fe50b3026e913f3b7f291725e4258e9c975b35bef8c03c84b7ac15
```

bootstrap's `TOOLS_SERVER` line becomes `TOOLS_SERVER="just k3d kubectl helm kubectl-argo-rollouts
gator occ"`. Comments sit on their own lines, because dotenv parsers differ on inline comments.

## Contracts with later changes

**C0. Pin contract.** These keys are defined once, here. Later changes reuse them and MUST NOT
add a second key for the same tool or a key with another platform suffix.

| Key | Value format | Used by |
|---|---|---|
| `K3D_VERSION`, `K3D_SHA256_LINUX_AMD64` | `5.9.0`, 64 hex | this change |
| `K3D_PROXY_IMAGE`, `K3D_TOOLS_IMAGE` | `repo:<K3D_VERSION>@sha256:<64 hex>` | this change (k3d's load balancer and tools node) |
| `KUBECTL_VERSION`, `KUBECTL_SHA256_LINUX_AMD64` | `1.36.6`, 64 hex | every layer |
| `HELM_VERSION`, `HELM_SHA256_LINUX_AMD64` | `4.3.2`, 64 hex | every layer that installs charts; a change that needs helm in another group adds `helm` to that group only |
| `ARGO_ROLLOUTS_VERSION`, `KUBECTL_ARGO_ROLLOUTS_SHA256_LINUX_AMD64` | `1.10.2`, 64 hex | `add-progressive-delivery` (image tags `v${ARGO_ROLLOUTS_VERSION}`) |
| `GATEKEEPER_VERSION`, `GATOR_SHA256_LINUX_AMD64` | `3.23.1`, 64 hex | `add-policy-guardrails` (chart and image tags add `v` where needed) |
| `OPENCHOREO_VERSION`, `OCC_SHA256_LINUX_AMD64` | `1.3.3`, 64 hex | `add-openchoreo-core`, `add-team-tenancy`, `add-osp-cli` |
| `K3S_IMAGE`, `PROBE_IMAGE` | `repo:tag@sha256:<64 hex>` | this change; `PROBE_IMAGE` also for later smoke tests |

New checksum keys follow bootstrap's platform suffix, so on this server and in CI they end in
`_SHA256_LINUX_AMD64`, never `_LINUX_X86_64`. `check-foundation` rejects `_LINUX_X86_64`.

- **C1. Every change that configures an OpenChoreo URL** (`add-openchoreo-core`,
  `add-team-tenancy`, `add-osp-cli`, `add-capstone-demo`):
  - Use port 8180 for the console, API and ThunderID. `add-openchoreo-core` sets
    `gateway.httpPort: 8180` and changes every `:8080` URL to `:8180` in the control-plane values
    (`openchoreoApi.config.server.publicUrl`, `backstage.baseUrl`, `security.oidc.*`), the
    ThunderID values (`publicUrl`, `port`, the redirect URIs, the MCP resource identifiers) and
    the observability values (`openchoreoApiUrl`, `authServerBaseUrl`, CORS origins).
    `check-foundation` fails on `localhost:8080` outside `openspec/` and `docs/adr/`.
  - Do not apply upstream's `coredns-custom.yaml`, and do not install the workflow-plane
    registry or its mirror. The registry reserves no workflow-plane or OpenSearch ports.
  - Prefer `remoteAgentRouter.enabled=false` and `remoteConnect.enabled=false`.
  - The machine ID is already present.
  - Use `ensure_secret` for generated credentials, so no upstream default password survives.
  - In-cluster callers that hard-code `*.localhost` handling (curl, browsers, Go 1.28 or later)
    do not use the hairpin. They call in-cluster Service URLs, or get a `hostAliases` entry
    (D4). `add-openchoreo-core` re-checks this on every OpenChoreo upgrade.
  - Fill in the `check` URLs of the `openchoreo` and `observer` rows once they serve.
  - `add-openchoreo-core`'s `open-portal` is `just open-tunnels openchoreo observer apps`.
- **C2. `add-observability`:** Grafana only, on NodePort 30030 (the `grafana` row). The registry
  has no Prometheus or Alertmanager row; PromQL goes through the API server's service proxy. Do
  not install a second metrics-server, because k3s bundles one. `open-grafana` is
  `just open-tunnels grafana`.
- **C3. `add-progressive-delivery`:** the dashboard Service uses NodePort **30031** (the
  `rollouts` row), not 31100, with base path `/rollouts`. `open-rollouts` is
  `just open-tunnels rollouts`. The change does not add a k3d port line, run
  `k3d cluster edit --port-add`, or open its own `ssh -L`; the foundation already publishes
  `127.0.0.1:3100`. `ARGO_ROLLOUTS_VERSION` drives both the controller and the CLI.
- **C4. `add-policy-guardrails`:** `GATEKEEPER_VERSION` drives both Gatekeeper and gator. Exclude
  `kube-system`, where the servicelb pods need `NET_ADMIN`, and `oss-platform-probe` from the
  constraints, or show that the probe passes them. It is non-root, with resources set and no
  privilege.
- **C5. `add-runtime-security`:** no Falcosidekick UI, so no row is reserved. A later change that
  adds a UI adds its own row under C6.
- **C6. All layers:**
  - Scripts source `scripts/lib/common.sh` and, when they talk to the cluster,
    `scripts/lib/kube.sh`, and call `require_cluster` before they change anything. The PASS/FAIL
    output of `verify-<layer>` comes from `report.sh`, including its `VERIFY_ROWS` rows (D11);
    a layer that reports from Python writes the same rows.
  - Server recipes follow bootstrap's delegation shape, with their script at
    `scripts/<recipe>.sh` or `scripts/<capability>/<recipe>.sh`.
  - The foundation's entry scripts live in `scripts/foundation/`, and later layers call them by
    those paths: `scripts/foundation/create-cluster.sh` (a bring-up recipe runs it first),
    `scripts/foundation/open-tunnels.sh` (the only script that opens an ssh forward; an
    `open-<ui>` recipe calls `just open-tunnels <name>`), `scripts/foundation/deploy-probe.sh`
    and `scripts/foundation/delete-probe.sh` (smoke tests that need a workload), and
    `scripts/foundation/verify-foundation.sh` (the first layer of the aggregate verify).
  - A script that runs another script reporting through `report.sh` clears `VERIFY_ROWS` for
    that call, and a `server` recipe writes rows only when it runs on the server (D11).
  - The registry is binding. A reserved row is never renumbered or re-mapped by another change,
    and no change other than this one runs `ssh -L`. Every `nodePort` under `platform/` equals
    its registry row.
  - A new host port means a new registry row with its NodePort in 30000-30085, plus a k3d config
    line, and the cluster is recreated (or `k3d node edit k3d-oss-platform-serverlb --port-add`
    is used and documented).
  - Only symmetric rows are hairpin targets (D4).
- **C7. `add-osp-cli`:** install the workstation `occ` through bootstrap's installer in a
  workstation tool group, reusing `OPENCHOREO_VERSION` and `OCC_SHA256_LINUX_AMD64`. Do not add
  `OCC_VERSION` or any `_LINUX_X86_64` key. Default the API URL to
  `http://api.openchoreo.localhost:8180` and the portal URL to `http://openchoreo.localhost:8180`.
  arm64 workstations need a per-platform URL, which bootstrap's installer does not support yet,
  so they are out of scope here.

## Risks / Trade-offs

- **[k3d 5.9.0 and Docker 29.9]** The docker client is v28.5.2. → API negotiation lands on 1.51,
  above the daemon's minimum of 1.40. Spike S1 proves it before any recipe is written. Fallback:
  export `DOCKER_API_VERSION=1.51` in `kube.sh`.
- **[`127.0.0.1:` port specs or the `tag@digest` image are not accepted by the config]** → Spike
  S1. Fallbacks: pass the same specs as `--port` flags built from the registry, and pull by
  digest plus tag the image (D1). We do not fall back to publishing on all interfaces; that would
  need a new decision by the owner.
- **[Node image identity on the containerd image store]** → D1 compares by digest with a
  `RepoDigests` fallback, and S1 records both fields, so the idempotent path cannot be broken by
  a string format.
- **[The hairpin target becomes stale after a Docker restart]** The server node's IP is static
  and survived a restart in Spike S2, but `NodeHosts` did not: k3s re-applies its CoreDNS
  manifest without it, and only the node's own line returns, about six minutes later. →
  `create-cluster` detects any missing k3d entry and restarts the cluster through k3d, which
  re-injects them (D4, D13). `verify-foundation` catches any regression. The fallbacks for the
  target itself are listed in D4.
- **[Clients that resolve `*.localhost` themselves]** curl and browsers do today, and Go 1.28
  will. → Live checks use `wget` and `getent`. In-cluster callers use Service URLs or
  `hostAliases` (D4, C1), and the OpenChoreo pin is re-checked on every upgrade.
- **[A leftover k3d network after an interrupted create]** → `create-cluster` sweeps before it
  creates, `delete-cluster` removes the network by exact name, and both prove it is gone.
- **[Moving the control plane to 8180 ripples through OpenChoreo's values and other changes]**
  → Contracts C1 and C7, and the repository-wide `no-8080-urls` check. A port that clashes later
  is a one-row change in the registry plus the same values.
- **[A Docker Hub rate limit during repeated rebuilds]** The measured limit is 100 anonymous
  pulls per hour. → Fallback pull-through cache (D6), through a new change. Most platform images
  come from GHCR, quay.io or registry.k8s.io.
- **[Common workstation ports such as 3000 are busy]** → `open-tunnels` fails fast and names the
  port. Names select a subset. Remapping a workstation port is a registry edit checked against
  the reserved list.
- **[An ssh multiplexing configuration keeps forwards alive]** → `ControlMaster=no` and
  `ControlPath=none`, covered by a test of the `--print` output.
- **[k3s 1.36.6 instead of the 1.36.1 that upstream tested]** → Same minor version. Fallback
  digest in D1, with `KUBECTL_VERSION` moved to match.
- **[A random NodePort collides with a reserved one]** → Every reserved NodePort is in the static
  band, which automatic allocation does not use while the dynamic band has room.
- **[Reserving ports for UIs that may never exist]** Bindings on loopback with no listener cost
  nothing. The registry keeps them owned and documented, and `open-tunnels --check` reports such
  rows as "not installed".
- **[Server reboot]** k3d containers use Docker's `unless-stopped` policy, so the cluster comes
  back by itself, but without CoreDNS's `NodeHosts` (Spike S2). `just create-cluster`
  (idempotent) starts a stopped cluster and repairs `NodeHosts`, and `just verify-foundation`
  confirms its health. This is documented in `docs/platform-foundation.md`.

## Migration Plan

1. Merge `bootstrap-repository`, then run `just setup-server` from the workstation once this
   change's installer rows exist (task 2.2).
2. Run the spikes (tasks group 1) on the server and record their results in
   `docs/platform-foundation.md`.
3. Run `just create-cluster`, `just verify-foundation` and `just verify-tunnels`.

The server has no earlier oss-platform cluster, so nothing needs migrating. Docker objects that
this change did not create are never touched.

**Rollback:** run `just destroy-foundation --tools` and revert the pull request. Nothing outside
the state directory, the Docker objects described in D13, the pulled images and the foundation's
tool store entries is changed.

## Open Questions

None. Whether `add-openchoreo-core` installs the workflow plane or the OpenSearch endpoints is
settled (it installs neither), so their ports are not reserved.
