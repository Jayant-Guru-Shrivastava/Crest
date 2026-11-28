"""Wait a bounded portion of a long native build for its verified Mac engine."""
import json
import os
import subprocess
import sys
import time

def api(path):
    r = subprocess.run(["gh","api","repos/"+os.environ["GITHUB_REPOSITORY"]+path],capture_output=True,text=True,timeout=40)
    return json.loads(r.stdout) if r.returncode == 0 else None

def mark(value):
    with open(os.environ["GITHUB_OUTPUT"],"a") as output:
        print("ready="+str(value).lower(),file=output)

run = "/actions/runs/46125182837"
until = time.monotonic()+int(sys.argv[1])*60
last = None
while time.monotonic() < until:
    state = api(run)
    jobs = api(run+"/jobs")
    assets = api(run+"/artifacts")
    if state and jobs and assets:
        complete = any(j["conclusion"]=="success" and (j["name"]=="assemble" or
                       (j["name"]=="checkpoint" and any(step["name"]=="Package the completed native engine" and step["conclusion"]=="success" for step in j["steps"]))) for j in jobs["jobs"])
        published = any(a["name"]=="crest-pip-engine-arm64" and not a["expired"] for a in assets["artifacts"])
        summary = [(j["name"],j["status"],j["conclusion"]) for j in jobs["jobs"]]
        if summary != last:
            print(summary,flush=True);last=summary
        if complete and published:
            print("Verified native assemble job and its Apple-silicon engine artifact are available.")
            mark(True);raise SystemExit(0)
        if state["status"]=="completed":
            raise SystemExit("The contingency build finished without its verified native engine.")
    time.sleep(55)
mark(False)
if "--final" in sys.argv:
    raise SystemExit("The native assembly has not completed within both hosted wait jobs.")
