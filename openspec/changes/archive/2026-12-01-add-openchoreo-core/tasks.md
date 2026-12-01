# Tasks

Every task ends with `just check` green on the workstation, and live tasks also with the named
`just verify-openchoreo` check passing on the server. A live check is only expected to pass once
the phases it depends on exist; each task names that dependency. Spike outcomes go under "Spike
outcomes" in `design.md` before the tasks that depend on them start.

## 1. Contracts and spikes

- [x] 1.1 Confirm the consumed contracts against the merged `bootstrap-repository` and
  `add-platform-foundation`, and the planned `add-observability`, `add-policy-guardrails`,
  `add-team-tenancy`, `add-osp-cli` and `add-capstone-demo`: versions.env format and the checksum
  suffix (`_LINUX_AMD64`, which bootstrap's `check-versions` enforces; this change adds no
  platform-suffixed key), the helm
  and occ keys (C0), tool groups and per-tool installs, the server recipe shape and
  `check-justfile`, that `check-tests` runs `bats --recursive tests`, the `scripts/lib` function names,
  the registry's nine columns and its `openchoreo`/`observer`/`apps` rows, the hairpin target,
  `PROBE_IMAGE`, the metrics module's pod names, the guardrails verify label, the team-tenancy
  derived Secret and the capstone bring-up and registry names. Record any difference and the
  adjusted name in design.md; verify `openspec validate add-openchoreo-core --strict` still passes.
- [x] 1.2 Spike: on the foundation's cluster, install every chart of this layer by hand with draft
  values and the foundation's pinned helm 4.3.2 (ports 8180/11080/19080, TLS off, remote connect
  off), upgrade each once with unchanged values, and record whether any pod restarted and whether
  Helm 4's server-side apply, ThunderID's hooks and `lookup` behave. Name the `cluster-gateway-ca`
  case: with the control-plane release on `--server-side=false`, copy the CA with the forced apply,
  upgrade, and record that the ConfigMap still holds the PEM; record what a server-side upgrade
  does instead. Confirm OpenSearch becomes Ready and writes with `enableInitChown: false`. Verify by
  the recorded `helm list`, pod restart counts and ConfigMap contents, and apply the D2 fallback if
  needed.
- [x] 1.3 Spike: prove ThunderID's setup Job resolves `{{ .OC_* }}` from `setup.secretEnv` and
  `{{ .PUBLIC_URL }}` from `setup.sh`, that `setup.admin.passwordRef` replaces the generated console
  password (no `thunder-admin-credentials` Secret; the console accepts our value), that
  self-registration is off, that `POST /flow/execute` with `credentials_auth` for the CLI
  application returns `COMPLETE` for the right password and `ERROR` for `Admin@123`, and how the
  system application gets a management API token (its `resource` parameter); record the request
  shapes, or switch to the D8 and identity-check fallbacks.
- [x] 1.4 Spike: prove the foundation's hairpin carries the OIDC paths on 8180 and 11080 (portal
  sign-in completes, the API accepts a ThunderID token, the observer reaches the API), and record
  the Backstage path that starts the `openchoreo-auth` sign-in and the redirect it returns; verify
  with a browser sign-in through `just open-tunnels openchoreo observer` and an authenticated API
  call, or adopt the per-host Service rewrite fallback in design.md.
- [x] 1.5 Spike: install OpenBao with a generated dev root token passed through a 0600 values file,
  `postStart` using `$VAULT_DEV_ROOT_TOKEN_ID`, the writer role bound to `external-secrets-openbao`
  only, and `bao token revoke -self` at the end; verify ClusterSecretStore `default` is Ready, an
  ExternalSecret syncs a value written through Kubernetes auth, a secret created through
  OpenChoreo's secret management resolves (on the draft control plane from 1.2), `bao token
  lookup` fails for both `root` and the generated token, and all of it holds again after
  `kubectl delete pod openbao-0`;
  otherwise take the D7 fallback.
- [x] 1.6 Spike: apply the vendored defaults with the `allowedWorkflows` patch, Project `smoke`
  with only a development binding, and the podinfo Component and Workload through `occ apply` as
  `oss-platform-automation`; record the cell namespace name and labels, the HTTPRoute host and path,
  the observer logs query and the `occ auditlogs` record, or adopt the D11 fallbacks.
- [x] 1.7 Spike: in an empty `HOME`, find the `occ` commands that set the control plane URL and a
  client-credentials login, and record the MCP handshake (session header, JSON or event-stream
  answers) for both MCP servers; verify `occ project list --namespace default` and `tools/list`
  work by hand.
- [x] 1.8 Spike: measure the layer's working set after the smoke component has served traffic
  (`kubectl top pods` over the system namespaces), and check the `excludedPods` pattern against the
  pod names add-observability's module creates (install it by hand if needed); record the total
  and top five pods and apply the D5 decision rule if it exceeds 6144 MiB.
- [x] 1.9 Spike: run the draft install a second time and record any pod that restarts and why, and
  the `resourceVersion` of every credential Secret; change one OpenBao value, re-run twice and
  verify the first re-run replaces `openbao-0` and the second keeps its UID. Then reset with
  `just delete-cluster` and `just create-cluster` and verify the cluster is empty of OpenChoreo
  objects before group 2 starts.
- [x] 1.10 Spike: on OpenSearch 3.3.0 as the logs module installs it, list
  `_plugins/_security/api/internalusers`, try each credential from the image's demo
  `internal_users.yml`, record whether the demo admin certificate is installed, and try port 9200
  from a pod in `oss-platform-probe`; record the users and passwords for `published-defaults.txt`
  and choose D5's option if any demo user other than `admin` exists.

## 2. Pins, tooling and scaffolding

- [x] 2.1 Add the `# --- openchoreo-core ---` block to `versions.env` with every variable and
  checksum from the design's Versions table (bare versions; no helm or occ key), and
  `tests/openchoreo/pins.bats` proving a missing or malformed pin, or a second `HELM_VERSION`, fails
  `just check` with the variable's name.
- [x] 2.2 Add `helm` to `TOOLS_CHECK` (the foundation already pins it and puts it in
  `TOOLS_SERVER`) and bootstrap's pinned `yq` to `TOOLS_SERVER` (the install phases use it on the
  server); verify `just install-tools` installs helm on the workstation and `helm version --short`
  reports v4.3.2 from the tool store, and that after `just setup-server` the server's `yq --version`
  reports `YQ_VERSION` from `~/.local/bin`, not the system copy.
- [x] 2.3 Write `scripts/openchoreo/lib.sh` with `fetch_chart` (pull into
  `~/.cache/oss-platform/charts/`, verify sha256, add the `v` for cert-manager and kgateway, print
  the archive path) and `fetch_gateway_api`; add `tests/openchoreo/lib.bats` with stub helm and
  curl proving a checksum mismatch exits non-zero, names both checksums and leaves nothing for the
  caller to apply.
- [x] 2.4 Write the `install-openchoreo.sh` skeleton (phase dispatch in the fixed order, `load_versions`,
  `require_cluster`, lock file, per-phase logging and timeout reporting) and the `verify-openchoreo.sh`
  skeleton (named checks through `report.sh`); add `just/openchoreo.just` with the delegated
  `install-openchoreo` and `verify-openchoreo` recipes and their entry points
  `scripts/openchoreo/install-openchoreo.sh` and `scripts/openchoreo/verify-openchoreo.sh`; add
  `tests/openchoreo/install-openchoreo.bats` with stub kubectl and helm proving phase order, single-phase runs
  and that a failing phase stops later ones, and `tests/openchoreo/verify-openchoreo.bats` proving every check
  runs after a failure. Verify `just check-lint` accepts the recipes.
- [x] 2.5 Write `render.sh` (verified archives, `helm template --kube-version` from `K3S_IMAGE`,
  `platform/openchoreo/render/values-openbao-render.yaml`, output to `.render/openchoreo/`) and
  `check-render.sh` (image tags including init containers, the D3 URL rule, published defaults,
  `.invalid` hosts, Gateway listener ports), add `check-openchoreo` with
  `scripts/openchoreo/check-openchoreo.sh` to `check`'s dependencies, add an `actions/cache` step (pinned by
  commit) for `~/.cache/oss-platform/charts` keyed on `hashFiles('versions.env')` to the CI
  workflow, and add `tests/openchoreo/check-openchoreo.bats` with fixture manifests that each fail one
  assertion plus one in-cluster `svc.cluster.local:8080` URL that must pass. Verify
  `just check-lint` (workflow rules) and `just check` pass.
- [x] 2.6 Write `platform/openchoreo/published-defaults.txt` (the `secret` and `setting` lines from
  design.md Context; `opensearch-user` lines from spike 1.10) and add
  `tests/openchoreo/no-remote.bats` and `tests/openchoreo/no-defaults.bats` (no
  `raw.githubusercontent.com`, no download piped to a shell, no URL values file, no listed value
  outside the list file, no OpenBao root token set to `root`, no `observability-metrics-prometheus`
  reference under `platform/openchoreo/` or `scripts/openchoreo/`); verify each fails on a planted
  fixture.
- [x] 2.7 Create `docs/platform-core.md` with the layer overview, the architecture sketch and the
  namespace table from design.md, and `platform/openchoreo/README.md`; verify the docs link and
  recipe checks in `just check-lint` pass.

## 3. Ports and workstation access

- [x] 3.1 Fill in the `check` column of the registry rows `openchoreo`
  (`http://openchoreo.localhost:8180/`) and `observer`
  (`http://observer.openchoreo.localhost:11080/health`) in `platform/foundation/ports.tsv`, leaving
  `apps` at `-`; add `tests/openchoreo/ports.bats` pinning the three rows to 8180, 11080 and 19080
  and those two check URLs; verify the foundation's `check-foundation` still passes.
- [x] 3.2 Add `open-portal` (`just open-tunnels openchoreo observer apps`) and `login-occ`
  (`scripts/openchoreo/login-occ.sh`: pinned occ through `scripts/install-tools.sh --quiet --link-user-bin
  occ`, tunnel check on the API's `/health`, control plane URL set, `occ login`) to
  `just/openchoreo.just`; verify with `open-tunnels --print` that the three forwards are produced,
  and with `tests/openchoreo/login-occ.bats` (stub installer, curl and occ) that only `occ` is installed and a
  failed health check exits non-zero with the `just open-portal` hint before `occ login` starts.
- [x] 3.3 Document the access table, the same-URL rule (with the in-cluster exception) and the
  callbacks that stay local in `docs/platform-core.md`; regenerate the ports table in
  `docs/access.md` with `just show-ports --update-docs` and put the portal, API and observer prose
  outside the generated block; verify the foundation's `access-docs` check and the docs checks pass.

## 4. Credentials

- [x] 4.1 Write `platform/openchoreo/credentials/credentials.json` and the `ensure` command of
  `scripts/openchoreo/credentials.py` per D6 (add-only, base64 `data` only, refuses listed published
  values); add `tests/openchoreo/credentials.bats` with a stub kubectl recording argv and stdin,
  proving first run, add-only re-run, derived values equal to their source, 100 values meeting the
  strength rule, no `stringData`, and a byte-identical second apply.
- [x] 4.2 Add the `get` and `show` commands and `show-openchoreo-credentials` with
  `scripts/openchoreo/show-openchoreo-credentials.sh`; extend the bats file to prove no generated value in argv
  and that `show` prints only the console and ThunderID console logins (all users with `--all`).
- [x] 4.3 Wire the `credentials` phase into `install-openchoreo.sh`; run it on the server and verify the
  Secret and the four derived Secrets exist and a second run leaves every `resourceVersion`
  unchanged.
- [x] 4.4 Add the `credentials` check to `verify-openchoreo.sh` (source keys complete, derived values match,
  none equals a published default) and write ADR NNN "Keep platform credentials out of the
  workload secret store" with its index entry, including the OpenBao root-token exposure and the
  contract with add-team-tenancy (D7); verify the check's Secret comparisons print PASS live and the
  ADR index check passes.

## 5. Prerequisites and the workload secret store

- [x] 5.1 Add `values-cert-manager.yaml`, `values-external-secrets.yaml`, the kgateway releases and
  the Gateway API step to the `prerequisites` phase and to `render.sh`; run the phase on the server
  and verify the eight Gateway API CRDs are Established and GatewayClass `kgateway` is Accepted.
- [x] 5.2 Add `values-openbao.yaml` (dev mode, our `postStart`, no seeds, root revoked at the end),
  the 0600 root-token values file, the restart rule (pod `controller-revision-hash` against
  `status.updateRevision`, covered in `tests/openchoreo/install-openchoreo.bats` with a stubbed kubectl whose
  `currentRevision` differs) and `cluster-secret-store.yaml`; verify ClusterSecretStore `default` is
  Ready, a second run does not restart `openbao-0`, and OpenBao rejects both `root` and the
  generated token (extend the `credentials` check).
- [x] 5.3 Add the `secrets` check (store Ready, writer login for `external-secrets-openbao` only,
  ExternalSecret round-trip in a temporary namespace labelled `oss-platform.dev/verify=platform-core`,
  trap clean-up); verify it prints PASS live and leaves no namespace or KV path behind.
- [x] 5.4 Add the `releases` and `pods` checks to `verify-openchoreo.sh` (pods skip `excludedPods`); verify
  both print PASS for the prerequisite releases.

## 6. Identity

- [x] 6.1 Write `platform/openchoreo/identity/values-thunder.yaml` per D8 (kept, dropped and added
  documents, no CSP override or logos, self-registration off, service MCP token 3600 s,
  placeholders, `setup.secretEnv`, `setup.admin.passwordRef`, 8180 URLs, `IfNotPresent`), with its
  "modified from" header; create `NOTICE` and `LICENSES/Apache-2.0.txt` if absent and add its entry;
  add `tests/openchoreo/thunder.bats` proving every placeholder is in `setup.secretEnv` or the
  allowlist `PUBLIC_URL`, `ADMIN_USERNAME`, `ADMIN_PASSWORD`, and every referenced Secret key is in
  `credentials.json`; add the release to `render.sh` with its schema-less assertions and verify
  `check-openchoreo` passes.
- [x] 6.2 Add the `identity` phase; run it and verify by outcome: release `thunder` is `deployed`,
  its Deployment is available, and no `thunder-admin-credentials` Secret exists (the setup Job
  deletes itself on success, so its log is not read). Document the failed-first-install runbook.
- [x] 6.3 Add the `identity` check (issuer, application list with sample ids absent, exact portal
  redirect URI, self-registration off, flow-based sign-in or the recorded fallback from 1.3) with
  stubbed-curl cases in `tests/openchoreo/verify-openchoreo.bats`; its live PASS needs the control-plane
  Gateway and is verified in task 7.3.

## 7. Control plane

- [x] 7.1 Write `values-control-plane.yaml` per the design outline and `authz-automation.yaml`, add
  the release (CRDs from the archive, `--skip-crds`, `--server-side=false`) to the `control-plane`
  phase and `render.sh`; extend `tests/openchoreo/install-openchoreo.bats` to assert the control-plane helm
  call carries `--server-side=false` and the CA copy is the only forced apply; verify
  `check-openchoreo` passes and the rendered Backstage, API and OIDC URLs all use 8180.
- [x] 7.2 Run the phase (release, CA copy, automation binding, `default` label); verify every
  control-plane Deployment is available, ConfigMap `cluster-gateway-ca` holds the Certificate's CA,
  and after a second `just install-openchoreo control-plane` it still holds the same PEM.
- [x] 7.3 Add the `portal` and `api` checks (200 portal; `/health` 200 without a token; 401 without
  a token; 200 with the automation token listing `default`) and document the console sign-in and the
  ThunderID console in `docs/platform-core.md`; verify `portal`, `api` and `identity` print PASS
  live (this is the first point at which ThunderID's public URL exists).

## 8. Default resources

- [x] 8.1 Vendor the ten upstream files into `platform/openchoreo/defaults/upstream/` with
  `SHA256SUMS` and their `NOTICE` entries; write `update-openchoreo-defaults` with
  `scripts/openchoreo/update-openchoreo-defaults.sh` (shallow `git clone` at the tag into a temporary
  directory); add `tests/openchoreo/vendored.bats` and `tests/openchoreo/notice.bats` proving an
  edited, unlisted or unattributed file fails `just check`, and `tests/openchoreo/update-openchoreo-defaults.bats`
  with a stub git.
- [x] 8.2 Write `kustomization.yaml`, `patches/remove-allowed-workflows.yaml`, `environments.yaml`,
  `deployment-pipeline.yaml` and `projects.yaml`; add `tests/openchoreo/defaults.bats` proving the
  patch targets every vendored ClusterComponentType and every Project has a binding per environment
  it deploys to.
- [x] 8.3 Add the `defaults` phase and confirm the rendered `backstage.features.workflows.enabled:
  false` assertion; run the phase and verify the objects exist and the portal shows no build
  features.
- [x] 8.4 Add the `defaults` check without the bindings assertion (environments, pipeline order,
  Projects, ClusterProjectType, the four ClusterComponentTypes, the five ClusterTraits, no workflow
  plane objects, no `allowedWorkflows`) and write ADR NNN "Install OpenChoreo without the workflow
  plane", which states that it deviates from the project's original four-plane decision and needs
  the owner's confirmation, with its index entry; verify the check prints PASS live.

## 9. Data plane

- [x] 9.1 Write `values-data-plane.yaml` and `cluster-data-plane.yaml`, add the `data-plane` phase
  (CA copy, release, agent CA, yq render with or without `observabilityPlaneRef`) and the release
  to `render.sh`; verify `check-openchoreo` passes.
- [x] 9.2 Run the phase and add the "every ProjectReleaseBinding Ready" assertion to the `defaults`
  check; verify ClusterDataPlane `default` is connected and `defaults` prints PASS with the bindings
  Ready.

## 10. Observability plane

- [x] 10.1 Write `values-observability-plane.yaml`, `values-logs-opensearch.yaml` (password from
  the Secret, `enableInitChown: false`, the spike 1.10 outcome), `values-tracing-opensearch.yaml`,
  `values-events-otel-collector.yaml` (attributed) and `cluster-observability-plane.yaml`; add the
  releases and their schema-less assertions to `render.sh` and `check-render.sh`; verify
  `check-openchoreo` passes, the rendered OpenSearch has no literal admin password and no
  `fsgroup-volume` init container, and no image in the logs release ends in `:latest`.
- [x] 10.2 Add the `observability-plane` phase (CRD, releases, the demo-user step if spike 1.10
  needs one, registration, re-applied ClusterDataPlane, observer health); run it and verify both
  planes are connected.
- [x] 10.3 Add the `planes` check and extend `credentials` with the OpenSearch tests (`admin` 401
  with the published password and 200 with ours, every `opensearch-user` line 401); verify both
  print PASS live.
- [x] 10.4 Prove the failure path: scale the observability plane's cluster agent to zero, poll
  ClusterObservabilityPlane `default` until `connected` is false (at most 120 s), run
  `just verify-openchoreo` and verify `planes` prints FAIL naming it, the other checks still run
  and the recipe exits non-zero; restore the agent and verify `planes` passes again.

## 11. CLI and MCP access

- [x] 11.1 Add the `occ` check (temporary home, client-credentials login from the environment,
  `occ project list --namespace default`, clean-up) using the commands recorded in 1.7; verify it
  prints PASS and leaves no directory behind.
- [x] 11.2 Add `show-mcp-token` with `scripts/openchoreo/show-mcp-token.sh` (curl with a 0600 `-K` file) and
  the `mcp` check (401 without a token; token lifetime at most 3600 s; `initialize` and
  `tools/list` on both servers); add `tests/openchoreo/show-mcp-token.bats` proving the secret never reaches
  argv; verify both live.
- [x] 11.3 Document `occ` on the workstation and the server, both MCP servers, the interactive and
  header-token client set-ups in generic form (stating that the header token is an admin token
  valid for one hour), and the plain-HTTP caveat in `docs/platform-core.md`; add
  `tests/openchoreo/docs.bats` for the required sections; verify the documented recipes exist
  (`just check-lint`).

## 12. Namespace contract and smoke test

- [x] 12.1 Write `platform/openchoreo/namespaces.yaml` per D12 and `tests/openchoreo/contract.bats`
  for its shape; add `stray_environment_namespaces` to `scripts/lib/kube.sh` with cases in
  `tests/lib/kube.bats` (a non-`dp-*` namespace with the label is reported, a verify-labelled one is
  not); add the `namespaces` check; verify it prints PASS live and FAILs, naming it, when a test
  namespace outside `dp-*` without the verify label is given `openchoreo.dev/environment`.
- [x] 12.2 Write `platform/openchoreo/smoke/podinfo-smoke.yaml` (image token `@@PROBE_IMAGE@@`) and
  the first half of the `smoke` check per D11 (occ apply, waits, contract assertions, gateway request
  with version match, trap clean-up on EXIT, INT and TERM); verify it prints PASS and that the
  Component, Workload and Deployment are gone afterwards, also after Ctrl+C.
- [x] 12.3 Add the observer half of the `smoke` check (logs query until a line appears, `occ
  auditlogs` record); verify `smoke` prints PASS live.
- [x] 12.4 Add the `footprint` check (this layer's namespaces minus `excludedPods`) and document the
  contract, the ProjectReleaseBinding rule and the smoke test in `docs/platform-core.md`; verify the
  check prints the total and PASS.

## 13. Integration

- [x] 13.1 Add `create-platform` with `scripts/openchoreo/create-platform.sh` (`create-cluster.sh`, then
  `install-openchoreo.sh`) and `tests/openchoreo/create-platform.bats` (order, and a failing step stops the
  rest); update the README layout and the Proof cells of the `docs/capstone.md` rows this layer proves
  (`AREA-3` platform API, `RUB-T3` API, `RUB-T5` UI); verify
  `just check` passes.
- [x] 13.2 From a fresh `just delete-cluster`, run `just create-platform` and `just
  verify-openchoreo`; verify every check prints PASS, then run `just install-openchoreo` again and
  verify no pod restarted, every credential Secret's `resourceVersion` is unchanged and the
  control-plane CA is unchanged.
- [x] 13.3 From the workstation run `just verify-portal-access` (it opens and closes its own
  tunnel) and verify it passes; then, through `just open-portal`, load the portal in a browser and
  verify its sign-in start reaches ThunderID's sign-in page. Done: `just verify-portal-access`
  passed 4/4 and closed its tunnel, and the browser reached ThunderID's sign-in page; the
  `identity` check proves that the generated password signs in and the published one does not.
  The steps that need a person typing a password moved to "Workflow follow-up" as an owner action.
- [x] 13.4 Bring the big picture up to date: on page 2 of `docs/masterplan.drawio`, show the three
  installed planes with their gateways on 8180, 11080 and 19080, OpenBao with ESO, cert-manager and
  kgateway, the OpenSearch logs and traces with the observer and its MCP server, and a "no workflow
  plane (ADR NNN)" note, and replace "UIs listen on NodePorts" with the gateway and NodePort split;
  re-export with `just export-diagrams`; update the `openspec/config.yaml` context to say the
  workflow plane is intentionally not installed, linking the ADR. Verify the README image and links
  resolve (`just check-lint`).
- [x] 13.5 Run the CI security workflow's secret scan on the branch; if it fires on
  `published-defaults.txt` or the bats fixtures, add a path-scoped allowlist for exactly those files
  with a comment explaining why, and record it in D6; verify the scan passes.
- [x] 13.6 Run `openspec validate add-openchoreo-core --strict --no-interactive` and the repository
  scrub check, and verify both pass with `just check` green.

## 14. Review follow-ups

- [x] 14.1 Keep OpenBao's start banner, which prints the root token, out of the logs: the pod
  annotation `fluentbit.io/exclude: "true"` with a render assertion, NetworkPolicy
  `openbao/openbao-api-from-external-secrets` applied before OpenBao, a `credentials` check that
  counts banner records in `container-logs-*`, and D7, ADR 006 and the add-team-tenancy contract
  (`pods/log`, `pods/exec`) updated; verify the probe namespace is refused on port 8200 while
  `secrets` passes.
- [x] 14.2 Make the install converge after an interruption and never apply an empty agent CA:
  delete a stale `opensearch-hash` pod first and on exit and name kubectl's error,
  `render_plane` fails without a PEM CA, the data-plane phase waits only for the bindings
  `projects.yaml` names, and the re-linked ClusterDataPlane must stay connected; bats cases for
  each, and verify a second `just install-openchoreo` replaces only the OpenSearch setup Jobs.
- [x] 14.3 Make the checks prove what they report: OpenBao's tokens count as rejected only on its
  own refusal after a `bao status` control, the smoke and secrets clean-ups fail their check when
  something is left, and the smoke check's logs query and `occ auditlogs --start` begin at this
  run's apply; bats cases for each, and verify `secrets` and `smoke` pass live and leave nothing.
- [x] 14.4 Attribute `environments.yaml` and `deployment-pipeline.yaml` (taken unchanged from
  `samples/getting-started/` apart from their headers) in `NOTICE`, widen the `notice` rule to
  other wordings, and add the static `urls` check over the layer's values files and manifests;
  bats cases for both.
- [x] 14.5 Turn the identity and OpenSearch runbooks into the server recipes `reset-identity` and
  `reset-opensearch` with bats tests, make `update-openchoreo-defaults` refuse to run where the
  platform lives, and stop the fake tunnel in `verify-portal-access.bats` from idling for 30 s.

## Workflow follow-up

- Owner action, because typing a password into a sign-in form needs a person: run
  `just open-portal`, sign in to the portal as `admin@openchoreo.dev` with the password from
  `just show-openchoreo-credentials`, confirm that `Admin@123` is rejected in the form, open the
  ThunderID console as `admin`, and run `just login-occ` (which installs the pinned occ) and
  `occ project list --namespace default`.
- Owner action on the cluster built before this change's review fixes: run
  `just reset-opensearch` once. It removes the OpenBao start-banner records that OpenSearch
  already holds and restarts Fluent Bit with fresh pod metadata (D7); until then
  `just verify-openchoreo credentials` fails, naming them. A cluster created from this change
  never ships the banner.

- Open the implementation pull request with the What/Why/How/Test description, and list the
  workflow-plane deviation (D4) under decisions needing the owner's confirmation; merge only when
  CI's `Result` is green.
- Archive the change with `openspec archive add-openchoreo-core -y` in the same pull request, after
  the implementation is green, and verify `openspec validate --all --strict` afterwards.
- Track the bump to OpenChoreo v1.3.4 when it is released, together with ThunderID 1.0.3 and
  cert-manager v1.19.6 if upstream adopts them (design: D1 and the Migration Plan), and the
  replacement of OpenSearch's demo TLS material (D5).
