"""Measure whether ccache can retain native objects that import Clang modules."""
from pathlib import Path
import re
import os
import subprocess
import sys

out = Path(sys.argv[1])
ninja = ["ninja", "-C", str(out)]
raw = subprocess.check_output([*ninja, "-t", "targets", "all"])
files = [os.fsdecode(row.split(b": ", 1)[0]) for row in raw.splitlines()]
samples = []
for directory, filename in [("obj/base/", "at_exit.o"), ("obj/media/", "video_frame.o")]:
    match = next((f for f in files if f.startswith(directory) and f.endswith("/" + filename)), None)
    if match:
        samples.append(match)
if not samples:
    raise SystemExit("No native compiler samples in this generated Chromium build.")

for path in samples:
    commands = subprocess.check_output([*ninja, "-t", "commands", path])
    line = next((row for row in reversed(commands.splitlines()) if b" -c " in row and os.fsencode(path) in row), b"")
    print(path, "Clang modules:", b"-fmodules" in line, "dependency flags:", b" -MMD " in line or b" -MD " in line, flush=True)

cache = Path("/Users/runner/crest-pip-cache-probe")
settings = (
    ("baseline", {}, 1),
    ("modules", {"CCACHE_DEPEND": "true", "CCACHE_SLOPPINESS": "modules"}, 2),
)
for label, settings_env, repeats in settings:
    env = dict(os.environ, CCACHE_DIR=str(cache / label), **settings_env)
    print("Native compiler cache trial", label, flush=True)
    for _ in range(repeats):
        for target in samples:
            (out / target).unlink(missing_ok=True)
        result = subprocess.run([*ninja, "-j4", *samples], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        tail = result.stdout.decode(errors="replace").splitlines()
        print("\n".join(tail[-22:]), flush=True)
        result.check_returncode()
        stats = subprocess.check_output(["ccache", "--show-stats", "-v"], env=env, text=True)
        print("\n".join(row for row in stats.splitlines() if re.search("Cacheable|Uncacheable|[Hh]its|[Mm]isses|[Mm]odule|[Pp]reprocess|Unsupported|[Dd]irect", row)), flush=True)
