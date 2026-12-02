# ADR 014: Register apps through the OpenChoreo API with the caller's own login

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-02 | u-ways | u-ways | none |

## Problem statement

`osp` runs on a developer's workstation and must create and update OpenChoreo Components and
Workloads, read release bindings and check permissions. The workstation reaches the server only over
ssh, with every platform UI and API on an `ssh -L` tunnel to `127.0.0.1` (ADR 004); the control-plane
gateway is port 8180 in the port registry. OpenChoreo v1.3.3 serves a REST API with create, read,
update and delete for components and workloads, cursor pagination and `POST /api/v1/authz/evaluates`
([API spec at v1.3.3](https://github.com/openchoreo/openchoreo/blob/v1.3.3/openapi/openchoreo-api.yaml)),
and `occ login` keeps a PKCE or client-credentials login in `~/.openchoreo/config`, refreshing an
expired token on use under its own lock
([occ's config storage at v1.3.3](https://github.com/openchoreo/openchoreo/blob/v1.3.3/internal/occ/cmd/config/storage.go)). Checked live on 2026-12-02: a team member's token
(`groups: [team-payments]`) may evaluate its own permissions, create, update and delete Components
and Workloads in `team-payments`, and is denied in `team-catalogue`.

## Decision

`osp` calls the OpenChoreo REST API over the existing tunnel with `httpx`, as the developer: it
reuses the current `occ login` (or `OSP_OPENCHOREO_TOKEN`), stores no credential, and lets `occ`
refresh an expired token by running one `occ` command. Before sending any token it fetches the API's
RFC 9728 protected-resource metadata without credentials and refuses a URL that does not answer with
OpenChoreo's shape. It asks `authz/evaluates` for every action a run needs before changing anything.

## Reasons for the decision

Acting as the developer keeps OpenChoreo's authorisation and audit meaningful: the team's role
bindings decide what `osp` may do, and the API's log shows who did it. The REST API is typed and
testable with recorded replies, and the identity check means a token never reaches a stray local
service listening on the tunnel's port.

| Alternative | Reason not chosen |
| --- | --- |
| `occ` as a subprocess for every call | The v1.3 reference documents no machine-readable output for listing, so `osp` would parse text and occ's wording |
| `kubectl` over ssh on the server | Bypasses OpenChoreo's authorisation and audit, and needs cluster-admin credentials for a developer action |
| A client-credentials token from a cluster Secret | Every action would run as one service account, so team role bindings and the audit log would not apply |
| A built-in PKCE flow | About 150 lines of security-sensitive code duplicating `occ login`, and a second token cache to protect |

## Consequences

**Positive:**

- A developer's rights in the portal, `occ` and `osp` are the same rights.
- `osp` keeps no secrets; a denied action fails before the first change, naming the action and namespace.

**Negative:**

- `osp` needs the tunnel and an `occ login` (`osp doctor` checks both).
- A transfer between teams needs rights in both namespaces: a member of both groups, a platform
  engineer or the admin.

**Neutral:**

- Automation uses the same path with `occ login --client-credentials` or `OSP_OPENCHOREO_TOKEN`.

## Related documents

- OpenSpec change `add-osp-cli` (design D2, D3 and D14) and the `osp-cli` capability.
- [`docs/osp-cli.md`](../osp-cli.md), [ADR 004](004-bind-platform-ports-to-loopback.md),
  [ADR 015](015-register-each-app-as-a-component-in-its-teams-project.md).
- [RFC 9728: OAuth 2.0 Protected Resource Metadata](https://www.rfc-editor.org/rfc/rfc9728).
