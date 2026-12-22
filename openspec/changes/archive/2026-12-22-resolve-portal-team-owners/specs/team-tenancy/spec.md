## MODIFIED Requirements

### Requirement: Portal team groups

Team projects SHALL carry the portal owner `group:default/team-<name>`. The controller SHALL
publish the default `openchoreo-users` Group and one Group per observed managed team namespace
in `portal-team-groups`. It SHALL publish only group names and required Group fields, without
users or membership data. These entries SHALL grant no access.

#### Scenario: The owner is set for the portal

- **WHEN** the team `payments` has been reconciled and the catalogue has refreshed
- **THEN** its project carries `backstage.io/owner: group:default/team-payments` and that Group exists

#### Scenario: A held team keeps its Group

- **WHEN** the team file is removed but the controller retains the namespace for its Components
- **THEN** its Group remains until the managed namespace disappears

#### Scenario: The portal gap is reported, not hidden

- **WHEN** the portal has no ThunderID catalogue sync and a team owner has no matching Group
- **THEN** `portal-groups` reports FAIL and names the missing Group

### Requirement: Least-privilege controller

The controller's service account SHALL be limited to the verbs and resources it needs (namespaces,
the OpenChoreo kinds it manages, resource quotas, events and its own ConfigMaps) and MUST NOT be
able to create workloads or pods, exec into pods, or read Secrets. For ConfigMaps in
`openchoreo-control-plane` it SHALL have only `get` and `patch` on `portal-team-groups`.

#### Scenario: The controller cannot create a Deployment or exec

- **WHEN** `kubectl auth can-i` is asked for `create deployments -n team-payments` and
  `create pods/exec -n oss-platform-teams` as `system:serviceaccount:oss-platform-teams:teams-controller`
- **THEN** both answers are `no`

#### Scenario: Only the portal group file can be maintained

- **WHEN** the controller's ConfigMap permissions are checked in `openchoreo-control-plane`
- **THEN** it can get and patch `portal-team-groups` but cannot create or delete it, list
  ConfigMaps or patch any other ConfigMap

## ADDED Requirements

### Requirement: Verify portal owner links

The `portal-groups` check in `just verify-teams` SHALL read the portal catalogue without
changing it, require the default Group and the exact set of team Groups, and fail on any
unresolved team owner. An unreadable catalogue SHALL fail the check. It MUST never skip.

#### Scenario: Verify the processed catalogue

- **WHEN** the catalogue contains the default Group and exactly the managed team Groups and
  every team owner resolves
- **THEN** `portal-groups` reports PASS

#### Scenario: Missing or stale catalogue data

- **WHEN** the catalogue cannot be read, a required Group is missing, a stale team Group remains
  or a System, Component or API references a missing team owner
- **THEN** `portal-groups` reports FAIL with the reason and verification exits non-zero
