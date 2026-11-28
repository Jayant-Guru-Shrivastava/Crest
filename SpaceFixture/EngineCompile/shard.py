"""Select disjoint Chromium compilation units for a bounded fallback CI run."""
import os, re, subprocess, sys, shutil, signal, threading, time
from pathlib import Path
out=Path(sys.argv[1]); slot=int(sys.argv[2]);total=int(sys.argv[3])
if not 0<=slot<total:raise ValueError('shard outside matrix')
# Ninja can list every transitive file directly. Its command lines can contain
# binary generator arguments, and do not identify unique targets reliably.
raw=subprocess.check_output(['ninja','-C',str(out),'-t','inputs','-0','-E','chrome'])
targets={os.fsdecode(path) for path in raw.split(b'\0') if path.startswith(b'obj/') and path.endswith(b'.o')}
if len(targets)<10000:raise SystemExit(f'Expected Chromium object inputs, found {len(targets)}')
if total != 3:
    raise ValueError("The browser, renderer, and remaining dependencies are three build groups.")
def group(path):
    if path.startswith(("obj/chrome/", "obj/components/", "obj/extensions/")):
        return 0
    if path.startswith(("obj/third_party/blink/", "obj/content/", "obj/v8/", "obj/third_party/v8/")):
        return 1
    return 2
shard=sorted(path for path in targets if group(path)==slot)
ninja=out/f'pip-shard-{slot}.ninja'
with ninja.open('w',encoding='utf-8',errors='surrogateescape') as f:
 f.write('include build.ninja\n\nbuild pip-cache-shard: phony')
 for name in shard:f.write(' $\n  '+name.replace('$','$$').replace(' ','$ ').replace(':','$:'))
 f.write('\n')
print(f'Shard {slot+1}/{total}: {len(shard)} of {len(targets)} browser object files',flush=True)
if '--list-only' in sys.argv[4:]:raise SystemExit(0)
p=subprocess.Popen(['ninja','-C',str(out),'-f',ninja.name,'-j4','pip-cache-shard'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,errors='replace',start_new_session=True)
partial=[]
def budget():
 deadline=time.monotonic()+250*60
 while p.poll() is None:
  if time.monotonic()>deadline or shutil.disk_usage(out).free<15*2**30:
   partial.append(True)
   print('Saving the warm compiler cache before the hosted job or disk reserve is exhausted.',flush=True)
   os.killpg(p.pid,signal.SIGINT);return
  time.sleep(10)
threading.Thread(target=budget,daemon=True).start()
for line in p.stdout:
 m=re.match(r'^\[(\d+)/\d+\]',line)
 if not m or int(m.group(1))%300==0:print(line.rstrip(),flush=True)
result=p.wait();sys.exit(0 if partial else result)
