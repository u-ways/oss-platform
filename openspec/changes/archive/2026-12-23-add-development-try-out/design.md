# Development is the only execution target

## Interaction

Use the existing entity and its permission and digest checks. Give Definition
a structured, readable operation, channel, direction, required fields, constraints
and synthetic example, with optional raw source. Try Out should feel at home
beside the existing HTTP console. Show Development prominently and leave out
environment selectors. Keep the task short enough to use in a discussion.
Only an explicit action sends. Explain that no real receipt is sent. Keep input
local to the page, reset after identity changes and offer a deliberate copy
action for safe examples and results. Never write to the clipboard automatically.

## Execution boundary

Use the existing pinned OpenChoreo 1.3.3 portal and NATS Server 2.15.4
development installation. Require a signed-in, authorised caller at the server.
Validate the same AsyncAPI 3.0.0 message contract on both sides. Bind the
destination, identity and operation at the server. No broker credentials,
caller-chosen endpoint, arbitrary subject or shell command belongs in the browser.
Do not forward the user's credentials to the broker. Bound the work and fail
closed. A demonstration must not consume another developer's pending request.
A broker acknowledgement proves storage only. Do not show a worker result
without evidence for that exact message. Never retry an uncertain send silently.

A generic WebSocket console would need a public broker listener and credentials.
A browser simulation cannot verify actual delivery. Keep a useful local validation
path as well as a real, tightly scoped development action.

## Isolated receipt runner

Resolve the Payments development cell from current project and environment
bindings. A control-plane ExternalName points only to the private Service in
that cell. A NetworkPolicy accepts the Backstage pods on TCP 8080 and denies
outbound traffic. The adapter runs with a second copy of the pinned NATS
server listening only on Pod loopback. This allows the exact application
channel to be exercised without taking a delivery meant for another worker.
A separate consumer on the shared work queue could compete for existing work.
The adapter uses the application's validator and result transaction. The
runner's temporary state disappears with the Pod. It mounts no credentials.

## Signed-in operation

The catalogue module registers one POST at `/api/catalog/osp/receipts/try`.
[Backstage HTTP authentication](https://backstage.io/docs/backend-system/core-services/http-auth/)
requires a user principal. Resolve the active receipt API and publisher with
the caller's permissions on each submission. The right to inspect both grants
access to this isolated synthetic exercise only. Deny missing or stale entries.
The route accepts only the two synthetic identifiers from the reviewed schema,
a matching definition digest and the portal origin. Limit the body, concurrency
and duration. Send a fresh request to the private Payments development runner
with only the identifiers and contract digest. Reject redirects and malformed
or mismatched responses. Keep no message history. Never forward browser
credentials or the destination from the request.

Use a dedicated local JetStream and worker in the development test Pod so
a discussion cannot drain pending work or fill the shared queue. Label the
result as an isolated development test. The shared operator proof remains
the way to test persistence and redelivery across restarts.

## A conversation across tabs

A team can switch to chat and return. Recheck the caller and permissions as
usual and retain only a valid synthetic example and its outcome in memory
for that user on that page. A link opens a fresh example. Putting IDs in a
link would leak draft data to history and make an old result easy to mistake
for a new delivery. Offer explicit copy actions instead.

## Native HTTP and GraphQL

Reuse the signed-in service view's provider, release and gateway evidence.
Require one public development route for this endpoint on the selected
release. A saved environment, the first deployment and a declared server
are all insufficient evidence. Keep Definition readable when the check fails.

Give Swagger a self-contained copy with its servers fixed to that route.
Check the final request after parameter expansion and reject redirects.
Give GraphiQL a fixed fetch target and require a usable schema before mounting
the editor. Retain manual API key and bearer headers. A configurable OAuth
client credentials URL would let the console contact an unrelated server.
Keep that flow out of Try Out. Copyable examples on the service page still
describe the selected release and never execute there.

## API tab responsibilities

Overview answers who provides and uses the API and what it is for. Put
the broker relationship there for messages. Definition answers what
developers can send and expect. Show operations and their fields before
the original source, even if there is no running development deployment.
Keep examples on service pages in the context of their selected release.
Try Out answers what happened when a developer ran an operation. Keep
input hints close to controls, hide unrelated schema lists and let users
return to the contract. A full embedded Swagger console on Definition
would duplicate execution controls and introduce a second way to send.

## Identify the target

Display the exact verified development URL, service, endpoint and release.
For a message, show the reviewed subject and the private runner's queue
details. Its loopback address is local to the Pod and would misdirect a
developer copying it on their workstation. Let them copy the subject
instead. Name the test stream and consumer explicitly to distinguish
them from the shared example.

## Client source

These are two roles in the same small example and share their contract,
implementation, tests and delivery. Keep them together. Record the GitHub
repository and source location on the Components so the links work even
without a bound release. Link the reviewed file on the main branch, keeping
deployed identity and build evidence separate. Do not infer source from a
component name or construct links from unchecked URLs.
