# Proposal

## Why

By the time this change lands, every layer of the platform exists (cluster, OpenChoreo, team tenancy,
guardrails, Falco, observability, Argo Rollouts, `osp`), but nothing proves that the pieces work
together, on demand, in one run. The platform-engineering capstone is graded on exactly that: an
integration test of the whole IDP (a new Gatekeeper policy, an API released through an Argo Rollout
that passes it, verified in the Argo Rollouts dashboard and in Grafana), a live demo, and the ability
to explain the architecture and its trade-offs. The earlier capstone run was proven by hand and then
torn down. This change makes the proof repeatable, and makes the presentation material match what
was built.

## What Changes

- **`just verify`**: one read-only entry point that runs every layer's live checks, one layer at a
  time (on the server for cluster layers, on the workstation for GitHub, `osp` and tunnel checks),
  prints one PASS/FAIL table, a capstone rubric summary and a final `RESULT` line, writes a redacted
  run report, and exits non-zero on any failure. Layers are listed in a registry, so a missing layer
  or an unreported check fails loudly instead of passing silently. An `evidence` layer shows the
  latest end-to-end proof (golden path, team lifecycle, drill) with its date, so the rubric does not
  read "not run" for work that was proven.
- **Capstone checks**: every capstone item gets one named check. Admission, runtime, platform and
  Rollouts install items are the named checks the owning layers already publish; a new `capstone`
  layer adds only what no layer covers: the demo app's production Rollout, endpoint and bearer-token
  enforcement, the Rollouts dashboard and Grafana for that Rollout, its GHCR tags, the analysis
  wiring to the platform Prometheus, and cross-layer pod health.
- **Golden-path run (`just run-golden-path`)**: from the workstation, `osp app create` makes a demo
  API from the template and waits for its CI (including the security workflow) and its GHCR image;
  the run then checks the registration against the platform contract, feeds the image's scan and
  coverage data through the guardrails' own data files, promotes to staging and production, and
  ships a second release that production takes as a canary Rollout paused at its first step with
  every policy passing. Every stage is timed.
- **Capstone drill (`just drill-capstone`)**: the canary drill on the template-generated demo app,
  with authenticated traffic: traffic split, promote to 100%, a manual abort back to stable, and an
  automatic abort when the analysis sees injected errors, ending Healthy on the recorded release.
- **`just prove-capstone`**: platform verify, golden path, team lifecycle (`just
  test-team-tenancy`), drill and a full verify again into one report, optionally from an empty
  cluster; `just record-evidence` writes a sanitised summary for the owner to commit.
- **Docs**: `docs/capstone.md`, seeded by `bootstrap-repository`, is extended in place into the
  capstone map: its seeded rows keep their stable IDs (`AREA-1`, `M8-3`, `GAP-2`, `RUB-T1` and so
  on) and gain proof, and every capstone README requirement, Minimum Viable Capstone item, requirement area, rubric line
  (50 technical / 30 integration / 20 understanding), success-checklist item, expected output,
  module row and closed gap mapped to its code and its proof command, generated from a catalogue and
  checked for drift. Also `docs/demo-script.md` (ten minutes, every live step a `just run-demo`
  command with a fallback, plus a 30-minute prep check), `docs/retrospective.md`,
  `docs/capstone-demo.md` (operator guide) and an ADR for the verify-and-prove design.
- **As-built masterplan**: `docs/masterplan.drawio` updated from "planned" to "as built" (roadmap
  status, pinned versions and deviations, a new capstone proof page), exported with the existing
  `just export-diagrams`, stamped, and structurally checked by `just check`.
- **Version 1**: the pull request that completes this change with the proof green moves
  `.project-version` to `1`, as the repository's release rules say.

Out of scope: new platform components or policies (this change only proves and presents what
earlier changes built), GitOps, scanner-fed admission data
and the OpenChoreo build plane (recorded as next steps in the retrospective), running live checks in
GitHub Actions (the lab is reachable only over ssh), changing GHCR package settings by automation,
and deleting anything on GitHub.

## Capabilities

### New Capabilities

- `capstone-demo`: on-demand, end-to-end proof that the platform meets the capstone (the verify
  entry point and its layer registry, the capstone checks, the golden-path run, the team lifecycle
  phase, the canary drill, the evidence layer) and the material that presents it (evidence matrix,
  demo script, retrospective, as-built masterplan).

### Modified Capabilities

None. `repository-workflow` already exempts the aggregate `verify` from `[verb]-[noun]` naming and
leaves the items and proof of `docs/capstone.md` to this capability ("Capstone coverage
document"); `progressive-delivery` already makes `just apply-releases` skip, with a warning, a
record whose Component is not registered yet. The layers (`repository-workflow`,
`platform-foundation`, `platform-core`, `team-tenancy`, `policy-guardrails`,
`runtime-security`, `observability`, `osp-cli`) are called through their published recipes and check
ids without changing their requirements. Lab scan and coverage data follow the guardrails' own
supply path (data files changed in git, published with `just apply-policies`).

## Impact

- New files: `verify/` (layer registry, proof catalogue, demo settings), `scripts/capstone-demo/`
  (standard-library Python), `tests/capstone-demo/`, `just/capstone-demo.just`, thin server wrappers
  `scripts/capstone-demo/{verify-layers,drill-capstone,verify-image-admission,import-image,run-demo-step}.sh` with
  bats tests, `docs/capstone.md`, `docs/capstone-demo.md`, `docs/demo-script.md`,
  `docs/retrospective.md`, `docs/evidence/capstone-proof.{md,json}`, one ADR.
- New recipes: `verify` (replacing any earlier sequential body), `verify-layers`, `run-golden-path`,
  `record-policy-data`, `verify-image-admission`, `import-image`, `drill-capstone`, `prove-capstone`,
  `record-evidence`, `prepare-demo`, `run-demo`, `run-demo-step`, `render-capstone` and
  `check-capstone` (joins `just check`).
- Changed files: the root `justfile` (import), `scripts/export-diagrams.sh` (writes the stamp),
  `docs/capstone.md` (extended in place: the seeded rows keep their IDs, and the generated matrix
  replaces the hand-kept table), `docs/masterplan.drawio` and its images, `README.md`, `AGENTS.md`, `.gitignore` (`.evidence/`),
  `.project-version`, `policies/vulnerability-scan/constraint.yaml` and
  `policies/code-coverage/constraint.yaml` (the demo app's data), and `releases/` (the demo app's
  recorded production release). The VERIFY_ROWS row format (`add-platform-foundation`'s
  `report.sh`), the `verify` naming exception (`bootstrap-repository`), ruff and mypy in `tools/`
  (`add-team-tenancy`) and `apply-releases` skipping unregistered components
  (`add-progressive-delivery`) already exist and are used as they are.
- External side effects, only after the owner's explicit go-ahead in a message of their own: the
  golden path uses one public repository: the owner chose to reuse `u-ways/osp-smoke-api` (the
  repository `osp`'s live checks use, team `payments`) rather than create another, so the golden
  path makes its ownership and release commits there with the workstation's own gh login, and its
  CI runs and GHCR package belong to it.
  The package was publicly pullable from its first publish. For private packages, the owner sets
  visibility in GitHub. The workstation uses its own GitHub credentials throughout.
- Runtime dependencies: Python 3.12 or newer standard library only (the server has 3.14), `gh` and
  docker on the workstation, `occ` and `kubectl-argo-rollouts` as pinned by earlier changes, openssl
  on the server (3.5.5 today), draw.io Desktop on the workstation for diagram export.
- Sources: OpenChoreo v1.3.x docs (deploy and promote, ReleaseBinding, CLI reference,
  <https://openchoreo.dev/docs/>), Argo Rollouts docs (<https://argo-rollouts.readthedocs.io/>),
  the just manual for recipe attributes (<https://just.systems/man/en/>), GitHub Packages visibility
  docs
  (<https://docs.github.com/en/packages/learn-github-packages/configuring-a-packages-access-control-and-visibility>),
  and the public capstone brief in `InternalDeveloperPlatform/pe-architect-course`
  (`workshop/capstone/README.md` at commit `5d34f48`). That repository has no licence, so its
  requirements are referenced and paraphrased, never copied.
