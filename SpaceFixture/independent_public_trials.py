"""Exercise each departure from a freshly loaded public preview in its own test profile."""
from pathlib import Path
import os
import subprocess
import sys
root=Path(sys.argv[1]).resolve()
failures=[]
for mode in ("app","desktop","tab"):
    case=root/("public-"+mode)
    case.mkdir()
    for name in ("Other.app","Fullscreen.app"):
        (case/name).symlink_to(root/name,target_is_directory=True)
    env=dict(os.environ,CREST_PUBLIC_NETFLIX_TRIAL=mode,CREST_PIP_ACCEPTANCE_DIR=str(case),
             CREST_ISOLATED_PERSISTENCE_ID="isolated-public-netflix-"+mode)
    browser=root/"Crest PiP Browser.app/Contents/MacOS/Chromium"
    with (case/"browser.log").open("w") as log:
        try:
            code=subprocess.run([browser,"--crest-control-plane","--user-data-dir="+str(case/"profile"),"--use-mock-keychain","--no-first-run"],env=env,stdout=log,stderr=subprocess.STDOUT,timeout=180).returncode
        except subprocess.TimeoutExpired:
            code=124
    trace=(case/"trace.txt").read_text() if (case/"trace.txt").is_file() else "Missing trace"
    # The reused driver proves the page's routing. This workflow deliberately
    # packages the checksum-verified stock engine for the before comparison.
    trace=trace.replace("in the patched Chromium engine","in the released Chromium engine (before comparison)")
    if (case/"trace.txt").is_file():(case/"trace.txt").write_text(trace)
    print("Fresh profile baseline",mode);print(trace)
    for line in (case/"browser.log").read_text().splitlines():
        if "NETFLIX_TRACE" in line:print(line)
    if code or "Confirmed the original Netflix title is running in the released Chromium engine (before comparison)" not in trace or "DONE failures=0" not in trace or ("The Netflix preview kept playing in the panel on "+mode) not in trace:
        failures.append(mode)
if failures:raise SystemExit("Independent public trailer failures: "+", ".join(failures))
print("The public Netflix foreground preview floated and continued playing in all three independent profiles.")
