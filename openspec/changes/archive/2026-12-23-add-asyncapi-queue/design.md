# A private work queue and an application contract

## Journey

1. Platform supplies a single broker and provisions one stream and durable
   consumer. Payments declares its dependency and owns the receipt message.
2. With the worker stopped, submit a synthetic request. Only a JetStream
   publish acknowledgement counts as queued. Start the worker, observe the
   same message ID and acknowledge only after a successful result.
3. In **APIs**, choose **Payment receipts**. The summary shows **AsyncAPI**,
   owner **Payments**, the channel, sender and receiver. Expand the payload,
   copy a synthetic example or open the definition. Follow the sender or worker
   back to its service. Platform owns the broker, not the receipt contract.

## Decisions

### Use one NATS JetStream work queue

Target [NATS Server 2.15.4](https://github.com/nats-io/nats-server/releases/tag/v2.15.4).
Confirm the image, immutable digest, licence and compatibility before adding
the executable pin in `versions.env`. Prefer the smallest supported client
and reuse pinned tooling. Record exact client choices with their project locks.

Use one file-backed stream on a small persistent volume. Limit age, bytes and
message size. Refuse new messages at capacity rather than silently dropping
pending work. Use one durable pull consumer, explicit acknowledgements, finite
redelivery and a documented way to identify exhausted work. A work queue serves
one logical pool of workers. Independent subscribers would need a different
retention model. Core NATS cannot replay a request missed by an offline worker.
RabbitMQ could also do this but the example needs no exchange topology.
One lab node gives no availability guarantee. See [JetStream delivery](https://docs.nats.io/concepts/jetstream).

### Separate infrastructure from application behaviour

Use the existing `team-platform/platform` and `team-payments/payments`
development cells. Identify cells from verified project and environment labels.
The [OpenChoreo 1.3.3 Workload definition](https://github.com/openchoreo/openchoreo/blob/v1.3.3/install/helm/openchoreo-control-plane/crds/openchoreo.dev_workloads.yaml)
does not express a different team namespace in an endpoint dependency. Use an
explicit, narrow grant and private discovery. Prove which supported mechanism
owns the broker storage and lifecycle before adding an installer. Keep the
broker visible as a Platform dependency, including when a platform recipe
owns its Kubernetes resources. Do not hand-edit reconciled resources.

Keep default deny. Authorise only the two development clients on the broker
client port. Authenticate the server and protect credentials on the wire.
Generate separate scoped identities per cluster. A publisher needs only its
subject and reply path. A worker needs only the pre-provisioned consumer,
acknowledgements and required replies. Neither can manage JetStream. Keep
administrative credentials with Platform under ADR 006. Check both network
and [subject permissions](https://docs.nats.io/learn/security/authorization).
Do not use shared demo passwords, a public port, broad wildcards or a global
policy exemption.

### Keep the contract beside the application

Use a self-contained `asyncapi.yaml` in the Payments example, with AsyncAPI
3.0.0, `action: send` from the publisher's perspective and a named JSON
message on `payments.receipt.requested.v1`. Use synthetic identifiers only.
Validate the document, examples and both clients against the same payload
schema in CI. Keep the receiver relationship explicit. Do not reverse an
operation automatically or duplicate the schema. Use an idempotent synthetic
result keyed by request ID. Show redelivery without claiming exactly-once
delivery. No modifications to the live smoke API or its release records.

### Publish one catalogue entity

The [pinned importer](https://github.com/openchoreo/backstage-plugins/blob/6d09816f163d0455164ba72cf16054da37ed541f/plugins/catalog-backend-module-openchoreo/src/utils/helpers.ts#L179-L347)
maps endpoint schemas. A publisher and an endpoint-free worker are broker
clients. Giving either a dummy WebSocket would document the wrong interface.
First prove one supported catalogue ingestion path, the actual provider and
consumer links and the visibility checks with the pinned backend. Prefer a
reviewed local catalogue source or small enrichment of existing entities.
Register a Backstage API of type `asyncapi`, owner `group:default/team-payments`,
with the definition derived from the application file. Never take over existing
Components, forge management labels, read arbitrary URLs or bypass the current
authorisation checks. Test update, removal and conflicts.

[Upstream Backstage](https://github.com/backstage/backstage/blob/master/plugins/api-docs/README.md)
supports AsyncAPI, while the [pinned Definition view](https://github.com/openchoreo/backstage-plugins/blob/6d09816f163d0455164ba72cf16054da37ed541f/packages/portal-app/src/apis/customOverrides.tsx#L277-L287)
shows source. Reuse the pinned renderer if safe and suitable. Prefer a compact
summary with expandable schema and source. Treat descriptions as untrusted
text. Show declared dependencies separately from observations. A catalogue
entry proves neither deployment nor traffic. The browser needs no broker access.

## Delivery and recovery

Prove the catalogue join and private connection before polishing views. Keep
a disposable, isolated real-broker proof separate from offline checks. Provide
a dry run, opt-in delegated lab installation, read-only verification and scoped
rollback with explicit handling of pending work and storage. Prove an unchanged
second install. Exercise offline happy and failure cases, then the real broker
and compiled browser journeys. Record separately what was demonstrated in the
lab. Retain the existing stock portal restore path.

## Pinned integration findings

At OpenChoreo 1.3.3 the [project binding controller](https://github.com/openchoreo/openchoreo/blob/v1.3.3/internal/controller/projectreleasebinding/controller_render.go#L175-L199)
sets the cell identity labels. Match the two project and environment UIDs,
the team and the binding's actual namespace. A [workload resource reference](https://github.com/openchoreo/openchoreo/blob/v1.3.3/api/v1alpha1/workload_types.go#L162-L229)
cannot grant access to another team's broker. Use registered Components
with automatic deployment off and separate operator-owned Kubernetes
resources. A standalone claim survives broker replacement. Keep the two
client Workloads endpoint-free. Do not give the broker pod OpenChoreo's
component label, which admits Prometheus in this project type. The
[existing cell check](../../../../scripts/team-tenancy/verify_teams.py)
rejects any additional grant. Compare this one by scope and content without
changing the project type. [NetworkPolicy allows are additive](https://kubernetes.io/docs/concepts/services-networking/network-policies/).

The pinned [catalogue capability list](https://github.com/openchoreo/backstage-plugins/blob/6d09816f163d0455164ba72cf16054da37ed541f/plugins/openchoreo-common/src/permissions.ts#L1396-L1423)
omits APIs. The [rule](https://github.com/openchoreo/backstage-plugins/blob/6d09816f163d0455164ba72cf16054da37ed541f/plugins/permission-backend-module-openchoreo-policy/src/rules/matchesCatalogEntityCapability.ts#L367-L486)
allows other kinds both in individual decisions and in search. A file location
alone would expose the definition to other signed-in users. Scope the new
API to the publisher's component read at both entry points of the enhanced
backend. Leave other APIs alone. Add the reviewed definition on the provider's
full import only with the intended registrations. Emit relationship pairs
from that API in a catalogue processor so removing the API removes its edges
and ordinary component updates never overwrite them. Preserve the stock
image, settings, sign-in, locations and the existing image-only rollback.

Use the [ADR 006](../../../../docs/adr/006-keep-platform-credentials-out-of-the-workload-secret-store.md)
source Secret for an optional TLS file set. The core install runs before cells
exist. Map each role in the core credentials file and derive only those files
in the delegated queue recipe after verifying both live cell identities. Bind
the set to namespace, project and environment UIDs because the same cell names
can recur after deletion. Keep the operator identity out of both projects.

The pinned [Backstage chart](https://github.com/openchoreo/openchoreo/blob/v1.3.3/install/helm/openchoreo-control-plane/templates/backstage/deployment.yaml#L293-L300)
uses an emptyDir for SQLite with this repository's values. Switching to stock
rebuilds the catalogue from its normal inputs. Only the enhanced image includes
the extra processor, receipt definition and restricted read policy.

## Verification budget

The first hosted run with the client cleanup regression reached the previous
15-minute limit while finishing the queue tests. Give the Check job 20 minutes
to run the same suite. Keep the Result gate and all required checks unchanged.
