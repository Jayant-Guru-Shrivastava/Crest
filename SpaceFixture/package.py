from pathlib import Path
import plistlib,shutil,subprocess,sys,importlib.util
work=Path(sys.argv[1]).resolve()
repo=Path.cwd()
cp=subprocess.run
def run(*args): cp([str(a) for a in args],check=True)
sys.path.insert(0,str(repo/'Scripts/control-plane'))
spec=importlib.util.spec_from_file_location('packager',repo/'Scripts/control-plane/package-chromium-host.py')
packager=importlib.util.module_from_spec(spec);spec.loader.exec_module(packager)
products=work/'pip-products'
src=work/'engine/Chromium.app'
app=work/'Crest PiP Browser.app'
if app.exists(): raise SystemExit('Test bundle already exists')
run('cp','-cR',src,app)
contents=app/'Contents'; fws=contents/'Frameworks'; resources=contents/'Resources'
identity='local.crest.pip-experiment.browser' if work.name=='production' else 'local.crest.pip-experiment.validation'
name='Crest PiP Experiment'
for item in ('CrestChromiumUI.framework','Sparkle.framework'):
    run('ditto',products/item,fws/item)
shutil.copy2(products/'CrestCore.Native.dylib',fws/'CrestCore.Native.dylib')
for item in (products/'CrestChromiumUI.framework/Resources').iterdir():
    if item.name!='Info.plist':run('ditto',item,resources/item.name)
(contents/'PlugIns').mkdir(exist_ok=True)
(contents/'Helpers').mkdir(exist_ok=True)
run('ditto',products/'CrestDockTilePlugin.docktileplugin',contents/'PlugIns/CrestDockTilePlugin.docktileplugin')
shutil.copy2(products/'crest-browser',contents/'Helpers/crest-browser')
(resources/'Crest-Isolated-Experiment').write_text('Explicit experimental profile required.\n')
(resources/'Crest-App-Owned-Host').write_text('Crest starts engines on demand.\n')
assert not (resources/'Crest-Native-Host').exists()
assert not (products/'CrestChromiumUI.framework/Resources/Crest-Native-Host').exists()
original=plistlib.loads((contents/'Info.plist').read_bytes())
old=original['CFBundleIdentifier']
ui_info=plistlib.loads((products/'CrestChromiumUI.framework/Resources/Info.plist').read_bytes())
original['CrestChromiumEngineVersion']=original['CFBundleShortVersionString']
original['CFBundleShortVersionString']=ui_info['CFBundleShortVersionString']
original['CFBundleVersion']=ui_info['CFBundleVersion']
original.update(CFBundleIdentifier=identity,CFBundleName=name,CFBundleDisplayName=name,CFBundleIconFile='Crest',CFBundleIconName='Crest',CrestAppIconPreferenceDomain=identity,NSDockTilePlugIn='CrestDockTilePlugin.docktileplugin')
for key in ('CFBundleURLTypes','CFBundleDocumentTypes','NSAppleScriptEnabled','OSAScriptingDefinition','SUFeedURL','CrestCloudKitContainerIdentifier'):
    original.pop(key,None)
(contents/'Info.plist').write_bytes(plistlib.dumps(original))
packager.require_known_engine_helpers(fws)
packager.remove_engine_alerts_helper(fws)
packager.identify_engine_helpers(fws,old,identity)
packager.name_engine_helpers(fws,name)
packager.name_product_in_localized_info(resources,name)
for item in (fws/'CrestCore.Native.dylib',fws/'CrestChromiumUI.framework',contents/'PlugIns/CrestDockTilePlugin.docktileplugin',contents/'Helpers/crest-browser'):
    run('codesign','--force','--sign','-',item)
engine=fws/'Chromium Framework.framework'
for member in engine.rglob('*'):
    if member.is_file() and not member.is_symlink() and packager.is_macho(member) and not packager.is_bundle_executable(member):
        run('codesign','--force','--sign','-',member)
for helper in packager.engine_helpers(fws):
    run('codesign','--force','--preserve-metadata=entitlements','--sign','-',helper)
run('codesign','--force','--sign','-',engine)
run('codesign','--force','--sign','-',app)
run('codesign','--verify','--deep','--strict',app)
print(app)
