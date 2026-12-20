"""GitHub through the gh CLI with the owner account's token in the child environment (design D4).

The active gh account is never switched, request bodies travel on stdin, and no token ever reaches argv.
"""

import base64
import json
import os
import subprocess
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from typing import Any, Protocol
from urllib.parse import quote

from osp.errors import Conflict, NotFound, OspError
from osp.logs import Masker

GH_TIMEOUT = 60.0
COMMIT_MUTATION = """mutation($input: CreateCommitOnBranchInput!) {
  createCommitOnBranch(input: $input) { commit { oid } }
}"""


@dataclass(frozen=True)
class Completed:
    returncode: int
    stdout: str
    stderr: str


class Runner(Protocol):
    def __call__(
        self, argv: Sequence[str], *, env: Mapping[str, str] | None = None, stdin: str | None = None, timeout: float
    ) -> Completed: ...


def subprocess_runner(
    argv: Sequence[str], *, env: Mapping[str, str] | None = None, stdin: str | None = None, timeout: float
) -> Completed:
    """Run a child process; `env` adds to (or overrides) the current environment."""
    merged = {**os.environ, **(env or {})}
    try:
        done = subprocess.run(
            list(argv), env=merged, input=stdin, capture_output=True, text=True, timeout=timeout, check=False
        )
    except FileNotFoundError:
        return Completed(127, "", f"{argv[0]}: command not found")
    except subprocess.TimeoutExpired:
        return Completed(124, "", f"{argv[0]} timed out after {timeout:.0f}s")
    return Completed(done.returncode, done.stdout, done.stderr)


@dataclass(frozen=True)
class Repo:
    full_name: str
    template: str | None
    default_branch: str
    url: str
    topics: tuple[str, ...]
    visibility: str
    is_template: bool = False

    @property
    def name(self) -> str:
        return self.full_name.split("/", 1)[-1]


@dataclass(frozen=True)
class Commit:
    sha: str
    authored_at: str


@dataclass(frozen=True)
class Run:
    id: int
    status: str
    conclusion: str | None
    url: str
    head_sha: str


@dataclass(frozen=True)
class Job:
    name: str
    status: str
    conclusion: str | None


@dataclass(frozen=True)
class PullRequest:
    number: int
    url: str
    head_oid: str = ""
    cross_repository: bool = False  # opened from a fork
    head_owner: str = ""  # login of the head repository's owner


@dataclass(frozen=True)
class Check:
    name: str
    bucket: str  # pass, fail, pending, skipping or cancel
    link: str


class RepoExists(Conflict):
    """`gh repo create` reported that the name is taken."""


class GitHub(Protocol):
    def login(self) -> str: ...
    def get_repo(self, full_name: str) -> Repo | None: ...
    def create_repo(self, name: str, *, visibility: str, description: str) -> None: ...
    def read_file(self, name: str, path: str, ref: str) -> str | None: ...
    def head(self, name: str, branch: str) -> Commit: ...
    def workflow_runs(self, name: str, workflow: str, head_sha: str | None = None) -> list[Run]: ...
    def run_jobs(self, name: str, run_id: int) -> list[Job]: ...
    def dispatch(self, name: str, workflow: str, ref: str) -> None: ...
    def branch_rules(self, name: str, branch: str) -> list[str]: ...
    def branch_sha(self, name: str, branch: str) -> str | None: ...
    def create_branch(self, name: str, branch: str, sha: str) -> None: ...
    def commit_files(
        self, name: str, branch: str, expected_head: str, message: str, files: Mapping[str, str]
    ) -> str: ...
    def open_prs(self, name: str, head: str) -> list[PullRequest]: ...
    def create_pr(self, name: str, *, head: str, base: str, title: str, body: str) -> PullRequest: ...
    def pr_checks(self, name: str, number: int) -> list[Check]: ...
    def pr_files(self, name: str, number: int) -> list[str]: ...
    def merge_pr(self, name: str, number: int, head_oid: str) -> None: ...
    def set_topics(self, name: str, topics: Sequence[str]) -> None: ...
    def list_app_repos(self, topic: str) -> list[Repo]: ...


def _status(stderr: str) -> int | None:
    marker = "(HTTP "
    if marker in stderr:
        code = stderr.split(marker, 1)[1][:3]
        if code.isdigit():
            return int(code)
    return None


def repo_from_api(data: Mapping[str, Any]) -> Repo:
    template = data.get("template_repository") or {}
    return Repo(
        full_name=str(data["full_name"]),
        template=str(template["full_name"]) if template.get("full_name") else None,
        default_branch=str(data.get("default_branch") or "main"),
        url=str(data.get("html_url") or ""),
        topics=tuple(str(t) for t in data.get("topics") or []),
        visibility=str(data.get("visibility") or ""),
        is_template=bool(data.get("is_template")),
    )


class GhCli:
    """The GitHub port over the `gh` executable."""

    def __init__(self, runner: Runner, env: Mapping[str, str], owner: str, template: str, masker: Masker) -> None:
        self.runner = runner
        self.env = env
        self.owner = owner
        self.template = template
        self.masker = masker
        self._token: str | None = None

    def token(self) -> str:
        if self._token is None:
            explicit = self.env.get("GH_TOKEN")
            if explicit:
                self._token = explicit
            else:
                done = self.runner(["gh", "auth", "token", "--user", self.owner], timeout=GH_TIMEOUT)
                if done.returncode != 0 or not done.stdout.strip():
                    raise OspError(
                        f"no gh login for the owner account {self.owner}",
                        hint=f"run `gh auth login` for {self.owner} (gh 2.40 or later keeps several accounts)",
                    )
                self._token = done.stdout.strip()
            self.masker.add(self._token)
        return self._token

    def _gh(self, args: Sequence[str], *, stdin: str | None = None) -> str:
        argv = ["gh", *args]
        done = self.runner(argv, env={"GH_TOKEN": self.token()}, stdin=stdin, timeout=GH_TIMEOUT)
        if done.returncode == 0:
            return done.stdout
        message = (done.stderr.strip() or done.stdout.strip() or f"exit {done.returncode}").splitlines()[-1]
        status = _status(done.stderr)
        if status == 404:
            raise NotFound(f"gh {' '.join(args[:2])}: not found")
        if status == 409 or "Expected branch to point to" in done.stderr + done.stdout:
            raise Conflict(f"gh {' '.join(args[:2])}: {message}")
        raise OspError(f"gh {' '.join(args[:2])} failed: {message}")

    def _json(self, args: Sequence[str], *, stdin: str | None = None) -> Any:
        out = self._gh(args, stdin=stdin)
        return json.loads(out) if out.strip() else None

    def _repo(self, name: str) -> str:
        return name if "/" in name else f"{self.owner}/{name}"

    def login(self) -> str:
        return self._gh(["api", "user", "--jq", ".login"]).strip()

    def get_repo(self, full_name: str) -> Repo | None:
        try:
            return repo_from_api(self._json(["api", f"repos/{self._repo(full_name)}"]))
        except NotFound:
            return None

    def create_repo(self, name: str, *, visibility: str, description: str) -> None:
        args = ["repo", "create", self._repo(name), "--template", self.template, f"--{visibility}"]
        if description:
            args += ["--description", description]
        try:
            self._gh(args)
        except OspError as exc:
            if "already exists" in exc.message.lower():
                raise RepoExists(exc.message) from exc
            raise

    def read_file(self, name: str, path: str, ref: str) -> str | None:
        try:
            data = self._json(["api", f"repos/{self._repo(name)}/contents/{quote(path)}?ref={ref}"])
        except NotFound:
            return None
        if not isinstance(data, dict) or "content" not in data:
            return None
        return base64.b64decode(str(data["content"])).decode("utf-8")

    def head(self, name: str, branch: str) -> Commit:
        data = self._json(["api", f"repos/{self._repo(name)}/commits/{branch}"])
        return Commit(sha=str(data["sha"]), authored_at=str(data["commit"]["author"]["date"]))

    def workflow_runs(self, name: str, workflow: str, head_sha: str | None = None) -> list[Run]:
        base = workflow.rsplit("/", 1)[-1]
        endpoint = f"repos/{self._repo(name)}/actions/workflows/{base}/runs"
        query = f"head_sha={head_sha}&per_page=20" if head_sha else "per_page=5"
        try:
            data = self._json(["api", f"{endpoint}?{query}"])
            runs = data.get("workflow_runs", [])
            # GitHub's filtered list can lag the workflow's recent runs.
            if head_sha and not any(run.get("head_sha") == head_sha for run in runs):
                runs = self._json(["api", f"{endpoint}?per_page=20"]).get("workflow_runs", [])
        except NotFound:
            return []
        return [
            Run(int(r["id"]), str(r["status"]), r.get("conclusion"), str(r["html_url"]), str(r["head_sha"]))
            for r in runs
            if head_sha is None or r.get("head_sha") == head_sha
        ]

    def run_jobs(self, name: str, run_id: int) -> list[Job]:
        data = self._json(["api", f"repos/{self._repo(name)}/actions/runs/{run_id}/jobs"])
        return [Job(str(j["name"]), str(j["status"]), j.get("conclusion")) for j in data.get("jobs", [])]

    def dispatch(self, name: str, workflow: str, ref: str) -> None:
        self._gh(["workflow", "run", workflow.rsplit("/", 1)[-1], "--repo", self._repo(name), "--ref", ref])

    def branch_rules(self, name: str, branch: str) -> list[str]:
        try:
            data = self._json(["api", f"repos/{self._repo(name)}/rules/branches/{branch}"])
        except NotFound:
            return []
        return [str(rule.get("type")) for rule in data or []]

    def branch_sha(self, name: str, branch: str) -> str | None:
        try:
            data = self._json(["api", f"repos/{self._repo(name)}/git/ref/heads/{branch}"])
        except NotFound:
            return None
        return str(data["object"]["sha"])

    def create_branch(self, name: str, branch: str, sha: str) -> None:
        body = json.dumps({"ref": f"refs/heads/{branch}", "sha": sha})
        self._gh(["api", "-X", "POST", f"repos/{self._repo(name)}/git/refs", "--input", "-"], stdin=body)

    def commit_files(self, name: str, branch: str, expected_head: str, message: str, files: Mapping[str, str]) -> str:
        additions = [
            {"path": path, "contents": base64.b64encode(text.encode("utf-8")).decode("ascii")}
            for path, text in files.items()
        ]
        body = {
            "query": COMMIT_MUTATION,
            "variables": {
                "input": {
                    "branch": {"repositoryNameWithOwner": self._repo(name), "branchName": branch},
                    "expectedHeadOid": expected_head,
                    "message": {"headline": message},
                    "fileChanges": {"additions": additions},
                }
            },
        }
        data = self._json(["api", "graphql", "--input", "-"], stdin=json.dumps(body))
        return str(data["data"]["createCommitOnBranch"]["commit"]["oid"])

    def open_prs(self, name: str, head: str) -> list[PullRequest]:
        """Open pull requests whose head branch has this name, from this repository or from forks: gh's
        `--head` filter matches the branch name only."""
        fields = "number,url,headRefOid,isCrossRepository,headRepositoryOwner"
        data = self._json(
            ["pr", "list", "--repo", self._repo(name), "--head", head, "--state", "open", "--json", fields]
        )
        return [
            PullRequest(
                int(item["number"]),
                str(item["url"]),
                str(item.get("headRefOid") or ""),
                bool(item.get("isCrossRepository")),
                str((item.get("headRepositoryOwner") or {}).get("login") or ""),
            )
            for item in data or []
        ]

    def create_pr(self, name: str, *, head: str, base: str, title: str, body: str) -> PullRequest:
        args = ["pr", "create", "--repo", self._repo(name), "--head", head, "--base", base, "--title", title]
        url = self._gh([*args, "--body-file", "-"], stdin=body).strip().splitlines()[-1]
        return PullRequest(int(url.rstrip("/").rsplit("/", 1)[-1]), url)

    def pr_checks(self, name: str, number: int) -> list[Check]:
        argv = [
            "gh",
            "pr",
            "checks",
            str(number),
            "--repo",
            self._repo(name),
            "--required",
            "--json",
            "name,bucket,link",
        ]
        done = self.runner(argv, env={"GH_TOKEN": self.token()}, timeout=GH_TIMEOUT)
        # gh exits 1 when a check failed and 8 while checks are pending; the JSON is printed either way.
        if done.returncode not in (0, 1, 8):
            raise OspError(f"gh pr checks failed: {done.stderr.strip() or done.returncode}")
        if not done.stdout.strip():
            return []
        return [Check(str(c["name"]), str(c["bucket"]), str(c.get("link") or "")) for c in json.loads(done.stdout)]

    def pr_files(self, name: str, number: int) -> list[str]:
        data = self._json(["pr", "view", str(number), "--repo", self._repo(name), "--json", "files"])
        return [str(item["path"]) for item in (data or {}).get("files") or []]

    def merge_pr(self, name: str, number: int, head_oid: str) -> None:
        args = ["pr", "merge", str(number), "--repo", self._repo(name), "--squash", "--admin"]
        self._gh([*args, "--match-head-commit", head_oid])

    def set_topics(self, name: str, topics: Sequence[str]) -> None:
        body = json.dumps({"names": list(topics)})
        self._gh(["api", "-X", "PUT", f"repos/{self._repo(name)}/topics", "--input", "-"], stdin=body)

    def list_app_repos(self, topic: str) -> list[Repo]:
        data = self._json(
            [
                "repo",
                "list",
                self.owner,
                "--topic",
                topic,
                "--json",
                "name,url,visibility,repositoryTopics",
                "--limit",
                "1000",
            ]
        )
        repos = []
        for item in data or []:
            topics = tuple(str(t["name"]) for t in item.get("repositoryTopics") or [])
            repos.append(
                Repo(
                    full_name=f"{self.owner}/{item['name']}",
                    template=None,
                    default_branch="",
                    url=str(item.get("url") or ""),
                    topics=topics,
                    visibility=str(item.get("visibility") or "").lower(),
                )
            )
        return repos
