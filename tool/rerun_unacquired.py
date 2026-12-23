#!/usr/bin/env python3
"""Reruns the jobs of a Tag or Release run that GitHub never handed a runner
("The job was not acquired by Runner of type hosted"), as happens to the
macOS arm64 runners when GitHub is short of them, when that is all that went
wrong. e2e.yml's report-only jobs (continue-on-error) do not count: they fail
often and hold nothing back.

Run by .github/workflows/rerun_unacquired.yml with RUN_ID and REPO set.
"""
import json
import os
import subprocess

import yaml

NOT_ACQUIRED = "not acquired by Runner"
# The run's first two attempts are rerun, the third is left as it is.
MAX_RERUNS = 2


def failed(job):
    return job["conclusion"] in ("failure", "cancelled", "timed_out")


def report_only(workflow):
    """The names e2e.yml's continue-on-error jobs run under in a Tag run."""
    return {
        f"e2e / {job.get('name', key)}"
        for key, job in yaml.safe_load(workflow)["jobs"].items()
        if job.get("continue-on-error") is True
    }


def gating(jobs, ignored):
    """The failed jobs that hold the release back. A matrix job's name has its
    entry after it, in brackets."""
    return [
        j for j in jobs if failed(j) and j["name"].split(" (")[0] not in ignored
    ]


def verdict(run, jobs, annotations, newer, ignored=frozenset()):
    """(job ids to rerun, why). `annotations` maps a failed job's id to the
    check run's annotations; `newer` lists later runs of the same workflow as
    (status, released)."""
    if run["run_attempt"] > MAX_RERUNS:
        return [], f"attempt {run['run_attempt']}: {MAX_RERUNS} reruns are enough"
    bad = gating(jobs, ignored)
    if not bad:
        return [], "no failed job that holds anything back"
    for job in bad:
        messages = [a.get("message") or "" for a in annotations.get(job["id"], [])]
        if not any(NOT_ACQUIRED in m for m in messages):
            return [], f"'{job['name']}' failed for another reason"
    # A rerun joins the workflow's concurrency group, where it would push out a
    # newer run that is waiting; and after a newer release it would put the
    # older build back over it.
    for status, released in newer:
        if status != "completed":
            return [], "a newer run is waiting or running"
        if released:
            return [], "a newer run has released since"
    return [j["id"] for j in bad], "never given a runner: " + ", ".join(
        j["name"] for j in bad
    )


def released(jobs):
    """Whether a run got as far as publishing a build."""
    return any(
        j["name"].split("/")[-1].strip() == "android" and j["conclusion"] == "success"
        for j in jobs
    )


def api(path):
    out = subprocess.run(
        ["gh", "api", path], check=True, capture_output=True, text=True
    ).stdout
    return json.loads(out)


def main():
    repo, run_id = os.environ["REPO"], os.environ["RUN_ID"]
    run = api(f"repos/{repo}/actions/runs/{run_id}")

    def jobs_of(i):
        return api(f"repos/{repo}/actions/runs/{i}/jobs?per_page=100")["jobs"]

    jobs = jobs_of(run_id)
    with open(".github/workflows/e2e.yml", encoding="utf-8") as f:
        ignored = report_only(f.read())
    annotations = {
        j["id"]: api(f"repos/{repo}/check-runs/{j['id']}/annotations")
        for j in gating(jobs, ignored)
    }
    runs = api(f"repos/{repo}/actions/workflows/{run['workflow_id']}/runs?per_page=30")
    newer = [
        (
            r["status"],
            r["status"] == "completed" and released(jobs_of(r["id"])),
        )
        for r in runs["workflow_runs"]
        if r["run_number"] > run["run_number"]
    ]
    ids, why = verdict(run, jobs, annotations, newer, ignored)
    print(("rerunning: " if ids else "not rerunning: ") + why)
    # A job's rerun takes the jobs that depend on it along (feed, notes), and
    # nothing else. While it runs GitHub refuses a second one, which the run's
    # next completion is left to do.
    for n, job_id in enumerate(ids):
        done = subprocess.run(
            ["gh", "run", "rerun", "--job", str(job_id), "--repo", repo]
        )
        if done.returncode and not n:
            raise SystemExit(done.returncode)


if __name__ == "__main__":
    main()
