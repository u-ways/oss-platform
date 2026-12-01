# Tasks

Each task is one focused, signed, Conventional Commit. The spikes in group 1 run before
any justfile exists and change no tracked file beyond recording their outcome in this
file, so they are exempt from the `just check` rule. From task 2.1 on, a task is done
only when `just check` is green as well as its own verification, and every new script
arrives with its bats test. Design references (D1–D18) point into `design.md`.

## 1. Spikes

- [x] 1.1 Confirm the masterplan is present: `git ls-files docs/` (or the working tree,
  if the spec pull request has not landed it) lists `docs/masterplan.drawio`,
  `docs/masterplan-1-golden-path.png`, `docs/masterplan-2-platform-by-plane.png` and
  `docs/masterplan-3-build-roadmap.png`. Record any name difference in this task and use
  the real names in tasks 9.7 and 9.8. If the diagram is missing, stop and report it as
  a blocker, because it is drawn outside this change.
  Outcome (2026-12-01): all four files are tracked with exactly these names; the pages are
  named "1 Golden path", "2 Platform by plane" and "3 Build roadmap".
- [x] 1.2 Spike the sync against the server (D4), with the exact flags of
  `sync_rsync_args` including `--rsync-path` and the personal excludes file built from
  `~/.config/git/ignore` and `.git/info/exclude`.
  - Create scratch `.env`, `.tools/x`, `.claude/settings.local.json` and
    `.claude/worktrees/w/README.md`, run the rsync with `-n -i`, and check that none of
    them appears.
  - Sync for real, create `~/oss-platform/tools/.venv/marker` on the server, delete a
    scratch tracked file locally, sync again, and confirm the scratch file is gone and the
    marker remains.
  - In a second terminal hold the server lock
    (`ssh u-server 'mkdir -p ~/.local/state/oss-platform && flock ~/.local/state/oss-platform/server.lock sleep 30'`)
    and confirm that a sync started meanwhile waits until the hold ends.

  If any check fails, switch `sync_rsync_args` to the fallback in D4 (exclude list plus
  protect rules) and record the switch here.
  Outcome (2026-12-01, rsync 3.4.1 both ends): the dry run listed none of the scratch
  ignored files (a file ignored only by `.git/info/exclude` was also left out); the second
  sync removed the deleted tracked file and kept `tools/.venv/marker` and a remote-only
  `.env`; with the server lock held for 20 s a sync started 3 s later waited 18 s and then
  succeeded, and the preflight with `-w 2` exited 75. No fallback needed.
- [x] 1.3 Spike the Dependabot schema. Validate a draft `.github/dependabot.yml` (D14)
  with `uvx check-jsonschema@0.40.0 --builtin-schema vendor.dependabot .github/dependabot.yml`.
  If `cooldown` is rejected, drop it and the 7-day wording from the spec. If
  `package-ecosystem: uv` is rejected, try the newest check-jsonschema; failing that, drop
  the schema part of the `dependabot` step and rely on GitHub's own validation after
  merge. Record the outcome here.
  Outcome (2026-12-01): check-jsonschema 0.40.0 accepts both `cooldown` and
  `package-ecosystem: uv`, and rejects an unknown ecosystem. No change to the spec.
- [x] 1.4 Spike bats from git. In a scratch directory, run
  `git clone --depth 1 --branch v1.14.0 https://github.com/bats-core/bats-core.git src`,
  check that `git -C src rev-parse HEAD` prints
  `eb7f42f8d608ac693d7a4b67474f6714ea68cfc5`, remove `src/.git`, link
  `scratch/.tools/bin/bats` to `src/bin/bats`, and check that running
  `scratch/.tools/bin/bats --version` through the link prints `Bats 1.14.0`. If the link
  breaks bats' root detection, install a two-line wrapper that `exec`s the store path
  instead, and record the switch here.
  Outcome (2026-12-01): the tag resolves to `eb7f42f8…`, and bats run through the symlink
  prints `Bats 1.14.0` and runs a test, so links work and no wrapper is needed. The
  shallow clone of the annotated tag prints a harmless "is not a commit" notice, which the
  installer shows only when the clone fails.

## 2. Walking skeleton

- [x] 2.1 Add the skeleton that makes `just check` exist:
  - `.gitignore` (D1 list, no `!` lines), so `.tools/` and `.env` are ignored from the
    first commit;
  - `versions.env` exactly as in D5;
  - `scripts/lib/common.sh` and `scripts/lib/report.sh` (D1);
  - `scripts/install-tools.sh` (D6);
  - `scripts/check-lint.sh` with only the `shellcheck` and `openspec` steps, run-all
    behaviour and step selection;
  - the `justfile` header, settings, `default`, `install-tools` (without the `uv sync`
    line, which 2.4 adds), `check`, `check-lint` and `check-tests` (D2);
  - `tests/helpers.bash` (D9), `tests/lib/common.bats` and `tests/lib/report.bats`.

  Verify: `scripts/install-tools.sh just`, then `just install-tools` and `just check`
  exit 0; `ls -l ~/.local/bin` is the same before and after; `.tools/bin/just --version`
  prints `just 1.59.0`. Also re-download the actionlint archive and check it against its
  line with `sha256sum -c`.
- [x] 2.2 Add `tests/install-tools.bats` (D9 row). Verify that it passes and that
  `just check` is green.
- [x] 2.3 Add `.gitattributes`, `.editorconfig`, `.env.example`
  (`OSS_PLATFORM_SERVER=u-server` plus commented `OSS_PLATFORM_REMOTE_DIR` and
  `OSS_PLATFORM_HOME`) and `.project-version` (`0`), and the `gitignore` lint step.
  Verify with `git -c core.excludesFile=/dev/null status --ignored --short` (so personal
  excludes do not count) that scratch
  `.env`, `.tools/x`, `.claude/settings.local.json` and `.claude/worktrees/w/README.md`
  are ignored, and that adding `!foo` to `.gitignore` makes `just check-lint gitignore`
  fail (then revert).
- [x] 2.4 Add `tools/pyproject.toml` (D7), create `tools/uv.lock` with the pinned
  `uv lock --project tools`, add the `uv sync` line to `install-tools`, and add
  `.yamllint.yaml` with the `yamllint` step. Verify that
  `tools/.venv/bin/yamllint --version` prints `yamllint 1.38.0` and `just check` is green.
- [x] 2.5 Add `scripts/check-versions.sh` (D9), `tests/check-versions.bats` and the
  `versions` step, plus `install-tools.sh --list`. Verify that the bats tests pass, that a
  scratch duplicate `UV_VERSION` line makes `just check-lint versions` name both line
  numbers, and that `just check` is green after reverting it.

## 3. Justfile conventions

- [x] 3.1 Add `scripts/check-justfile.sh` (D2 rules, read from
  `just --dump --dump-format json`, with an optional justfile argument),
  `tests/check-justfile.bats` with its fixtures, the `justfile format` step (every
  tracked `justfile` and `*.just`, each with `--justfile`), the `justfile conventions`
  step, and the `format-justfile` recipe. Add `tests/justfile.bats`. Verify that the bats
  tests pass and that a badly formatted fixture `just/example.just` imported by a scratch
  copy of the justfile makes the format step fail and name it.
- [x] 3.2 Add the `script tests` step and `tests/check-lint.bats` (run-all, PASS and
  FAIL lines, summary, step selection, a script without a test). Verify that the bats
  tests pass and that a scratch `scripts/x/y.sh` without a test makes
  `just check-lint` fail and name it.

## 4. Server delegation

- [x] 4.1 Add `scripts/lib/delegate.sh` (D3, D4), `scripts/sync-server.sh`, the
  `sync-server` recipe, `tests/lib/delegate.bats` and `tests/sync-server.bats` (D9 rows,
  with a real local rsync). Verify that the bats tests pass and that `just sync-server`
  from the workstation leaves no `.env`, `.claude/settings.local.json` or
  `.claude/worktrees/` in `~/oss-platform` (`ssh u-server 'ls -A ~/oss-platform ~/oss-platform/.claude 2>&1'`).
- [x] 4.2 Add `scripts/on-server.sh` (D3) and `tests/on-server.bats` (D9 row). Verify
  that the bats tests pass, including the `=x` argument through `zsh -c` on the
  workstation.
- [x] 4.3 Add `scripts/setup-server.sh` (D6), the `setup-server` recipe and
  `tests/setup-server.bats`. Verify from the workstation:
  - `just setup-server` reports host `u-server` and just 1.59.0 installed;
  - `ssh u-server 'readlink ~/.local/bin/just'` points into `~/.local/share/oss-platform`,
    and `ssh u-server 'zsh -ic "command -v just"'` prints `~/.local/bin/just` expanded;
  - a second run reports up to date;
  - `ssh u-server 'cd ~/oss-platform && ~/.local/bin/just setup-server'` runs in place;
  - `CI=true just setup-server` still delegates (the report names `u-server`);
  - `OSS_PLATFORM_SERVER=nonexistent.invalid just setup-server` fails with the D3
    message;
  - while `ssh u-server 'flock ~/.local/state/oss-platform/server.lock sleep 20'` holds
    the lock, `just setup-server` waits and then succeeds.

  Outcome (2026-12-01): every point held. The first report already read
  `just 1.59.0 up to date`, because the remote bootstrap (`install-tools.sh --quiet just`)
  installs just quietly just before the recipe runs; the `~/.local/bin/just` link was
  created by that first run. Unreachable host: exit 1 in 0.05 s with the D3 message. Held
  lock: the run started 3 s into a 20 s hold waited 18 s, then passed. A scratch server
  recipe called with `'a b' =x '$HOME' "it's"` printed those four arguments on u-server
  and its exit status 3 came back as the local status.

## 5. Workflow and documentation checks

- [x] 5.1 Add `.github/actionlint.yaml` (D8), `scripts/check-workflows.sh` (D8 rules,
  using yq), `tests/check-workflows.bats` with its fixtures, and the `actionlint` and
  `workflows` steps. Verify that the bats tests pass, and that the pinned actionlint run
  on a fixture workflow with `runs-on: ubuntu-26.04` passes with the config and fails
  without it.
- [x] 5.2 Add `scripts/check-docs.sh` (D9), `tests/check-docs.bats` with its fixtures,
  and the `docs` step. Verify that the bats tests and `just check-lint` pass.

## 6. CI, security and contribution files

- [x] 6.1 Add `.github/workflows/ci.yml` exactly as in D8. Verify that
  `just check-lint actionlint workflows yamllint` passes and `just check` is green.
- [x] 6.2 Add `.github/dependabot.yml` (D14, as settled by spike 1.3) and the
  `dependabot` step with the one-entry-per-uv-project rule, and extend
  `tests/check-lint.bats` with a fixture whose second `uv.lock` has no entry. Verify that
  the bats tests and `just check` pass.
- [x] 6.3 Add `.github/PULL_REQUEST_TEMPLATE.md` (D14), `.github/release.yml` (D13) and
  `tests/repository-files.bats` (four headings, the three checklist items, category
  order with dependencies first and `*` last, `.project-version` an integer). Verify that
  the bats tests pass.
- [x] 6.4 Adopt the shared security workflow (D18). Check
  `GH_TOKEN="$(gh auth token -u u-ways)" gh release list -R u-ways/oss-security-workflows`.
  If no release exists, record the blocker in this task and report it; groups 7 to 9 may
  go on, but task 10.3 (opening the pull request for merge) waits until a release exists
  and this task is done. Otherwise add
  `.github/workflows/security.yml` pinned to the release's commit SHA with its
  `# vX.Y.Z` comment and the permissions its README lists, each commented. Verify that
  `just check` is green.
  Outcome (2026-12-01): at first no release existed, so the caller was wired with a
  placeholder pin. `u-ways/oss-security-workflows` then published v1.0.0 at
  `e9683f08fd9b5379994688a8637b8f376bb00988` (the floating tag `v1` points at the same
  commit), and the caller is now pinned to that SHA with `# v1.0.0`. It grants the four
  permissions that release's README lists (`actions: read`, `contents: read`,
  `pull-requests: write`, `security-events: write`), each commented; `packages: read` is
  left out because this repository scans no private image.
  Deviation (after the first Security run, task 10.3): the caller also passes
  `licences-policy: .github/licences-policy.yaml`, a copy of the v1.0.0 default grant
  policy that ignores only yamllint (D7, D18), and the `security-events` comment now says
  why the grant is needed although SARIF upload stays off.

## 7. Releases

- [x] 7.1 Add `scripts/next-version.sh` (D13) and `tests/next-version.bats` against a
  temporary git repository (helpers' git isolation, lightweight tags): no tag gives
  `v0.1.0`, `v0.3.2` gives `v0.4.0`, major 1 over `v0.9.0` gives `v1.0.0`, non-release
  tags are ignored, and a higher-major tag is an error. Verify that the bats tests pass.
- [x] 7.2 Add `scripts/draft-release.sh`, the `draft-release` recipe,
  `.github/workflows/draft-release.yml` (D8) and `tests/draft-release.bats` with a fake
  `gh`. Verify that the bats tests pass and `just check` is green.
- [x] 7.3 Add `scripts/publish-release.sh`, the `publish-release` recipe and
  `tests/publish-release.bats`. Verify that the bats tests pass.
- [x] 7.4 Write `docs/RELEASING.md`: the version rule, what the draft workflow does, how
  to publish with `just publish-release`, how to make a patch release by editing the
  draft's tag, how to cut a new major (an ADR plus an edit of `.project-version`), and that
  published releases are immutable. Verify that the `docs` step passes.

## 8. Repository settings, merging and drift

- [x] 8.1 Add `.github/rulesets/main.json` and `.github/rulesets/release-tags.json`
  (D10), and `tests/rulesets.bats` with jq assertions:
  - the `Managed: ` prefix;
  - rule types present;
  - `allowed_merge_methods == ["squash"]` and 0 approvals;
  - `Result` and `Security / Result`, each with `integration_id` 15368;
  - the admin bypass in `pull_request` mode on `main`;
  - tag rules `deletion`, `non_fast_forward` and `update` on `refs/tags/v*`.

  Verify that the bats tests pass.
- [x] 8.2 Add `.github/repository.json` (D11) and extend `tests/rulesets.bats`: squash
  only, `PR_TITLE` and `PR_BODY`, auto-merge allowed, read-only workflow token, push
  protection enabled, `immutable_releases` true. Verify that the bats tests pass.
- [x] 8.3 Add `scripts/apply-rulesets.sh`, its recipe and `tests/apply-rulesets.bats`
  (D9 row). Verify that the bats tests pass.
- [x] 8.4 Add `scripts/diff-rulesets.sh` (drift and bypasses), its recipe and
  `tests/diff-rulesets.bats` (D9 row). Verify that the bats tests pass.
- [x] 8.5 Add `scripts/apply-repo-settings.sh`, its recipe and
  `tests/apply-repo-settings.bats` (D9 row). Verify that the bats tests pass.
- [x] 8.6 Add `scripts/merge-pr.sh` (D12), its recipe and `tests/merge-pr.bats` (D9
  row). Verify that the bats tests pass and that no test path reaches `gh pr merge`
  unless every required check is green.

## 9. Documentation and decisions

- [x] 9.1 Write `AGENTS.md` (D14 outline, generic wording) and `CLAUDE.md` (exactly
  `@AGENTS.md`). Verify that the `docs` step passes.
- [x] 9.2 Write `docs/adr/README.md` (rules, statuses, index) and `000-template.md`
  (D16, sentence-case headings). Verify that the `docs` step passes.
- [x] 9.3 Write ADR 001 "Build the IDP on OpenChoreo" (D16), Accepted, under about 100
  lines. Verify that every cited URL resolves (`curl -fsIL <url>` exits 0) and that the
  `docs` step passes.
- [x] 9.4 Write ADR 002 "Adopt spec-driven development with OpenSpec" as
  `002-adopt-spec-driven-development-with-openspec.md` (D16). Verify the links and the
  `docs` step as in 9.3.
- [x] 9.5 Write ADR 003 "Use just as the only command surface" (D16), including
  delegation, imports and the `install-tools`/`setup-server` split. Verify the links and
  the `docs` step as in 9.3.
- [x] 9.6 Write `docs/capstone.md` with the D16 seed rows. Verify that the `docs` step
  passes (unique IDs, every delivering change exists).
- [x] 9.7 Add `scripts/export-diagrams.sh`, the `export-diagrams` recipe and
  `tests/export-diagrams.bats`. For each `docs/*.drawio` the script reads the page names
  from the file's `<diagram name="…">` elements, because an index past the last page
  silently renders the last page. For page `i` (1-based, as `--page-index` expects) it
  runs `drawio --export --format png --page-index <i> --output docs/<base>-<slug>.png`,
  where `<slug>` is the page name in lower-case kebab form ("1 Golden path" becomes
  `1-golden-path`). With neither `DISPLAY` nor `WAYLAND_DISPLAY` set it uses `xvfb-run`,
  and it fails with a clear message when `drawio` is missing, or when no display and no
  `xvfb-run` exist. Verify on the workstation that `just export-diagrams` re-creates the
  three PNG names from 1.1.
  Outcome (2026-12-01): the export uses `--scale 2 --border 10 --embed-diagram`, the
  settings the committed PNGs were made with, so the re-export was byte-identical
  (`git status docs/` stayed clean).
- [x] 9.8 Write `README.md` (D15), with every roadmap row Planned. Verify that the
  `docs` step passes (every relative link resolves, every `just` recipe shown exists, the
  roadmap matches the archive) and that `just check` passes.

## 10. Integration and roll-out

- [x] 10.1 Run a clean-clone check. Clone the branch into a temporary directory, then
  run `scripts/install-tools.sh just`, `just install-tools` and `just check`. Verify that
  all exit 0 with no pre-existing `.tools/` or `tools/.venv`.
  Outcome (2026-12-01): passed from a fresh clone with an empty tool store as well: every
  download matched its checksum, 13 lint steps passed and 204 bats tests passed.
- [x] 10.2 Review the full diff, the commit messages and the pull request description
  against `AGENTS.md`: independence, no tool attribution, British English, no secrets.
  Verify that `git log --format=%B origin/main..HEAD` shows only Conventional Commits
  with no co-author or "generated" trailers.
- [x] 10.3 Push the branch and open the pull request using the template. Verify that
  `Check`, `Result` and `Security / Result` pass on GitHub.
  Outcome (2026-12-01): pull request #2 is open; `Check` and `Result` passed throughout.
  With the caller repinned to v1.0.0 (task 6.4) the Security workflow started, and its
  first run (46613070075, on `aec8980`) failed `Security / Result` on two findings. The
  commit that recorded them (`ca9a194`) quoted the flagged value and so added a third,
  which its run (46613896564) reported; three findings were blocking, not two:
  - Secrets: gitleaks `generic-api-key` flagged
    `openspec/changes/add-osp-cli/design.md:404`, an example image reference in a sample
    plan (the `orders-api` image with a 12-hex tag). It is not a secret. That design now
    shows a placeholder, as the plan above it does.
  - Secrets: the same rule flagged `ca9a194`'s quote in this file (line 275). A later
    commit removed it, but the pull request's history scan still reads `ca9a194`, and
    the branch could not be rewritten, so `.gitleaksignore` names that one commit's
    fingerprint (D18).
  - SCA (licences): grant denied yamllint 1.38.0 (`GPL-3.0-or-later`) from
    `tools/uv.lock` under the default policy. The caller now passes
    `.github/licences-policy.yaml`, which ignores only yamllint (D7, D18).
  Run 46616540881 on `63b8357` passed `Security / Result`: Plan, Secrets (no findings),
  SCA, SAST, IaC, Workflow lint and Dependency review passed; Container scan and
  Scorecard are skipped by default. grant still reports check-jsonschema, pathspec and
  the `oss-platform-tools` project itself as having no detected licence (LOW, not
  blocking).
- [x] 10.4 With the owner's token, run `just apply-repo-settings`, then
  `just apply-rulesets` twice (the first creates, the second updates), then
  `just diff-rulesets`. Verify that:
  - `diff-rulesets` exits 0;
  - `gh api repos/u-ways/oss-platform` reports squash-only merges, `allow_auto_merge` and
    `delete_branch_on_merge: true`;
  - `gh api repos/u-ways/oss-platform/immutable-releases` reports `enabled: true`. If the
    `PUT` was refused, record the response here, ask the owner to switch immutable
    releases on in the repository settings, and re-check.

  Outcome (2026-12-01): before, merge commits and rebase merges were allowed, auto-merge
  and branch deletion were off, and `immutable-releases` read `{"enabled":false}`. After
  `just apply-repo-settings`: squash only with `PR_TITLE`/`PR_BODY`, `allow_auto_merge`
  and `delete_branch_on_merge` true, secret scanning and push protection enabled,
  Dependabot security updates enabled, the workflow token read-only, the topics and the
  `dependencies` label set, and `immutable-releases` reads `{"enabled":true}` (the `PUT`
  was accepted). `just apply-rulesets` printed `created` for both rulesets, then
  `updated` for both; `just diff-rulesets` printed "no drift, and no bypass on main in
  the last week" and exited 0.
  Order: this ran before task 10.3 was green, against step 4 of the design's Migration
  Plan, so that the merge-guard drill (10.6) could run. From then on `main` required
  `Security / Result`, which only a branch carrying `security.yml` produces, so the
  Security fixes were committed to this pull request rather than a separate one.
- [ ] 10.5 Prove the protection works:
  - `gh api repos/u-ways/oss-platform/rules/branches/main` lists the D10 rules with both
    required checks;
  - `gh api repos/u-ways/oss-platform/rulesets/<id>` for "Managed: release tags" shows
    `enforcement: active`, target `tag`, `refs/tags/v*` and the three rules;
  - pushing an empty signed commit based on `origin/main` (`git push origin <sha>:main`)
    is rejected by the ruleset. If it is accepted, stop, report the misconfiguration and
    revert it through a pull request;
  - the pull request shows squash as the only merge method and requests no approval.

  Status (2026-12-01): `rules/branches/main` lists deletion, non_fast_forward,
  required_linear_history, required_signatures, pull_request (`squash` only) and
  required_status_checks (`Result` and `Security / Result`, both integration 15368). The
  tag ruleset reads active, target `tag`, `refs/tags/v*`, rules deletion,
  non_fast_forward and update, admin bypass `always`. On pull request #2 GraphQL reports
  `squashMergeAllowed: true`, merge and rebase not allowed, and `reviewDecision: null`
  (no approval requested). The direct-push probe was not run: the session's permission
  policy refused a push to `main`, so it remains to be done by the owner: create an empty
  signed commit on `origin/main` (`git commit --allow-empty -S` on a detached
  `origin/main`), run `git push origin <sha>:main`, and confirm that GitHub rejects it
  naming the ruleset.
- [x] 10.6 Prove the merge guard. Open a throwaway pull request whose `Result` fails (a
  scratch script with a ShellCheck warning). Verify that `just merge-pr <n>` exits
  non-zero naming `Result` and that the pull request stays open. Record here its
  `mergeStateStatus` (`gh pr view <n> --json mergeStateStatus`) and GraphQL
  `viewerCanMergeAsAdmin`; if the latter is true, the raw merge API would let the owner's
  token bypass the red check, as the Risks section assumes. Close the pull request,
  delete its branch, and verify that `just diff-rulesets` still exits 0.

  Outcome (2026-12-01): throwaway pull request #3 (a script with SC2086) turned `Check`
  and `Result` red. `just merge-pr 3` exited 1 with "required check Result concluded
  failure on c8cb146…", "required check Security / Result has no run on c8cb146…" and
  "check Check concluded failure on c8cb146…", and made no merge request (no auto-merge
  was set). `mergeStateStatus` was `BLOCKED` and `viewerCanMergeAsAdmin` was `false` for
  the owner's token. The pull request was closed and its branch deleted; `just
  diff-rulesets` still exited 0.
- [x] 10.7 Prove the secret gate. Open a throwaway pull request adding a file with a fake
  generic credential (a random 40-character value assigned to `api_key`), which the
  shared workflow's gitleaks flags. Verify that `Security / Result` fails and
  `just merge-pr <n>` refuses. If push protection blocks the push first, record that and
  use another generic form. Close the pull request and delete its branch.
  Outcome (2026-12-01): throwaway pull request #4 added `secret-gate-drill.txt` with a
  random 40-character value assigned to `api_key`. It was based on this branch, because
  `main` had no `security.yml` yet (a pull request from `main` gets no Security run at
  all). Push protection did not block the push. gitleaks reported one CRITICAL blocking
  finding, `feafa53…:secret-gate-drill.txt:generic-api-key:2`, so `Security / Secrets`
  and `Security / Result` failed while `Check` and `Result` passed; this branch's
  `.gitleaksignore` entry did not hide it. `just merge-pr 4` exited 1 with "required
  check Security / Result concluded failure on feafa53…" and made no merge request;
  `mergeStateStatus` was `BLOCKED`. The pull request was closed and its branch deleted;
  `just diff-rulesets` still exited 0.
- [x] 10.8 Archive the change in the pull request (`openspec archive bootstrap-repository -y`),
  flip this change's README roadmap row to Done, and check that
  `openspec/specs/repository-workflow/spec.md` exists with this Purpose. Verify that
  `just check` passes and CI is green again.
  Outcome (2026-12-01): archived as `openspec/changes/archive/2026-12-01-bootstrap-repository`
  (OpenSpec warned about the open tasks 10.5, 10.8 to 10.10 and continued because of
  `-y`); `openspec/specs/repository-workflow/spec.md` was created with its Purpose and
  every requirement, the README roadmap row reads Done, and
  `openspec validate --all --strict --no-interactive` passed 10 of 10.
- [ ] 10.9 Merge with `just merge-pr <n>`. Verify that the pull request is squash-merged,
  that the `Draft release` workflow on `main` leaves exactly one draft, `v0.1.0`,
  targeting the merge commit (`gh release list`), and that `just diff-rulesets` exits 0.
- [ ] 10.10 Publish the first release with `just publish-release`. Verify that
  `gh api repos/u-ways/oss-platform/releases/tags/v0.1.0 --jq .immutable` prints `true`
  and that the tag points at the merge commit.
