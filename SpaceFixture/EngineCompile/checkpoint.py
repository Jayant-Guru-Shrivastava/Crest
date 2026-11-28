"""Fill omissions in the three shards, then either link Chrome or retain the new objects."""
from pathlib import Path
import os
import re
import shutil
import signal
import subprocess
import threading
import time

native=Path("/Users/runner/crest-pip-native/src")
out=native/"out/CrestBaseline"
cache=Path(os.environ["CCACHE_DIR"])
cache.mkdir(exist_ok=True)
for slot in range(3):
    src=Path("/Users/runner/crest-pip-shards")/str(slot)
    if src.is_dir():
        subprocess.run(["rsync","-a","--exclude","stats","--exclude","ccache.conf",str(src)+"/",str(cache)+"/"],check=True)
def entries():
    # ccache 4.x shards the digest by its first two hex digits. Current
    # versions keep bare digest names, while older caches append M or R.
    digest = re.compile(r"[0-9a-f]{38}(?:[MR])?\Z")
    return {
        p.relative_to(cache): p.stat().st_size
        for p in cache.glob("[0-9a-f]/[0-9a-f]/*")
        if digest.fullmatch(p.name) and p.is_file()
    }

initial=entries()
if not initial:
    raise SystemExit("No compiler result files were found in the restored caches.")
print("Restored compiler entries:",len(initial),flush=True)
proc=subprocess.Popen(["ninja","-C",out,"-j4","chrome"],start_new_session=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,errors="replace")
checkpoint=[]
def limit():
    deadline=time.monotonic()+272*60
    while proc.poll() is None:
        if time.monotonic()>=deadline or shutil.disk_usage(out).free<14*2**30:
            checkpoint.append(True)
            print("Saving the new objects while the VM still has time and space.",flush=True)
            os.killpg(proc.pid,signal.SIGINT)
            return
        time.sleep(8)
threading.Thread(target=limit,daemon=True).start()
for line in proc.stdout:
    mark=re.match(r'^\[(\d+)/\d+\]',line)
    if not mark or int(mark[1])%300==0:print(line.rstrip(),flush=True)
code=proc.wait()
if code and not checkpoint:raise SystemExit(code)
built=code==0
with open(os.environ['GITHUB_OUTPUT'],'a') as f:print('built='+str(built).lower(),file=f)
if not built:
    delta=Path('/Users/runner/crest-pip-linkdelta')
    delta.mkdir(exist_ok=True)
    new=[(p,size) for p,size in entries().items() if initial.get(p)!=size]
    new.sort(key=lambda item:-(cache/item[0]).stat().st_mtime)
    if not new:
        raise SystemExit("The checkpoint saved no new compiler objects.")
    used=0
    for p,size in new:
        if used+size>2_250_000_000:continue
        target=delta/p;target.parent.mkdir(parents=True,exist_ok=True)
        os.link(cache/p,target)
        used+=size
    print("New objects and manifests retained in bytes:",used,"candidate entries:",len(new),flush=True)
