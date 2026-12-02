"""runtime_check.py, the live test, verification and demo (tasks 6.1, 6.2 and 6.6): the pure logic,
the control flow and the verify checks themselves, against a fake command runner. No cluster is
needed."""

import io
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest
from datetime import UTC, datetime, timedelta

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parents[1]
sys.path.insert(0, str(REPO / "scripts" / "runtime-security"))
import falco_alerts  # noqa: E402
import runtime_check as rc  # noqa: E402

KUBECONFIG = "/home/op/.local/state/oss-platform/kubeconfig"
ENV = {"HOME": "/home/op", "XDG_STATE_HOME": "/home/op/.local/state", "KUBECONFIG": KUBECONFIG,
       "PATH": os.environ.get("PATH", ""), "FALCO_VERSION": "9.9.9",
       "FALCO_TEST_IMAGE": "docker.io/library/busybox:0.0.1@sha256:" + "0" * 64,
       "FALCO_CONTAINER_PLUGIN_REF": "ghcr.io/example/plugin/container:0.0.7@sha256:" + "1" * 64}
NOW = datetime(2099, 12, 2, 2, 0, 0, tzinfo=UTC)
RUN = "abc123"
POD = f"falco-probe-{RUN}"


def alert(rule, pid, proc="sh", ns="falco-test", pod=POD, cmdline=None, cid="0123456789ab", time="2099-12-02T02:00:01Z"):
    fields = {"proc.pid": pid, "proc.name": proc, "k8s.ns.name": ns, "k8s.pod.name": pod, "container.id": cid,
              "proc.cmdline": cmdline if cmdline is not None else proc, "user.uid": 0}
    return falco_alerts.Alert(time=time, priority="Warning", rule=rule, fields=fields)


def probe_alerts():
    return [
        alert(rc.RULE_ROOT, 10, proc="id"),
        alert(rc.RULE_MARKER, 11, cmdline=f"sh -c true {rc.marker(RUN, 'a')}"),
        alert(rc.RULE_ROOT, 11, cmdline=f"sh -c true {rc.marker(RUN, 'a')}"),
        alert(rc.RULE_MARKER, 12, cmdline=f"sh -c true {rc.marker(RUN, 'b')}"),
        alert(rc.RULE_SHELL, 12, cmdline=f"sh -c true {rc.marker(RUN, 'b')}"),
        alert(rc.RULE_ROOT, 12, cmdline=f"sh -c true {rc.marker(RUN, 'b')}"),
    ]


def log_of(alerts):
    """The alerts as Falco's JSON output lines."""
    return "\n".join(json.dumps({"time": a.time, "priority": a.priority, "rule": a.rule, "output": a.rule,
                                 "output_fields": a.fields}) for a in alerts) + "\n"


class FakeRunner:
    """Answers commands by the first matching handler (every word must be in argv); records calls."""

    def __init__(self, handlers=()):
        self.handlers = list(handlers)
        self.calls = []

    def on(self, words, response):
        self.handlers.insert(0, (tuple(words), response))
        return self

    def __call__(self, argv, **kwargs):
        self.calls.append(list(argv))
        for words, response in self.handlers:
            if all(w in argv for w in words):
                out = response(argv, kwargs) if callable(response) else response
                if isinstance(out, BaseException):
                    raise out
                code, stdout, stderr = out
                return subprocess.CompletedProcess(argv, code, stdout, stderr)
        return subprocess.CompletedProcess(argv, 0, "", "")

    def ran(self, *words):
        return [c for c in self.calls if all(w in c for w in words)]


class Clock:
    def __init__(self):
        self.t = 0.0

    def __call__(self):
        return self.t

    def sleep(self, seconds):
        self.t += seconds


def stamp(seconds_ago):
    return (NOW - timedelta(seconds=seconds_ago)).strftime("%Y-%m-%dT%H:%M:%SZ")


def falco_pod(name="falco-x", started=7200, pod_started=None, rules="r" * 64, art="a" * 64, ready="True",
              restarts=0, last=None, ip="10.42.0.66"):
    """A Falco pod whose falco container started `started` seconds ago (the pod `pod_started` ago)."""
    status = {"name": "falco", "restartCount": restarts, "state": {"running": {"startedAt": stamp(started)}},
              "containerID": "containerd://falc0c0ntainer" + "0" * 51}
    if last is not None:
        status["lastState"] = {"terminated": last}
    return {"metadata": {"name": name, "creationTimestamp": stamp(pod_started or started),
                         "annotations": {"checksum/rules": rules, rc.ARTIFACTS_ANNOTATION: art}},
            "status": {"phase": "Running", "startTime": stamp(pod_started or started), "podIP": ip,
                       "conditions": [{"type": "Ready", "status": ready}], "containerStatuses": [status]}}


def daemonset(rules="r" * 64, art="a" * 64):
    return {"spec": {"template": {"metadata": {"annotations": {"checksum/rules": rules, rc.ARTIFACTS_ANNOTATION: art}},
                                  "spec": {"containers": [{"name": "falco", "image": "falco"}]}}},
            "status": {"desiredNumberScheduled": 1, "numberReady": 1, "updatedNumberScheduled": 1}}


def real_command(argv, kwargs):
    """Run the command for real (yq reads the committed rules file)."""
    result = subprocess.run(argv, capture_output=True, text=True, input=kwargs.get("input"))
    return result.returncode, result.stdout, result.stderr


def cluster(runner, pods, ds=None, rules_text=None):
    """Answer the Falco pod, DaemonSet and rules ConfigMap reads."""
    held = rc.RULES_FILE.read_text(encoding="utf-8") if rules_text is None else rules_text
    runner.on(["yq"], real_command)
    runner.on(["pods", "-l"], (0, json.dumps({"items": pods}), ""))
    runner.on(["daemonset"], (0, json.dumps(ds or daemonset()), ""))
    runner.on(["configmap", "falco-rules"], (0, json.dumps({"data": {rc.RULES_KEY: held}}), ""))
    return runner


def make_session(runner, run=RUN, env=ENV):
    clock = Clock()
    shell = rc.Shell(env=env, runner=runner, sleep=clock.sleep, clock=clock, now=lambda: NOW)
    return rc.Session(shell, env=env, run=run, promql=pathlib.Path("/nonexistent/promql.sh"))


def without_seconds(text):
    """The rows of a VERIFY_ROWS file with each row's seconds set to 0."""
    return [dict(json.loads(line), seconds=0) for line in text.splitlines()]


class ReporterParityTest(unittest.TestCase):
    """The Python lines and rows equal scripts/lib/report.sh's for the same results (task 6.2)."""

    def test_lines_and_rows_match_report_sh(self):
        with tempfile.TemporaryDirectory() as tmp:
            bash_rows, py_rows = pathlib.Path(tmp, "bash.jsonl"), pathlib.Path(tmp, "py.jsonl")
            script = (f'source "{REPO}/scripts/lib/report.sh"\n'
                      "check alpha true\n"
                      "check beta bash -c 'printf \"\\n  reason one\\nmore detail\\n\"; exit 1'\n"
                      "skip_check gamma 'no \"Prometheus\" here'\n"
                      "check delta bash -c 'exit 3'\n"
                      "report_exit\n")
            bash = subprocess.run(["bash", "-c", script], capture_output=True, text=True,
                                  env={**os.environ, "VERIFY_ROWS": str(bash_rows)})
            out, err = io.StringIO(), io.StringIO()
            reporter = rc.Reporter(out=out, err=err, rows=str(py_rows), clock=lambda: 0.0)
            reporter.record("alpha", "pass")
            reporter.record("beta", "fail", "\n  reason one\nmore detail\n")
            reporter.record("gamma", "skip", 'no "Prometheus" here')
            reporter.record("delta", "fail", "exit status 3")
            status = reporter.summary()
            self.assertEqual(out.getvalue(), bash.stdout)
            self.assertEqual(status, 1)
            self.assertEqual(bash.returncode, 1)
            # report.sh times a check with bash's whole-second $SECONDS, so a check that straddles a
            # second boundary records 1 where the fixed clock gives 0: compare everything but seconds.
            self.assertEqual(without_seconds(py_rows.read_text()), without_seconds(bash_rows.read_text()))

    def test_summary_without_failures(self):
        out = io.StringIO()
        reporter = rc.Reporter(out=out, err=io.StringIO(), rows="")
        reporter.check("one", lambda: None)
        reporter.check("two", lambda: (_ for _ in ()).throw(rc.Skip("not here")))
        self.assertEqual(reporter.summary(), 0)
        self.assertEqual(out.getvalue(), "PASS one\nSKIP two: not here\n1 passed, 0 failed, 1 skipped\n")


class RowsTest(unittest.TestCase):
    def test_verify_writes_one_valid_row_per_check_id_in_order(self):
        session = make_session(FakeRunner())
        names = {name: (lambda n=name: f"{n} ok") for name in rc.VERIFY_IDS}
        names["forwarding"] = lambda: (_ for _ in ()).throw(rc.Skip("forwarding is off"))
        names["noise-budget"] = lambda: (_ for _ in ()).throw(rc.Fail("2 alerts\nline"))
        for name, fn in names.items():
            if name in rc.PROBE_IDS:
                continue
            setattr(session, name.replace("-", "_"), fn)
        session.probe_done = True
        session.probe_results = {name: (True, "ok") for name in rc.PROBE_IDS}
        with tempfile.TemporaryDirectory() as tmp:
            rows = pathlib.Path(tmp, "rows.jsonl")
            out = io.StringIO()
            status = rc.run_checks(session, rc.VERIFY_IDS, rc.Reporter(out=out, err=io.StringIO(), rows=str(rows)))
            parsed = [json.loads(line) for line in rows.read_text().splitlines()]
        self.assertEqual(status, 1)
        self.assertEqual([r["check"] for r in parsed], list(rc.VERIFY_IDS))
        for row in parsed:
            self.assertEqual(set(row), {"v", "check", "status", "seconds", "detail"})
            self.assertEqual(row["v"], 1)
            self.assertIsInstance(row["seconds"], int)
        self.assertEqual({r["check"]: r["status"] for r in parsed}["forwarding"], "skip")
        self.assertEqual({r["check"]: r["detail"] for r in parsed}["noise-budget"], "2 alerts")
        self.assertEqual([line.split()[1].rstrip(":") for line in out.getvalue().splitlines()[:-1]], list(rc.VERIFY_IDS))

    def test_the_stable_ids(self):
        self.assertEqual(len(rc.VERIFY_IDS), 16)
        self.assertEqual(len(set(rc.VERIFY_IDS)), 16)
        self.assertEqual(rc.VERIFY_IDS[9:13], rc.PROBE_IDS)


class SystemNamespacesTest(unittest.TestCase):
    def test_the_reader_returns_the_list_the_macro_uses(self):
        shell = rc.Shell(env=ENV)
        names = rc.read_system_namespaces(shell)
        for name in ("kube-system", "falco-system", "monitoring", "argo-rollouts", "openchoreo-control-plane"):
            self.assertIn(name, names)
        self.assertFalse([n for n in names if "*" in n], "exact names only")
        self.assertEqual(len(names), len(set(names)))
        macro = subprocess.run(["yq", "-r", '.[] | select(.macro == "oss_platform_system_namespace") | .condition',
                                str(rc.RULES_FILE)], capture_output=True, text=True, check=True).stdout
        self.assertIn(f"({rc.SYSTEM_LIST})", macro)

    def test_uncovered_namespaces(self):
        namespaces = [
            {"metadata": {"name": "kube-system"}},
            {"metadata": {"name": "openchoreo-new-plane"}},
            {"metadata": {"name": "brand-new", "labels": {"app.kubernetes.io/managed-by": "oss-platform"}}},
            {"metadata": {"name": "falco-test", "labels": {"app.kubernetes.io/managed-by": "oss-platform"}}},
            {"metadata": {"name": "oss-platform-x", "labels": {"oss-platform.dev/verify": "policy-guardrails"}}},
            {"metadata": {"name": "openchoreo-dp", "labels": {"openchoreo.dev/environment": "development"}}},
            {"metadata": {"name": "team-ns"}},
        ]
        got = rc.uncovered_namespaces(namespaces, ["kube-*", "openchoreo-*", "oss-platform-*"], ["kube-system"])
        self.assertEqual(got, ["openchoreo-new-plane (the Gatekeeper Config excludes openchoreo-*)",
                               "brand-new (labelled app.kubernetes.io/managed-by=oss-platform)"])

    def test_gatekeeper_exclusions_only_from_every_process(self):
        config = {"spec": {"match": [{"processes": ["*"], "excludedNamespaces": ["kube-*", "falco-system"]},
                                     {"processes": ["audit"], "excludedNamespaces": ["only-audit"]}]}}
        self.assertEqual(rc.gatekeeper_exclusions(config), ["kube-*", "falco-system"])


class ProbeLogicTest(unittest.TestCase):
    def test_all_expected_alerts_pass_both_checks(self):
        verdicts = rc.evaluate_probe(probe_alerts(), POD, RUN)
        self.assertTrue(verdicts["detect-shell-and-root"][0], verdicts)
        self.assertTrue(verdicts["no-shell-alert-without-tty"][0], verdicts)

    def test_a_shell_alert_on_the_wrong_pid_does_not_count(self):
        alerts = [a for a in probe_alerts() if a.rule != rc.RULE_SHELL] + [alert(rc.RULE_SHELL, 99)]
        ok, detail = rc.evaluate_probe(alerts, POD, RUN)["detect-shell-and-root"]
        self.assertFalse(ok)
        self.assertIn("PID 12", detail)

    def test_a_shell_alert_for_the_shell_without_a_terminal_fails(self):
        alerts = probe_alerts() + [alert(rc.RULE_SHELL, 11)]
        ok, detail = rc.evaluate_probe(alerts, POD, RUN)["no-shell-alert-without-tty"]
        self.assertFalse(ok)
        self.assertIn("PID 11", detail)

    def test_the_root_alert_of_the_terminal_shell_must_be_for_sh(self):
        alerts = [a for a in probe_alerts() if not (a.rule == rc.RULE_ROOT and a.pid == 12)]
        alerts.append(alert(rc.RULE_ROOT, 12, proc="busybox"))
        self.assertFalse(rc.evaluate_probe(alerts, POD, RUN)["detect-shell-and-root"][0])

    def test_alerts_of_another_container_do_not_count(self):
        verdicts = rc.evaluate_probe(probe_alerts(), POD, RUN, container_id="ffffffffffff")
        self.assertFalse(verdicts["detect-shell-and-root"][0])
        self.assertTrue(rc.evaluate_probe(probe_alerts(), POD, RUN, container_id="0123456789ab")["detect-shell-and-root"][0])

    def test_another_runs_pod_or_marker_never_counts(self):
        old = [alert(a.rule, a.pid, proc=a.proc, pod="falco-probe-000000", cmdline=a.cmdline) for a in probe_alerts()]
        verdicts = rc.evaluate_probe(old, POD, RUN)
        self.assertFalse(any(ok for ok, _ in verdicts.values()))
        self.assertIn("did not observe marker", verdicts["no-shell-alert-without-tty"][1])

    def test_metric_sum_of_the_pods_series(self):
        text = ("# HELP x\n# TYPE falcosecurity_falcosidekick_falco_events_total counter\n"
                'falcosecurity_falcosidekick_falco_events_total{k8s_ns_name="falco-test",k8s_pod_name="falco-probe-abc123",'
                'priority="Warning",rule="Root process in workload container"} 3\n'
                'falcosecurity_falcosidekick_falco_events_total{k8s_ns_name="falco-test",k8s_pod_name="falco-probe-abc123",'
                'priority="Warning",rule="Interactive shell in workload container"} 1\n'
                'falcosecurity_falcosidekick_falco_events_total{k8s_pod_name="falco-probe-000000",rule="x"} 7\n'
                'falcosecurity_falcosidekick_inputs_total{k8s_pod_name="falco-probe-abc123"} 9\n')
        self.assertEqual(rc.metric_sum(text, rc.EVENTS_METRIC, k8s_pod_name=POD), 4.0)
        self.assertEqual(rc.metric_sum(text, rc.EVENTS_METRIC, k8s_pod_name="nobody"), 0.0)

    def test_promql_value(self):
        self.assertEqual(rc.promql_value('{}\t3\n'), 3.0)
        self.assertIsNone(rc.promql_value(""))

    def test_noise_offenders_ignore_the_self_test_marker(self):
        alerts = [alert(rc.RULE_MARKER, 1, ns="falco-system"), alert("Some stable rule", 2, ns="kube-system"),
                  alert("Some stable rule", 3, ns="team-a")]
        self.assertEqual([a.pid for a in rc.noise_offenders(alerts, ["falco-system", "kube-system"])], [2])


class ExemptTest(unittest.TestCase):
    TAG = rc.marker(RUN, "c")

    def test_marker_seen_and_no_platform_alert_passes(self):
        alerts = [alert(rc.RULE_MARKER, 5, ns="falco-system", cmdline=f"sh -c true {self.TAG}", cid="falc0container")]
        ok, _ = rc.exempt_verdict(alerts, self.TAG, "falco-system", "falc0container")
        self.assertTrue(ok)

    def test_missing_marker_is_not_a_pass(self):
        ok, detail = rc.exempt_verdict([], self.TAG, "falco-system", "falc0container")
        self.assertFalse(ok)
        self.assertIn("did not observe the marker", detail)

    def test_marker_with_the_wrong_container_fails(self):
        alerts = [alert(rc.RULE_MARKER, 5, ns="falco-system", cmdline=f"true {self.TAG}", cid="otherc0ntain")]
        ok, detail = rc.exempt_verdict(alerts, self.TAG, "falco-system", "falc0container")
        self.assertFalse(ok)
        self.assertIn("otherc0ntain", detail)

    def test_a_platform_alert_for_the_marker_pid_fails(self):
        alerts = [alert(rc.RULE_MARKER, 5, ns=None, pod=None, cmdline=f"true {self.TAG}", cid="n0de"),
                  alert(rc.RULE_ROOT, 5, ns=None, pod=None, cid="n0de")]
        ok, detail = rc.exempt_verdict(alerts, self.TAG, None, "n0de")
        self.assertFalse(ok)
        self.assertIn("platform rule fired", detail)

    def test_extra_selects_other_exempt_processes(self):
        alerts = [alert(rc.RULE_MARKER, 5, ns="falco-system", cmdline=f"true {self.TAG}", cid="c"),
                  alert(rc.RULE_ROOT, 4, proc="id", ns="falco-system", cid="c")]
        ok, _ = rc.exempt_verdict(alerts, self.TAG, "falco-system", "c", extra=lambda a: a.namespace == "falco-system")
        self.assertFalse(ok)


class ControlFlowTest(unittest.TestCase):
    def test_foreign_kubeconfig_is_refused_before_any_call(self):
        runner = FakeRunner()
        with self.assertRaises(SystemExit):
            rc.Shell(env={**ENV, "KUBECONFIG": "/tmp/other"}, runner=runner)
        self.assertEqual(runner.calls, [])

    def test_every_kubectl_call_names_the_platform_context(self):
        runner = FakeRunner()
        session = make_session(runner)
        session.shell.kubectl("get", "pods")
        session.shell.tty("-n", "falco-test", "exec", "-it", "p", "--", "sh")
        self.assertEqual(runner.calls[0][:3], ["kubectl", "--context", "k3d-oss-platform"])
        self.assertEqual(runner.calls[1][:2], ["script", "-qec"])
        self.assertIn("kubectl --context k3d-oss-platform -n falco-test exec -it p -- sh", runner.calls[1][2])

    def test_a_policed_namespace_fails_before_any_pod_is_created(self):
        runner = FakeRunner().on(["--dry-run=server"], (1, "", 'Error from server (Forbidden): admission webhook denied: [x] no\n'))
        session = make_session(runner)
        session.run_probe()
        self.assertIn(rc.POLICED_MESSAGE, session.probe_error)
        creates = [c for c in runner.ran("create", "-f", "-") if "--dry-run=server" not in c]
        self.assertEqual(len(creates), 1, "only the namespace is created")
        with self.assertRaises(rc.Fail):
            session.probe_check("detect-shell-and-root")()

    def test_poll_gives_up_at_the_timeout(self):
        clock = Clock()
        shell = rc.Shell(env=ENV, runner=FakeRunner(), sleep=clock.sleep, clock=clock, now=lambda: NOW)
        calls = []
        self.assertIsNone(shell.poll(lambda: calls.append(1), 10, interval=2))
        self.assertEqual(len(calls), 6)
        self.assertEqual(clock.t, 10)

    def test_probe_waits_for_the_alerts_then_reads_the_counter(self):
        runner = FakeRunner()
        logs = {"n": 0}

        def falco_logs(_argv, _kw):
            logs["n"] += 1
            return 0, log_of(probe_alerts() if logs["n"] >= 3 else probe_alerts()[:2]), ""

        metrics = f'falcosecurity_falcosidekick_falco_events_total{{k8s_pod_name="{POD}"}} 4\n'
        pod = {"metadata": {"name": POD}, "status": {"containerStatuses": [
            {"name": "probe", "containerID": "containerd://0123456789ab" + "f" * 52}]}}
        cluster(runner, [falco_pod()])
        runner.on(["get", "pod", POD], (0, json.dumps(pod), ""))
        runner.on(["logs", "-c", "falco"], falco_logs)
        runner.on(["--raw"], (0, metrics, ""))
        runner.on(["jsonpath={.spec.clusterIP}"], (0, "10.43.0.9", ""))
        runner.on(["wget"], (1, "", "wget: download timed out\n"))
        session = make_session(runner)
        session.run_probe()
        self.assertIsNone(session.probe_error)
        self.assertEqual(logs["n"], 3)
        for check in rc.PROBE_IDS:
            self.assertTrue(session.probe_results[check][0], (check, session.probe_results[check]))
        self.assertEqual(len(runner.ran("script", "-qec")), 1)
        self.assertIn(rc.marker(RUN, "b"), runner.ran("script", "-qec")[0][2])

    def test_a_falcosidekick_that_is_down_fails_only_the_counter(self):
        runner = cluster(FakeRunner(), [falco_pod()])
        runner.on(["logs", "-c", "falco"], (0, log_of(probe_alerts()), ""))
        pod = {"metadata": {"name": POD}, "status": {"containerStatuses": [
            {"name": "probe", "containerID": "containerd://0123456789ab" + "f" * 52}]}}
        runner.on(["get", "pod", POD], (0, json.dumps(pod), ""))
        runner.on(["--raw"], (1, "", 'Error from server (ServiceUnavailable): no endpoints available for service "x"\n'))
        runner.on(["jsonpath={.spec.clusterIP}"], (0, "10.43.0.9", ""))
        runner.on(["wget"], (1, "", "wget: can't connect to remote host\n"))
        session = make_session(runner)
        session.run_probe()
        self.assertTrue(session.probe_results["detect-shell-and-root"][0])
        self.assertTrue(session.probe_results["no-shell-alert-without-tty"][0])
        ok, detail = session.probe_results["sidekick-counted"]
        self.assertFalse(ok)
        self.assertIn("cannot read Falcosidekick /metrics: Error from server (ServiceUnavailable)", detail)
        self.assertTrue(session.probe_results["sidekick-isolated"][0])

    def test_a_reachable_falcosidekick_fails_isolation(self):
        runner = cluster(FakeRunner(), [falco_pod()]).on(["wget"], (0, "pong", ""))
        runner.on(["jsonpath={.spec.clusterIP}"], (0, "10.43.0.9", ""))
        ok, detail = make_session(runner)._sidekick_isolated()
        self.assertFalse(ok)
        self.assertIn("reached Falcosidekick at http://10.43.0.9:2801/ping", detail)

    def test_a_reachable_falco_webserver_fails_isolation(self):
        def wget(argv, _kw):
            return (0, '{"falco_version":"9.9.9"}', "") if ":8765/" in argv[-1] else (1, "", "wget: can't connect to remote host\n")

        runner = cluster(FakeRunner(), [falco_pod(ip="10.42.0.66")]).on(["wget"], wget)
        runner.on(["jsonpath={.spec.clusterIP}"], (0, "10.43.0.9", ""))
        ok, detail = make_session(runner)._sidekick_isolated()
        self.assertFalse(ok)
        self.assertIn("reached Falco's webserver at http://10.42.0.66:8765/versions", detail)

    def test_isolation_passes_when_neither_answers(self):
        runner = cluster(FakeRunner(), [falco_pod(ip="10.42.0.66")]).on(["wget"], (1, "", "wget: download timed out\n"))
        runner.on(["jsonpath={.spec.clusterIP}"], (0, "10.43.0.9", ""))
        ok, detail = make_session(runner)._sidekick_isolated()
        self.assertTrue(ok, detail)
        self.assertIn("http://10.43.0.9:2801/ping failed", detail)
        self.assertIn("http://10.42.0.66:8765/versions failed", detail)
        self.assertEqual(len(runner.ran("wget")), 2)

    def test_cleanup_runs_when_a_step_raises(self):
        runner = FakeRunner().on(["wait", "--for=condition=Ready"], (1, "", "timed out waiting for the condition\n"))
        session = make_session(runner)
        out = io.StringIO()
        for check in rc.PREFLIGHT_IDS:
            setattr(session, check.replace("-", "_"), lambda: "ok")
        status = rc.run_checks(session, rc.TEST_IDS, rc.Reporter(out=out, err=io.StringIO(), rows=""))
        self.assertEqual(status, 1)
        self.assertIn("FAIL detect-shell-and-root: kubectl --context k3d-oss-platform -n falco-test wait", out.getvalue())
        deletes = runner.ran("delete", "namespace", "falco-test")
        self.assertEqual(len(deletes), 2, "the leftover sweep, then the clean-up")

    def test_cleanup_runs_on_interrupt(self):
        runner = FakeRunner()
        session = make_session(runner)
        session.namespace_created = True

        def interrupted():
            raise KeyboardInterrupt

        session.falco_ready = interrupted
        status = rc.run_checks(session, rc.TEST_IDS, rc.Reporter(out=io.StringIO(), err=io.StringIO(), rows=""))
        self.assertEqual(status, 130)
        self.assertEqual(len(runner.ran("delete", "namespace", "falco-test")), 1)

    def test_a_failed_preflight_stops_the_test_before_anything_is_created(self):
        runner = FakeRunner()
        session = make_session(runner)
        session.falco_ready = lambda: (_ for _ in ()).throw(rc.Fail("daemonset falco-system/falco: 0/1 ready"))
        out = io.StringIO()
        status = rc.run_checks(session, rc.TEST_IDS, rc.Reporter(out=out, err=io.StringIO(), rows=""), stop_after_preflight=True)
        self.assertEqual(status, 1)
        self.assertEqual(out.getvalue(), "FAIL falco-ready: daemonset falco-system/falco: 0/1 ready\n0 passed, 1 failed\n")
        self.assertEqual(runner.ran("create"), [])

    def test_demo_without_a_terminal_creates_nothing(self):
        runner = FakeRunner()
        err = io.StringIO()
        status = rc.run_demo(make_session(runner), io.StringIO(), io.StringIO(), err)
        self.assertEqual(status, 2)
        self.assertIn("needs a terminal; use just test-runtime-detection", err.getvalue())
        self.assertEqual(runner.calls, [])

    def test_the_test_namespace_and_pod_carry_no_environment_label(self):
        text = json.dumps([rc.namespace_manifest(), rc.pod_manifest(POD, "img")])
        self.assertNotIn(rc.ENV_LABEL, text)
        self.assertEqual(rc.pod_manifest(POD, "img")["spec"]["securityContext"]["runAsUser"], 0)

    def test_falco_ready_fails_on_a_recent_crash(self):
        for reason, code in (("Error", 1), ("OOMKilled", 137), (None, 2)):
            last = {"finishedAt": stamp(300), "exitCode": code} | ({"reason": reason} if reason else {})
            runner = cluster(FakeRunner(), [falco_pod(started=290, restarts=2, last=last)])
            with self.assertRaises(rc.Fail, msg=reason) as ctx:
                make_session(runner).falco_ready()
            self.assertIn(f"restarted at {stamp(300)} ({reason or 'no reason'}, exit code {code}; 2 restarts)", str(ctx.exception))

    def test_falco_ready_passes_after_a_node_restart_and_says_so(self):
        """`k3d cluster stop` and `start` (or a reboot) restart every container: kubelet reports the
        lost container as Unknown, exit code 255, with a fresh finishedAt."""
        for reason, code in (("Unknown", 255), ("ContainerStatusUnknown", 137), ("Completed", 0)):
            last = {"reason": reason, "exitCode": code, "finishedAt": stamp(120)}
            runner = cluster(FakeRunner(), [falco_pod(started=60, pod_started=86400, restarts=2, last=last)])
            detail = make_session(runner).falco_ready()
            self.assertIn(f"restarted at {stamp(120)} ({reason}, exit code {code}; 2 restarts), a node or runtime restart", detail)

    def test_falco_ready_ignores_an_old_crash(self):
        last = {"reason": "Error", "exitCode": 1, "finishedAt": stamp(rc.RECENT + 1)}
        runner = cluster(FakeRunner(), [falco_pod(restarts=1, last=last)])
        self.assertTrue(make_session(runner).falco_ready().startswith("1/1 ready"))

    def test_short_id(self):
        self.assertEqual(rc.short_id("containerd://47195a1cd2e968fcf183e02b2c4e9c647da51bc7bb210839d559bbdb2b597c90"), "47195a1cd2e9")


class VerifyChecksTest(unittest.TestCase):
    """The verify checks themselves, against a fake cluster (task 6.2)."""

    def run_one(self, runner, check, session=None):
        session = session or make_session(runner)
        out, err = io.StringIO(), io.StringIO()
        status = rc.run_checks(session, [check], rc.Reporter(out=out, err=err, rows=""))
        return status, out.getvalue(), err.getvalue()

    # -- forwarding: the real Session.forwarding, through run_checks --

    def test_forwarding_off_is_a_skip_and_the_run_passes(self):
        runner = FakeRunner().on(["servicemonitors.monitoring.coreos.com"], (1, "", "Error from server (NotFound)\n"))
        status, out, _ = self.run_one(runner, "forwarding")
        self.assertEqual(status, 0)
        self.assertTrue(out.startswith("SKIP forwarding: forwarding is off (no ServiceMonitor falco-system/falco-falcosidekick)"), out)
        self.assertEqual(runner.ran("service", rc.PROMETHEUS_SERVICE), [])

    def test_a_missing_servicemonitor_crd_is_a_skip_too(self):
        runner = FakeRunner().on(["servicemonitors.monitoring.coreos.com"],
                                 (1, "", 'error: the server doesn\'t have a resource type "servicemonitors"\n'))
        status, out, _ = self.run_one(runner, "forwarding")
        self.assertEqual(status, 0)
        self.assertIn("SKIP forwarding: forwarding is off", out)

    def test_no_platform_prometheus_is_a_skip(self):
        runner = FakeRunner().on(["get", "service", rc.PROMETHEUS_SERVICE], (1, "", "Error from server (NotFound)\n"))
        status, out, _ = self.run_one(runner, "forwarding")
        self.assertEqual(status, 0)
        self.assertEqual(out, "SKIP forwarding: no platform Prometheus (Service openchoreo-observability-plane/"
                              "openchoreo-observability-prometheus)\n0 passed, 0 failed, 1 skipped\n")

    def test_forwarding_without_the_live_test_fails(self):
        status, out, _ = self.run_one(FakeRunner(), "forwarding")
        self.assertEqual(status, 1)
        self.assertIn("FAIL forwarding: the live test did not run", out)

    def test_forwarding_reads_this_runs_series_from_prometheus(self):
        result = {"data": {"result": [{"metric": {}, "value": [0, "3"]}]}}
        runner = FakeRunner().on(["--raw"], (0, json.dumps(result), ""))
        session = make_session(runner)
        session.probe_done = True
        status, out, _ = self.run_one(runner, "forwarding", session)
        self.assertEqual(status, 0, out)
        self.assertIn("PASS forwarding", out)
        self.assertIn(urllib_quote(f'k8s_pod_name="{POD}"'), runner.ran("--raw")[0][-1])

    # -- rules-loaded --

    def test_rules_loaded_on_an_old_pod_needs_no_log(self):
        runner = cluster(FakeRunner(), [falco_pod(started=rc.RECENT * 30)])
        detail = make_session(runner).rules_loaded()
        self.assertIn("the cluster holds the repository's rules", detail)
        self.assertNotIn("schema validation", detail)
        self.assertEqual(runner.ran("logs"), [], "a long-lived pod's start-up lines may have rotated away")

    def test_rules_loaded_fails_naming_the_configmap_when_it_differs(self):
        runner = cluster(FakeRunner(), [falco_pod(started=rc.RECENT * 30)], rules_text="- list: stale\n")
        with self.assertRaises(rc.Fail) as ctx:
            make_session(runner).rules_loaded()
        self.assertIn("oss-platform-rules.yaml in ConfigMap falco-system/falco-rules differs from the repository file",
                      str(ctx.exception))

    def test_rules_loaded_fails_when_a_pod_runs_other_artefacts(self):
        runner = cluster(FakeRunner(), [falco_pod(art="b" * 64)])
        with self.assertRaises(rc.Fail) as ctx:
            make_session(runner).rules_loaded()
        self.assertIn("runs artefacts bbbbbbbbbbbb (oss-platform.dev/artifacts), the DaemonSet template aaaaaaaaaaaa",
                      str(ctx.exception))

    def test_rules_loaded_on_a_young_container_reads_its_log(self):
        """A container restarted by a node restart is young although its pod is old: its log starts again."""
        runner = cluster(FakeRunner(), [falco_pod(started=60, pod_started=86400)])
        runner.on(["logs"], (0, "Loading rules\n", ""))
        with self.assertRaises(rc.Fail) as ctx:
            make_session(runner).rules_loaded()
        self.assertIn("started less than an hour ago, but its log lacks", str(ctx.exception))
        runner.on(["logs"], (0, f"   {rc.RULES_LINE}\n", ""))
        self.assertIn("its log shows the schema validation", make_session(runner).rules_loaded())

    # -- noise-budget --

    def test_noise_budget_covers_ten_minutes_of_an_old_container(self):
        runner = cluster(FakeRunner(), [falco_pod(started=86400)])
        detail = make_session(runner).noise_budget()
        self.assertIn(f"window {stamp(600)} to {stamp(0)} (600 s)", detail)
        self.assertIn(f"--since-time={stamp(600)}", runner.ran("logs")[0])

    def test_noise_budget_narrows_to_a_younger_falco_container(self):
        runner = cluster(FakeRunner(), [falco_pod(started=120, pod_started=86400)])
        detail = make_session(runner).noise_budget()
        self.assertIn(f"window {stamp(120)} to {stamp(0)} (120 s)", detail)
        self.assertIn(f"--since-time={stamp(120)}", runner.ran("logs")[0])

    def test_noise_budget_fails_on_a_platform_alert_and_escapes_it(self):
        runner = cluster(FakeRunner(), [falco_pod(started=86400)])
        runner.on(["logs"], (0, log_of([alert("Some stable rule", 7, proc="x", ns="kube-system",
                                              cmdline="x \x1b[2K\x07")]), ""))
        status, out, err = self.run_one(runner, "noise-budget")
        self.assertEqual(status, 1)
        self.assertIn("FAIL noise-budget: 1 alerts from platform namespaces", out)
        self.assertIn("kube-system/falco-probe-abc123\tx \\x1b[2K\\x07", err)
        self.assertNotIn("\x1b", out + err)

    # -- guardrails-admit --

    def test_guardrails_admit_passes_without_failedcreate_events(self):
        runner = cluster(FakeRunner(), [falco_pod()])
        runner.on(["events", "--field-selector", "reason=FailedCreate"], (0, json.dumps({"items": []}), ""))
        self.assertIn("no FailedCreate event", make_session(runner).guardrails_admit())

    def test_guardrails_admit_fails_naming_each_failedcreate_event(self):
        events = {"items": [{"involvedObject": {"kind": "DaemonSet", "name": "falco"},
                             "message": 'Error creating: admission webhook "validation.gatekeeper.sh" denied the request'}]}
        runner = cluster(FakeRunner(), [falco_pod()])
        runner.on(["events", "--field-selector", "reason=FailedCreate"], (0, json.dumps(events), ""))
        status, out, err = self.run_one(runner, "guardrails-admit")
        self.assertEqual(status, 1)
        self.assertIn("FAIL guardrails-admit: 1 FailedCreate events in falco-system", out)
        self.assertIn('DaemonSet falco: Error creating: admission webhook "validation.gatekeeper.sh" denied the request', err)

    # -- the reporter and the exemptions never print a control character --

    def test_reporter_escapes_control_characters(self):
        out, err = io.StringIO(), io.StringIO()
        reporter = rc.Reporter(out=out, err=err, rows="")
        reporter.record("x", "fail", "bad \x1b]0;pwned\x07 one\nline \x1b[1A two")
        self.assertEqual(out.getvalue(), "FAIL x: bad \\x1b]0;pwned\\x07 one\n")
        self.assertIn("line \\x1b[1A two", err.getvalue())

    def test_exempt_verdict_escapes_the_process_name(self):
        tag = rc.marker(RUN, "c")
        alerts = [alert(rc.RULE_MARKER, 5, ns="falco-system", cmdline=f"true {tag}", cid="c"),
                  alert(rc.RULE_ROOT, 5, proc="\x1b[2Kid", ns="falco-system", cid="c")]
        ok, detail = rc.exempt_verdict(alerts, tag, "falco-system", "c")
        self.assertFalse(ok)
        self.assertIn("\\x1b[2Kid", detail)
        self.assertNotIn("\x1b", detail)


def urllib_quote(text):
    import urllib.parse
    return urllib.parse.urlencode({"q": text})[2:]


if __name__ == "__main__":
    unittest.main()
