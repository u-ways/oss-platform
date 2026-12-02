# ADR 012: Detect runtime threats with Falco on the modern eBPF probe

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-02 | u-ways | u-ways | none |

## Problem statement

Admission guardrails see only what a manifest declares, and the platform's guardrails police only
staging and production, with a webhook that fails open. Nothing sees a shell opened in a running
container or a root process where admission did not look, and the capstone asks for runtime
detection beside the guardrails ("Falco watches"). The platform runs on one k3d node, a privileged
Docker container on a shared Ubuntu kernel (7.0, with BTF) where automation has no sudo. Facts
checked on 2026-12-02.

## Decision

Run [Falco](https://falco.org/) 0.45.2 from its upstream Helm chart 9.2.2 as a DaemonSet in
`falco-system`, on the modern eBPF probe (`driver.kind: modern_ebpf`), with the pinned stable
ruleset and the platform's own rules, and Falcosidekick for alert delivery. The install refuses to
start when the node's kernel exposes no BTF. The course's upstream rules are replaced by
namespace-scoped platform rules:

| Course rule | Platform rule |
| --- | --- |
| Terminal shell in container | Interactive shell in workload container |
| Container Running as Root | Root process in workload container |

## Reasons for the decision

Falco is the CNCF's graduated runtime-detection project, open source under Apache-2.0
([CNCF](https://www.cncf.io/projects/falco/), [licence](https://github.com/falcosecurity/falco/blob/master/LICENSE)),
and the course's choice. The modern probe is CO-RE: it needs only the kernel's BTF type
information, so there is no driver loader, no kernel headers and no kernel module
([drivers](https://falco.org/docs/concepts/event-sources/kernel/)). Inside the privileged k3d node
it opened the syscall source and resolved pod metadata through k3s's containerd socket on
2026-12-02, with no metadata collector.

| Alternative | Reason not chosen |
| --- | --- |
| The kernel-module driver (`kmod`) | It must be built against host kernel headers that the server does not ship for automation, and it would load out-of-tree code into the one kernel every service on the server shares |
| `driver.kind: auto` | It adds the driver loader and may pick the kernel module, so the driver would not be deterministic |
| Falco's operator chart (`falco-operator`) | More moving parts, and never verified in the course's lab; the plain chart covers every setting needed |
| No runtime detection | Root and shells in the unpoliced development environment, and anything during a webhook outage, would go unseen; the capstone requires it |

## Consequences

**Positive:**

- Detection covers every namespace the guardrails do not police, and every syscall on the server.
- Every artefact is pinned: chart by checksum, images, ruleset and plugin by digest.

**Negative:**

- The Falco pod is privileged and runs as root inside a privileged node container: a compromise of
  `falco-system` is root on the server, so the namespace stays platform-owned.
- Falco sees host processes and unrelated containers too; the platform rules need pod metadata, and
  host-level stable alerts are accepted and documented.

**Neutral:**

- The priority floor (`warning`), `rule_matching: all` and the exemptions are operating choices,
  recorded in [`docs/runtime-security.md`](../runtime-security.md), not here.

## Related documents

- OpenSpec change `add-runtime-security` (design D1 to D3, D14).
- [Runtime security](../runtime-security.md), the layer's operator guide.
- [ADR 008](008-scope-guardrails-by-environment-label.md): the guardrails' scope.
- Falco chart: <https://github.com/falcosecurity/charts/tree/master/charts/falco>.
- Stable ruleset: <https://github.com/falcosecurity/rules>.
