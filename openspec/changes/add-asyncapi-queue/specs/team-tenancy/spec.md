## MODIFIED Requirements

### Requirement: Cell network isolation

Each team cell SHALL deny ingress by default. The project type SHALL add only the
canonical Prometheus allowance. OpenChoreo endpoint visibility governs component and
gateway traffic. Component types MAY add Prometheus-only allowances. Outside the project
type, verification SHALL accept only one additional broker grant, from the two verified
Payments development clients to the Platform development receipt broker on TCP 4222.

#### Scenario: Another team cannot reach the service

- **WHEN** a pod in a `catalogue` development cell connects to a service in a `payments`
  development cell
- **THEN** the connection fails: it is refused or times out (k3s's policy controller refuses it)

#### Scenario: Another project of the same team cannot reach a project-only endpoint

- **WHEN** a pod in another project's cell of the same team and environment calls an endpoint with
  project visibility
- **THEN** the connection fails: it is refused or times out

#### Scenario: The same project and Prometheus can reach the service

- **WHEN** a pod in the same cell calls the endpoint, and Prometheus scrapes the component pod
- **THEN** the endpoint answers, the scrape target reports `up == 1`, and the pod stays Ready

#### Scenario: The type adds only the two policies

- **WHEN** the `team-project` type is rendered offline
- **THEN** its only NetworkPolicies are `deny-ingress-by-default` and an `allow-prometheus-scrape`
  whose spec equals the observability layer's canonical file

#### Scenario: Check the optional development queue

- **WHEN** the operator checks cell isolation after installing the queue
- **THEN** the exact broker grant in Platform development passes
- **AND** changing its namespace, workload selector, protocol or port fails the check
