"""Run all desktop departures on a real muted video without any audio track."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import time
f=Path(sys.argv[1]);case=f/"silent"
case.mkdir()
for name in ("Other.app","Fullscreen.app"):
    (case/name).symlink_to(f/name,target_is_directory=True)
subprocess.run(["ffmpeg","-v","error","-nostdin","-i",f/"clip.mp4","-map","0:v:0","-an","-c:v","copy","-movflags","+faststart",case/"clip.mp4"],check=True)
assert not subprocess.check_output(["ffprobe","-v","error","-select_streams","a","-show_entries","stream=codec_name","-of","csv=p=0",case/"clip.mp4"]).strip()
shutil.copyfile("SpaceFixture/server.mjs",case/"server.mjs")
env=dict(os.environ,CREST_ISOLATED_SESSION="1",CREST_USE_IN_MEMORY_CREDENTIALS="1",CREST_PIP_ACCEPTANCE_DIR=str(case),CREST_ISOLATED_PERSISTENCE_ID="pip-silent-standby")
server=subprocess.Popen(["node",case/"server.mjs"],env=env)
try:
    for _ in range(100):
        if (case/"port").is_file():break
        time.sleep(.1)
    with (case/"browser.log").open("w") as out:
        result=subprocess.run([f/"Crest PiP Browser.app/Contents/MacOS/Chromium","--crest-control-plane","--no-first-run","--use-mock-keychain","--user-data-dir="+str(case/"profile")],env=env,stdout=out,stderr=subprocess.STDOUT,timeout=300)
finally:
    server.terminate();server.wait(timeout=10)
trace=(case/"trace.txt").read_text();print(trace,flush=True)
assert result.returncode==0 and all(s+" kept the video moving" in trace for s in ("tab","app","desktop","swipe","fullscreen-source")) and "DONE failures=0" in trace
print("The real no-audio-track Chromium player passed all desktop and transport checks.")
