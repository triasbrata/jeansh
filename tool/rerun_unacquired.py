#!/usr/bin/env python3
"""Reruns a Tag or Release run whose only failures are GitHub not handing a
job a runner ("The job was not acquired by Runner of type hosted"), as the
macOS arm64 runners do when GitHub is short of them.

Run by .github/workflows/rerun_unacquired.yml with RUN_ID and REPO set.
"""
import json
import os
import subprocess

NOT_ACQUIRED = "not acquired by Runner"
# The run's first two attempts are rerun, the third is left as it is.
MAX_RERUNS = 2


def failed(job):
    return job["conclusion"] in ("failure", "cancelled", "timed_out")


def verdict(run, jobs, annotations, newer):
    """(rerun?, why). `annotations` maps a failed job's id to the check run's
    annotations; `newer` lists later runs of the same workflow as
    (status, released)."""
    if run["run_attempt"] > MAX_RERUNS:
        return False, f"attempt {run['run_attempt']}: {MAX_RERUNS} reruns are enough"
    bad = [j for j in jobs if failed(j)]
    if not bad:
        return False, "no failed job"
    for job in bad:
        messages = [a.get("message") or "" for a in annotations.get(job["id"], [])]
        if not any(NOT_ACQUIRED in m for m in messages):
            return False, f"'{job['name']}' failed for another reason"
    # A rerun joins the workflow's concurrency group, where it would push out a
    # newer run that is waiting; and after a newer release it would put the
    # older build back over it.
    for status, released in newer:
        if status != "completed":
            return False, "a newer run is waiting or running"
        if released:
            return False, "a newer run has released since"
    return True, "every failed job was never given a runner: " + ", ".join(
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
    annotations = {
        j["id"]: api(f"repos/{repo}/check-runs/{j['id']}/annotations")
        for j in jobs
        if failed(j)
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
    rerun, why = verdict(run, jobs, annotations, newer)
    print(("rerunning: " if rerun else "not rerunning: ") + why)
    if rerun:
        subprocess.run(
            ["gh", "run", "rerun", run_id, "--failed", "--repo", repo], check=True
        )


if __name__ == "__main__":
    main()
