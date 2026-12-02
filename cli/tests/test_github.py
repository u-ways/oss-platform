"""The gh adapter over a recording runner: the token travels in the environment, never in argv (design D4)."""

import base64
import json
from pathlib import Path

import pytest
from fakes import FIXTURES, FakeRunner

from osp.errors import Conflict, OspError
from osp.github import Completed, GhCli, RepoExists, repo_from_api, subprocess_runner
from osp.logs import Masker

GH = FIXTURES / "github"
TOKEN = "gho_owner-test-token-0001"


def recorded(name: str) -> str:
    return (GH / name).read_text()


def cli(runner: FakeRunner, env: dict[str, str] | None = None) -> GhCli:
    return GhCli(runner, env or {}, "u-ways", "u-ways/fastapi-app-template", Masker())


def owner_runner() -> FakeRunner:
    return FakeRunner(
        {
            ("gh", "auth", "token", "--user", "u-ways"): Completed(0, TOKEN + "\n", ""),
            ("gh", "api", "user"): Completed(0, "u-ways\n", ""),
            ("gh", "api", "repos/u-ways/fastapi-app-template"): Completed(0, recorded("repo-template.json"), ""),
            ("gh", "api", "repos/u-ways/fastapi-app-template/contents/catalog-info.yaml?ref=main"): Completed(
                0, recorded("contents-catalog-info.json"), ""
            ),
            ("gh", "api", "repos/u-ways/fastapi-app-template/commits/main"): Completed(
                0, recorded("commit-main.json"), ""
            ),
            ("gh", "api", "repos/u-ways/fastapi-app-template/rules/branches/main"): Completed(
                0, recorded("rules-main.json"), ""
            ),
            ("gh", "repo", "list"): Completed(0, recorded("repo-list-topic.json"), ""),
            ("gh", "pr", "checks"): Completed(0, recorded("pr-checks.json"), ""),
            ("gh", "api", "-X", "PUT"): Completed(0, "{}", ""),
        }
    )


def test_token_passed_by_environment() -> None:
    runner = owner_runner()
    gh = cli(runner)
    gh.login()
    gh.set_topics("orders-api", ["oss-platform-app", "team-payments"])
    calls = [c for c in runner.calls if c.argv[:3] != ["gh", "auth", "token"]]
    assert calls and all(c.env.get("GH_TOKEN") == TOKEN for c in calls)
    assert all(TOKEN not in " ".join(c.argv) for c in runner.calls)
    assert json.loads(runner.calls[-1].stdin or "{}") == {"names": ["oss-platform-app", "team-payments"]}


def test_active_gh_account_untouched() -> None:
    runner = owner_runner()
    gh = cli(runner)
    gh.login()
    gh.get_repo("u-ways/fastapi-app-template")
    argvs = [c.argv for c in runner.calls]
    assert ["gh", "auth", "token", "--user", "u-ways"] in argvs
    assert not [a for a in argvs if a[:3] in (["gh", "auth", "switch"], ["gh", "auth", "login"])]


def test_explicit_gh_token_is_used() -> None:
    runner = owner_runner()
    explicit = "gho_" + "x" * 16
    gh = cli(runner, {"GH_TOKEN": explicit})
    gh.login()
    assert [c.argv[:3] for c in runner.calls] == [["gh", "api", "user"]]
    assert runner.calls[0].env["GH_TOKEN"] == explicit


def test_no_owner_login() -> None:
    gh = cli(FakeRunner({("gh", "auth", "token"): Completed(1, "", "no oauth token found for u-ways")}))
    with pytest.raises(OspError, match="no gh login"):
        gh.login()


def test_recorded_replies_parse() -> None:
    gh = cli(owner_runner())
    repo = gh.get_repo("u-ways/fastapi-app-template")
    assert repo is not None and repo.is_template and repo.default_branch == "main"
    text = gh.read_file("u-ways/fastapi-app-template", "catalog-info.yaml", "main")
    assert text is not None and "kind: Component" in text
    head = gh.head("u-ways/fastapi-app-template", "main")
    assert len(head.sha) == 40 and head.authored_at.endswith("Z")
    assert "pull_request" in gh.branch_rules("u-ways/fastapi-app-template", "main")
    assert gh.list_app_repos("oss-platform-app") == []
    checks = gh.pr_checks("u-ways/fastapi-app-template", 5)
    assert checks and all(c.bucket == "pass" for c in checks)


def test_runs_and_jobs_parse() -> None:
    runs = json.loads(recorded("ci-runs.json"))
    jobs = json.loads(recorded("ci-jobs.json"))
    runner = FakeRunner(
        {
            ("gh", "auth", "token"): Completed(0, TOKEN, ""),
            ("gh", "api", "repos/u-ways/orders-api/actions/workflows/CI.yml/runs?head_sha=abc&per_page=20"): Completed(
                0, json.dumps(runs), ""
            ),
            ("gh", "api", "repos/u-ways/orders-api/actions/workflows/BOOTSTRAP.yml/runs?per_page=5"): Completed(
                1, "", "gh: Not Found (HTTP 404)"
            ),
            ("gh", "api", f"repos/u-ways/orders-api/actions/runs/{runs['workflow_runs'][0]['id']}/jobs"): Completed(
                0, json.dumps(jobs), ""
            ),
        }
    )
    gh = cli(runner)
    (run, *_) = gh.workflow_runs("orders-api", ".github/workflows/CI.yml", "abc")
    assert run.conclusion == "success" and run.url.startswith("https://github.com/")
    assert gh.workflow_runs("orders-api", ".github/workflows/BOOTSTRAP.yml") == []
    publish = next(j for j in gh.run_jobs("orders-api", run.id) if j.name == "Publish")
    assert publish.conclusion == "success"


def test_create_repo_and_errors() -> None:
    runner = FakeRunner(
        {
            ("gh", "auth", "token"): Completed(0, TOKEN, ""),
            ("gh", "repo", "create", "u-ways/taken"): Completed(
                1, "", "GraphQL: Name already exists on this account (createRepository)"
            ),
            ("gh", "repo", "create", "u-ways/broken"): Completed(1, "", "HTTP 422: something else"),
            ("gh", "repo", "create", "u-ways/orders-api"): Completed(0, "https://github.com/u-ways/orders-api\n", ""),
            ("gh", "api", "repos/u-ways/missing"): Completed(1, "", "gh: Not Found (HTTP 404)"),
        }
    )
    gh = cli(runner)
    gh.create_repo("orders-api", visibility="public", description="Orders API")
    assert runner.calls[-1].argv == [
        "gh",
        "repo",
        "create",
        "u-ways/orders-api",
        "--template",
        "u-ways/fastapi-app-template",
        "--public",
        "--description",
        "Orders API",
    ]
    with pytest.raises(RepoExists):
        gh.create_repo("taken", visibility="private", description="")
    with pytest.raises(OspError, match="something else"):
        gh.create_repo("broken", visibility="private", description="")
    assert gh.get_repo("missing") is None


def test_commit_through_graphql() -> None:
    runner = FakeRunner(
        {
            ("gh", "auth", "token"): Completed(0, TOKEN, ""),
            ("gh", "api", "graphql"): Completed(
                0, json.dumps({"data": {"createCommitOnBranch": {"commit": {"oid": "f" * 40}}}}), ""
            ),
        }
    )
    gh = cli(runner)
    oid = gh.commit_files("orders-api", "main", "a" * 40, "chore(ownership): assign", {"catalog-info.yaml": "x: 1\n"})
    assert oid == "f" * 40
    body = json.loads(runner.calls[-1].stdin or "{}")
    change = body["variables"]["input"]
    assert change["expectedHeadOid"] == "a" * 40
    assert change["branch"] == {"repositoryNameWithOwner": "u-ways/orders-api", "branchName": "main"}
    assert base64.b64decode(change["fileChanges"]["additions"][0]["contents"]) == b"x: 1\n"
    runner.answers[("gh", "api", "graphql")] = Completed(
        1, "", 'GraphQL: Expected branch to point to "abc" but it did not'
    )
    with pytest.raises(Conflict):
        gh.commit_files("orders-api", "main", "a" * 40, "m", {"f": "x"})


def test_branches_and_pull_requests() -> None:
    runner = FakeRunner(
        {
            ("gh", "auth", "token"): Completed(0, TOKEN, ""),
            ("gh", "api", "repos/u-ways/orders-api/git/ref/heads/osp/ownership-payments"): Completed(
                1, "", "gh: Not Found (HTTP 404)"
            ),
            ("gh", "api", "repos/u-ways/orders-api/git/ref/heads/main"): Completed(
                0, json.dumps({"object": {"sha": "b" * 40}}), ""
            ),
            ("gh", "api", "-X", "POST"): Completed(0, "{}", ""),
            ("gh", "pr", "list"): Completed(0, "[]", ""),
            ("gh", "pr", "create"): Completed(0, "https://github.com/u-ways/orders-api/pull/7\n", ""),
            ("gh", "pr", "merge"): Completed(0, "", ""),
            ("gh", "pr", "view"): Completed(0, json.dumps({"files": [{"path": "catalog-info.yaml"}]}), ""),
            ("gh", "pr", "checks"): Completed(
                8, json.dumps([{"name": "Validate", "bucket": "pending", "link": ""}]), ""
            ),
            ("gh", "workflow", "run"): Completed(0, "", ""),
            ("gh", "api", "repos/u-ways/orders-api/rules/branches/main"): Completed(1, "", "gh: Not Found (HTTP 404)"),
        }
    )
    gh = cli(runner)
    assert gh.branch_sha("orders-api", "osp/ownership-payments") is None
    assert gh.branch_sha("orders-api", "main") == "b" * 40
    gh.create_branch("orders-api", "osp/ownership-payments", "b" * 40)
    assert json.loads(runner.calls[-1].stdin or "{}") == {"ref": "refs/heads/osp/ownership-payments", "sha": "b" * 40}
    assert gh.open_prs("orders-api", "osp/ownership-payments") == []
    pr = gh.create_pr("orders-api", head="osp/ownership-payments", base="main", title="t", body="the body")
    assert pr.number == 7 and runner.calls[-1].stdin == "the body"
    assert gh.pr_checks("orders-api", 7)[0].bucket == "pending"
    assert gh.pr_files("orders-api", 7) == ["catalog-info.yaml"]
    assert runner.calls[-1].argv[1:] == ["pr", "view", "7", "--repo", "u-ways/orders-api", "--json", "files"]
    gh.merge_pr("orders-api", 7, "c" * 40)
    assert runner.calls[-1].argv[-4:] == ["--squash", "--admin", "--match-head-commit", "c" * 40]
    gh.dispatch("orders-api", ".github/workflows/CI.yml", "main")
    assert runner.calls[-1].argv == ["gh", "workflow", "run", "CI.yml", "--repo", "u-ways/orders-api", "--ref", "main"]
    assert gh.branch_rules("orders-api", "main") == []
    listed = [
        {
            "number": 7,
            "url": "u7",
            "headRefOid": "c" * 40,
            "isCrossRepository": False,
            "headRepositoryOwner": {"login": "u-ways"},
        },
        {
            "number": 9,
            "url": "u9",
            "headRefOid": "d" * 40,
            "isCrossRepository": True,
            "headRepositoryOwner": {"login": "outsider"},
        },
    ]
    runner.answers[("gh", "pr", "list")] = Completed(0, json.dumps(listed), "")
    own, fork = gh.open_prs("orders-api", "osp/ownership-payments")
    assert (own.number, own.head_oid, own.cross_repository, own.head_owner) == (7, "c" * 40, False, "u-ways")
    assert (fork.number, fork.cross_repository, fork.head_owner) == (9, True, "outsider")
    fields = runner.calls[-1].argv[runner.calls[-1].argv.index("--json") + 1].split(",")
    assert {"isCrossRepository", "headRepositoryOwner", "headRefOid"} <= set(fields)
    runner.answers[("gh", "pr", "checks")] = Completed(4, "", "auth")
    with pytest.raises(OspError):
        gh.pr_checks("orders-api", 7)
    runner.answers[("gh", "pr", "checks")] = Completed(1, "", "no required checks reported")
    assert gh.pr_checks("orders-api", 7) == []


def test_repo_from_api_handles_generated_repositories() -> None:
    data = json.loads(recorded("repo-template.json"))
    data["template_repository"] = {"full_name": "u-ways/fastapi-app-template"}
    repo = repo_from_api(data)
    assert repo.template == "u-ways/fastapi-app-template" and repo.name == "fastapi-app-template"


def test_read_file_edge_cases() -> None:
    runner = FakeRunner(
        {
            ("gh", "auth", "token"): Completed(0, TOKEN, ""),
            ("gh", "api", "repos/u-ways/a/contents/x?ref=main"): Completed(0, "[]", ""),
            ("gh", "api", "repos/u-ways/a/contents/y?ref=main"): Completed(1, "", "gh: Not Found (HTTP 404)"),
        }
    )
    gh = cli(runner)
    assert gh.read_file("a", "x", "main") is None and gh.read_file("a", "y", "main") is None


def test_subprocess_runner(tmp_path: Path) -> None:
    done = subprocess_runner(
        ["sh", "-c", 'printf "%s" "$OSP_TEST_VALUE"'], env={"OSP_TEST_VALUE": "in-env"}, timeout=10
    )
    assert (done.returncode, done.stdout) == (0, "in-env")
    assert subprocess_runner([str(tmp_path / "missing")], timeout=10).returncode == 127
    assert subprocess_runner(["sleep", "5"], timeout=0.2).returncode == 124
