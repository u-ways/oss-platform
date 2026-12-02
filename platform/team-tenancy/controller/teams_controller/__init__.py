"""The teams controller of oss-platform (OpenSpec change add-team-tenancy).

Teams are files (teams/<name>.yaml); `just apply-teams` publishes them as one canonical snapshot
(the ConfigMap oss-platform-teams/teams-source), and this package reconciles that snapshot into
OpenChoreo namespaces, environments, projects, bindings and access bindings, and ThunderID groups,
one level-triggered pass every 10 s. Standard library only; it runs on a pinned upstream Python
image with its code mounted from a ConfigMap, on the server's python3 for render-source and
validate, and in CI for the unit tests.
"""

FIELD_MANAGER = "oss-platform-teams"
MANAGED_BY_LABEL = "app.kubernetes.io/managed-by"
MANAGED_BY = "oss-platform-teams"
TEAM_LABEL = "oss-platform.dev/team"
TEAM_ANNOTATION = "oss-platform.dev/team"
SOURCE_HASH_ANNOTATION = "oss-platform.dev/source-sha256"
APPROVAL_ANNOTATION = "oss-platform.dev/approve-mass-removal"
GROUP_MARKER = "managed-by=oss-platform-teams;"
