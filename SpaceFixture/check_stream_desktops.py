"""Leave an already-open desktop and a full-screen source with real H.264/AAC MediaSource playback."""
from pathlib import Path
import json
import os
import subprocess
import sys
import time

root = Path(sys.argv[1]).resolve()
stream = root / "streaming"
stream.mkdir()
for name in ("Other.app", "Fullscreen.app"):
    (stream / name).symlink_to(root / name, target_is_directory=True)
subprocess.run(["bash", "SpaceFixture/make-mse-tracks.sh", stream], check=True)
(stream / "server.mjs").write_bytes(Path("SpaceFixture/MSEPlayer.mjs").read_bytes())
env = dict(os.environ, CREST_ISOLATED_SESSION="1", CREST_USE_IN_MEMORY_CREDENTIALS="1",
           CREST_ISOLATED_PERSISTENCE_ID="pip-aac-media-source", CREST_PIP_ACCEPTANCE_DIR=str(stream),
           CREST_PIP_EXISTING_SPACE_ONLY="1")
server = subprocess.Popen(["node", stream / "server.mjs"], env=env)
try:
    for _ in range(100):
        if (stream / "port").is_file():
            break
        time.sleep(0.1)
    with (stream / "browser.log").open("w") as log:
        result = subprocess.run([root / "Crest PiP Browser.app/Contents/MacOS/Chromium", "--crest-control-plane",
                                 "--user-data-dir=" + str(stream / "profile"), "--use-mock-keychain", "--no-first-run"],
                                stdout=log, stderr=subprocess.STDOUT, env=env, timeout=300)
finally:
    server.terminate()
    server.wait(timeout=8)
trace = (stream / "trace.txt").read_text()
print(trace)
events = [json.loads(row) for row in (stream / "events.jsonl").read_text().splitlines()]
assert any(e["event"] == "media-source-ready" and "2 tracks; muted=true" in e["detail"] for e in events)
assert result.returncode == 0 and all(s in trace for s in ("swipe kept the video moving",
                                                          "fullscreen-source kept the video moving", "DONE failures=0"))
print("The original Chromium MediaSource video and its two H.264/AAC buffers kept playing across both desktop departures.")
