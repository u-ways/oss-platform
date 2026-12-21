## MODIFIED Requirements

### Requirement: Team lifecycle is proven end to end

`just prove-capstone` SHALL run the team-tenancy lifecycle proof between the golden path and the
drill and record its rows and timings in the proof report.

#### Scenario: Throwaway team appears, disappears and is repaired

- **WHEN** `just prove-capstone` runs on a healthy platform
- **THEN** its `team-lifecycle.*` rows show the namespace, project, access binding and group
  within 30 s of publication and a deleted, still-declared namespace restored within 30 s
- **AND** within 30 s of publishing the removal, the access binding and group are gone
  and namespace deletion has started
- **AND** the proof waits up to another 180 s for namespace NotFound and reports the
  measured time separately

### Requirement: Demo preparation

`just prepare-demo` SHALL bring production to the demo's start state, check the portal,
Grafana, Rollouts dashboard and application gateway through their tunnels, run the fast
verify layers and print what is not ready. The script SHALL cover the local Teams
companion and the observer's preflight separately.

#### Scenario: Tunnel not open

- **WHEN** the Grafana tunnel is not open at prep time
- **THEN** the output marks Grafana as not ready, prints the command that opens it, and exits 1
