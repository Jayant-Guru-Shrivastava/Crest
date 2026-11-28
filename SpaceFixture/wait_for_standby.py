"""Locate the verified Mac Chromium artifact, preserving its actual build ID across runner time limits."""
from datetime import datetime, timezone
from urllib.parse import quote
import json
import os
import subprocess
import sys
import time

repo = os.environ["GITHUB_REPOSITORY"]
gh = os.environ.get("PIP_GH_BIN", "gh")
workflows = {
    "test/pip-resumable-native": ".github/workflows/pip-resumable-native.yml",
    "test/pip-module-cache-native": ".github/workflows/pip-module-native.yml",
}

def api(path):
    try:
        call = subprocess.run([gh, "api", "repos/" + repo + path], capture_output=True, text=True, timeout=45)
        return json.loads(call.stdout) if call.returncode == 0 else None
    except (subprocess.SubprocessError, ValueError):
        return None

def record(run=None):
    with open(os.environ["GITHUB_OUTPUT"], "a") as stream:
        print("ready=" + ("true" if run else "false"), file=stream)
        if run:
            print("engine=" + str(run), file=stream)

def compiled(job):
    if job["conclusion"] != "success":
        return False
    if job["name"] == "assemble":
        return True
    return job["name"] == "checkpoint" and any(
        step["name"] == "Package the completed native engine" and step["conclusion"] == "success"
        for step in job["steps"]
    )

def matching_sources(revision):
    # The test host adds Apple-side diagnostics. Compare all the native
    # overlay and patch inputs directly with the source this check tested.
    tree = {e["path"]: e["sha"] for e in api("/git/trees/" + revision)["tree"]}
    engines = {e["path"]: e["sha"] for e in api("/git/trees/" + tree["CrestEngines"])["tree"]}
    chromium = {e["path"]: e["sha"] for e in api("/git/trees/" + engines["Chromium"])["tree"]}
    for path in ("Overlay", "Patches", "source.lock.json", "host-inputs.json"):
        expected = subprocess.check_output(["git", "rev-parse", "HEAD:CrestEngines/Chromium/" + path], text=True).strip()
        if expected != chromium[path]:
            raise SystemExit("The compiled Chromium inputs differ at " + path)

until = time.monotonic() + int(sys.argv[1]) * 60
previous = {}
while time.monotonic() < until:
    latest = []
    for branch, workflow in workflows.items():
        found = api("/actions/runs?branch=" + quote(branch, safe="") + "&event=push&per_page=5")
        runs = [] if not found else [
            run for run in found["workflow_runs"]
            if run["path"] == workflow and run["head_branch"] == branch
        ]
        if not runs:
            continue
        latest.append(runs[0])
        for selected in [runs[0], *[run for run in runs[1:] if run["conclusion"] == "success"]]:
            run_id = selected["id"]
            native = "/actions/runs/" + str(run_id)
            jobs = api(native + "/jobs")
            if not jobs:
                continue
            summary = [(job["name"], job["status"], job["conclusion"]) for job in jobs["jobs"]]
            if summary != previous.get(run_id):
                print(run_id, summary, flush=True)
                previous[run_id] = summary
            if not any(compiled(job) for job in jobs["jobs"]):
                continue
            assets = api(native + "/artifacts")
            if not assets or not any(
                a["name"] == "crest-pip-engine-arm64" and not a["expired"]
                for a in assets["artifacts"]
            ):
                continue
            try:
                matching_sources(selected["head_sha"])
            except (KeyError, TypeError, subprocess.SubprocessError):
                continue
            print("Verified Chromium engine run", run_id, flush=True)
            record(run_id)
            raise SystemExit(0)
    if len(latest) == len(workflows) and all(run["status"] == "completed" for run in latest):
        newest = max(datetime.fromisoformat(run["updated_at"].replace("Z", "+00:00")) for run in latest)
        if (datetime.now(timezone.utc) - newest).total_seconds() > 20 * 60:
            raise SystemExit("Both native Chromium build workflows finished without a verified artifact.")
    time.sleep(50)
record()
if "--final" in sys.argv:
    raise SystemExit("The full native engine has not finished within the hosted waits.")
