# Access

The platform runs on the server, and the workstation reaches it only over ssh. Nothing the
cluster publishes is reachable from another machine: every host port binds `127.0.0.1` on the
server, and each cluster UI is opened through an ssh tunnel from the same port on the workstation's
`127.0.0.1`. [ADR 004](adr/004-bind-platform-ports-to-loopback.md) records the decision.

## Ports

[`platform/foundation/ports.tsv`](../platform/foundation/ports.tsv) is the single list of host
ports. The k3d config publishes exactly its rows, tunnels and health checks read it, and every
`nodePort` under `platform/` must match it; `just check-foundation` proves all of that. Print it
with `just show-ports`. The table below is generated from it by `just show-ports --update-docs`:
do not edit it by hand.

<!-- ports:start -->
| Name | Server port | Node port | Kind | Workstation port | Default tunnel | Owner | URL | Health check |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `kube-api` | 6550 | 6443 | kube-api | - | no | `add-platform-foundation` | `https://127.0.0.1:6550` | - |
| `openchoreo` | 8180 | 8180 | loadbalancer | 8180 | yes | `add-openchoreo-core` | `http://openchoreo.localhost:8180` | `http://openchoreo.localhost:8180/` |
| `openchoreo-tls` | 8443 | 8443 | loadbalancer | - | no | `add-openchoreo-core` | `https://openchoreo.localhost:8443` | - |
| `apps` | 19080 | 19080 | loadbalancer | 19080 | yes | `add-openchoreo-core` | `http://*.openchoreoapis.localhost:19080` | - |
| `apps-tls` | 19443 | 19443 | loadbalancer | - | no | `add-openchoreo-core` | `https://*.openchoreoapis.localhost:19443` | - |
| `observer` | 11080 | 11080 | loadbalancer | 11080 | yes | `add-openchoreo-core` | `http://observer.openchoreo.localhost:11080` | `http://observer.openchoreo.localhost:11080/health` |
| `observer-tls` | 11085 | 11085 | loadbalancer | - | no | `add-openchoreo-core` | `https://observer.openchoreo.localhost:11085` | - |
| `grafana` | 3000 | 30030 | nodeport | 3000 | yes | `add-observability` | `http://localhost:3000` | `http://localhost:3000/api/health` |
| `rollouts` | 3100 | 30031 | nodeport | 3100 | yes | `add-progressive-delivery` | `http://localhost:3100/rollouts` | `http://localhost:3100/rollouts/` |
| `probe` | 30000 | 30000 | nodeport | 30000 | no | `add-platform-foundation` | `http://127.0.0.1:30000/healthz` | `http://127.0.0.1:30000/healthz` |
<!-- ports:end -->

The columns:

- **Server port:** the port on the server's `127.0.0.1` that k3d's load balancer publishes.
- **Node port:** the port on the k3d node behind it: a LoadBalancer Service port (k3s servicelb
  listens on the node with the Service's own port) or a NodePort.
- **Kind:** `kube-api` (the Kubernetes API, never tunnelled), `loadbalancer` or `nodeport`.
- **Workstation port:** the tunnel's local port, or `-` when the row is not tunnelled.
- **Default tunnel:** `yes` when a tunnel opened without names includes the row.
- **Owner:** the OpenSpec change that installs what listens there. A reserved row costs
  nothing until then: a loopback binding with nothing behind it.
- **URL** and **Health check:** what to open on the workstation, and what a tunnel check
  fetches (`-` for none yet; the owning change fills it in).

## OpenChoreo

The portal, OpenChoreo API and ThunderID share the control-plane gateway on 8180, the observer has 11080
and applications 19080. `just open-portal` forwards all three, and `just verify-portal-access`
proves the portal, its sign-in redirect and the observer through a tunnel of its own. The URLs,
logins, occ and MCP set-up are in [`platform-core.md`](platform-core.md#access).

### Teams on the workstation

`just serve-teams` serves the [Teams view](team-tenancy.md#open-teams) and its API at
`http://127.0.0.1:8765/` on the workstation. Keep this port free. It needs no cluster
port or ssh forward. The portal link opens the view in a separate tab. Pair it with
the one-time code from the terminal. The CLI uses a private Unix socket for the same
checkout. Both clients rely on the workstation's ssh connection for live observations.

## Tunnels

`just open-tunnels` opens one ssh session to the server with one forward per selected row, from
`127.0.0.1:<port>` on the workstation to `127.0.0.1:<same port>` on the server, and runs no
command there. Without names it forwards the rows whose default tunnel is `yes`; names select
rows:

```bash
just open-tunnels                 # every default row; Ctrl+C closes them all
just open-tunnels grafana         # one UI
just open-tunnels --check         # open, fetch each health-check URL, close again
```

Before ssh starts it refuses a reserved workstation port and a port that something on the
workstation already listens on, naming the port, so no partial set of forwards is left open.
It refuses to run on the server itself (or wherever `OSS_PLATFORM_SERVER` is `local`), where the
ports are already local. `ControlMaster=no` and `ControlPath=none` keep the forwards out of any
ssh multiplexing set-up, so Ctrl+C really closes them.

`--check` reports one line per row: PASS for HTTP 2xx or 3xx, FAIL for any other status, a
warning "not installed" when nothing listens behind the server port yet (the owning change has
not installed the UI), and SKIP for a row without a health-check URL. `--strict` turns "not
installed" into FAIL.

`just verify-tunnels` proves the whole path in one go: it deploys the probe on the server,
fetches `http://127.0.0.1:30000/healthz` through a tunnel from the workstation, then closes the
tunnel and deletes the probe, also after a failure.

This is the only place in the repository that opens an ssh forward; `just check-foundation`
fails on any other. A layer that adds a cluster UI adds a one-line `open-<ui>` recipe that calls
`just open-tunnels <name>` with its registry row, for example
`open-grafana: just open-tunnels grafana`, and never its own `ssh -L` or k3d port.

## The same port everywhere

A tunnelled URL works unchanged on the workstation, on the server and, for OpenChoreo's gateways, inside
a pod. That matters because OpenChoreo bakes its public URLs into OAuth redirects, the portal's
base URL, the API's public URL and the identity provider's issuer. If the workstation used one
port and the server another, the browser would be sent back to the wrong port after every
login.

OpenChoreo's upstream guide serves the control plane on port 8080, which is reserved on the
workstation, so this platform moves the control-plane gateway to **8180** and uses that number
in every OpenChoreo URL. `just check-foundation` fails on a `localhost` URL with port 8080 in
any tracked file outside `openspec/` and `docs/adr/`. The data plane (19080) and the
observability plane (11080) keep their upstream ports.

The gateway rows are symmetric (server port, node port and workstation port are one number),
which also makes them hairpin targets: inside the cluster, CoreDNS answers
`*.openchoreo.localhost` and `*.openchoreoapis.localhost` with the k3d server node's IP, where
k3s's load balancer listens on the same port. Rows that are not symmetric, such as Grafana's
(server 3000, NodePort 30030), are reached inside the cluster through their Service name and
port instead.

## NodePorts live in the static band

Since Kubernetes 1.29 the NodePort range 30000-32767 is split in two: automatic allocation takes
ports from 30086-32767 while it has room, and 30000-30085 is left for Services that ask for a
port by number. Every NodePort this platform reserves sits in that static band, so a Service
that gets a random NodePort (OpenChoreo's gateways and every other LoadBalancer Service) does
not take a reserved one first.

## Reserved workstation ports

These ports are taken on the workstation, so no registry row may tunnel to them: 8080, 8085,
18080, 18888, 2222, 4317, 4318, 3333 and 631. Another workstation sets its own list in `.env`:

```bash
OSS_WORKSTATION_RESERVED_PORTS="8080 8085 18080"
```

`just check-foundation` checks the registry against the list in effect.

## Kubernetes from the workstation

The workstation holds no kubeconfig, and the Kubernetes API is never tunnelled. kubectl runs on
the server, where the dedicated kubeconfig lives:

```bash
just run-kubectl get nodes -o name               # node/k3d-oss-platform-server-0
just run-kubectl -n kube-system get pods
```

`just run-kubectl` is a `server` recipe, so from the workstation it syncs the tree and runs
there through ssh. Arguments arrive unchanged, and kubectl's output and exit code come back.
On the server, the kubeconfig is `~/.local/state/oss-platform/kubeconfig` (context
`k3d-oss-platform`, API `https://127.0.0.1:6550`); every recipe uses it whatever `KUBECONFIG`
says, and `~/.kube/config` is left alone.
