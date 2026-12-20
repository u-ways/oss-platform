## ADDED Requirements

### Requirement: Publish HTTP endpoint schemas

For each HTTP endpoint with a `schemaFile` in `workload.yaml`, `osp app create` SHALL read the
repository-relative file at the same commit as the image and descriptor and include it in the
Workload as an inline OpenAPI schema. It SHALL reject invalid paths and missing files before
writing the Workload.

#### Scenario: Publish a referenced definition

- **WHEN** the `http` endpoint references `docs/api/openapi.json`
- **THEN** the created or updated Workload identifies `spec.endpoints.http.schema` as OpenAPI
  and its `content` holds the document from that commit

#### Scenario: Invalid or missing reference

- **WHEN** the reference is absolute, escapes the repository or points to a missing file
- **THEN** `osp` reports the invalid reference and exits with code 1 without writing the Workload

#### Scenario: No definition supplied

- **WHEN** an HTTP endpoint omits `schemaFile`
- **THEN** its Workload endpoint has no `schema` field
