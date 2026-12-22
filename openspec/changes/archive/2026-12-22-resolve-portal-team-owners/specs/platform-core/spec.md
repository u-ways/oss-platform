## ADDED Requirements

### Requirement: Portal organisation file

The control plane SHALL seed ConfigMap `portal-team-groups` in `openchoreo-control-plane`
with an `org.yaml` containing the stock `openchoreo-users` Group and mount it read-only at
`/app/catalog-entities` as a directory. It SHALL preserve the stock catalogue locations,
templates and any team Groups already published.

#### Scenario: Install before team tenancy

- **WHEN** the control plane is installed without the teams controller
- **THEN** the portal can load its default owner from the mounted file and retains its templates

#### Scenario: Repeat the installation

- **WHEN** the control plane is installed again after teams have been published
- **THEN** the organisation file still contains the default owner and the published teams
