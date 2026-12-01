# ADR 004: Bind every platform port to loopback and reach UIs through same-port tunnels

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-01 | u-ways | u-ways | none |

## Problem statement

The platform runs on one server that the workstation reaches only over ssh. The cluster
publishes the Kubernetes API, OpenChoreo's gateways and lab dashboards (Grafana, the Argo
Rollouts dashboard) whose authentication is weak or absent. OpenChoreo's k3d guide publishes
every port on all interfaces and serves its control plane on port 8080
([k3d config at v1.3.3](https://github.com/openchoreo/openchoreo/tree/v1.3.3/install/k3d/single-cluster)),
which is already taken on the workstation. Ports that Docker publishes on all interfaces are
reachable from the network whatever the host's firewall front end says
([Docker packet filtering](https://docs.docker.com/engine/network/packet-filtering-firewalls/)),
and the course lab that came before this project lost its remote `kubectl port-forward`
processes on every rollout.

## Decision

Every host port the k3d cluster publishes, the Kubernetes API included, binds `127.0.0.1` on
the server, and the one list of those ports is the registry `platform/foundation/ports.tsv`. The
workstation reaches a UI through one ssh session with one `-L 127.0.0.1:P:127.0.0.1:P` forward
per UI, opened only by `just open-tunnels`. A port has the same number on the workstation, on
the server and, for OpenChoreo's gateways, inside the cluster.

## Reasons for the decision

A loopback binding cannot be reached from another machine even when the firewall is off, and
ssh already authenticates the only path in. Using the same port everywhere keeps every URL
valid on both machines, which OAuth redirects need. k3d accepts `IP:host:container` port specs
and a `hostIP` for the API ([k3d config file](https://k3d.io/stable/usage/configfile/)), so the
decision needs no extra component.

| Alternative | Reason not chosen |
| --- | --- |
| Publish on all interfaces and rely on the firewall | One configuration slip exposes unauthenticated dashboards to the network. |
| Generate the k3d config from the registry | The config stops being readable in git; a consistency check gives the same guarantee. |
| Remote `kubectl port-forward` loops | They die on every rollout and outlive the ssh session that started them. |
| Workstation 8180 forwarded to server 8080 | OpenChoreo's redirects and base URLs carry the server's port, so the browser would land on the workstation's 8080 after login. |
| TLS on 8443 only | Needs certificates for `*.localhost` and moves further from upstream. |
| One ssh process per UI, or autossh | More processes to clean up, or another tool, for a link that is easy to reopen. |

## Consequences

**Positive:**

- No platform port is reachable from the network, whatever the server's firewall does.
- One URL works on the workstation and the server, so OpenChoreo's login flow works through a
  tunnel.
- Every port has an owner and a purpose, and `just check-foundation` keeps the k3d config, the
  docs and every manifest in step with the registry.

**Negative:**

- OpenChoreo's control-plane gateway moves from 8080 to 8180, which changes roughly twenty URL
  and port values in its Helm values (`add-openchoreo-core`), and every other OpenChoreo URL in
  this repository must use 8180.
- Pods can no longer reach the gateways through `host.k3d.internal`, because nothing listens on
  the Docker gateway. A CoreDNS rewrite to the k3d server node replaces it, and clients that
  answer `*.localhost` themselves (curl, browsers, Go 1.28 or later) bypass that rewrite and use
  in-cluster Service URLs instead.
- A new UI port is a registry row plus a k3d config line, and the cluster has to be recreated.

- The guarantee needs Docker Engine 28 or later: older engines let hosts on the same network
  segment reach ports published on `127.0.0.1`
  ([port publishing](https://docs.docker.com/engine/network/port-publishing/)), so
  `just verify-host` refuses them.

**Neutral:**

- The Kubernetes API is never tunnelled; the workstation runs kubectl on the server through
  delegation.
- NodePorts that the platform reserves sit in Kubernetes' static band 30000-30085, which
  automatic allocation leaves alone
  ([KEP-3668](https://github.com/kubernetes/enhancements/tree/master/keps/sig-network/3668-reserved-service-nodeport-range)).

## Related documents

- [Access](../access.md): the generated ports table, the same-port rule and the reserved ports
- The `add-platform-foundation` OpenSpec change (design D2, D3, D4 and D9)
- [ADR 003: Use just as the only command surface](003-use-just-as-the-only-command-surface.md)
