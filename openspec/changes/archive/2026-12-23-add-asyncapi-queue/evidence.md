# Receipt queue checks

Checks on 23 December 2026. The [operator guide](../../../../docs/queue.md)
and [Payments example](../../../../examples/payments-receipts/README.md) give the
repeatable commands. The isolated checks and the subsequent development
lab rehearsal are recorded separately.

## Integration choices

- [Pins](../../../../versions.env) cover the [NATS Server 2.15.4 release](https://github.com/nats-io/nats-server/releases/tag/v2.15.4),
  its Linux archives and public image digest, and the
  [nats-py 2.17.0 wheel](https://pypi.org/project/nats-py/2.17.0/). Both
  [server](https://github.com/nats-io/nats-server/blob/v2.15.4/LICENSE) and
  [client](https://github.com/nats-io/nats.py/blob/v2.17.0/LICENSE) use
  Apache-2.0. The verified pure Python wheel has only optional dependencies.
  Both applications use the existing pinned Python 3.14.10 image.
- OpenChoreo 1.3.3 supplies the project bindings, ownership and catalogue
  registrations. The [design](design.md#pinned-integration-findings) records
  the cross-namespace limitation and the importer and policy findings.
  The separate development resources follow ADRs 004, 005, 006, 013 and 018.
  This example changes neither the golden path for `osp` nor team privileges.
- The [contract](../../../../examples/payments-receipts/asyncapi.yaml) is the one
  source for validation, clients, catalogue and examples. Its exact bytes
  pass the pinned workspace's AsyncAPI parser. The frontend checks their
  digest after an authorised read. It bundles no definition or example.

## Isolated processes and resources

`just check` passed across the repository, including 155 portal tests, 52
offline browser journeys, seven application and 29 queue tests. Both
`just build-portal --offline` and the local packaging run exercised all 23
compiled browser journeys. Strict OpenSpec validation passed.

| Exercise | Result |
| --- | --- |
| `just test-queue` | Five independent loopback broker cases passed. A pending message survived abrupt restart. An interrupted worker committed once, redelivered on attempt two, acknowledged and left one SQLite row. Three invalid deliveries exhausted the limit. Oversize and full-stream requests failed without evicting prior work. |
| TLS and authorisation | The server refused missing client identity. The client refused a mismatched broker name. The two roles could neither exchange duties, read each other's replies, manage JetStream nor use unrelated subjects. The pinned OCI images also ran as UID 65532 with read-only roots. |
| Disposable k3s v1.36.6+k3s1 | A private VM used the repository's Kubernetes version and images, eight OpenChoreo chart CRDs, actual DNS, NetworkPolicies and local-path storage. Development clients connected. The wrong role, an unrelated namespace and Payments staging were blocked. Ambiguous namespace and egress conflicts failed preflight. |
| Delegated entry points in the isolated test | Dry run made no changes. Reapply retained all 16 objects and the pending ID. Removal refused it. Two `just run-receipt prove` runs ended at zero stored, pending and unacknowledged. A startup race found on the first installation led to a bounded provisioning retry. A fresh install then succeeded in one apply. |
| Rollback | Draining then withdrawing preserved both claim UIDs and the credential set across reinstall. Explicit storage deletion removed the queue, claims, volumes and just its source key. The original policies and unrelated source data remained. The VM and its loopback forward were removed. |
| `just build-portal --catalogue` | The verified OpenChoreo provider and permission policy processed rendered objects. The API had one owner, a provider, a consumer and both broker dependencies. Updated content retained the reference. Conflicts, duplicates, wrong ownership and missing registrations failed closed. |
| `just build-portal --image` | The local image loaded the two patched module entry points from the pinned release. Its real Backstage catalogue processed the API in SQLite. The operator query matched the file and relationships. Denying publisher access hid both individual and list results. Withdrawing the sender removed the API and its edges on the surviving worker. |
| Chromium | Both stock and enhanced builds exercised sign-in, Teams, native API tabs, HTTP Try Out and service navigation. The enhanced journey checked the message, keyboard copy, original source, broker link, denied reads and context changes without contacting NATS. |

## Boundaries of the isolated checks

An additional offline experiment used the [OpenChoreo 1.3.3 controllers](https://github.com/openchoreo/openchoreo/tree/v1.3.3/internal/controller/component),
Go 1.26.10 and controller-runtime's fake Kubernetes client. The webhook
accepted the rendered objects. All three Components reached `Ready=True` at
the current generation with automatic deployment off. No release, binding
or workflow run appeared. Removing a Workload led to `WorkloadNotFound`
and Component finalisation succeeded. Replaying the API handlers' serialised
Namespaces, Projects, Components and Workloads through the pinned importer
passed the same catalogue tests, including omission of false `autoDeploy`.

The VM had synthetic team and binding records, supplied Component conditions
and a stub for the portal query. Full verification correctly refused that empty
catalogue. The packaged Backstage test ran separately with synthetic OpenChoreo
responses and caller grants. All 23 compiled browser tests also passed on replay
with the four processed rows from the image's authenticated catalogue client.

One further isolated run connected Chromium to the running image's catalogue
over a private pipe. Across 85 catalogue calls, revoking publisher access hid
the API and source, restoring it reopened the contract, and withdrawing just
the sender cleared the worker's receipt edges. The same browser and SQLite
database stayed up throughout. Sign-in, OpenChoreo responses, environment
records and the unrelated HTTP entry were fixtures. These isolated tests used
synthetic identities.

## Development lab on 23 December 2026

The [lab rehearsal](../../../../docs/queue.md#rehearse-on-an-authorised-lab)
used the installed OpenChoreo controllers and the packaged portal preview.
The deployment changed only the Backstage image. The broker and clients
used the existing Platform and Payments development cells.

- `just install-queue --dry-run` planned 16 creations. After the first
  `just install-queue --apply`, the next plan kept all 16 resources.
- The first publisher succeeded but its finished Pod remained and the
  command could not confirm storage. The broker showed one pending request.
  After a conditional cleanup of that Pod, `just run-receipt work` processed
  and acknowledged the original ID without a second submission. A regression
  test exercises a late revision change during cleanup and a replacement Pod.
- Two subsequent `just run-receipt prove` runs each stored one request with
  the worker offline. The first delivery committed and stopped. The retry
  recognised the same ID on delivery two and acknowledged it. Both runs
  ended with zero stored, pending and unacknowledged messages.
- A separate request survived reapplication of the installation. A removal
  preview reported that pending work blocked removal. After processing it,
  `just verify-queue` confirmed the empty broker, application file digest,
  provider, consumer, owners and broker dependency.
- The signed-in APIs index listed Payment receipts and the existing HTTP
  API. The receipt overview showed the channel, publisher, worker and broker.
  Expanding the schema exposed the two required identifiers. Definition
  opened the AsyncAPI source. The worker's Architecture and API examples
  views linked back to the contract.
- The lab check used an authorised account. Denied reads were tested against
  the packaged catalogue with synthetic grants. No live permissions changed.
- After a drained `just remove-queue --dry-run`, `just remove-queue --apply`
  preserved the two bound claims. The next full import removed the API and
  all three receipt Components. The HTTP API and its Component remained.
- Reinstallation created 14 resources and reused both claims and their
  original volumes. A third interruption proof succeeded with the next
  sequence number and left the queue empty. The development HTTP health
  route returned 200 through the existing gateway. All three smoke release
  bindings retained their release names.
- After signing in again, the smoke service showed six HTTP operations
  in development. Its registered Definition and Try Out tabs opened and
  listed the public health operation. No request was submitted in Try Out.
- After the next full sync, the restored contract appeared in both APIs
  and Teams → Payments. `just verify-queue` matched the definition and all
  required relationships again. `just verify-teams cell-netpol portal-groups`
  passed with three managed Groups and nine resolved owner links.
