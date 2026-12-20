"""In-memory fakes for the three ports (GitHub, GHCR, OpenChoreo), a clock and a process runner.

The fakes share one FakeClock: scheduled events (a bootstrap commit, a CI run finishing, a binding turning
Ready) happen when the clock passes their time, so waits and timeouts are tested without waiting.
"""

import copy
import hashlib
import itertools
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from osp.errors import Conflict, NotFound, OspError
from osp.ghcr import PullCheck
from osp.github import Check, Commit, Completed, Job, PullRequest, Repo, RepoExists, Run
from osp.openchoreo import Authz, action_for, denied_hint

FIXTURES = Path(__file__).parent / "fixtures"
OWNER = "u-ways"
TEMPLATE = "u-ways/fastapi-app-template"
TEMPLATE_FILES = {
    "catalog-info.yaml": (FIXTURES / "app-repo" / "catalog-info.yaml").read_text(),
    "workload.yaml": (FIXTURES / "app-repo" / "workload.yaml").read_text(),
    "docs/api/openapi.json": (FIXTURES / "app-repo" / "docs/api/openapi.json").read_text(),
    ".github/CODEOWNERS": (FIXTURES / "app-repo" / ".github" / "CODEOWNERS").read_text(),
    ".github/workflows/BOOTSTRAP.yml": "name: Bootstrap\n",
    ".github/workflows/CI.yml": "name: CI\n",
}


class FakeClock:
    def __init__(self, start: float = 1_800_000_000.0) -> None:
        self.time = start
        self.sleeps: list[float] = []
        self.events: list[tuple[float, int, Callable[[], None]]] = []
        self._order = itertools.count()

    def now(self) -> float:
        return self.time

    def sleep(self, seconds: float) -> None:
        self.sleeps.append(seconds)
        self.time += seconds
        self.fire()

    def at(self, delay: float, action: Callable[[], None]) -> None:
        self.events.append((self.time + delay, next(self._order), action))

    def fire(self) -> None:
        while True:
            due = sorted(e for e in self.events if e[0] <= self.time)
            if not due:
                return
            self.events.remove(due[0])
            due[0][2]()


def sha_of(*parts: str) -> str:
    return hashlib.sha1("\0".join(parts).encode(), usedforsecurity=False).hexdigest()


# --- GHCR --------------------------------------------------------------------------------------------------------


class FakeGhcr:
    def __init__(self) -> None:
        self.public: set[str] = set()
        self.tags: dict[str, set[str]] = {}
        self.calls: list[tuple[str, str, str]] = []

    def publish(self, repository: str, tag: str) -> None:
        self.tags.setdefault(repository, set()).add(tag)

    def pull_check(self, owner: str, name: str, tag: str) -> PullCheck:
        self.calls.append((owner, name, tag))
        repository = f"{owner}/{name}"
        if repository not in self.tags or repository not in self.public:
            return PullCheck(False, "anonymous token request answered 403")
        if tag not in self.tags[repository]:
            return PullCheck(False, f"manifest {tag} answered 404")
        return PullCheck(True, "anonymous pull allowed")


# --- GitHub ------------------------------------------------------------------------------------------------------


@dataclass
class FakeCommit:
    sha: str
    files: dict[str, str]
    message: str
    authored_at: str
    verified: bool = True


@dataclass
class FakeRepo:
    name: str
    template: str | None
    visibility: str = "public"
    description: str = ""
    topics: list[str] = field(default_factory=list)
    branches: dict[str, list[FakeCommit]] = field(default_factory=dict)
    rules: list[str] = field(default_factory=list)
    runs: dict[str, list[Run]] = field(default_factory=dict)
    jobs: dict[int, list[Job]] = field(default_factory=dict)
    prs: list[dict[str, Any]] = field(default_factory=list)
    is_template: bool = False

    def head(self, branch: str = "main") -> FakeCommit:
        return self.branches[branch][-1]

    def commit(self, sha: str) -> FakeCommit | None:
        for commits in self.branches.values():
            for item in commits:
                if item.sha == sha:
                    return item
        return None


class FakeGitHub:
    """Repositories, files, topics, rules, pull requests and workflow runs, with the template's behaviour."""

    def __init__(self, clock: FakeClock, ghcr: FakeGhcr, login: str = OWNER) -> None:
        self.clock = clock
        self.ghcr = ghcr
        self.user = login
        self.repos: dict[str, FakeRepo] = {}
        self.mutations: list[tuple[str, ...]] = []
        self.calls: list[str] = []
        self.file_reads: list[tuple[str, str, str]] = []
        self.bootstrap_delay: float | None = 20.0
        self.bootstrap_fails = False
        self.ci_delay = 100.0
        self.ci_conclusion = "success"
        self.publish_conclusion = "success"
        self.check_bucket: str | None = "pass"  # None: no required check reports at all
        self.on_checks: Callable[[], None] | None = None  # runs on every `pr_checks` call (a push meanwhile)
        self.create_error: OspError | None = None
        self.hidden: set[str] = set()
        self.run_ids = itertools.count(9000)
        self.ci_runs_on_push = True
        template = FakeRepo("fastapi-app-template", None, is_template=True)
        template.branches["main"] = [
            FakeCommit(sha_of("template"), dict(TEMPLATE_FILES), "template", "2026-12-01T00:00:00Z")
        ]
        self.repos[TEMPLATE] = template

    # helpers for tests
    def full(self, name: str) -> str:
        return name if "/" in name else f"{OWNER}/{name}"

    def repo(self, name: str) -> FakeRepo:
        return self.repos[self.full(name)]

    def tick(self) -> None:
        self.clock.fire()

    def add_commit(self, name: str, files: Mapping[str, str | None], message: str, branch: str = "main") -> FakeCommit:
        repo = self.repo(name)
        head = repo.head(branch) if repo.branches.get(branch) else None
        content = dict(head.files) if head else {}
        for path, text in files.items():
            if text is None:
                content.pop(path, None)
            else:
                content[path] = text
        commit = FakeCommit(
            sha_of(name, message, str(self.clock.now()), str(len(self.mutations))),
            content,
            message,
            "2026-12-02T08:00:00Z",
        )
        repo.branches.setdefault(branch, []).append(commit)
        if branch == "main" and self.ci_runs_on_push and ".github/workflows/BOOTSTRAP.yml" not in content:
            self.start_ci(name, commit.sha)
        return commit

    def start_ci(self, name: str, sha: str) -> Run:
        repo = self.repo(name)
        run_id = next(self.run_ids)
        url = f"https://github.com/{self.full(name)}/actions/runs/{run_id}"
        run = Run(run_id, "in_progress", None, url, sha)
        repo.runs.setdefault("CI.yml", []).append(run)

        def finish() -> None:
            runs = repo.runs["CI.yml"]
            runs[runs.index(run)] = Run(run_id, "completed", self.ci_conclusion, url, sha)
            publish = self.publish_conclusion if self.ci_conclusion == "success" else "skipped"
            repo.jobs[run_id] = [Job("Validate", "completed", self.ci_conclusion), Job("Publish", "completed", publish)]
            if publish == "success":
                self.ghcr.publish(self.full(name), sha)

        self.clock.at(self.ci_delay, finish)
        return run

    def bootstrap(self, name: str) -> None:
        repo = self.repo(name)
        app = repo.name
        run_id = next(self.run_ids)
        url = f"https://github.com/{self.full(name)}/actions/runs/{run_id}"
        if self.bootstrap_fails:
            repo.runs.setdefault("BOOTSTRAP.yml", []).append(Run(run_id, "completed", "failure", url, repo.head().sha))
            return
        head = repo.head()
        files: dict[str, str | None] = {
            path: text.replace("fastapi-app-template", app)
            for path, text in head.files.items()
            if path.endswith(".yaml")
        }
        files[".github/workflows/BOOTSTRAP.yml"] = None
        repo.runs.setdefault("BOOTSTRAP.yml", []).append(Run(run_id, "completed", "success", url, head.sha))
        self.add_commit(name, files, "chore: bootstrap from fastapi-app-template")

    # the GitHub port
    def login(self) -> str:
        self.calls.append("login")
        return self.user

    def get_repo(self, full_name: str) -> Repo | None:
        self.tick()
        repo = self.repos.get(self.full(full_name))
        if repo is None or self.full(full_name) in self.hidden:
            return None
        return Repo(
            full_name=self.full(full_name),
            template=repo.template,
            default_branch="main",
            url=f"https://github.com/{self.full(full_name)}",
            topics=tuple(repo.topics),
            visibility=repo.visibility,
            is_template=repo.is_template,
        )

    def create_repo(self, name: str, *, visibility: str, description: str) -> None:
        self.tick()
        if self.create_error is not None:
            raise self.create_error
        full = self.full(name)
        if full in self.repos:
            raise RepoExists(f"GraphQL: Name already exists on this account ({full})")
        self.mutations.append(("create_repo", full, visibility, description))
        repo = FakeRepo(name, TEMPLATE, visibility, description)
        template = self.repos[TEMPLATE].head()
        repo.branches["main"] = [
            FakeCommit(sha_of(full, "initial"), dict(template.files), "Initial commit", "2026-12-02T08:00:00Z")
        ]
        self.repos[full] = repo
        if self.bootstrap_delay is not None:
            self.clock.at(self.bootstrap_delay, lambda: self.bootstrap(name))

    def read_file(self, name: str, path: str, ref: str) -> str | None:
        self.tick()
        self.file_reads.append((name, path, ref))
        repo = self.repo(name)
        commit = repo.commit(ref) or (repo.head(ref) if ref in repo.branches else None)
        return None if commit is None else commit.files.get(path)

    def head(self, name: str, branch: str) -> Commit:
        self.tick()
        commit = self.repo(name).head(branch)
        return Commit(commit.sha, commit.authored_at)

    def workflow_runs(self, name: str, workflow: str, head_sha: str | None = None) -> list[Run]:
        self.tick()
        runs = self.repo(name).runs.get(workflow.rsplit("/", 1)[-1], [])
        return [r for r in runs if head_sha is None or r.head_sha == head_sha]

    def run_jobs(self, name: str, run_id: int) -> list[Job]:
        self.tick()
        return list(self.repo(name).jobs.get(run_id, []))

    def dispatch(self, name: str, workflow: str, ref: str) -> None:
        self.mutations.append(("dispatch", self.full(name), workflow, ref))
        self.start_ci(name, self.repo(name).head(ref).sha)

    def branch_rules(self, name: str, branch: str) -> list[str]:
        return list(self.repo(name).rules) if branch == "main" else []

    def branch_sha(self, name: str, branch: str) -> str | None:
        commits = self.repo(name).branches.get(branch)
        return commits[-1].sha if commits else None

    def create_branch(self, name: str, branch: str, sha: str) -> None:
        self.mutations.append(("create_branch", self.full(name), branch))
        repo = self.repo(name)
        base = repo.commit(sha)
        assert base is not None
        repo.branches[branch] = [base]

    def commit_files(self, name: str, branch: str, expected_head: str, message: str, files: Mapping[str, str]) -> str:
        repo = self.repo(name)
        if repo.head(branch).sha != expected_head:
            raise Conflict("Expected branch to point to another commit")
        if branch == "main" and "pull_request" in repo.rules:
            raise OspError(
                "gh api graphql failed: Repository rule violations found: changes must be made through a pull request"
            )
        self.mutations.append(("commit", self.full(name), branch, message, *sorted(files)))
        return self.add_commit(name, dict(files), message, branch).sha

    def open_pr_from_fork(self, name: str, head: str, files: Sequence[str], fork_owner: str = "outsider") -> int:
        """An outsider's pull request from a fork whose branch has the given name."""
        repo = self.repo(name)
        number = len(repo.prs) + 1
        url = f"https://github.com/{self.full(name)}/pull/{number}"
        repo.prs.append(
            {
                "number": number,
                "url": url,
                "head": head,
                "base": "main",
                "title": "chore(ownership): assign",
                "state": "open",
                "fork": fork_owner,
                "files": list(files),
                "head_oid": sha_of(fork_owner, head),
            }
        )
        return number

    def open_prs(self, name: str, head: str) -> list[PullRequest]:
        repo = self.repo(name)
        found = []
        for pr in repo.prs:
            if pr["head"] != head or pr["state"] != "open":
                continue
            if pr.get("fork"):
                found.append(PullRequest(pr["number"], pr["url"], pr["head_oid"], True, pr["fork"]))
            else:
                found.append(PullRequest(pr["number"], pr["url"], repo.head(head).sha, False, OWNER))
        return found

    def create_pr(self, name: str, *, head: str, base: str, title: str, body: str) -> PullRequest:
        repo = self.repo(name)
        number = len(repo.prs) + 1
        url = f"https://github.com/{self.full(name)}/pull/{number}"
        repo.prs.append({"number": number, "url": url, "head": head, "base": base, "title": title, "state": "open"})
        self.mutations.append(("create_pr", self.full(name), head, title))
        return PullRequest(number, url, repo.head(head).sha, False, OWNER)

    def pr_checks(self, name: str, number: int) -> list[Check]:
        if self.on_checks is not None:
            self.on_checks()
        if self.check_bucket is None:
            return []
        return [Check("Validate", self.check_bucket, "https://example.invalid/check")]

    def pr_files(self, name: str, number: int) -> list[str]:
        repo = self.repo(name)
        pr = next(p for p in repo.prs if p["number"] == number)
        if pr.get("fork"):
            return list(pr["files"])
        branch, main = repo.head(pr["head"]).files, repo.head().files
        return sorted(path for path in set(branch) | set(main) if branch.get(path) != main.get(path))

    def merge_pr(self, name: str, number: int, head_oid: str) -> None:
        repo = self.repo(name)
        pr = next(p for p in repo.prs if p["number"] == number)
        head = pr["head_oid"] if pr.get("fork") else repo.head(pr["head"]).sha
        if head != head_oid:
            raise OspError(f"gh pr merge failed: Head branch was modified. Review and try the merge again. ({number})")
        files = repo.head(pr["head"]).files
        changed = {path: text for path, text in files.items() if repo.head().files.get(path) != text}
        pr["state"] = "merged"
        self.mutations.append(("merge_pr", self.full(name), str(number)))
        self.add_commit(name, changed, pr["title"])

    def set_topics(self, name: str, topics: Sequence[str]) -> None:
        self.mutations.append(("set_topics", self.full(name), *topics))
        self.repo(name).topics = list(topics)

    def list_app_repos(self, topic: str) -> list[Repo]:
        found = []
        for full in sorted(self.repos):
            repo = self.get_repo(full)
            if repo is not None and topic in repo.topics:
                found.append(repo)
        return found


# --- OpenChoreo --------------------------------------------------------------------------------------------------

DEVELOPER_ACTIONS = (
    "project:view",
    "projectreleasebinding:view",
    "component:view",
    "component:create",
    "component:update",
    "component:delete",
    "workload:view",
    "workload:create",
    "workload:update",
    "workload:delete",
    "releasebinding:view",
    "releasebinding:create",
    "releasebinding:update",
    "componentrelease:view",
    "componentrelease:create",
)


class FakeOpenChoreo:
    """Resources per namespace and kind, a role table, and the component controller's autoDeploy."""

    def __init__(self, clock: FakeClock, teams: Sequence[str] = ("catalogue", "payments", "platform")) -> None:
        self.clock = clock
        self.url = "http://api.openchoreo.localhost:8180"
        self.security = True
        self.verified = False
        self.store: dict[tuple[str, str, str], dict[str, Any]] = {}
        self.allowed: set[tuple[str, str]] = set()
        self.mutations: list[tuple[str, str, str, str]] = []
        self.evaluations: list[list[Authz]] = []
        self.auto_deploy = True
        self.ready_delay = 30.0
        self.crash = False
        self.forbid_once: set[tuple[str, str]] = set()
        self.subject = "payments-dev@example.org"
        self.schema: dict[str, Any] = {"properties": {"commitSha": {"type": "string"}}}
        self.present: set[str] = set()  # namespaces that exist; every action elsewhere is denied, as for real
        self.generations: dict[tuple[str, str, str], int] = {}
        self.stale_ready = False  # keep a binding's old Ready condition until the controller reconciles a move
        for team in teams:
            self.add_team(team)
            self.grant(f"team-{team}")

    def add_team(self, team: str) -> None:
        ns = f"team-{team}"
        self.present.add(ns)
        self.store[(ns, "projects", team)] = {
            "metadata": {"name": team, "namespace": ns},
            "spec": {"type": {"kind": "ClusterProjectType", "name": "team-project"}},
        }
        for env in ("development", "staging", "production"):
            self.store[(ns, "projectreleasebindings", f"{team}-{env}")] = {
                "metadata": {"name": f"{team}-{env}", "namespace": ns},
                "spec": {"environment": env, "owner": {"projectName": team}},
            }

    def remove_team(self, team: str) -> None:
        """A team that is not published: no namespace, no project, no access binding."""
        ns = f"team-{team}"
        self.present.discard(ns)
        self.revoke(ns)
        for key in [k for k in self.store if k[0] == ns]:
            del self.store[key]

    def permitted(self, action: str, namespace: str) -> bool:
        return not self.security or ((action, namespace) in self.allowed and namespace in self.present)

    def grant(self, namespace: str, actions: Sequence[str] = DEVELOPER_ACTIONS) -> None:
        self.allowed.update((action, namespace) for action in actions)

    def revoke(self, namespace: str, actions: Sequence[str] | None = None) -> None:
        self.allowed = {
            (a, ns) for a, ns in self.allowed if not (ns == namespace and (actions is None or a in actions))
        }

    def _require(self, action: str, namespace: str) -> None:
        forced = (action, namespace) in self.forbid_once
        self.forbid_once.discard((action, namespace))
        if forced or not self.permitted(action, namespace):
            raise OspError(f"permission denied: {action} in {namespace}", hint=denied_hint([action], namespace))

    # the OpenChoreo port
    def verify(self) -> Mapping[str, Any]:
        self.verified = True
        return {
            "resource": f"{self.url}/mcp",
            "authorization_servers": ["x"],
            "openchoreo_security_enabled": self.security,
        }

    def probe(self, path: str) -> int:
        return 200

    def version(self) -> str:
        return "1.3.3"

    def identity(self) -> tuple[str, str]:
        return self.subject, "2027-01-15T08:00:00Z"

    def namespaces(self, limit: int = 1) -> list[str]:
        return sorted({ns for (ns, _, _) in self.store})[:limit]

    def evaluate(self, requests: Sequence[Authz]) -> list[bool]:
        self.evaluations.append(list(requests))
        return [self.permitted(r.action, r.namespace) for r in requests]

    def get(self, namespace: str, kind: str, name: str) -> dict[str, Any] | None:
        self.clock.fire()
        self._require(action_for("GET", f"/api/v1/namespaces/{namespace}/{kind}/{name}")[0], namespace)
        found = self.store.get((namespace, kind, name))
        return copy.deepcopy(found) if found else None

    def list_resources(
        self, namespace: str, kind: str, *, label_selector: str | None = None, **query: str
    ) -> list[dict[str, Any]]:
        self.clock.fire()
        action = action_for("GET", f"/api/v1/namespaces/{namespace}/{kind}")[0]
        if not self.permitted(action, namespace):
            return []  # the real API filters a list by authorisation instead of refusing it
        items = []
        for (ns, k, _), item in sorted(self.store.items()):
            if ns != namespace or k != kind:
                continue
            if label_selector:
                key, _, value = label_selector.partition("=")
                if ((item.get("metadata") or {}).get("labels") or {}).get(key) != value:
                    continue
            if (
                "component" in query
                and ((item.get("spec") or {}).get("owner") or {}).get("componentName") != query["component"]
            ):
                continue
            items.append(copy.deepcopy(item))
        return items

    def create(self, namespace: str, kind: str, body: Mapping[str, Any]) -> dict[str, Any]:
        self._require(action_for("POST", f"/api/v1/namespaces/{namespace}/{kind}")[0], namespace)
        name = str(body["metadata"]["name"])
        if (namespace, kind, name) in self.store:
            raise Conflict(f"POST {kind}: already exists")
        self.mutations.append(("create", namespace, kind, name))
        stored = copy.deepcopy(dict(body))
        stored["metadata"]["namespace"] = namespace
        self.store[(namespace, kind, name)] = stored
        self._after_write(namespace, kind, stored)
        return copy.deepcopy(stored)

    def update(self, namespace: str, kind: str, name: str, body: Mapping[str, Any]) -> dict[str, Any]:
        self._require(action_for("PUT", f"/api/v1/namespaces/{namespace}/{kind}/{name}")[0], namespace)
        if (namespace, kind, name) not in self.store:
            raise NotFound(f"PUT {kind}/{name}: not found")
        self.mutations.append(("update", namespace, kind, name))
        stored = copy.deepcopy(dict(body))
        previous = self.store[(namespace, kind, name)]
        if "status" in previous:
            stored["status"] = previous["status"]
        self.store[(namespace, kind, name)] = stored
        self._after_write(namespace, kind, stored)
        return copy.deepcopy(stored)

    def delete(self, namespace: str, kind: str, name: str) -> None:
        self._require(action_for("DELETE", f"/api/v1/namespaces/{namespace}/{kind}/{name}")[0], namespace)
        if self.store.pop((namespace, kind, name), None) is not None:
            self.mutations.append(("delete", namespace, kind, name))
        if kind == "components":
            for key in [
                k
                for k, v in self.store.items()
                if k[0] == namespace
                and k[1] in ("releasebindings", "componentreleases")
                and ((v.get("spec") or {}).get("owner") or {}).get("componentName") == name
            ]:
                del self.store[key]

    def component_type_schema(self, ref: str) -> dict[str, Any]:
        return copy.deepcopy(self.schema)

    def binding_tree(self, namespace: str, binding: str) -> dict[str, Any]:
        if not self.crash:
            return {"renderedReleases": []}
        pod = {
            "kind": "Pod",
            "name": "app-pod-1",
            "version": "v1",
            "object": {
                "status": {
                    "containerStatuses": [
                        {
                            "state": {
                                "waiting": {
                                    "reason": "CrashLoopBackOff",
                                    "message": "back-off 40s restarting failed container",
                                }
                            }
                        }
                    ]
                }
            },
        }
        return {"renderedReleases": [{"name": binding, "nodes": [pod]}]}

    def binding_events(
        self, namespace: str, binding: str, *, kind: str, name: str, group: str, version: str
    ) -> list[dict[str, Any]]:
        if not self.crash:
            return []
        return [
            {"type": "Warning", "reason": "BackOff", "message": "Back-off restarting failed container main"},
            {"type": "Normal", "reason": "Pulled", "message": "image already present"},
        ]

    # the controller
    def _move_binding(self, key: tuple[str, str, str], body: dict[str, Any], previous: dict[str, Any] | None) -> None:
        """A binding spec change: a new generation, then Ready on it after `ready_delay`."""
        generation = self.generations.get(key, 0) + 1
        self.generations[key] = generation
        progressing = {
            "observedGeneration": generation,
            "conditions": [
                {
                    "type": "Ready",
                    "status": "False",
                    "reason": "ResourcesProgressing",
                    "message": "progressing",
                    "observedGeneration": generation,
                }
            ],
        }
        old_status = (previous or {}).get("status")
        body["status"] = copy.deepcopy(old_status) if self.stale_ready and old_status else progressing
        self.store[key] = body
        release = str(body["spec"].get("releaseName"))
        self.clock.at(self.ready_delay, lambda: self._settle(key, release))

    def _after_write(self, namespace: str, kind: str, stored: dict[str, Any]) -> None:
        if kind == "releasebindings":
            key = (namespace, kind, str(stored["metadata"]["name"]))
            self._move_binding(key, stored, stored)
            return
        if kind != "workloads":
            return
        owner = (stored.get("spec") or {}).get("owner") or {}
        app, project = owner.get("componentName"), owner.get("projectName")
        component = self.store.get((namespace, "components", str(app)))
        if component is None or not (component.get("spec") or {}).get("autoDeploy"):
            return
        image = stored["spec"]["container"]["image"]
        release = f"{app}-{hashlib.sha1(image.encode(), usedforsecurity=False).hexdigest()[:9]}"
        self.store[(namespace, "componentreleases", release)] = {
            "metadata": {"name": release, "namespace": namespace},
            "spec": {
                "owner": {"projectName": project, "componentName": app},
                "workload": {"container": {"image": image}},
            },
        }
        component.setdefault("status", {})["latestRelease"] = {"name": release}
        binding_key = (namespace, "releasebindings", f"{app}-development")
        binding = self.store.get(binding_key)
        if binding is not None and not self.auto_deploy:
            return
        body = {
            "metadata": {"name": f"{app}-development", "namespace": namespace},
            "spec": {
                "environment": "development",
                "owner": {"projectName": project, "componentName": app},
                "releaseName": release,
            },
        }
        self._move_binding(binding_key, body, binding)

    def _settle(self, key: tuple[str, str, str], release: str) -> None:
        binding = self.store.get(key)
        if binding is None or binding["spec"].get("releaseName") != release:
            return
        generation = self.generations.get(key, 1)
        if self.crash:
            message = "Primary workload Deployment is progressing"
            ready = {"type": "Ready", "status": "False", "reason": "ResourcesDegraded", "message": message}
        else:
            ready = {"type": "Ready", "status": "True", "reason": "Ready", "message": "ReleaseBinding is ready"}
        binding["status"] = {
            "observedGeneration": generation,
            "conditions": [{**ready, "observedGeneration": generation}],
        }


# --- runner ------------------------------------------------------------------------------------------------------


@dataclass
class Invocation:
    argv: list[str]
    env: dict[str, str]
    stdin: str | None


class FakeRunner:
    """Records every child process and answers from a table of argv prefixes."""

    def __init__(self, answers: Mapping[tuple[str, ...], Completed] | None = None) -> None:
        self.answers: dict[tuple[str, ...], Completed] = dict(answers or {})
        self.calls: list[Invocation] = []

    def __call__(
        self, argv: Sequence[str], *, env: Mapping[str, str] | None = None, stdin: str | None = None, timeout: float
    ) -> Completed:
        self.calls.append(Invocation(list(argv), dict(env or {}), stdin))
        best: tuple[str, ...] | None = None
        for prefix in self.answers:
            if tuple(argv[: len(prefix)]) == prefix and (best is None or len(prefix) > len(best)):
                best = prefix
        if best is None:
            return Completed(127, "", f"{argv[0]}: command not found")
        return self.answers[best]
