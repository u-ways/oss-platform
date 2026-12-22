# Resolve team owners in the portal

## Why

The portal catalogue contains only `group:default/openchoreo-users`. Five team owner links
across three Systems, one Component and one API have no matching Group. The portal skips its
ThunderID provider and `just verify-teams` always skips the check.

## What changes

Publish one catalogue Group for each managed team namespace through the portal's existing
organisation file. Check that the portal ingests the groups and resolves team owners.
User profiles, group membership, sign-in and access policy are outside this change.

## Capabilities

### Modified capabilities

- `platform-core` mounts the organisation file and preserves the built-in catalogue.
- `team-tenancy` maintains team Groups and checks live owner links.

## Impact

The control plane creates one ConfigMap. The teams controller can read and patch that
ConfigMap. The portal keeps its existing image and templates.
