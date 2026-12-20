## MODIFIED Requirements

### Requirement: Same URLs on the workstation and in the cluster

The console, API and ThunderID SHALL use port 8180, the observer port 11080 and applications port
19080, with the same host names and ports on the workstation, on the server and inside the cluster,
for every issuer, redirect URI, public URL and resource identifier. Server-to-server calls that
upstream sends to in-cluster Services MAY keep those Service URLs and ports. URLs on the gateway
host names and on loopback hosts MUST NOT use port 8080.

#### Scenario: Rendered URLs

- **WHEN** `just check-openchoreo` inspects the rendered releases, and the values files and
  manifests under `platform/openchoreo/` apart from the vendored upstream files
- **THEN** it fails on any `openchoreo.localhost` or `openchoreoapis.localhost` URL that does not use
  its gateway's port (8180, 11080 or 19080), and on any `localhost` or `127.0.0.1` URL other than the
  three client callbacks of `occ` and the interactive MCP clients, OpenBao's in-pod API address
  `http://127.0.0.1:8200` and the exact workstation Teams link `http://127.0.0.1:8765/` in the
  portal configuration
- **AND** it passes an in-cluster Service URL such as
  `http://openchoreo-api.openchoreo-control-plane.svc.cluster.local:8080`

#### Scenario: The API validates against the public issuer

- **WHEN** `just check-openchoreo` reads the rendered API configuration, and `just verify-openchoreo
  api` then calls the API with an automation token
- **THEN** the configured JWKS URL is `http://thunder.openchoreo.localhost:8180/oauth2/jwks` and the
  API accepts the token

## ADDED Requirements

### Requirement: Teams link in the portal

The pinned portal SHALL offer a Teams link to the workstation view through supported
configuration. The link SHALL convey no authority or credentials. The view SHALL link back
to the portal and use the same Teams API as `osp` for a refreshing table, a creation form
and deletion with a preview and typed confirmation for the displayed team and namespace.

#### Scenario: Follow the Teams link

- **WHEN** a signed-in operator follows Teams with the companion running
- **THEN** the view offers pairing, shows the team phases after pairing and links back to OpenChoreo

#### Scenario: Delete from a stale view

- **WHEN** an operator confirms the name after the displayed revision has changed
- **THEN** the request fails with a refresh instruction and the replacement remains untouched
