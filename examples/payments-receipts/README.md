# Request one synthetic receipt

The [AsyncAPI 3.0.0 contract](asyncapi.yaml) describes the publisher. Its
`requestReceipt` operation sends `ReceiptRequested` to
`payments.receipt.requested.v1`. The worker pulls from the same durable
consumer on each run. Both are broker clients with no incoming endpoints.

Both services use [receipt.py](receipt.py). For `receipt-publisher`, start
at `publish()`. For `receipt-worker`, start at `work()` and follow `record()`.
They share [contract validation](contract.py) and [tests](test_receipt.py).
The [Try Out runner](../../platform/queue/try_out.py) uses the same validator
and result handling on its own development broker.

Run `just check-queue` to validate the file and clients and `just test-queue`
for the disposable delivery proof. After an authorised
[development installation](../../docs/queue.md), try the following.

```bash
just run-receipt publish receipt-0123456789abcdef
just verify-queue --broker-only
just run-receipt work
just verify-queue --broker-only
```

A JetStream acknowledgement supplies the sequence number. If storage is
unconfirmed, retry the **same request ID**. The broker remembers IDs for
two minutes. The worker validates the [payload](contract.py), commits the
synthetic result once per request ID to SQLite and then acknowledges. A
redelivery reports a duplicate without inserting another result. Use
`just run-receipt publish` without an ID for a new synthetic request.

## Change the contract

Edit the one application file. It uses the JSON subset of YAML, one local send
operation, a closed two-field schema and a synthetic example. Keep the file
within 8 KiB. The validator refuses external references and unsupported shapes.
Both services use [receipt.py](receipt.py). For `receipt-publisher`, start
at `publish()`. For `receipt-worker`, start at `work()` and follow `record()`.
They share [contract validation](contract.py) and [tests](test_receipt.py).
The [Try Out runner](../../platform/queue/try_out.py) uses the same validator
and result handling on its own development broker.

Run `just check-queue` and `just build-portal --catalogue` to check the actual
pinned importer, AsyncAPI parser and permissions. For an approved update,
rebuild and preview the portal, reapply the queue and verify the next import.
The API keeps the same reference, `api:team-payments/payment-receipts`.
