#!/bin/bash
set -euo pipefail
if [[ "${GITHUB_ACTIONS:-}" != true || "${CREST_PIP_RUNNER_KIND:-}" != github-hosted || "$(uname -s)" != Darwin || "$(id -un)" != runner ]]; then
  echo 'This build recipe runs on a disposable GitHub-hosted Mac.' >&2
  exit 2
fi
root=/Users/runner/crest-pip-native
mkdir -p "$root"
# Keep the selected Xcode and reclaim only redundant Xcodes from the hosted
# image if a previously attempted engine build ran out of room.
python3 - <<'PY'
from pathlib import Path
import os,re,shutil,subprocess
root=Path('/Users/runner/crest-pip-native')
chosen=Path(subprocess.check_output(['xcode-select','-p'],text=True).strip()).resolve().parents[1]
assert chosen.suffix=='.app' and chosen.parent==Path('/Applications')
for candidate in sorted(Path('/Applications').glob('Xcode_*.app')):
    if shutil.disk_usage(root).free>135*2**30:break
    if candidate.is_symlink() or candidate.resolve()==chosen or not re.fullmatch(r'Xcode_[0-9.]+\.app',candidate.name):continue
    subprocess.run(['sudo','/bin/rm','-rf','--',str(candidate)],check=True)
available=shutil.disk_usage(root).free/2**30
assert available>=50
print(f'Disposable Mac free disk {available:.1f} GiB, selected toolchain {chosen}')
PY
command -v ninja >/dev/null || brew install ninja
command -v ccache >/dev/null || brew install ccache
command -v go >/dev/null || brew install go
xcrun --find metal
python3 -u Scripts/control-plane/prepare-chromium.py --source "$root/src" --downloads "$root/downloads"
python3 Scripts/control-plane/apply-chromium-host.py --source "$root/src" --apply
python3 Scripts/control-plane/configure-chromium.py --source "$root/src" --configuration development --cpu arm64
python3 - "$root/src/out/CrestBaseline/args.gn" <<'PY'
from pathlib import Path
import re,sys
p=Path(sys.argv[1]); raw,n=re.subn(r'(?m)^symbol_level\s*=\s*1\s*$', 'symbol_level = 0',p.read_text())
assert n==1
p.write_text(raw.rstrip()+'\ncc_wrapper = "ccache"\n')
PY
(cd "$root/src" && out/CrestBaseline/gn gen out/CrestBaseline --fail-on-unused-args)

if [[ -n "${CCACHE_EXTRAFILES:-}" ]]; then
  # Clang's -MMD omits system headers. Key the experimental cache to the
  # exact SDK and frozen sources that every participating runner uses.
  {
    xcodebuild -version
    xcrun --sdk macosx --show-sdk-build-version
    sw_vers -buildVersion
    shasum -a 256 "$root/src/out/CrestBaseline/args.gn"
    git rev-parse HEAD:CrestEngines/Chromium/source.lock.json
    git rev-parse HEAD:CrestEngines/Chromium/host-inputs.json
  } > "$CCACHE_EXTRAFILES"
fi
