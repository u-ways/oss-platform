## MODIFIED Requirements

### Requirement: Ownership boundaries

For a declared team the controller MUST adopt a same-named namespace and reconcile
its access binding and identity-provider group. It MUST leave unmarked objects of
undeclared teams alone. Removal SHALL require a name starting with `team-` and an
ownership mark. Namespaces and access bindings need the managed-by label or team
annotation. Groups need the platform marker in their description.

#### Scenario: An unmanaged namespace is left alone

- **WHEN** a namespace `team-legacy` without the managed-by label or team annotation exists and no
  team `legacy` is in the snapshot
- **THEN** it is never deleted or modified

#### Scenario: A hand-made namespace for a declared team is adopted

- **WHEN** a namespace `team-payments` exists without labels and the team `payments` is in the
  snapshot
- **THEN** the next pass adds the ownership labels and annotations and the scaffolding

#### Scenario: An existing group matches a declared team

- **WHEN** the published snapshot declares `payments` and the existing group
  `team-payments` carries no ownership marker
- **THEN** the controller adopts the group and reconciles its membership
