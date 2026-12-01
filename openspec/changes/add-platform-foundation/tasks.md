# Tasks

Rules for every task:

- It ends with `just check` green, which includes bootstrap's `check-justfile.sh` for every new
  recipe and, from task 2.3 on, `check-foundation`.
- A task that changes behaviour adds or updates the bats test (`tests/<path>.bats` mirroring
  `scripts/<path>.sh`; `check-tests` runs `bats --recursive tests`) or the live check that proves its spec
  scenario.
- Documentation names only recipes that exist when the task lands, because bootstrap's
  `check-docs` fails on an unknown `just <recipe>`. Each recipe's documentation lands with the
  recipe.
- Live steps run on the server through delegation (`OSS_PLATFORM_SERVER=u-server`), one at a
  time. They touch only containers and volumes labelled `k3d.cluster=oss-platform` (or
  `oss-platform-spike`), the networks named exactly `k3d-oss-platform` (or
  `k3d-oss-platform-spike`) and objects they created themselves.

## 1. Spikes on the server (run first, before any recipe is written)

- [x] 1.1 Spike S1: cluster, ports, kubeconfig, image and Docker 29.
  - Download k3d 5.9.0 into a new temporary directory on the server and check it against
    `06d8f25b…800a0` from design D7.
  - Create a throwaway cluster `oss-platform-spike` from a draft of the D15 config, holding only
    the rows `127.0.0.1:8180:8180` and `127.0.0.1:30000:30000`, the kubeAPI binding
    `127.0.0.1:6550`, and `image:` set to the `tag@digest` reference.
  - Record in a new `docs/platform-foundation.md` ("Spike results", dated):
    - `docker ps` port bindings (expect only `127.0.0.1`);
    - the server URL from `k3d kubeconfig get oss-platform-spike` and whether it sets
      `current-context`;
    - whether the `tag@digest` image is accepted;
    - `docker inspect -f '{{.Config.Image}} {{.Image}}' k3d-oss-platform-spike-server-0` and
      `docker image inspect` of `K3S_IMAGE` (`Id`, `RepoTags`, `RepoDigests`), to settle the D1
      digest comparison;
    - `docker network inspect k3d-oss-platform-spike --format '{{json .Labels}}'` (expect only
      `app=k3d`);
    - node Ready and `kubectl top node`, and how long after metrics-server became Available the
      metrics API first listed the node;
    - that Traefik is absent;
    - the field names in `k3d cluster list -o json`.
  - If anything fails, apply the D1/D2 fallback and update `design.md` in the same commit. Done
    when the results table is committed.
  - Result: no fallback needed. The metrics timing is measured by `create-cluster` itself and
    recorded with task 4.6.
- [x] 1.2 Spike S2: hairpin.
  - On the spike cluster, deploy the probe from D10 (NodePort 30000), plus a LoadBalancer Service
    on port 8180 that targets it.
  - Apply the D15 CoreDNS override with the target `k3d-oss-platform-spike-server-0`, then restart
    CoreDNS.
  - From the probe pod, record:
    - `getent hosts probe.openchoreo.localhost` and `probe.openchoreoapis.localhost`, and that
      the answer equals the server node's IP on the spike network;
    - `wget -q -O- -T 5` to `probe.openchoreo.localhost:30000`, `probe.openchoreo.localhost:8180`
      and `probe.openchoreoapis.localhost:30000` (expect success);
    - `wget` to `host.k3d.internal:30000` (expect failure);
    - `curl -v` to `probe.openchoreo.localhost:30000`, to document that curl resolves the name to
      loopback itself and fails (expect failure).
  - From the server, record `curl` to its first global IPv4 address on port 30000 (expect
    failure).
  - `docker restart` the server node, wait for Ready, then repeat the `getent` and `wget` checks
    and confirm `/etc/machine-id` is unchanged.
  - If the server-node target fails, try the fallbacks from D4 in order, and record which one
    works in `design.md`. Done when the results are committed.
  - Result: the server-node target works, but `docker restart` drops CoreDNS's `NodeHosts`
    (k3s re-applies its manifest); `k3d cluster stop` and `start` restore it. D4, D13 and the
    spec ("Node restarted outside k3d") now cover the repair.
- [x] 1.3 Spike S3: workstation tunnel.
  - Run
    `ssh -N -T -o ExitOnForwardFailure=yes -o ControlMaster=no -o ControlPath=none -L 127.0.0.1:8180:127.0.0.1:8180 -L 127.0.0.1:30000:127.0.0.1:30000 u-server`.
  - Record:
    - `curl http://probe.openchoreo.localhost:8180/healthz` and
      `curl http://127.0.0.1:30000/healthz` from the workstation (expect 200);
    - what curl reports through a forward whose server port has nothing behind it (expect an
      empty reply or a reset, which D9 reports as "not installed");
    - that ssh exits non-zero at once when workstation port 30000 is already in use;
    - that after Ctrl+C no ssh process remains on the workstation and no new process remains on
      the server.
  - Done when the results are committed.
- [x] 1.4 Spike S4: tool smoke.
  - Download kubectl, helm, kubectl-argo-rollouts, gator and occ at the D7 pins into the
    temporary directory and check each against its SHA-256.
  - Record each version command's exact output, which `verify-host` and `verify-foundation`
    match on, and the mode of each archive member as unpacked.
  - Done when the outputs are in `docs/platform-foundation.md`.
- [x] 1.5 Spike S5: teardown.
  - Run `k3d cluster delete oss-platform-spike`.
  - Record any containers and volumes still labelled `k3d.cluster=oss-platform-spike`, whether
    the network `k3d-oss-platform-spike` remains, and the k3d images left in Docker.
  - Create `k3d-oss-platform-spike` again with `docker network create --label app=k3d`, run
    `k3d cluster delete oss-platform-spike`, and record that the network survives. Then remove it
    with the D13 routine (exact name, `app=k3d`, no attached containers).
  - Record whether `docker rmi` by `repo:tag`, by `repo@digest` and by image ID removes the k3s
    image on the containerd image store, and what an image still used by a stopped container
    reports.
  - Remove the temporary directory.
  - Done when the results are committed and
    `docker ps -a --filter label=k3d.cluster=oss-platform-spike -q` and
    `docker network ls -q --filter name=^k3d-oss-platform-spike$` print nothing.

## 2. Installer, pins, offline checks and the port registry

- [x] 2.1 Extend bootstrap's `scripts/install-tools.sh` (D7) before any pin uses it:
  - a test that bootstrap's `<TOOL>_VERSION_KEY` and `-` to `_` key lookup resolve the three
    shared versions (no new column);
  - mode 0755 for every installed member and plain binary;
  - `--print-keys <tool>…`, which prints `<tool> <version variable> <checksum key>` and
    downloads nothing.

  Add cases to `tests/install-tools.bats` with fixture rows and a fixture `versions.env`: a tool
  with `<TOOL>_VERSION_KEY` installs the shared version into that store path; `kubectl-argo-rollouts`
  looks up `KUBECTL_ARGO_ROLLOUTS_SHA256_LINUX_AMD64`; a member archived with mode 0777 is
  installed with 0755; `--print-keys` prints the expected keys and makes no download. Verify with
  `just check-tests`.
  The six installer table rows land here too, because the cases above need them; 2.2 adds the
  pins and the group.
- [x] 2.2 Add the D15 foundation block to `versions.env`, the six rows from D7 to the
  `install-tools.sh` table, and the six tools to `TOOLS_SERVER`. Verify by running
  `just setup-server` from the workstation: each tool resolves from the pinned tool directory
  with mode 0755 and prints the version recorded in 1.4, and a second run downloads nothing.
- [x] 2.3 Add `scripts/foundation/check-foundation.sh` with the `pins`, `installer-keys` and `kubectl-skew`
  checks from D14, the `check-foundation` recipe in the `check` group, and add it to `check`'s
  dependencies. Add `tests/foundation/check-foundation.bats` with fixtures under `tests/fixtures/foundation/`:
  each check fails on a broken copy of `versions.env` (missing key, `v` prefix, tag-only image,
  short checksum, `_LINUX_X86_64` key, an `OCC_VERSION` key, a kubectl minor that differs from
  `K3S_IMAGE`) and passes on the real file.
- [x] 2.4 Add `platform/foundation/ports.tsv` with the D15 rows, `scripts/lib/ports.sh`,
  `scripts/foundation/show-ports.sh` (table, `--markdown`, `--update-docs`) and the `show-ports` recipe in a
  new `info` group. Declare the `info` group in `AGENTS.md` and the README next to bootstrap's
  groups; if `check-justfile.sh` keeps a list of known groups, add it there. Extend
  `check-foundation` with the `registry`, `gateway-rows`, `hairpin-rows` and `owners` checks.
  Add `tests/lib/ports.bats`, `tests/foundation/show-ports.bats` and fixtures that prove each check against
  a broken registry: duplicate names and ports, a reserved workstation port, an
  `OSS_WORKSTATION_RESERVED_PORTS` override, a NodePort of 30086, an asymmetric row on
  `openchoreo.localhost`, an `openchoreo` row on 8080, an unknown owner, and duplicate `-`
  workstation ports that must pass.
- [x] 2.5 Create `docs/access.md`:
  - the ports table, generated by `just show-ports --update-docs` between
    `<!-- ports:start -->` and `<!-- ports:end -->`;
  - the rule that the same port is used everywhere, and why the control plane uses 8180 (written
    without the literal `localhost:8080`);
  - the static NodePort band and why reserved NodePorts live there;
  - the reserved workstation ports and `OSS_WORKSTATION_RESERVED_PORTS`, which also gets a
    commented line in `.env.example`.

  Extend `check-foundation` with the `access-docs` check and prove it with a fixture: one row
  edited without regenerating fails and prints `just show-ports --update-docs`.
- [x] 2.6 Extend `check-foundation` with the repository-wide checks from D14: `no-8080-urls`
  (tracked files outside `openspec/` and `docs/adr/`), `tunnels-only` (no `ssh` with `-L` in
  `justfile`, `just/` or `scripts/` other than `scripts/foundation/open-tunnels.sh`) and `node-ports`
  (every `nodePort` in YAML under `platform/` is a `nodeport` row). Prove each with fixture
  trees: a file with `http://api.openchoreo.localhost:8080`, a script with `ssh -L`, and a
  manifest with `nodePort: 31100`.
- [x] 2.7 Write `docs/adr/NNN-bind-platform-ports-to-loopback.md` (the next free number after
  bootstrap's ADRs): one decision, bind every platform port to `127.0.0.1` and reach UIs through
  same-port ssh tunnels, with the alternatives from D2 and D9. Record the 8180 move as a
  consequence. Keep it under about 100 lines and leave the contracts in `design.md` and
  `docs/access.md`. Add it to the ADR index and verify that `just check-lint` passes.

## 3. Shared shell library

- [x] 3.1 Extend bootstrap's `scripts/lib/report.sh` (D11) with `skip_check` and the
  `VERIFY_ROWS` rows, without changing its printed output. Extend bootstrap's
  `tests/lib/report.bats`: `report_exit` returns 1 after any FAIL and 0 after only PASS, WARN and
  SKIP lines; with `VERIFY_ROWS` set, two checks append exactly two valid JSON lines with `"v":1`,
  their names and statuses; without it, no file is written and the output is byte-identical.
  Verify with `just check-tests`.
- [x] 3.2 Add `scripts/lib/kube.sh` with the cluster constants, the forced `KUBECONFIG` and
  `HELM_KUBECONTEXT` exports, `require_cluster` and `wait_for_deployments`. Add fake `docker`,
  `k3d`, `kubectl`, `helm`, `ss` and `sysctl` commands to `tests/helpers.bash`, in the same style
  as bootstrap's fakes (argv to `calls.log`, behaviour from `FAKE_*`), with kubectl and helm also
  recording `KUBECONFIG` and `HELM_KUBECONTEXT`. Add `tests/lib/kube.bats`:
  - with the caller's `KUBECONFIG` and `HELM_KUBECONTEXT` set elsewhere, every recorded call
    sees the dedicated kubeconfig and `k3d-oss-platform`;
  - sourcing `common.sh` alone leaves `KUBECONFIG` untouched;
  - a missing kubeconfig, a wrong context, an unready API and a wrong node name each fail with
    "run `just create-cluster`", and no mutating kubectl call follows.

  Verify with `just check-tests`.
- [x] 3.3 Add `ensure_namespace`, `ensure_secret` and `secret_value` (D8) to `kube.sh`. Extend
  `tests/lib/kube.bats`, with the fake `kubectl` recording argv and stdin:
  - the namespace is created before the Secret, with the managed-by label;
  - an existing Secret is reported as kept, with no create call;
  - an `AlreadyExists` race is reported as kept;
  - a generated value appears only in the recorded stdin, never in argv or the helper's output;
  - a literal with a character outside `[A-Za-z0-9._@-]` is rejected without being echoed;
  - 100 generated values each have at least 32 characters and all four classes;
  - the helper runs with no `python3` and no `jq` on `PATH`.

  Verify with `just check-tests`.

## 4. Cluster lifecycle

- [x] 4.1 Add `platform/foundation/k3d-config.yaml` exactly as in D15, adjusted by the spike
  results. Extend `check-foundation` with the `k3d-config` check and prove each rule against a
  broken fixture: a `0.0.0.0:` port, a missing registry row, a kubeAPI on another port, no
  `--disable=traefik`, a `registries:` key, a second `$` expansion, and
  `updateDefaultKubeconfig: true`.
- [x] 4.2 Add `platform/foundation/coredns-custom.yaml` (D15, with the target chosen in 1.2).
  Extend `check-foundation` with the `coredns` check and prove it against a fixture whose target
  is `host.k3d.internal`.
- [x] 4.3 Write `docs/adr/NNN-pull-images-from-public-registries.md` (D6): no local or in-cluster
  registry, applications from GHCR, the measured Docker Hub limit, and the pull-through cache as
  a fallback that needs a new change. Add it to the index and verify with `just check-lint`.
- [x] 4.4 Add `scripts/foundation/verify-host.sh` (the D14 table) and the `verify-host` recipe in the
  `server` group with the delegation body. Add `tests/foundation/verify-host.bats`, using the fakes:
  - a healthy host gives only PASS lines and exit 0;
  - a port held by another container fails and names it;
  - a helm or kubectl that reports another version fails, names both versions and says
    "run `just setup-server`";
  - missing BTF gives a WARN and exit 0;
  - low inotify limits fail.

  Verify that `scripts/check-justfile.sh` accepts the recipe and that
  `scripts/on-server.sh verify-host` finds the script. Verify live: `just verify-host` from the
  workstation exits 0.
- [x] 4.5 Extend bootstrap's `scripts/setup-server.sh` so that its readiness report lists the six
  foundation tools in its tool table and ends with the `verify-host` table, without changing its
  exit status. Add or extend `tests/setup-server.bats`: a failing `verify-host` row is printed
  with "run `just verify-host`" and the exit status stays 0. Verify live with
  `just setup-server`.
- [x] 4.6 Add `scripts/foundation/create-cluster.sh` (D13 steps 1-7) and the `create-cluster` recipe. Add
  `tests/foundation/create-cluster.bats`:
  - a node image with another digest fails, names both images and never calls
    `k3d cluster create`;
  - a node image whose digest matches (by `.Image`, and by `RepoDigests` in the fallback) leads
    to no create call;
  - a stopped cluster leads to `k3d cluster start` only;
  - with no cluster, a leftover `k3d-oss-platform` network with no containers is removed before
    `k3d cluster create`;
  - the kubeconfig is written with mode 0600;
  - the metrics poll gives up after 120 s with a clear message.

  Verify live that the spec scenarios "Create from nothing", "Traefik is absent", "Kubeconfig
  after creation" (with `~/.kube/config` checksummed before and after) and "Cluster already
  exists" (second run, no CoreDNS restart) all hold. Document creation and reboot behaviour in
  `docs/platform-foundation.md`, naming only `just create-cluster` for now.
- [x] 4.7 Add `scripts/foundation/delete-cluster.sh` (D13) and the `delete-cluster` recipe. Add
  `tests/foundation/delete-cluster.bats`:
  - a missing cluster gives exit 0 and "nothing to delete";
  - container and volume removals carry the `k3d.cluster=oss-platform` label filter, the network
    removal uses the exact name `^k3d-oss-platform$` with `label=app=k3d`, and no other docker
    removal call is made;
  - a leftover network with no nodes and no cluster is removed;
  - a network with attached containers is not removed and is reported as FAIL with their names;
  - `k3d-oss-platform-sentinel` is never removed.

  Verify live:
  - after delete, there are no labelled containers or volumes, no `k3d-oss-platform` network, no
    listener on any registry port and no kubeconfig;
  - a second run exits 0;
  - a sentinel network created for the test (`docker network create --label app=k3d
    k3d-oss-platform-sentinel`) survives, and is then removed by hand;
  - `just create-cluster` rebuilds the cluster.
- [x] 4.8 Add `scripts/foundation/run-kubectl.sh` (sources the libraries, calls `require_cluster`, then
  `exec kubectl "$@"`) and the `run-kubectl` recipe with the delegation body. Add
  `tests/foundation/run-kubectl.bats`: arguments with spaces reach kubectl unchanged, and kubectl's exit
  code is returned. Verify from the workstation:
  - `just run-kubectl get nodes -o name` prints `node/k3d-oss-platform-server-0`;
  - `just run-kubectl get pod does-not-exist` exits with kubectl's non-zero code;
  - no `oss-platform` kubeconfig exists on the workstation.

  Document the command in `docs/access.md`.

## 5. Probe and foundation verification

- [x] 5.1 Add `platform/foundation/probe.yaml` (D10), `scripts/foundation/deploy-probe.sh`,
  `scripts/foundation/delete-probe.sh` and the `deploy-probe` and `delete-probe` recipes. Add
  `tests/foundation/deploy-probe.bats` (the token is replaced from `versions.env` and the manifest goes to
  `kubectl apply -f -`) and `tests/foundation/delete-probe.bats` (a missing namespace is not an error).
  Extend `check-foundation` with the `probe` check. Verify live:
  - `just deploy-probe` makes the pod Ready with no `imagePullSecrets`;
  - `curl http://127.0.0.1:30000/healthz` on the server returns 200;
  - `just delete-probe` removes the namespace.
- [x] 5.2 Add `scripts/foundation/verify-foundation.sh` with every D14 check, an `EXIT`/`INT` trap that runs
  `scripts/foundation/delete-probe.sh`, and the `verify-foundation` recipe. The hairpin checks use busybox
  `wget` and `getent` in the probe, never curl. Add `tests/foundation/verify-foundation.bats`:
  - a fake `docker inspect` returning a `0.0.0.0` binding makes the loopback check FAIL with the
    port and the exit status non-zero;
  - a `getent` answer other than the server node's IP makes `hairpin-dns` FAIL;
  - no hairpin command line contains `curl`.

  Verify live:
  - `just verify-foundation` prints only PASS lines and exits 0;
  - an interrupted run (SIGINT during the hairpin check) leaves no `oss-platform-probe`
    namespace.

  Document every check and its fix in `docs/platform-foundation.md`, add
  `just verify-foundation` to the reboot section, and add a section on clients that bypass the
  hairpin (curl, browsers, Go 1.28 or later) and the Service URL or `hostAliases` remedy (D4).

## 6. Workstation tunnels

- [x] 6.1 Add `scripts/foundation/open-tunnels.sh` (D9) and the `open-tunnels` recipe in a new
  `workstation` group. Declare the `workstation` group in `AGENTS.md` and the README; if
  `check-justfile.sh` keeps a list of known groups, add it there. Add `tests/foundation/open-tunnels.bats`,
  with the fake `ssh` and `CI` unset where a test needs the non-refusing path:
  - with no names, the default rows are forwarded, each as `-L 127.0.0.1:P:127.0.0.1:P`;
  - names select rows, and an unknown name fails;
  - `--print` contains `ExitOnForwardFailure=yes`, `ControlMaster=no` and `ControlPath=none`;
  - a reserved port is refused, also one added through `OSS_WORKSTATION_RESERVED_PORTS`;
  - a port held by a real local listener is refused before ssh starts;
  - it refuses when `run_here` holds, when `OSS_PLATFORM_SERVER=local`, or when a fake `docker`
    reports an `oss-platform` container;
  - `--check` maps an HTTP 200 to PASS, a 500 to FAIL, a connection closed without a response to
    "not installed" (FAIL with `--strict`), and a `-` check URL to "not checked".

  Verify with `just check-tests`. Document usage and the `open-<ui>` convention in
  `docs/access.md`.
- [x] 6.2 Add `scripts/foundation/verify-tunnels.sh` and the `verify-tunnels` recipe (workstation group):
  `scripts/on-server.sh deploy-probe`, then `scripts/foundation/open-tunnels.sh --check --strict probe`,
  then `scripts/on-server.sh delete-probe`, all under a trap. Add `tests/foundation/verify-tunnels.bats`: the
  probe is deleted and the ssh process is stopped when the check fails. Verify live from the
  workstation:
  - it reports PASS for `http://127.0.0.1:30000/healthz`;
  - afterwards nothing listens on workstation port 30000, no ssh process from the run remains,
    and the probe namespace is gone.

## 7. Teardown

- [x] 7.1 Add `scripts/foundation/destroy-foundation.sh` (D13, with `--tools`) and the `destroy-foundation`
  recipe. Add `tests/foundation/destroy-foundation.bats`:
  - an image still used by a stopped container is reported as kept with the container's name;
  - "No such image" counts as PASS;
  - without `--tools`, the six tools are listed as kept;
  - with `--tools`, the six store directories and their links go, a regular file in
    `~/.local/bin` is kept and reported, and just is untouched;
  - no removal touches an object outside the D13 filters.

  Verify live:
  - `just destroy-foundation` prints only PASS lines, and the state directory and the pinned
    k3s and k3d images are gone;
  - `just create-cluster` followed by `just verify-foundation` then passes from scratch.

  Document teardown, `--tools` and rebuilding in `docs/platform-foundation.md`.

## 8. Integration and hand-over

- [x] 8.1 Update the README Quick start and the annotated Layout (`platform/foundation/`,
  `scripts/lib/`, the new docs). This change's Roadmap row flips to Done in the commit that
  archives the change, because `just check-lint` (`scripts/check-docs.sh`) requires Done exactly
  when the change is archived (see the follow-up below). In `docs/capstone.md`, set the Proof
  cell of row `AREA-1` to `just verify-foundation` for the cluster half (Grafana's half follows in
  `add-observability`; the document has no status column). Verify that
  `just check-lint` (links, recipe names, ADR index) passes.
- [x] 8.2 Run the end-to-end sequence on the server from the workstation, in this order:
  1. `just setup-server`
  2. `just verify-host`
  3. `just create-cluster`, twice (the second run changes nothing)
  4. `just verify-foundation`
  5. `just verify-tunnels`
  6. `just run-kubectl get nodes`
  7. `just delete-cluster`, twice
  8. `just create-cluster`
  9. `just verify-foundation`
  10. `just destroy-foundation --tools`
  11. `just setup-server`
  12. `just create-cluster`
  13. `just verify-foundation`

  Paste the condensed outputs into the PR's Test section. Done when every step exits 0 and every
  check line reads PASS.
- [x] 8.3 Run `openspec validate add-platform-foundation --strict --no-interactive`, the
  repository scrub check and `just check`. All pass with no finding.

## Workflow follow-up

- Archive the change with `openspec archive add-platform-foundation -y` in the implementing
  pull request, after CI and review are green, as `bootstrap-repository`'s spec-driven rule
  requires, and set this change's README Roadmap row to Done in the same commit.
- After merge, leave the cluster running for `add-openchoreo-core`. Its first spike reads C0 and
  C1 in `design.md`.
- Before their own implementation, the owners of `add-openchoreo-core`, `add-observability`,
  `add-progressive-delivery`, `add-team-tenancy` and `add-osp-cli` align with contracts C0-C7:
  checksum keys ending `_LINUX_AMD64`, bare shared versions, NodePorts 30030 and 30031, no own
  `ssh -L` or k3d port edits, and 8180 in every OpenChoreo URL.
- Later changes call the foundation's scripts at their paths under `scripts/foundation/`, not at
  the top of `scripts/`: `create-cluster.sh` (first step of `add-openchoreo-core`'s
  `create-platform`), `open-tunnels.sh` (its `verify-portal-access` and every `open-<ui>`
  recipe, through `just open-tunnels`), `deploy-probe.sh` and `delete-probe.sh`, and
  `verify-foundation.sh`. The two references in `add-openchoreo-core`'s design were corrected in
  this change's pull request.
- `add-capstone-demo` must not rely on `VERIFY_ROWS` reaching a delegated `server` recipe:
  `scripts/on-server.sh` does not send it (and warns when it is set). Its server-side hop (its D3)
  runs the server layers on the server, where each layer gets a row file on the server; a
  workstation layer such as `verify-tunnels` writes its rows on the workstation.
