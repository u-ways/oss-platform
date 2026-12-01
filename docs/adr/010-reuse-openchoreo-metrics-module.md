# ADR 010: Reuse OpenChoreo's metrics module as the only Prometheus

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-01 | u-ways | u-ways | none |

## Problem statement

The capstone needs Prometheus for Grafana, the Argo Rollouts metrics and the canary analysis.
OpenChoreo's metrics module, `observability-metrics-prometheus`, already is a
kube-prometheus-stack: version 0.8.0, the one OpenChoreo v1.3.3 installs, bundles chart 92.11.0
with Prometheus Operator v0.94.1, Prometheus v3.15.1 and the `monitoring.coreos.com` CRDs, plus an
adapter that serves metrics to OpenChoreo's portal
([module 0.8.0](https://github.com/openchoreo/community-modules/tree/observability-metrics-prometheus-0.8.0/observability-metrics-prometheus),
[OpenChoreo's k3d install script](https://github.com/openchoreo/openchoreo/blob/v1.3.3/install/k3d/k3d-install.sh)).
The course installs a second kube-prometheus-stack beside it. Facts checked on 2026-12-01.

## Decision

The module is the platform's only Prometheus, only Prometheus Operator and only owner of the
`monitoring.coreos.com` CRDs. The observability layer owns its Helm release
`observability-metrics-prometheus` in `openchoreo-observability-plane`: `just install-observability`
always runs `helm upgrade --install` with the verified 0.8.0 archive and a small values overlay,
so an install made by OpenChoreo's upstream script is taken over in place, never duplicated.
Grafana is a separate release in `monitoring`. `just check-observability` fails when anything
outside the layer's folders references a second stack.

## Reasons for the decision

One operator reconciling one set of CRDs is the only stable arrangement: Helm skips CRDs that
already exist, so a second release would run against the first one's CRD versions, and two
operators would both reconcile every monitor and rule. Reusing the module also keeps OpenChoreo's
portal metrics working through its adapter. The module's gaps (selectors that need a `release`
label, nine kube-state-metrics metrics, no Grafana, no memory limit on the config reloader) are
closed by the overlay, and the offline render check proves the overlay keeps every upstream entry.

| Alternative | Reason not chosen |
| --- | --- |
| A second kube-prometheus-stack beside the module (the course's approach) | Two operators on the same CRDs, every kubelet scraped twice, about 1.5 GiB more memory |
| Our own stack, with the module installed as `kube-prometheus-stack.enabled=false` | The adapter is wired to the module's Service name and namespace; we would imitate OpenChoreo's names and follow its changes by hand |
| Prometheus without the operator | No ServiceMonitor or PodMonitor, which progressive delivery, runtime security and OpenChoreo's alert rules use |
| Grafana bundled in the module | Its lifecycle tied to OpenChoreo's release and its defaults (`admin`/`admin`, sidecars off), in a namespace whose policy blocks node ports |

## Consequences

**Positive:**

- One Prometheus serves Grafana, AnalysisTemplates, verification and OpenChoreo's portal.
- About 1.2 GiB of memory requests for the whole layer, Grafana included.

**Negative:**

- The layer depends on OpenChoreo's module layout: the Service name and port, the Prometheus pod
  labels and the values keys. `just check-observability` asserts them on every render, so a module
  bump fails offline first.
- Removing the layer empties the portal's metrics views, so `just uninstall-observability` needs
  `--force`.

**Neutral:**

- The module keeps its tested defaults, including retention (10 days, 8 GiB) and its remote-write
  receiver; Prometheus is never published on the host.

## Related documents

- OpenSpec change `add-observability` (design D1 to D4).
- [`docs/observability.md`](../observability.md).
- [ADR 001](001-build-the-idp-on-openchoreo.md): build the IDP on OpenChoreo.
