"""One contract suite, run against FakeGitHub and against the gh adapter on recorded replies, so the fake the
scenario tests use cannot drift from what `gh` answered for the template repository (spike 1.1)."""

import json
from collections.abc import Callable

import pytest
from fakes import TEMPLATE, FakeClock, FakeGhcr, FakeGitHub
from recorded import github_runner, recorded_gh

from osp.github import GhCli, GitHub, RepoExists
from osp.logs import Masker

BUCKETS = {"pass", "fail", "pending", "skipping", "cancel"}


def fake() -> GitHub:
    github = FakeGitHub(FakeClock(), FakeGhcr())
    github.repo(TEMPLATE).rules = [rule["type"] for rule in json.loads(recorded_gh("rules-main.json"))]
    return github


def gh_cli() -> GitHub:
    return GhCli(github_runner(), {}, "u-ways", TEMPLATE, Masker())


IMPLEMENTATIONS: list[Callable[[], GitHub]] = [fake, gh_cli]


@pytest.fixture(params=IMPLEMENTATIONS, ids=["fake", "gh"])
def github(request: pytest.FixtureRequest) -> GitHub:
    factory: Callable[[], GitHub] = request.param
    return factory()


def test_login_is_the_owner(github: GitHub) -> None:
    assert github.login() == "u-ways"


def test_template_repository_facts(github: GitHub) -> None:
    repo = github.get_repo(TEMPLATE)
    assert repo is not None
    assert (repo.full_name, repo.default_branch, repo.is_template, repo.template) == (TEMPLATE, "main", True, None)
    assert repo.url == "https://github.com/u-ways/fastapi-app-template"


def test_missing_repository_reads_as_none(github: GitHub) -> None:
    assert github.get_repo("u-ways/absent") is None


def test_existing_name_is_refused_on_create(github: GitHub) -> None:
    with pytest.raises(RepoExists):
        github.create_repo("fastapi-app-template", visibility="public", description="")


def test_files_read_as_text(github: GitHub) -> None:
    catalog = github.read_file(TEMPLATE, "catalog-info.yaml", "main")
    assert catalog is not None and "kind: Component" in catalog and "owner: group:default/platform" in catalog
    assert github.read_file(TEMPLATE, "absent.yaml", "main") is None


def test_head_commit(github: GitHub) -> None:
    head = github.head(TEMPLATE, "main")
    assert len(head.sha) == 40 and all(c in "0123456789abcdef" for c in head.sha)
    assert head.authored_at.endswith("Z")


def test_branch_rules_name_the_pull_request_rule(github: GitHub) -> None:
    rules = github.branch_rules(TEMPLATE, "main")
    assert "pull_request" in rules and "required_status_checks" in rules


def test_required_checks_have_known_buckets(github: GitHub) -> None:
    checks = github.pr_checks(TEMPLATE, 5)
    assert checks and all(c.name and c.bucket in BUCKETS for c in checks)


def test_no_app_repositories_yet(github: GitHub) -> None:
    assert github.list_app_repos("oss-platform-app") == []
