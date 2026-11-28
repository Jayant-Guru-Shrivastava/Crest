#!/bin/bash
set -euo pipefail
src=/Users/runner/crest-pip-native/src
python3 - "$src" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0,'Scripts/control-plane')
import chromium_fork
app=Path(sys.argv[1])/'out/CrestBaseline/Chromium.app'
chromium_fork.require_crest_launch(app)
with chromium_fork.launch_directory('crest-resume-render-') as d:
    chromium_fork.check_renders_page(app/'Contents/MacOS/Chromium',d,timeout=120)
PY
ditto -c -k --keepParent "$src/out/CrestBaseline/Chromium.app" "$RUNNER_TEMP/crest-pip-arm64.zip"
shasum -a 256 "$RUNNER_TEMP/crest-pip-arm64.zip"
