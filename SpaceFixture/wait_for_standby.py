"""Locate the verified Mac Chromium artifact, preserving its actual build ID across runner time limits."""
from datetime import datetime, timezone
import json
import os
import subprocess
import sys
import time

repo = os.environ["GITHUB_REPOSITORY"]
gh = os.environ.get("PIP_GH_BIN", "gh")
branch = "test/pip-resumable-native"
workflow = ".github/workflows/pip-resumable-native.yml"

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
previous = None
while time.monotonic() < until:
    found = api("/actions/runs?branch=test%2Fpip-resumable-native&event=push&per_page=5")
    runs = [] if not found else [r for r in found["workflow_runs"] if r["path"] == workflow and r["head_branch"] == branch]
    if runs:
        selected = runs[0]
        native = "/actions/runs/" + str(selected["id"])
        jobs = api(native + "/jobs")
        assets = api(native + "/artifacts")
        if jobs and assets:
            summary = (selected["id"], [(j["name"], j["status"], j["conclusion"]) for j in jobs["jobs"]])
            if summary != previous:
                print(summary, flush=True)
                previous = summary
            if any(compiled(j) for j in jobs["jobs"]) and any(
                a["name"] == "crest-pip-engine-arm64" and not a["expired"] for a in assets["artifacts"]
            ):
                try:
                    matching_sources(selected["head_sha"])
                except (KeyError,TypeError,subprocess.SubprocessError):
                    time.sleep(30);continue
                print("Verified Chromium engine run", selected["id"], flush=True)
                record(selected["id"])
                raise SystemExit(0)
            if selected["status"] == "completed":
                updated = datetime.fromisoformat(selected["updated_at"].replace("Z","+00:00"))
                if (datetime.now(timezone.utc) - updated).total_seconds() > 20 * 60:
                    raise SystemExit("The most recent native build finished without a verified engine artifact.")
    time.sleep(50)
record()
if "--final" in sys.argv:
    raise SystemExit("The full native engine has not finished within the hosted waits.")
