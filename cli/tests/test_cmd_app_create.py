"""`osp app create`: one test per spec scenario, named after it, run against the fakes."""

from conftest import World
from fakes import OWNER, TEMPLATE

from osp.errors import OspError


def test_deployed_to_development(world: World) -> None:
    world.ghcr.public.add(f"{OWNER}/orders-api")
    result = world.run("app", "create", "orders-api", "--team", "payments")
    assert result.code == 0, result.err
    assert "https://github.com/u-ways/orders-api" in result.out
    assert "portal: http://openchoreo.localhost:8180/catalog/team-payments/component/orders-api" in result.out
    for step in ("repository", "bootstrap", "topics", "ownership", "component", "CI image", "workload", "development"):
        assert step in result.out
    assert "next: clone u-ways/orders-api" in result.out
    binding = world.oc.store[("team-payments", "releasebindings", "orders-api-development")]
    assert binding["status"]["conditions"][0]["status"] == "True"


def test_new_repository(world: World) -> None:
    world.ghcr.public.add(f"{OWNER}/orders-api")
    result = world.run(
        "app", "create", "orders-api", "--team", "payments", "--description", "Orders", "--format", "json"
    )
    assert result.code == 0, result.err
    creates = [m for m in world.github.mutations if m[0] == "create_repo"]
    assert creates == [("create_repo", "u-ways/orders-api", "public", "Orders")]
    steps = {s["kind"]: s["result"] for s in result.json()["steps"]}
    assert steps["repository"] == "created"
    assert world.github.repo("orders-api").template == "u-ways/fastapi-app-template"


def test_run_document(world: World) -> None:
    result = world.create_app()
    assert result.code == 0, result.err
    doc = result.json()
    assert set(doc) == {"app", "team", "namespace", "project", "dryRun", "steps", "links"}
    assert doc["dryRun"] is False
    assert all(set(step) == {"marker", "action", "kind", "target", "detail", "result"} for step in doc["steps"])
    dry = world.run("app", "create", "orders-api", "--team", "payments", "--dry-run", "--format", "json").json()
    assert set(dry) == set(doc)
    assert dry["dryRun"] is True


def test_second_run_changes_nothing(world: World) -> None:
    assert world.create_app().code == 0
    gh_before, oc_before = len(world.github.mutations), len(world.oc.mutations)
    result = world.create_app()
    assert result.code == 0, result.err
    assert all(step["result"] == "unchanged" for step in result.json()["steps"])
    assert (len(world.github.mutations), len(world.oc.mutations)) == (gh_before, oc_before)


def test_plan_for_a_new_app(world: World) -> None:
    result = world.run("app", "create", "orders-api", "--team", "payments", "--dry-run")
    assert result.code == 0, result.err
    lines = result.out.splitlines()
    assert lines[0] == "Plan for orders-api (team payments, namespace team-payments, project payments):"
    markers = [(line[0], line.split()[2]) for line in lines[1:-1]]
    assert markers == [
        ("+", "repository"),
        ("+", "topics"),
        ("+", "ownership"),
        ("+", "component"),
        ("!", "package"),
        ("+", "workload"),
    ]
    assert lines[-1] == "Plan: 5 to create, 1 to change, 0 to delete. Waits: bootstrap, CI image, development."
    assert world.github.mutations == [] and world.oc.mutations == []


def test_plan_for_a_converged_app(world: World) -> None:
    assert world.create_app().code == 0
    result = world.run("app", "create", "orders-api", "--team", "payments", "--dry-run")
    assert result.code == 0, result.err
    assert result.out.splitlines()[-1] == "No changes."


def test_json_plan(world: World) -> None:
    result = world.run("app", "create", "orders-api", "--team", "payments", "--dry-run", "--format", "json")
    assert result.code == 0
    steps = result.json()["steps"]
    assert [s["marker"] for s in steps] == ["+", "+", "+", "+", "!", "+"]
    assert all({"marker", "action", "kind", "target", "detail"} <= set(s) for s in steps)


def test_unknown_team(world: World) -> None:
    result = world.run("app", "create", "orders-api", "--team", "billing")
    assert result.code == 1
    assert "catalogue, payments, platform" in result.err
    assert world.github.mutations == [] and world.oc.mutations == []


def test_reserved_name(world: World) -> None:
    result = world.run("app", "create", "oss-platform", "--team", "payments")
    assert result.code == 2
    assert world.github.calls == [] and world.oc.evaluations == []


def test_app_named_after_a_team(world: World) -> None:
    result = world.run("app", "create", "payments", "--team", "payments")
    assert result.code == 2
    assert "app names must differ from team names" in result.err
    assert world.github.calls == []


def test_invalid_app_name_is_a_usage_error(world: World) -> None:
    result = world.run("app", "create", "Orders_API", "--team", "payments")
    assert result.code == 2
    assert "lower-case letters, digits and single hyphens" in result.err
    assert world.github.calls == [] and world.oc.evaluations == [] and not world.oc.verified


def test_multi_line_description_is_folded(world: World) -> None:
    world.run("app", "create", "orders-api", "--team", "payments", "--description", "Orders\n  API   for\tcards")
    assert world.github.mutations[0] == ("create_repo", "u-ways/orders-api", "public", "Orders API for cards")


def test_token_for_another_account(world: World) -> None:
    world.github.user = "someone-else"
    result = world.run("app", "create", "orders-api", "--team", "payments")
    assert result.code == 1
    record = result.last()
    assert "someone-else" in record["message"] and "u-ways" in record["message"]
    assert "GH_TOKEN" in record["hint"] and "gh auth token --user u-ways" in record["hint"]
    assert world.github.mutations == [] and world.oc.mutations == []


def test_foreign_repository_with_the_same_name(world: World) -> None:
    world.github.repos["u-ways/orders-api"] = world.github.repos["u-ways/fastapi-app-template"].__class__(
        "orders-api", None
    )
    result = world.run("app", "create", "orders-api", "--team", "payments")
    assert result.code == 1
    assert "u-ways/orders-api exists but was not generated from" in result.last()["message"]
    assert world.github.mutations == [] and world.oc.mutations == []


def test_repository_hidden_from_the_token(world: World) -> None:
    world.github.create_repo("orders-api", visibility="public", description="")
    world.github.mutations.clear()
    world.github.hidden.add("u-ways/orders-api")
    result = world.run("app", "create", "orders-api", "--team", "payments")
    assert result.code == 1
    assert "cannot read it" in result.last()["message"]
    assert "access" in result.last()["hint"]


def test_remote_failure(world: World) -> None:
    world.github.create_error = OspError("gh repo create failed: HTTP 422 repository creation failed")
    result = world.run("app", "create", "orders-api", "--team", "payments")
    assert result.code == 1
    assert result.last()["event"] == "osp.failed" and result.last()["step"] == "repository"


def test_failure_record_in_json(world: World) -> None:
    world.github.create_error = OspError("gh repo create failed", hint="check the token")
    result = world.run("app", "create", "orders-api", "--team", "payments")
    last = result.last()
    assert (last["level"], last["event"], last["step"], result.code) == ("error", "osp.failed", "repository", 1)
    assert last["hint"] == "check the token"


def test_failure_record_in_a_terminal(world: World) -> None:
    world.env["OSP_LOG_FORMAT"] = "pretty"
    world.github.create_error = OspError("gh repo create failed", hint="check the token")
    result = world.run("app", "create", "orders-api", "--team", "payments")
    lines = result.err.splitlines()
    assert lines[-2].startswith("error: gh repo create failed") and "step=repository" in lines[-2]
    assert lines[-1] == "hint: check the token"


def test_bootstrap_finishes(world: World) -> None:
    world.github.bootstrap_delay = 40.0
    result = world.create_app()
    assert result.code == 0, result.err
    bootstrap = next(s for s in result.json()["steps"] if s["kind"] == "bootstrap")
    assert bootstrap["result"].startswith("waited")
    assert world.github.repo("orders-api").head().files.get(".github/workflows/BOOTSTRAP.yml") is None


def test_bootstrap_run_fails(world: World) -> None:
    world.github.bootstrap_fails = True
    result = world.run("app", "create", "orders-api", "--team", "payments")
    assert result.code == 1
    assert "actions/runs/" in result.last()["message"] and result.last()["step"] == "bootstrap"
    assert world.clock.sleeps.count(5.0) < 10


def test_bootstrap_rerun_after_a_failure_counts(world: World) -> None:
    world.github.bootstrap_fails = True
    assert world.run("app", "create", "orders-api", "--team", "payments").code == 1
    world.github.bootstrap_fails = False
    world.github.bootstrap("orders-api")
    assert world.create_app().code == 0


def test_bootstrap_times_out(world: World) -> None:
    world.github.bootstrap_delay = None
    result = world.run("app", "create", "orders-api", "--team", "payments")
    assert result.code == 1
    assert "BOOTSTRAP.yml still exists" in result.last()["message"]
    assert "re-running the same command resumes" in result.last()["hint"]


def test_different_team_on_re_run(world: World) -> None:
    assert world.create_app().code == 0
    before = list(world.github.mutations)
    result = world.run("app", "create", "orders-api", "--team", "catalogue")
    assert result.code == 1
    assert "osp app owner set" in result.last()["hint"]
    assert world.github.mutations == before


def test_resume_after_bootstrap_with_the_templates_default_owner(world: World) -> None:
    world.github.create_repo("orders-api", visibility="public", description="")
    world.clock.sleep(30)
    repo = world.github.repo("orders-api")
    assert "owner: group:default/platform" in repo.head().files["catalog-info.yaml"]
    assert world.create_app().code == 0
    assert repo.topics == ["oss-platform-app", "team-payments"]
    assert "owner: group:default/payments" in repo.head().files["catalog-info.yaml"]


def test_records_written_in_one_commit(world: World) -> None:
    template = world.github.repo(TEMPLATE).head().files
    template[".github/CODEOWNERS"] = "# Default owners.\n* @template-maintainer\n/docs/ @docs-writer\n"
    assert world.create_app().code == 0
    commits = [m for m in world.github.mutations if m[0] == "commit"]
    message = "chore(ownership): assign orders-api to team payments"
    assert commits == [("commit", "u-ways/orders-api", "main", message, ".github/CODEOWNERS", "catalog-info.yaml")]
    files = world.github.repo("orders-api").head().files
    assert files[".github/CODEOWNERS"] == "# Default owners.\n* @u-ways\n/docs/ @docs-writer\n"
    assert "owner: group:default/payments" in files["catalog-info.yaml"]


def test_records_already_correct(world: World) -> None:
    assert world.create_app().code == 0
    result = world.create_app()
    ownership = next(s for s in result.json()["steps"] if s["kind"] == "ownership")
    assert ownership["result"] == "unchanged"
    assert len([m for m in world.github.mutations if m[0] == "commit"]) == 1


def test_direct_commit_without_a_pull_request_rule(world: World) -> None:
    assert world.create_app().code == 0
    kinds = [m[0] for m in world.github.mutations]
    assert "commit" in kinds and "create_pr" not in kinds and "merge_pr" not in kinds


def _created_with_rules(world: World) -> None:
    world.github.create_repo("orders-api", visibility="public", description="")
    world.clock.sleep(30)
    world.github.repo("orders-api").rules = ["deletion", "pull_request", "required_status_checks"]


def test_pull_request_when_the_branch_requires_one(world: World) -> None:
    _created_with_rules(world)
    repo = world.github.repo("orders-api")
    before = len(repo.branches["main"])
    result = world.create_app()
    assert result.code == 0, result.err
    kinds = [m[0] for m in world.github.mutations]
    assert ("commit", "u-ways/orders-api", "main") not in [m[:3] for m in world.github.mutations]
    assert kinds.count("create_pr") == 1 and kinds.count("merge_pr") == 1
    assert len(repo.branches["main"]) == before + 1
    assert "owner: group:default/payments" in repo.head().files["catalog-info.yaml"]


def test_failed_check_stops_the_merge(world: World) -> None:
    _created_with_rules(world)
    world.github.check_bucket = "fail"
    result = world.create_app()
    assert result.code == 1
    pr = world.github.repo("orders-api").prs[0]
    assert pr["state"] == "open" and pr["url"] in result.last()["message"]


def test_resume_reuses_the_ownership_branch_and_pull_request(world: World) -> None:
    _created_with_rules(world)
    world.github.check_bucket = "fail"
    assert world.create_app().code == 1
    world.github.check_bucket = "pass"
    result = world.create_app()
    assert result.code == 0, result.err
    kinds = [m[0] for m in world.github.mutations]
    assert kinds.count("create_branch") == 1 and kinds.count("create_pr") == 1 and kinds.count("merge_pr") == 1
    assert len([m for m in world.github.mutations if m[0] == "commit"]) == 1


def test_pull_request_from_a_fork_is_never_merged(world: World) -> None:
    _created_with_rules(world)
    world.github.open_pr_from_fork("orders-api", "osp/ownership-payments", ["catalog-info.yaml", "app/main.py"])
    result = world.create_app()
    assert result.code == 1
    assert "another repository" in result.last()["message"] and "/pull/1" in result.last()["message"]
    kinds = [m[0] for m in world.github.mutations]
    assert "merge_pr" not in kinds and "create_branch" not in kinds
    assert world.github.repo("orders-api").prs[0]["state"] == "open"


def test_ownership_branch_moved_before_the_merge(world: World) -> None:
    _created_with_rules(world)

    def push() -> None:  # someone with write access pushes to the branch while the checks run
        world.github.on_checks = None
        world.github.add_commit("orders-api", {"catalog-info.yaml": "tampered\n"}, "chore: x", "osp/ownership-payments")

    world.github.on_checks = push
    result = world.create_app()
    assert result.code == 1
    assert "Head branch was modified" in result.last()["message"]
    assert "merge_pr" not in [m[0] for m in world.github.mutations]
    assert world.github.repo("orders-api").prs[0]["state"] == "open"
    assert world.github.repo("orders-api").head().files["catalog-info.yaml"] != "tampered\n"


def test_ownership_branch_with_other_changes_is_not_merged(world: World) -> None:
    _created_with_rules(world)
    repo = world.github.repo("orders-api")
    world.github.create_branch("orders-api", "osp/ownership-payments", repo.head().sha)
    world.github.add_commit("orders-api", {"app/main.py": "evil\n"}, "feat: more", "osp/ownership-payments")
    result = world.create_app()
    assert result.code == 1
    assert "app/main.py" in result.last()["message"] and "will not merge" in result.last()["message"]
    assert "merge_pr" not in [m[0] for m in world.github.mutations]


def test_required_checks_must_report(world: World) -> None:
    _created_with_rules(world)
    world.github.check_bucket = None
    result = world.run("app", "create", "orders-api", "--team", "payments", "--timeout", "120")
    assert result.code == 1
    assert "no required check has reported yet" in result.last()["message"]
    assert "merge_pr" not in [m[0] for m in world.github.mutations]


def test_pull_request_checks_wait_honours_the_timeout(world: World) -> None:
    _created_with_rules(world)
    world.github.check_bucket = "pending"
    started = world.clock.now()
    result = world.run("app", "create", "orders-api", "--team", "payments", "--timeout", "120")
    assert result.code == 1
    assert "Validate" in result.last()["message"] and "re-running the same command resumes" in result.last()["hint"]
    assert world.clock.now() - started < 300


def test_no_pull_request_checks_needed_without_a_required_checks_rule(world: World) -> None:
    world.github.create_repo("orders-api", visibility="public", description="")
    world.clock.sleep(30)
    world.github.repo("orders-api").rules = ["pull_request"]
    world.github.check_bucket = None
    result = world.create_app()
    assert result.code == 0, result.err
    assert [m[0] for m in world.github.mutations].count("merge_pr") == 1


def test_caller_lacks_rights_in_the_team_namespace(world: World) -> None:
    world.oc.revoke("team-payments", ["component:create"])
    result = world.run("app", "create", "orders-api", "--team", "payments")
    assert result.code == 1
    assert "team-payments" in result.last()["message"] and "component:create" in result.last()["message"]
    assert "component:create in team-payments" in result.last()["hint"]
    assert "just apply-teams" not in result.last()["hint"]
    assert world.github.mutations == [] and world.oc.mutations == []


def test_plan_for_a_team_the_caller_cannot_reach(world: World) -> None:
    world.oc.revoke("team-catalogue")
    result = world.run("app", "create", "orders-api", "--team", "catalogue", "--dry-run")
    assert result.code == 1
    assert "Blocked: permission denied in team-catalogue" in result.out and "component:create" in result.out
    assert result.last()["step"] == "plan"


def test_denied_during_a_step(world: World) -> None:
    assert world.create_app().code == 0
    world.github.add_commit("orders-api", {"README.md": "changed\n"}, "docs: change the readme")
    world.oc.forbid_once.add(("workload:update", "team-payments"))
    result = world.create_app()
    assert result.code == 1
    assert "workload:update" in result.last()["hint"] and "team-payments" in result.last()["hint"]
    assert result.last()["step"] == "workload"


def test_component_registered_in_the_team_project(world: World) -> None:
    assert world.create_app().code == 0
    component = world.oc.store[("team-payments", "components", "orders-api")]
    assert component["spec"]["owner"] == {"projectName": "payments"}
    assert component["spec"]["componentType"] == {"kind": "ClusterComponentType", "name": "deployment/rollout-service"}
    assert component["spec"]["autoDeploy"] is True
    assert "parameters" not in component["spec"]
    assert component["metadata"]["annotations"]["backstage.io/owner"] == "group:default/team-payments"
    assert component["metadata"]["labels"]["app.kubernetes.io/managed-by"] == "osp"
    assert not [m for m in world.oc.mutations if m[2] == "projects"]


def test_port_parameter_for_a_type_that_declares_one(world: World) -> None:
    world.oc.schema = {"properties": {"port": {"type": "integer", "default": 8000}}}
    world.env["OSP_COMPONENT_TYPE"] = "deployment/service"
    assert world.create_app().code == 0
    component = world.oc.store[("team-payments", "components", "orders-api")]
    assert component["spec"]["parameters"] == {"port": 8080}


def test_missing_team_namespace_or_project(world: World) -> None:
    world.oc.remove_team("payments")  # not published: no namespace, no project and no access binding
    result = world.run("app", "create", "orders-api", "--team", "payments")
    assert result.code == 1
    hint = result.last()["hint"]
    assert "just apply-teams" in hint and "just show-team-status" in hint and "just login-occ" in hint
    assert world.oc.mutations == [] and world.github.mutations == []


def test_missing_team_project_with_access(world: World) -> None:
    del world.oc.store[("team-payments", "projects", "payments")]
    result = world.run("app", "create", "orders-api", "--team", "payments")
    assert result.code == 1
    assert "just apply-teams" in result.last()["hint"] and "just show-team-status" in result.last()["hint"]
    assert world.oc.mutations == []


def test_a_project_has_the_wrong_type(world: World) -> None:
    world.oc.store[("team-payments", "projects", "payments")]["spec"]["type"]["name"] = "default"
    result = world.run("app", "create", "orders-api", "--team", "payments", "--dry-run")
    assert result.code == 1
    hint = result.last()["hint"]
    assert "operator" in hint and "project-type-mismatch" in hint and "docs/team-tenancy.md" in hint
    assert "just apply-teams" not in hint and "just plan-teams" not in hint
    assert world.oc.mutations == [] and world.github.mutations == []


def test_missing_development_binding_waits_then_fails(world: World) -> None:
    del world.oc.store[("team-payments", "projectreleasebindings", "payments-development")]
    result = world.run("app", "create", "orders-api", "--team", "payments")
    assert result.code == 1
    assert result.last()["step"] == "team-project" and "just apply-teams" in result.last()["hint"]


def test_name_collides_with_an_unmanaged_component(world: World) -> None:
    world.oc.store[("team-payments", "components", "orders-api")] = {
        "metadata": {"name": "orders-api", "labels": {}},
        "spec": {},
    }
    result = world.run("app", "create", "orders-api", "--team", "payments")
    assert result.code == 1
    assert "team-payments/orders-api" in result.last()["message"]
    assert world.oc.mutations == []


def test_ci_failure_stops_the_run(world: World) -> None:
    world.github.ci_conclusion = "failure"
    result = world.create_app()
    assert result.code == 1
    assert "actions/runs/" in result.last()["message"] and result.last()["step"] == "image"
    assert not [m for m in world.oc.mutations if m[2] == "workloads"]


def test_successful_run_without_a_published_image(world: World) -> None:
    world.github.publish_conclusion = "skipped"
    result = world.create_app()
    assert result.code == 1
    assert "Publish job was skipped" in result.last()["message"] and "actions/runs/" in result.last()["message"]
    assert not [m for m in world.oc.mutations if m[2] == "workloads"]


def test_private_package_stops_before_the_workload(world: World) -> None:
    result = world.create_app(public=False)
    assert result.code == 1
    last = result.last()
    assert "private" in last["message"] and last["step"] == "package"
    assert "https://github.com/users/u-ways/packages/container/orders-api/settings" in last["hint"]
    assert "re-running" in last["hint"]
    assert not [m for m in world.oc.mutations if m[2] == "workloads"]
    resumed = world.create_app()
    assert resumed.code == 0, resumed.err


def test_pull_check_warn_continues(world: World) -> None:
    world.env["OSP_PULL_CHECK"] = "warn"
    result = world.create_app(public=False)
    assert result.code == 0, result.err
    package = next(s for s in result.json()["steps"] if s["kind"] == "package")
    assert (package["marker"], package["result"]) == ("!", "warned")


def test_identity_settings_supplied(world: World) -> None:
    assert world.create_app().code == 0
    workload = world.oc.store[("team-payments", "workloads", "orders-api-workload")]
    env = {e["key"]: e.get("value") for e in workload["spec"]["container"]["env"]}
    assert env["OIDC_ISSUER"] == "http://thunder.openchoreo.localhost:8180"
    assert env["OIDC_AUDIENCE"] == "orders-api"
    assert env["OIDC_JWKS_URL"] == "http://thunder.openchoreo.localhost:8180/oauth2/jwks"
    head = world.github.repo("orders-api").head()
    assert workload["spec"]["source"] == {
        "commit": head.sha,
        "branch": "main",
        "repository": "https://github.com/u-ways/orders-api",
        "authoredAt": head.authored_at,
    }
    assert workload["spec"]["container"]["image"] == f"ghcr.io/u-ways/orders-api:{head.sha}"


def test_development_not_ready_shows_the_cause(world: World) -> None:
    world.oc.crash = True
    world.env["OSP_LOG_FORMAT"] = "pretty"
    result = world.create_app()
    assert result.code == 1
    assert "CrashLoopBackOff" in result.err
    assert "Primary workload Deployment is progressing" in result.err
    assert "step=development" in result.err


def test_new_commit_reaches_development(world: World) -> None:
    assert world.create_app().code == 0
    commit = world.github.add_commit("orders-api", {"README.md": "a new line\n"}, "docs: one more line")
    result = world.create_app()
    assert result.code == 0, result.err
    results = {s["kind"]: s["result"] for s in result.json()["steps"]}
    assert {results[k] for k in ("repository", "topics", "ownership", "component")} == {"unchanged"}
    assert results["workload"] == "updated"
    workload = world.oc.store[("team-payments", "workloads", "orders-api-workload")]
    assert workload["spec"]["container"]["image"] == f"ghcr.io/u-ways/orders-api:{commit.sha}"


def test_stale_ready_condition_is_not_counted(world: World) -> None:
    assert world.create_app().code == 0
    world.oc.stale_ready = True
    commit = world.github.add_commit("orders-api", {"README.md": "a new line\n"}, "docs: one more line")
    result = world.create_app()
    assert result.code == 0, result.err
    development = next(s for s in result.json()["steps"] if s["kind"] == "development")
    assert development["result"].startswith("waited")
    binding = world.oc.store[("team-payments", "releasebindings", "orders-api-development")]
    assert binding["status"]["conditions"][0]["observedGeneration"] == 2
    release = world.oc.store[("team-payments", "componentreleases", binding["spec"]["releaseName"])]
    assert release["spec"]["workload"]["container"]["image"].endswith(commit.sha)


def test_new_commit_reaches_development_without_auto_deploy(world: World) -> None:
    assert world.create_app().code == 0
    world.oc.auto_deploy = False
    commit = world.github.add_commit("orders-api", {"README.md": "a new line\n"}, "docs: one more line")
    result = world.create_app()
    assert result.code == 0, result.err
    binding = world.oc.store[("team-payments", "releasebindings", "orders-api-development")]
    release = world.oc.store[("team-payments", "componentreleases", binding["spec"]["releaseName"])]
    assert release["spec"]["workload"]["container"]["image"].endswith(commit.sha)
    assert ("update", "team-payments", "releasebindings", "orders-api-development") in world.oc.mutations


def test_resume_after_a_timeout(world: World) -> None:
    world.github.ci_delay = 5000.0
    world.ghcr.public.add(f"{OWNER}/orders-api")
    first = world.run("app", "create", "orders-api", "--team", "payments", "--timeout", "600")
    assert first.code == 1 and first.last()["step"] == "image"
    world.clock.sleep(5000)
    second = world.create_app()
    assert second.code == 0, second.err
    results = {s["kind"]: s["result"] for s in second.json()["steps"]}
    assert {results[k] for k in ("repository", "topics", "ownership", "component")} == {"unchanged"}
    assert results["workload"] == "created" and results["development"].startswith("waited")


def test_ci_dispatched_once_when_no_run_appears(world: World) -> None:
    world.github.ci_runs_on_push = False
    result = world.create_app()
    assert result.code == 0, result.err
    assert len([m for m in world.github.mutations if m[0] == "dispatch"]) == 1


def test_publish_a_referenced_definition(world: World) -> None:
    assert world.create_app().code == 0
    head = world.github.repo("orders-api").head()
    path = "docs/api/openapi.json"
    assert ("orders-api", "workload.yaml", head.sha) in world.github.file_reads
    assert ("orders-api", path, head.sha) in world.github.file_reads
    workload = world.oc.store[("team-payments", "workloads", "orders-api-workload")]
    assert workload["spec"]["endpoints"]["http"]["schema"] == {"type": "openapi", "content": head.files[path]}


def test_rerun_adds_the_schema_to_an_existing_workload(world: World) -> None:
    assert world.create_app().code == 0
    key = ("team-payments", "workloads", "orders-api-workload")
    schema = world.oc.store[key]["spec"]["endpoints"]["http"].pop("schema")
    assert world.create_app().code == 0
    assert world.oc.store[key]["spec"]["endpoints"]["http"]["schema"] == schema


def test_invalid_or_missing_reference(world: World) -> None:
    del world.github.repo(TEMPLATE).head().files["docs/api/openapi.json"]
    result = world.create_app()
    assert result.code == 1
    assert "docs/api/openapi.json" in result.last()["message"]
    assert not [m for m in world.oc.mutations if m[2] == "workloads"]


def test_workload_descriptor_from_the_repository(world: World) -> None:
    descriptor = (
        "endpoints:\n  - name: http\n    type: HTTP\n    port: 9090\n    visibility: [project]\n"
        "configurations:\n  env:\n    - name: OIDC_ISSUER\n      value: own\n"
    )
    world.github.create_repo("orders-api", visibility="public", description="")
    world.clock.sleep(30)
    world.github.add_commit("orders-api", {"workload.yaml": descriptor}, "feat: own descriptor")
    assert world.create_app().code == 0
    workload = world.oc.store[("team-payments", "workloads", "orders-api-workload")]
    assert workload["spec"]["endpoints"] == {"http": {"type": "HTTP", "port": 9090, "visibility": ["project"]}}
    env = [e["key"] for e in workload["spec"]["container"]["env"]]
    assert env == ["OIDC_ISSUER", "OIDC_AUDIENCE", "OIDC_JWKS_URL"]
