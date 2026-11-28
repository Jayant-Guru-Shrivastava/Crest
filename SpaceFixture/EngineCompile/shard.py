"""Select disjoint Chromium compilation units for a bounded fallback CI run."""
import hashlib, os, re, subprocess, sys, shutil, signal, threading, time
from pathlib import Path
out=Path(sys.argv[1]); slot=int(sys.argv[2]);total=int(sys.argv[3])
if not 0<=slot<total:raise ValueError('shard outside matrix')
commands=subprocess.Popen(['ninja','-C',str(out),'-t','commands','chrome'],stdout=subprocess.PIPE,text=True)
output=re.compile(r'(?:^|\s)-o\s+(?:"([^"]+\.o)"|(obj/[^\s]+\.o))(?=\s|$)')
targets=set()
for cmd in commands.stdout:
    m=output.search(cmd)
    if not m or not re.search(r'(?:^|\s)-c(?:\s|$)',cmd):continue
    name=m.group(1) or m.group(2)
    if name.startswith('obj/'):targets.add(name)
if commands.wait():raise SystemExit("Ninja could not inspect the Chromium target")
if len(targets)<10000:
 graph=subprocess.Popen(['ninja','-C',str(out),'-t','graph','chrome'],stdout=subprocess.PIPE,text=True)
 for line in graph.stdout:
  match=re.search(r'\[label="(obj/[^"]+\.o)"',line)
  if match:targets.add(match.group(1))
 if graph.wait() or len(targets)<10000:raise SystemExit(f'Could not identify the Chromium compilation graph ({len(targets)} units)')
shard=sorted(t for t in targets if int.from_bytes(hashlib.sha256(t.encode()).digest()[:8],'big')%total==slot)
ninja=out/f'pip-shard-{slot}.ninja'
with ninja.open('w') as f:
 f.write('include build.ninja\n\nbuild pip-cache-shard: phony')
 for name in shard:f.write(' $\n  '+name.replace('$','$$').replace(' ','$ ').replace(':','$:'))
 f.write('\n')
print(f'Shard {slot+1}/{total}: {len(shard)} of {len(targets)} browser object files',flush=True)
p=subprocess.Popen(['ninja','-C',str(out),'-f',ninja.name,'-j4','pip-cache-shard'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,start_new_session=True)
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
