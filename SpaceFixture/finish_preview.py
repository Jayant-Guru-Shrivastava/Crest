"""Assemble the tested, isolated Apple-silicon preview and its first-run clip."""
from base64 import b64encode
from pathlib import Path
import json, os, plistlib, subprocess, sys
root=Path(sys.argv[1]).resolve()
inner=root/'production/Crest PiP Browser.app'
out=root/'Crest PiP Experiment.app'
mac=out/'Contents/MacOS'; res=out/'Contents/Resources'
mac.mkdir(parents=True);res.mkdir()
def run(*args):subprocess.run([str(a) for a in args],check=True)
run('cp','-cR',inner,res/inner.name)
run('cp',inner/'Contents/Resources/Crest.icns',res/'Crest.icns')
run('xcrun','swiftc','-swift-version','6','-warnings-as-errors','-parse-as-library','SpaceFixture/Launcher.swift','-o',mac/'LaunchCrestPiP')
info={'CFBundleIdentifier':'local.crest.pip-experiment.launcher','CFBundleName':'Crest PiP Experiment','CFBundleDisplayName':'Crest PiP Experiment','CFBundleExecutable':'LaunchCrestPiP','CFBundlePackageType':'APPL','CFBundleShortVersionString':'1.0','CFBundleVersion':'1','CFBundleIconFile':'Crest','LSUIElement':True,'LSMinimumSystemVersion':'15.0'}
(out/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
url=b64encode((root/'clip.mp4').read_bytes()).decode()
(res/'Picture in Picture test.html').write_text('''<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Picture in Picture test</title><style>:root{font:16px/1.45 system-ui,sans-serif;color-scheme:light dark}body{margin:0;min-height:100vh;display:grid;place-items:center}main{width:min(90vw,700px);padding:32px 0}h1{margin:0 0 8px;font-size:clamp(22px,3.5vw,32px)}p{margin:0 0 20px}video{width:100%;aspect-ratio:16/9;border-radius:14px;background:#161616}</style><main><h1>Picture in Picture test</h1><p>Swipe to another macOS desktop or switch tabs while the muted clip plays. Pinch over the floating player to resize it.</p><video autoplay muted loop playsinline controls src="data:video/mp4;base64,'''+url+'"></video></main></html>\n')
run('codesign','--force','--sign','-',out)
run('codesign','--verify','--deep','--strict',out)
z=root/'Crest-PiP-Experiment-Apple-Silicon.zip'
run('ditto','-c','-k','--keepParent',out,z)
run('shasum','-a','256',z)
artifacts=json.loads(subprocess.check_output(['gh','api','repos/'+os.environ['GITHUB_REPOSITORY']+'/actions/artifacts?per_page=100'],text=True))
used=sum(x['size_in_bytes'] for x in artifacts['artifacts'] if not x['expired'])
# A qualified public preview is the user-facing deliverable. Reuse an
# existing full ZIP when the primary acceptance run already published one.
primary=os.environ.get('PRIMARY_ACCEPTANCE_RUN','')
existing=[]
if primary:
    existing=json.loads(subprocess.check_output(['gh','api','repos/'+os.environ['GITHUB_REPOSITORY']+'/actions/runs/'+primary+'/artifacts'],text=True))['artifacts']
already=any(a['name']=='verified-crest-pip-apple-silicon' and not a['expired'] for a in existing)
visibility=subprocess.check_output(['gh','repo','view',os.environ['GITHUB_REPOSITORY'],'--json','visibility','--jq','.visibility'],text=True).strip()
upload=not already and (used+z.stat().st_size<475_000_000 or (visibility=='PUBLIC' and z.stat().st_size<475_000_000))
if already:print('The existing complete preview can be downloaded from run',primary)
with open(os.environ['GITHUB_OUTPUT'],'a') as f:f.write('upload_zip='+str(upload).lower()+'\n')
print('Verified standalone app bytes:',z.stat().st_size,'existing fork artifact bytes:',used,'upload complete ZIP:',upload)
