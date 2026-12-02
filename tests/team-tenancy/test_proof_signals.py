"""The throwaway-team proof (test_team_tenancy.py) cleans up when it is stopped by SIGTERM (the
capstone proof's runner after a timeout) or SIGHUP (a closed terminal), not only on Ctrl+C, and a
second signal cannot cut the clean-up short."""

import contextlib
import io
import os
import signal
import time
import unittest
from unittest import mock

import tthelp  # noqa: F401 (puts scripts/team-tenancy on sys.path)
import test_team_tenancy as proof_module


class FakeReport:
    def summary(self):
        return 0


class FakeProof:
    """Step 1 signals its own process; the clean-up records the handler it ran under."""

    signum = signal.SIGTERM
    cleanups = []

    def __init__(self):
        self.report = FakeReport()

    def __getattr__(self, name):
        if name.startswith("step"):
            return lambda: None
        raise AttributeError(name)

    def step1(self):
        os.kill(os.getpid(), FakeProof.signum)
        time.sleep(5)
        raise AssertionError("the signal did not stop the step")

    def cleanup(self):
        FakeProof.cleanups.append(signal.getsignal(FakeProof.signum))


class ProofSignalsTest(unittest.TestCase):
    def setUp(self):
        self.saved = {s: signal.getsignal(s) for s in (signal.SIGTERM, signal.SIGHUP)}
        FakeProof.cleanups = []

    def tearDown(self):
        for signum, handler in self.saved.items():
            signal.signal(signum, handler)

    def run_main(self, signum):
        FakeProof.signum = signum
        with mock.patch.object(proof_module, "Proof", FakeProof), contextlib.redirect_stdout(io.StringIO()):
            return proof_module.main(["--steps", "1,2"])

    def test_sigterm_runs_the_cleanup_with_signals_ignored_and_exits_130(self):
        self.assertEqual(self.run_main(signal.SIGTERM), 130)
        self.assertEqual(FakeProof.cleanups, [signal.SIG_IGN])

    def test_sighup_also_cleans_up(self):
        self.assertEqual(self.run_main(signal.SIGHUP), 130)
        self.assertEqual(len(FakeProof.cleanups), 1)


if __name__ == "__main__":
    unittest.main()
