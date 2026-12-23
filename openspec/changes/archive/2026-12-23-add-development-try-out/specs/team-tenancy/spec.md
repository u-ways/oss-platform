## MODIFIED Requirements

### Requirement: Cell network isolation

Each team cell SHALL deny ingress by default. The project type SHALL add only the
canonical Prometheus allowance. OpenChoreo endpoint visibility governs component and
gateway traffic. Component types MAY add Prometheus-only allowances. Outside the project
type, verification SHALL allow only two grants in development. The two
Payments clients can reach the Platform broker on TCP 4222, and only
Backstage can reach the Payments runner on TCP 8080.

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

#### Scenario: Check the optional message runner

- **WHEN** the development runner is installed
- **THEN** only Backstage in the control plane can connect to its private HTTP port
- **AND** an altered peer, extra port, other cell or overlapping ingress fails verification
- **AND** the runner has no external egress grant and cannot reach the shared broker
