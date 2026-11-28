"""Check motion in the center of only the test browser's synthetic video panel."""
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import time

def central_pixels(png):
    with png.open("rb") as stream:
        header = stream.read(24)
    if header[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    size = struct.unpack(">II", header[16:24])
    # Omit the border, timestamp, and browser controls.
    crop = "crop=iw*0.84:ih*0.4:iw*0.08:ih*0.33,scale=96:24:flags=bilinear"
    pixels = subprocess.check_output(["ffmpeg", "-nostdin", "-loglevel", "error", "-i", png, "-vf", crop,
                                      "-frames:v", "1", "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1"], timeout=5)
    rgb = list(zip(pixels[::3], pixels[1::3], pixels[2::3]))
    assert len(rgb) == 96 * 24
    color = sum(max(p) >= 75 and max(p)-min(p) >= 42 for p in rgb) / len(rgb)
    return size, rgb, color

def difference(lhs, rhs):
    return sum(max(abs(x-y) for x, y in zip(a, b)) >= 15 for a, b in zip(lhs, rhs)) / len(lhs)

if sys.argv[1] == "--compare":
    _, a, ac = central_pixels(Path(sys.argv[2]))
    _, b, bc = central_pixels(Path(sys.argv[3]))
    print(ac, bc, difference(a, b))
    raise SystemExit(0)

pid = int(sys.argv[1])
folder = Path(sys.argv[2])
window_tool = Path(sys.argv[3])
folder.mkdir(exist_ok=True)
previous = {}
rows = {}
current_png = folder / "sample.png"
until = time.monotonic() + 280
while time.monotonic() < until:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        break
    ids = subprocess.run([window_tool, str(pid)], capture_output=True, text=True, timeout=4)
    for window in ids.stdout.split():
        if not window.isdigit():
            continue
        shot = subprocess.run(["/usr/sbin/screencapture", "-x", "-o", "-l"+window, current_png],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)
        if shot.returncode or not current_png.is_file():
            continue
        size, pixels, color = central_pixels(current_png)
        row = rows.setdefault(window, {"samples": 0, "color": 0, "change": 0})
        row["samples"] += 1
        row["color"] = max(row["color"], color)
        if color > 0.25 and window in previous and previous[window][0] == size:
            delta = difference(previous[window][1], pixels)
            row["change"] = max(row["change"], delta)
            if delta >= .004:
                shutil.copyfile(previous[window][2], folder / "frame-a.png")
                shutil.copyfile(current_png, folder / "frame-b.png")
                (folder/"pixels.json").write_text(json.dumps(rows, indent=2))
                print("The native video surface displayed distinct colored frames on the destination Space.", flush=True)
                raise SystemExit(0)
        if color > .25:
            prior_file = folder / ("previous-"+window+".png")
            shutil.copyfile(current_png, prior_file)
            previous[window] = (size, pixels, prior_file)
    time.sleep(.24)
(folder/"pixels.json").write_text(json.dumps(rows, indent=2))
if any(r["samples"] >= 3 for r in rows.values()):
    raise SystemExit("The captured panel did not show the synthetic video moving.")
print("The cloud screen recorder did not return two comparable player frames.")
