"""Tests for ci-retry.sh, with gh mocked.

Run with: python3 dev/scripts/test_ci_retry.py
"""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("ci-retry.sh")
MOCK_GH = """#!/bin/bash
case "$1 $2" in
  "api repos/owner/repo/actions/runs/7/jobs") echo "$MOCK_JOBS" ;;
  "pr list") echo '[{"headRefOid": "other"}, {"headRefOid": "head"}]' ;;
  "run rerun") echo "$*" >"$CAPTURE" ;;
  *) echo "unexpected: gh $*" >&2; exit 1 ;;
esac
"""


def job(name, conclusion, runner="GitHub Actions 1"):
    return {"name": name, "conclusion": conclusion, "runner_name": runner}


GATE = job("Unit Tests Gate", "failure")
FORMAT = job("SwiftFormat", "success")
NO_RUNNER = job("Unit Tests (iOS 27)", "cancelled", runner="")


class CIRetryTests(unittest.TestCase):
    def rerun(self, *jobs, head="head"):
        """The gh command that re-ran jobs, or None when nothing was re-run."""
        with tempfile.TemporaryDirectory() as directory:
            gh = Path(directory, "gh")
            gh.write_text(MOCK_GH)
            gh.chmod(0o755)
            capture = Path(directory, "capture")
            subprocess.run([SCRIPT], check=True, stdout=subprocess.DEVNULL, env={
                "PATH": f"{directory}:{os.environ['PATH']}",
                "GH_REPO": "owner/repo", "RUN_ID": "7", "HEAD_SHA": head,
                "MOCK_JOBS": json.dumps({"jobs": jobs}), "CAPTURE": str(capture),
            })
            return capture.read_text().strip() if capture.exists() else None

    def test_reruns_a_job_that_never_got_a_runner(self):
        self.assertEqual(self.rerun(FORMAT, NO_RUNNER, GATE), "run rerun 7 --failed")

    def test_leaves_a_real_failure_alone(self):
        failed = job("Unit Tests (iOS 27)", "failure")
        self.assertIsNone(self.rerun(FORMAT, failed, GATE))
        self.assertIsNone(self.rerun(job("SwiftFormat", "failure"), NO_RUNNER, GATE))

    def test_leaves_a_job_cancelled_while_running_alone(self):
        self.assertIsNone(self.rerun(FORMAT, job("Unit Tests (iOS 27)", "cancelled"), GATE))

    def test_leaves_a_draft_with_skipped_tests_alone(self):
        self.assertIsNone(self.rerun(FORMAT, job("Unit Tests (iOS 27)", "skipped", runner=""), GATE))

    def test_leaves_an_outdated_commit_alone(self):
        self.assertIsNone(self.rerun(FORMAT, NO_RUNNER, GATE, head="old"))


if __name__ == "__main__":
    unittest.main()
