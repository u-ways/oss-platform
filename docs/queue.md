# Payment receipts in development

Platform operates one private JetStream work queue. Payments owns the
[publisher, worker and AsyncAPI file](../examples/payments-receipts/).
One request records a synthetic result. No email, payment or external call
takes place.

## Try it locally

```bash
just install-tools
just plan-queue
just check-queue
just test-queue
```

The plan uses illustrative cell names. The checks validate the contract, the
pinned OpenChoreo resource definitions and the operator's decisions. The last
command starts a disposable broker on loopback with fresh certificates. It
tests restart, interruption, invalid messages, capacity and denied clients.
It needs Python 3.10 or newer, OpenSSL and access to download the pinned broker on first use.

## Find the clients

Both clients live in [the Payments example](../examples/payments-receipts/README.md).
Use [Source on main](portal-services.md#find-code-in-a-shared-repository)
to open their shared implementation from the service or team page.
On an older matching installation, `just install-queue --dry-run` reports
`annotate` for the two client Components. After reviewing the plan,
`just install-queue --apply` fills in the missing source annotations.
An annotation-only upgrade leaves the broker and its stored work alone.
An existing conflicting source stops the operation.

## Inspect the contract

In the enhanced signed-in portal, open **APIs → Payment receipts** or follow
**Teams → Payments**. The title and description in **All APIs** come from
the contract's `info` block. Find the owner and clients on **Overview**. Open
**Definition** to inspect the fields, copy the synthetic JSON or choose
**View source** for the original file. Follow either client
to **API examples** or **Architecture**. The sender provides the contract,
the worker consumes it and each depends on Platform's broker. Links require
access to their targets. The browser never connects to NATS. A declaration
alone says nothing about what is running or what has been delivered.
The standard [team accounts](team-tenancy.md) have cluster-wide read access.
Use an already restricted account for a live denial check where available.

## Rehearse on an authorised lab

Use the existing Platform and Payments projects with ready development cells,
the default local-path provisioner and the stock team policies. The server
needs OpenSSL, Python 3 and access to the pinned wheel and public images. No
image or application repository needs to be published.

1. Build with `just build-portal --image` on the workstation and follow the
   [authorised preview](portal.md#package-and-roll-back) with the printed tag.
   The stock image alone does not import this contract.
2. Run `just install-queue --dry-run`. Inspect the two actual namespaces and
   the 16 proposed resources. An ambiguous cell, overlapping grant, foreign
   object or conflicting catalogue source stops installation.
3. Run `just install-queue --apply`. It creates the broker, provisions the
   stream and consumer, and registers three Components and their Workloads
   without automatic deployment. The clients run only when requested. If a
   run is interrupted, preview and reapply to finish the same installation.
4. Run `just verify-queue --broker-only` for configuration and counts. After
   the next full catalogue sync, run `just verify-queue` for the exact file,
   owners and links. These are read-only checks. Use the portal walkthrough
   above to check caller visibility and return to the smoke API's HTTP tabs.
5. With an empty queue, run `just run-receipt prove`. Look for one stored
   request while the worker is away, a first delivery interrupted after the
   result commits, a duplicate on delivery two with the same ID, an
   acknowledgement and zero stored, pending and unacknowledged messages.

For a manual check, run `just run-receipt publish`, repeat the install and
verify the request remains pending. Preview removal while it is pending.
Then run `just run-receipt work` once and verify again. The
[example guide](../examples/payments-receipts/README.md) explains retries.

## Install the optional development runner

After `just verify-queue` passes, preview the private route for **Try Out**.

```bash
just install-receipt-runner --dry-run
just install-receipt-runner --apply
just verify-receipt-runner
```

Check for five objects. The Payments development cell gets a NetworkPolicy,
an immutable ConfigMap, a Deployment and a private Service. An ExternalName
Service in the control plane points Backstage at that cell. Verification
checks the catalogue, isolation and contract digest, then checks broker
health from Backstage without publishing.

In **APIs → Payment receipts → Try Out**, use the synthetic example and
send once. A processed result confirms delivery to the isolated development
worker and its acknowledgement. Repeating the same pair of identifiers
returns a duplicate while the runner retains the result. Use a fresh request
ID for a different payment. If the result is uncertain, check the runner
before choosing whether to repeat the same example.

Only Backstage can reach the adapter on TCP 8080 under the policy. It
accepts the two reviewed fields and has no outbound network access.
The Pod runs its own JetStream on loopback. Its in-memory `TRY` stream
holds one message. Consumer `RUN` explicitly acknowledges a recorded result.
The subject matches the shared example, whose stream and consumer are
`RECEIPTS` and `WORKER`. Test results are temporary. Restarting the runner can clear duplicate detection.
This exercises the real channel and worker logic without consuming or
adding work on Platform's queue. Use `just run-receipt prove` for the
shared queue and its delivery guarantees.

## Boundaries and recovery

- One replica, one file-backed stream, one durable pull consumer, one request
  in flight. Retention ends after 24 hours. The stream rejects new work at
  32 messages or 32 KiB and limits a message to 1 KiB. Each local-path
  claim requests 128 MiB. A single node offers no failover. The worker's
  small SQLite result table persists until its claim is removed.
- Only the two labelled Payments development Pods can enter the broker's
  TCP 4222 Service under the grant. [Mutual TLS](https://docs.nats.io/learn/security/encryption)
  checks the private DNS name and maps a client certificate to a
  [restricted role](../platform/queue/nats.conf). The operator provisions
  through a temporary loopback forward. Its key stays out of both projects.
  Never copy or print the Secrets. Drain and recreate with fresh storage
  **before the one-year certificates expire**. The retained set belongs to
  the original cell, project and environment UIDs. Withdraw with storage
  deletion before replacing either project.
- Three deliveries, two seconds to acknowledge. Invalid work yields only a
  sequence and delivery count. If `stored` remains positive with `pending=0`
  and `unacked=0` after the last attempt, investigate exhausted work. It
  occupies capacity until expiry. There is no purge, automatic retry loop
  or dead-letter service. If the broker is unavailable, restore it and check
  counts before attempting removal.

## Withdraw the example

If the runner is installed, withdraw it first. Do this before replacing
its immutable source too, using the checkout that installed it.

```bash
just remove-receipt-runner --dry-run
just remove-receipt-runner --apply
```

This removes the private route and temporary results. It leaves the
shared queue, pending messages, catalogue and application data in place.

Run `just remove-queue --dry-run`, drain remaining valid work, then run
`just remove-queue --apply`. Removal refuses stored work and rechecks after
closing the grant. Ordinary removal keeps both claims and the bound certificate
set for reinstallation. To discard these too, preview and apply with
`--delete-storage` on a verified, drained installation. If already withdrawn,
reinstall with the retained claims first. This erases the synthetic results.

After a full import, check the API and its extra links have gone and the HTTP
API remains. Withdrawal leaves the projects, smoke service, releases and portal
image alone. The separate [stock restore](portal.md#restore-the-stock-portal)
changes only the portal image. It leaves a running queue in place.
