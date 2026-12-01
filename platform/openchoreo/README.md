# OpenChoreo core

What the `install-openchoreo` phases apply, as reviewed files (OpenSpec change
`add-openchoreo-core`; operator guide in [`docs/platform-core.md`](../../docs/platform-core.md)).
Nothing here is fetched at install time: every chart archive is verified against
[`versions.env`](../../versions.env), and the release table (release, namespace, chart, pins,
values file) lives in `oc_releases` in [`scripts/openchoreo/lib.sh`](../../scripts/openchoreo/lib.sh).

| Path | What it is | Phase |
| --- | --- | --- |
| `credentials/credentials.json` | Source keys of Secret `oss-platform-system/openchoreo-credentials` and the Secrets derived from them | credentials |
| `published-defaults.txt` | Upstream's published credentials, for the checks only | (checks) |
| `prerequisites/` | Values of cert-manager, External Secrets and OpenBao; OpenBao's NetworkPolicy; ClusterSecretStore `default` | prerequisites |
| `identity/values-thunder.yaml` | ThunderID with its trimmed, templated bootstrap | identity |
| `control-plane/` | Control-plane values; the automation client's ClusterAuthzRoleBinding | control-plane |
| `defaults/` | Environments, pipeline and Projects, plus OpenChoreo's ComponentTypes and Traits vendored in `upstream/` | defaults |
| `data-plane/` | Data-plane values; ClusterDataPlane template (the agent's CA is filled in at install) | data-plane |
| `observability-plane/` | Values of the observability plane and its OpenSearch logs, tracing and events modules; ClusterObservabilityPlane template | observability-plane |
| `namespaces.yaml` | The namespace and label contract later layers select on | (contract) |
| `render/values-openbao-render.yaml` | A placeholder root token for `just check-openchoreo` only | (checks) |
| `smoke/podinfo-smoke.yaml` | The smoke check's Component and Workload | (verify) |

## Bumping a pin

For a 1.3.x patch release: read the new tag's `install/k3d/k3d-install.sh` for the dependency
and module versions, and the `go.mod` of OpenChoreo and ThunderID (Go 1.28 or later resolves
`*.localhost` itself and bypasses the hairpin). Update the versions and chart checksums in
`versions.env` (a chart's checksum is the SHA-256 of the archive `helm pull` writes), run
`just update-openchoreo-defaults v1.3.N`, review the diff and `NOTICE`, then `just check`,
`just install-openchoreo` (which applies the new CRDs before each upgrade) and
`just verify-openchoreo`.

Files whose header says "modified from" or "taken unchanged from" are derived from upstream and
named in [`NOTICE`](../../NOTICE); `just check` fails when one is missing there.
