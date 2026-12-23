## 1. Build the service views

- [x] 1.1 Add the scoped overview with fixture tests for owner and build links, missing
  catalogue metadata, denied reads and a changed selection. Run `just check`.
- [x] 1.2 Compare bound releases with tests for a schema-only change, configuration
  redaction, an unbound environment and a parked Deployment. Run `just check`.
- [x] 1.3 Add the API explorer and test the gateway prefix, authentication examples,
  missing schemas and unsafe destinations without network access. Run `just check`.
- [x] 1.4 Add the service timeline with tests for correlated events, incomplete history
  and unknown actors. Run `just check`.

## 2. Verify the service journey

- [x] 2.1 Document the views in `docs/portal-services.md`. Exercise the module through
  the shared shell contract with fixtures for two teams, checking context and links
  across all four views. Run `just check`.
- [x] 2.2 Connect authorised history and reviewed public CI workflows. Test scope,
  partial data, anonymous reads, conflicting sources and matching runs. Run `just check`.
