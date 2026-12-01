# Platform foundation

The foundation is the layer every other part of oss-platform runs on: one single-node k3d
cluster on the server, its pinned tools, a dedicated kubeconfig, loopback-only host ports
listed in one registry, an in-cluster hairpin to the published gateways, and tunnels from the
workstation. The OpenSpec change `add-platform-foundation` describes it; ports and tunnels are
covered in [`access.md`](access.md).

## Host preflight

`just verify-host` checks the server before a cluster is created. From the workstation it runs
on the server through delegation, like every `server` recipe.

| Check | Passes when | Fix |
| --- | --- | --- |
| `docker` | `docker info` works and the server is version 28 or later (before 28.0, other hosts on the local network can reach ports published on `127.0.0.1`) | start Docker, or upgrade it |
| `tools` | k3d, kubectl and helm resolve from the pinned tool store and report their pins | `just setup-server` |
| `inotify` | `fs.inotify.max_user_instances` is at least 512 and `max_user_watches` at least 524288 | raise them with sysctl (needs root) |
| `ports` | every server port in the registry is free or published by the `oss-platform` cluster | stop the container or process the check names |
| `disk` | at least 20 GiB free on Docker's file system | free space |
| `disk-headroom` (warning) | at least 50 GiB free | free space before the later layers |
| `memory` (warning) | at least 16 GiB of memory | none needed for the foundation |
| `btf` (warning) | `/sys/kernel/btf/vmlinux` exists, which the runtime-security layer needs | a kernel built with BTF |

## Creating the cluster

`just create-cluster` creates the single-node k3d cluster `oss-platform` from
[`platform/foundation/k3d-config.yaml`](../platform/foundation/k3d-config.yaml), with the k3s
image pinned by digest in `versions.env`. k3d's own helper images, the load balancer
(`k3d-proxy`, which receives every published port) and the tools node (`k3d-tools`), are pinned
by digest there too (`K3D_PROXY_IMAGE` and `K3D_TOOLS_IMAGE`) and handed to k3d through
`K3D_IMAGE_LOADBALANCER` and `K3D_IMAGE_TOOLS`, so no image runs by a tag alone. It runs the
host checks first, and it is safe to run at any time:

- with no cluster, it removes any leftover `k3d-oss-platform` network (only when nothing is
  attached to it) so k3d never adopts it, then creates the cluster (about 80 seconds, image
  pulls included);
- with a stopped cluster, it starts it;
- with a cluster whose node runs another k3s image digest, it stops and tells you to delete the
  cluster first;
- with a healthy cluster, it only reads: no restart, no CoreDNS rollout.

Then it writes the dedicated kubeconfig `~/.local/state/oss-platform/kubeconfig` (mode 0600,
context `k3d-oss-platform`, server `https://127.0.0.1:6550`) and never touches
`~/.kube/config`; writes `/etc/machine-id` in the node for the log collectors of later layers;
waits for the node, CoreDNS, the local-path provisioner and metrics-server, and until
`kubectl top node` works; and applies the CoreDNS hairpin override when it has changed. It ends
by printing the API URL and the port table.

## Health check

`just verify-foundation` checks the whole layer on the live cluster and prints one PASS or FAIL
line per check. It first deletes any probe an earlier run left behind, then deploys a fresh one
(podinfo from GHCR behind NodePort 30000), and deletes it when it exits, also after a failure or
Ctrl+C.

For an aggregate report, `VERIFY_ROWS` naming a file makes a check script also append one JSON
row per check to it. The variable does not travel with delegation, because `scripts/on-server.sh`
sends only the recipe and its arguments, so `verify-foundation` writes rows only when it runs on
the server, to a path on the server (`VERIFY_ROWS=/tmp/rows.jsonl just verify-foundation` there).
From the workstation the same command writes no rows and prints a warning that says so.
`just verify-tunnels`, a workstation recipe, writes its rows on the workstation. Scripts that a
check script runs in turn never add rows of their own.

| Check | Passes when | Fix |
| --- | --- | --- |
| `tools` | k3d, kubectl, helm, kubectl-argo-rollouts, gator and occ resolve from the tool store at their pins | `just setup-server` |
| `cluster-shape` | one server, no agents, one load balancer, and the network `k3d-oss-platform` | `just create-cluster` |
| `node-version` | the node reports the Kubernetes version of `K3S_IMAGE` | `just delete-cluster`, then `just create-cluster` |
| `node-image` | the node runs the k3s image digest pinned in `K3S_IMAGE`, and the load balancer the k3d-proxy digest pinned in `K3D_PROXY_IMAGE` | `just delete-cluster`, then `just create-cluster` |
| `kubeconfig` | mode 0600, context `k3d-oss-platform`, server `https://127.0.0.1:6550`, and `~/.kube/config` does not mention the cluster | `just create-cluster` |
| `loopback-ports` | every published port binds `127.0.0.1`, the published ports are exactly the registry's, and nothing else listens on them | `just delete-cluster`, then `just create-cluster` |
| `traefik-absent` | no Traefik HelmChart, Deployment, Service or IngressClass | `just delete-cluster`, then `just create-cluster` |
| `addons` | CoreDNS, the local-path provisioner and metrics-server are Available, `local-path` is the default StorageClass, and the metrics API lists the node | `just create-cluster` |
| `machine-id` | `/etc/machine-id` in the node holds 32 hex characters | `just create-cluster` |
| `no-registry` | no registry container and no mirror in the node's `registries.yaml` ([ADR 005](adr/005-pull-images-from-public-registries.md)) | remove the registry |
| `ghcr-pull` | the probe pod is Ready from its GHCR image with no image pull secret | check the server can reach `ghcr.io` |
| `host-path` | `http://127.0.0.1:30000/healthz` answers 200 on the server | `just create-cluster` |
| `non-loopback-refused` | the same URL on the server's first global IPv4 address fails | `just delete-cluster`, then `just create-cluster` |
| `hairpin-dns` | `getent hosts` in the probe answers `probe.openchoreo.localhost` and `probe.openchoreoapis.localhost` with the server node's IP | `just create-cluster` (it restores CoreDNS's host entries and the override) |
| `hairpin` | busybox `wget` in the probe fetches `/healthz` through both names on port 30000 | `just create-cluster` |
| `docker-gateway-closed` | `host.k3d.internal` resolves in the probe, but nothing answers on it | `just create-cluster` when the name does not resolve (it restores CoreDNS's host entries); `just delete-cluster`, then `just create-cluster` when something answers |
| `secret-helper` | `ensure_secret` creates a random Secret once, then keeps it with the same `resourceVersion` | see `scripts/lib/kube.sh` |

## Clients that bypass the hairpin

The hairpin is a DNS answer: CoreDNS rewrites `*.openchoreo.localhost` and
`*.openchoreoapis.localhost` to the k3d server node, where the load balancer and the NodePorts
listen on the registry's symmetric ports. Only clients that ask DNS benefit. Some answer
`localhost` names themselves, as RFC 6761 allows, and inside a pod that means the pod's own
loopback:

- **curl** answers `localhost` and every `*.localhost` name with loopback and never asks DNS,
  so the live checks use busybox `wget` and `getent` in the probe instead.
- **Browsers** do the same, which is exactly right on the workstation, where the tunnels listen
  on loopback.
- **Go 1.28 and later** will answer `*.localhost` with loopback in the pure-Go resolver
  (upstream commit `b691ca7a35b6`, after go1.27.4), unless the hosts file has an entry.

An in-cluster component that calls a gateway by its public name and is one of these clients
uses the gateway's in-cluster Service URL instead, or gets a pod `hostAliases` entry for the
name with the server node's IP (read it with
`docker inspect -f '{{(index .NetworkSettings.Networks "k3d-oss-platform").IPAddress}}' k3d-oss-platform-server-0`
at install time, because a recreated cluster may get another subnet). Rows that are not
symmetric, such as Grafana's, are never hairpin targets: in-cluster callers use their Service
name and port.

## Deleting the cluster

`just delete-cluster` deletes the cluster with k3d, then sweeps what an interrupted create can
leave behind, and proves that nothing is left: no container or volume labelled
`k3d.cluster=oss-platform`, no network named `k3d-oss-platform`, no listener on a registry port
and no dedicated kubeconfig. It touches nothing else: other k3d or kind clusters, other networks
(even `k3d-oss-platform-something`), and a `k3d-oss-platform` network that still has containers
attached, which it reports as FAIL with their names. With no cluster it says there was nothing
to delete and exits 0. `~/.kube/config` is never edited.

## Teardown and rebuild

`just destroy-foundation` removes everything this layer created on the server and proves it:

1. it runs the cluster deletion above;
2. it removes the k3s, k3d-proxy and k3d-tools images pinned in `versions.env`, by each
   reference they carry (an image pulled by digest has no tag); an image that some
   container, running or stopped, still uses is kept and reported with that container's name;
3. it removes the foundation's files from `~/.local/state/oss-platform`, but keeps
   `server.lock`, the lock that serialises server recipes, because the running recipe holds it;
4. it lists the six foundation tools as kept.

`just destroy-foundation --tools` also removes k3d, kubectl, helm, kubectl-argo-rollouts, gator
and occ from the tool store, with their links in the checkout's `.tools/bin` and in
`~/.local/bin`. It removes a `~/.local/bin` entry only when it is a link into the tool store: a
file of your own there is kept and reported. just stays, because every recipe needs it.

To rebuild from nothing: `just setup-server` (when the tools were removed), then
`just create-cluster` and `just verify-foundation`.

## Reboot

The k3d containers use Docker's `unless-stopped` restart policy, so after a server reboot the
cluster comes back by itself, but not quite whole: k3s re-applies its own CoreDNS manifest when
it starts outside k3d, and that drops the `NodeHosts` entries k3d injected (see the restart
finding below). About six minutes later k3s puts back the node's own line, but never
`host.k3d.internal` or the load balancer's. Run `just create-cluster` after every reboot, however
long after it. It checks that `NodeHosts` holds all three entries k3d injects
(`host.k3d.internal`, `k3d-oss-platform-serverlb` and `k3d-oss-platform-server-0`), and when any
is missing it restarts the cluster through k3d (`k3d cluster stop` and `k3d cluster start`),
which injects them again, and returns once everything is ready, about 100 seconds in all. Then
run `just verify-foundation` to confirm the layer is healthy. A plain `docker restart` of the
node has the same effect and the same fix.

## Spike results (2026-12-01)

Before any recipe was written, five spikes ran on the server (Ubuntu 26.04.1, kernel 7.0,
Docker 29.9.2 with API 1.56 and the containerd image store) against a throwaway cluster
`oss-platform-spike`, created by k3d 5.9.0 from a draft of the k3d config with only the ports
`127.0.0.1:8180:8180` and `127.0.0.1:30000:30000`.

### S1: cluster, ports, kubeconfig, image and Docker 29

| What | Result |
| --- | --- |
| k3d 5.9.0 download | SHA-256 matches the pin; `k3d version` prints `k3d version v5.9.0` |
| Docker 29 | k3d's v28 client negotiates with the 29.9.2 daemon; `k3d cluster create` took 45 s |
| `tag@digest` image | accepted: k3d pulled `docker.io/rancher/k3s:v1.36.6-k3s1@sha256:88d3…ae2a0` itself |
| `docker ps` port bindings | `127.0.0.1:8180->8180/tcp, 127.0.0.1:30000->30000/tcp, 127.0.0.1:6550->6443/tcp` on the load balancer only; its unpublished `80/tcp` shows as `null` in `NetworkSettings.Ports` |
| Listeners on the server | `127.0.0.1:6550`, `127.0.0.1:8180`, `127.0.0.1:30000`; nothing on any other address |
| Kubeconfig | `k3d kubeconfig get` prints `server: https://127.0.0.1:6550` and sets `current-context` to the cluster's context |
| `~/.kube/config` after create | unchanged (same size and modification time) |
| Node container image | `.Config.Image` is the `tag@digest` reference; `.Image` is `sha256:88d3…ae2a0`, the index digest |
| `docker image inspect` of `K3S_IMAGE` | `Id` is the index digest; `RepoTags` and `RepoDigests` both hold only `rancher/k3s@sha256:88d3…ae2a0` (no tag) |
| Network labels | `{"app":"k3d"}` only; the containers and the image volume carry `k3d.cluster` |
| Node | Ready, `v1.36.6+k3s1`, containerd 2.3.7; `kubectl top node` answers |
| Metrics API | listed the node 35 s after metrics-server became Available (measured by the first create of `oss-platform`, which polls for it) |
| Traefik | no HelmChart, Deployment, Service or IngressClass |
| Default StorageClass | `local-path` |
| `/etc/machine-id` in the node | absent: the create recipe has to write it |
| `/etc/rancher/k3s/registries.yaml` | absent |
| Restart policy | `unless-stopped` on the server and load balancer containers |
| `k3d cluster list -o json` fields | `name`, `serversCount`, `serversRunning`, `agentsCount`, `agentsRunning`, `hasLoadbalancer`, `imageVolume`, `network`, `InitNode`, `nodes[]` (`name`, `role`, `State.Running`, `State.Status`) |

The digest comparison in design D1 holds: `.Image` equals the `@sha256:` part of `K3S_IMAGE`.

### S2: hairpin

The probe (podinfo 6.17.0 from GHCR) ran behind NodePort 30000 and a LoadBalancer Service on
8180, with the CoreDNS override pointing at `k3d-oss-platform-spike-server-0`.

| From | Request | Result |
| --- | --- | --- |
| probe pod | `getent hosts probe.openchoreo.localhost` and `probe.openchoreoapis.localhost` | `172.19.0.2`, the server node's IP on the cluster network |
| probe pod | busybox `wget` to `probe.openchoreo.localhost:30000`, `probe.openchoreo.localhost:8180`, `probe.openchoreoapis.localhost:30000` | HTTP 200 each |
| probe pod | busybox `wget` to `host.k3d.internal:30000` | fails (timeout): nothing listens on the Docker gateway |
| probe pod | `curl` to `probe.openchoreo.localhost:30000` | fails at once: curl answers `*.localhost` with the pod's own loopback |
| server | `curl` to port 30000 on the server's first global IPv4 address | connection refused |
| server | `curl` to `127.0.0.1:30000` and `127.0.0.1:8180` | HTTP 200 |

The rewrite regex is not anchored, so the search-path forms of a name (for example
`probe.openchoreo.localhost.oss-platform-probe.svc.cluster.local`) are rewritten too. The answer
is the same IP, so this is harmless.

**Restart finding.** After `docker restart` of the server node, `/etc/machine-id` kept its value
and the node IP stayed `172.19.0.2`, but the hairpin broke: k3s re-applies its packaged CoreDNS
manifest at start, which has no `NodeHosts` key, so the ConfigMap lost every k3d host entry.
New CoreDNS pods could not mount their configuration (`configmap references non-existent config
key: NodeHosts`), and the hairpin names returned `bad address`. k3s restored only the node's own
line after about six minutes (371 s in a second run). `k3d cluster start` on the running
cluster does not re-inject the entries; `k3d cluster stop` followed by `k3d cluster start` does,
within 30 s, after which every hairpin check passed again. A server reboot restarts the
containers the same way, so the create recipe repairs this (design D13).

### S3: workstation tunnel

`ssh -N -T -o ExitOnForwardFailure=yes -o ControlMaster=no -o ControlPath=none -L 127.0.0.1:8180:127.0.0.1:8180 -L 127.0.0.1:30000:127.0.0.1:30000 u-server`
from the workstation:

| Check | Result |
| --- | --- |
| `curl http://probe.openchoreo.localhost:8180/healthz` | HTTP 200 (curl resolves `*.localhost` to the forward on loopback) |
| `curl http://127.0.0.1:30000/healthz` | HTTP 200 |
| A forward with nothing behind its server port | ssh logs `connect failed: Connection refused`; curl exits 56 (`Recv failure: Connection reset by peer`) with status `000` |
| Workstation port 30000 already in use | the second ssh exits 255 at once: `bind [127.0.0.1]:30000: Address already in use` |
| SIGINT | ssh exits 255; no ssh process and no listener remain on the workstation; the server's `sshd-session` count returns to its earlier value |

A script that starts ssh in the background without job control has SIGINT ignored in the
child, so the tunnel recipe stops its own background session with SIGTERM.

### S4: tool smoke

Every download matched its pinned SHA-256. Version output, which the health checks match on:

| Tool | Command | Output |
| --- | --- | --- |
| k3d | `k3d version` | `k3d version v5.9.0` |
| kubectl | `kubectl version --client` | `Client Version: v1.36.6` |
| helm | `helm version --short` | `v4.3.2+g8346aaa` |
| kubectl-argo-rollouts | `kubectl-argo-rollouts version --short` | `kubectl-argo-rollouts: v1.10.2+be8a622` |
| gator | `gator --version` | `gator version v3.23.1 (Feature State: beta), opa/v1.17.1, …` |
| occ | `occ version` | `Client:` then `  Version:      1.3.3` |

Archive members as unpacked: `linux-amd64/helm` 0755, `gator` 0755, `occ` recorded as 0777 and
unpacked as 0775 under the server's umask, so the installer sets 0755 itself.

### S5: teardown

| Check | Result |
| --- | --- |
| `k3d cluster delete oss-platform-spike` | no labelled container or volume and no `k3d-oss-platform-spike` network left |
| Images left | `rancher/k3s` (untagged, by digest), `ghcr.io/k3d-io/k3d-proxy:5.9.0`, `ghcr.io/k3d-io/k3d-tools:5.9.0` |
| `~/.kube/config` | **rewritten** by the delete ("Removing cluster details from default kubeconfig") even though the config never wrote to it; k3d follows `KUBECONFIG`, so the recipes point it at the dedicated kubeconfig |
| Pre-created network `k3d-oss-platform-spike` (label `app=k3d`) | survives `k3d cluster delete` ("No nodes found"); removed by exact name after checking it has no containers |
| `docker rmi rancher/k3s:v1.36.6-k3s1` | `No such image`: the image has no tag |
| `docker rmi rancher/k3s@sha256:88d3…ae2a0` | removes the image |
| `docker rmi <image ID>` (k3d-proxy) and `docker rmi <repo:tag>` (k3d-tools) | each removes the image |
| An image used by a stopped container | `conflict: unable to delete … (must be forced) - container 2e572952f796 is using its referenced image` |

The temporary directory was removed, and no container, volume or network of the spike cluster
was left.
