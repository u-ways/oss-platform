## MODIFIED Requirements

### Requirement: Images come from public registries

The foundation SHALL NOT create an image registry, a registry mirror or a pull-through cache.
Workloads SHALL pull images from their public upstream registries, with the sole
portal exception of the explicit lab preview below. Application images SHALL be
pulled anonymously from GHCR without image pull secrets. Adding a registry or cache
requires a new change that modifies this requirement.

#### Scenario: No registry objects

- **WHEN** the cluster has been created
- **THEN** no registry container is labelled with the `oss-platform` cluster and the node has no
  registry mirror configuration

#### Scenario: Anonymous GHCR pull

- **WHEN** the probe Deployment, whose image is a public GHCR image pinned by digest, is applied
  without image pull secrets
- **THEN** its pod becomes Ready

#### Scenario: Rehearse the enhanced portal

- **WHEN** an operator explicitly previews a tested portal build on the lab cluster
- **THEN** the platform MAY relay that exact image through the delegated connection
  and import it into the single node after verifying its identity
- **AND** this requires no registry, credentials or permanent chart override and
  leaves the public image as the stock installation and rollback target
