## 1. Keep the investigation in context

- [x] 1.1 Map permitted binding, tree and event fields and supported evidence links in
  `docs/portal-operations.md`. Add a scoped reader in `platform/portal/operations/`
  and fixture tests in `tests/portal/operations/` for unknown and ambiguous selections,
  denied and unreachable sources, scope changes, late replies and sensitive fields.
  Run `just check`.
- [x] 1.2 Add the primary failure, next check and links to supporting evidence. Test
  image pull failures, admission denials, repeated and unrelated warnings, missing
  causes and retained filters with the shell and release interfaces stubbed.
  Run `just check`.

## 2. Explain production and architecture

- [x] 2.1 Present rollout steps, revisions and readiness alongside the release link.
  Test a paused four-pod canary, a parked Deployment, ambiguous Rollouts, a missing
  service module and a development Deployment. Run `just check`.
- [x] 2.2 Show analysis and recovery evidence. Test idle and missing counters, a failed
  scrape, low success rate, query errors, a pending sample, an abort and stable
  recovery with an unchanged binding. Run `just check`.
- [x] 2.3 Add keyboard navigation through declared and observed relationships into
  diagnostics. Test linked resources, missing and conflicting observations, and
  unrelated resources with shared labels. Run `just check`.

## 3. Prove the journeys

- [x] 3.1 Add isolated browser tests for the three journeys and negative cases,
  including request assertions for scope and read-only access. Test with synthetic
  responses before integrating the shell. Run `just check`.
- [ ] 3.2 Exercise the integrated browser paths from the service release and back.
  Test keyboard access and a change of environment. Record sanitised browser evidence
  and any unavailable sources in the guide, distinguishing fixtures from signed-in
  observations of `osp-smoke-api`. Do not induce a failure or rollout. Run `just check`.
- [ ] 3.3 Read service metrics with the caller's permission. Test sample times,
  missing evidence and separation from candidate traffic. Run `just check`.
