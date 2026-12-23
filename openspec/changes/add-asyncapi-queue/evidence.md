# Receipt queue checks

Local rehearsal on 23 December 2026. The [operator guide](../../../docs/queue.md)
and [Payments example](../../../examples/payments-receipts/README.md) give the
repeatable commands. No shared cluster, existing service, repository publication
or remote image was involved.

## Integration choices

- [Pins](../../../versions.env) cover the [NATS Server 2.15.4 release](https://github.com/nats-io/nats-server/releases/tag/v2.15.4),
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
- The [contract](../../../examples/payments-receipts/asyncapi.yaml) is the one
  source for validation, clients, catalogue and examples. Its exact bytes
  pass the pinned workspace's AsyncAPI parser. The frontend checks their
  digest after an authorised read. It bundles no definition or example.

## Real processes and resources

`just check` passed across the repository, including 155 portal tests, 52
offline browser journeys, seven application and 28 queue tests. Both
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

## Test boundaries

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
records and the unrelated HTTP entry were fixtures. No test authenticated
a real ThunderID user.

A future authorised [lab rehearsal](../../../docs/queue.md#rehearse-on-an-authorised-lab)
must check live controller reconciliation, one full catalogue sync, actual
caller visibility and delivery together, then verify the smoke HTTP journey
and scoped withdrawal. No such deployment is claimed here.
