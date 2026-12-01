# Rollout probe

The canary drill's workload (design D9 of `add-progressive-delivery`): a small HTTP service in
Go, standard library only, on distroless static as UID 65532. It fails on purpose, by a fixed
rule, so the drill can prove that a failing canary is rolled back automatically.

## Endpoints

| Path | Answer | Counted, faulted |
| --- | --- | --- |
| `GET /` | `{"version": "<APP_VERSION>", "pod": "<HOSTNAME>"}`, status 200 | yes |
| any other path | `{"error": "not found", "version": …}`, status 404 | yes |
| `GET /health` | `{"status": "UP", "version": "<APP_VERSION>"}` | never |
| `GET /health/liveness` | `{"status": "UP"}` | never |
| `GET /metrics` | Prometheus text: `http_requests_total{method,path,status}` (`path` is `/` or `other`) and `rollout_probe_build_info{version}` | never |

Health and metrics requests are never faulted and never counted, so kubelet probes and
Prometheus scrapes cannot dilute the error rate the canary analysis measures.

## Environment

| Variable | Default | Meaning |
| --- | --- | --- |
| `APP_VERSION` | `unknown` | reported by `/`, `/health` and the build-info metric |
| `PORT` | `8080` | the listening port |
| `FAULT_EVERY` | `0` | when N > 0, the Nth, 2Nth, … counted request returns 500 with the normal body (one counter per process) |

SIGTERM drains open requests for up to 10 seconds, then the process exits.

## Load mode

```sh
rollout-probe load -url URL (-requests N | -duration D) [-rate R] [-timeout T] [-warmup W]
```

Sends GET requests at `R` per second (default 10) until `N` were sent or `D` has passed, each on
a new TCP connection (keep-alives off), so a Kubernetes Service picks a pod per request and the
canary's share is visible. With `-warmup W` it first retries the URL until it answers, for at most
`W`, without counting: a new pod's first packets can be dropped while the cluster's network
policies catch up with its address. It prints one JSON summary:

```json
{"requests":200,"errors":0,"status":{"200":200},"version":{"1.0.0":151,"1.1.0":49}}
```

`errors` counts requests that got no response; `version` is read from each response body
(`unknown` when there is none). The drill runs it in a Job in the component's namespace.

## Try it

```sh
just build-rollout-probe
docker run -d --rm --name rollout-probe -p 127.0.0.1:18080:8080 -e APP_VERSION=1.0.0 -e FAULT_EVERY=2 \
  ghcr.io/u-ways/oss-platform/rollout-probe:"$(scripts/progressive-delivery/probe-tag.sh)"
curl -s localhost:18080/ ; curl -s localhost:18080/ ; curl -s localhost:18080/metrics
docker exec rollout-probe /rollout-probe load -url http://127.0.0.1:8080/ -requests 10 -rate 50 -warmup 2s
docker stop rollout-probe
```

## Tag, build and publish

- **Tag.** `scripts/progressive-delivery/probe-tag.sh` prints the first 40 hex characters of a
  SHA-256 over every file that goes into the image (`Dockerfile`, `.dockerignore`, `go.mod`, the
  Go files; path and content, in byte order) and the two pinned build images. It is known before
  any commit and has the 40-hex form the guardrails' coverage contract needs for `commit-sha`. It
  is a source digest, not a git commit. This README is not part of it.
- **Build.** `just build-rollout-probe` (any machine with Docker) runs the Dockerfile's `test`
  stage (`gofmt -l`, `go vet`, `go test` with an 80% coverage floor), then builds
  `ghcr.io/u-ways/oss-platform/rollout-probe:<tag>` as one manifest
  (`--provenance=false --sbom=false`) and prints `coverage=`, `tag=` and `image=` lines.
  `just check` runs the `test` stage on every pull request.
- **Publish.** `.github/workflows/rollout-probe.yml` runs on a push that touches the probe,
  `versions.env` or the workflow. It pushes the tag only when it does not exist yet (a tag is
  never overwritten; a re-run reports "tag exists, not pushed"), writes `<ref>@<digest>` and the
  coverage to the job summary, scans the image with the shared security workflow's container scan
  and records the critical and high counts. The package inherits the repository's public
  visibility, so the server pulls it without credentials.
- **Pin.** The same pull request sets `ROLLOUT_PROBE_IMAGE=<ref>@<digest>` in `versions.env`,
  adds the image reference with its counts to `policies/vulnerability-scan/constraint.yaml` and
  the tag with its coverage to `policies/code-coverage/constraint.yaml`. `just check` fails while
  the pinned tag is not the sources' tag, or either entry is missing.

## Workload metrics contract

Production apps on the `rollout-service` component type are judged by the same analysis, so they
serve what this probe serves: a Prometheus counter of handled requests on the HTTP endpoint's
port at `/metrics`, with a label that tells errors apart. The defaults are
`http_requests_total` and `status=~"5.."`; a component that counts differently sets the
`analysis.requestsMetric` and `analysis.errorFilter` parameters (see
[`docs/progressive-delivery.md`](../../../docs/progressive-delivery.md)). An app that is scraped
but serves no request counter is never aborted by the analysis, because an idle canary scores 1.
