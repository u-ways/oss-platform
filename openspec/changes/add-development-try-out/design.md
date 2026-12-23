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
