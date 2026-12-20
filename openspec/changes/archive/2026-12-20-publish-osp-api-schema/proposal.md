# Publish HTTP API definitions through osp

## Why

The FastAPI template names its OpenAPI document in `workload.yaml`. `osp` drops that reference,
so the portal lists the Component but has no API definition to display.

## What changes

Resolve each HTTP endpoint's `schemaFile` when creating or updating its Workload. Leave endpoints
without a reference unchanged. This change does not generate schemas or alter the portal.

## Capabilities

### Modified capabilities

- `osp-cli` gains support for repository-relative OpenAPI documents.

## Impact

The CLI reads the referenced file from the app repository. Existing apps pick up the definition
on the next `osp app create` run.
