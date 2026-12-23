#!/usr/bin/env python3
"""tool/rerun_unacquired.py's decision, on annotations as GitHub returns them."""
import json
import unittest

from rerun_unacquired import released, report_only, verdict

with open(".github/workflows/e2e.yml", encoding="utf-8") as f:
    REPORT_ONLY = report_only(f.read())

# GET /repos/{repo}/check-runs/{id}/annotations of a macOS job of 2026-12-23.
UNACQUIRED = json.loads("""[
  {"annotation_level": "failure",
   "message": "The job was not acquired by Runner of type hosted even after multiple attempts"},
  {"annotation_level": "notice",
   "message": "Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times."}
]""")
TESTS_FAILED = json.loads("""[
  {"annotation_level": "failure", "message": "Process completed with exit code 1."}
]""")
SUPERSEDED = json.loads("""[
  {"annotation_level": "failure",
   "message": "Canceling since a higher priority waiting request for tag exists"}
]""")


def job(i, name, conclusion):
    return {"id": i, "name": name, "conclusion": conclusion}


MAC = job(1, "release / desktop (macos)", "cancelled")
JOBS = [MAC, job(2, "release / android", "success"), job(3, "release / feed", "skipped")]


def decide(attempt=1, jobs=JOBS, annotations=None, newer=()):
    return verdict(
        {"run_attempt": attempt},
        jobs,
        {1: UNACQUIRED} if annotations is None else annotations,
        list(newer),
        REPORT_ONLY,
    )[0]


class Verdict(unittest.TestCase):
    def test_only_a_missing_runner_is_rerun(self):
        self.assertEqual(decide(), [1])
        self.assertEqual(decide(attempt=2), [1])

    def test_two_reruns_at_most(self):
        self.assertFalse(decide(attempt=3))

    def test_a_real_failure_beside_it_is_not(self):
        jobs = JOBS + [job(4, "e2e / android (shard 1 of 5)", "failure")]
        self.assertFalse(decide(jobs=jobs, annotations={1: UNACQUIRED, 4: TESTS_FAILED}))
        self.assertFalse(decide(annotations={1: TESTS_FAILED}))
        self.assertFalse(decide(annotations={}))

    def test_report_only_failures_do_not_count_and_are_not_rerun(self):
        jobs = JOBS + [
            job(5, "e2e / desktop-windows", "failure"),
            job(6, "e2e / desktop-macos-phases", "cancelled"),
            job(7, "e2e / desktop (linux)", "failure"),
        ]
        self.assertEqual(decide(jobs=jobs), [1])
        self.assertEqual(decide(jobs=jobs[1:], annotations={}), [])

    def test_the_report_only_set_is_e2e_ymls(self):
        self.assertIn("e2e / desktop-ade", REPORT_ONLY)
        self.assertFalse(
            {n for n in REPORT_ONLY if n.startswith("e2e / android (")}
        )
        self.assertNotIn("e2e / run", REPORT_ONLY)

    def test_a_cancel_by_a_newer_run_is_not(self):
        self.assertFalse(decide(annotations={1: SUPERSEDED}))

    def test_nothing_failed(self):
        self.assertFalse(decide(jobs=JOBS[1:]))

    def test_a_newer_run_is_left_alone(self):
        self.assertFalse(decide(newer=[("pending", False)]))
        self.assertFalse(decide(newer=[("completed", True)]))
        self.assertEqual(decide(newer=[("completed", False)]), [1])

    def test_released(self):
        self.assertTrue(released(JOBS))
        self.assertFalse(released([MAC]))


if __name__ == "__main__":
    unittest.main()
