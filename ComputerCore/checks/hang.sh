#!/bin/bash
# One program maps memory and takes signals while others read about it in /proc. ./hang.sh <host> <private disk clone>
set -euo pipefail
perl -e 'alarm 60; exec @ARGV' "$1" run "$2" "$(cat <<'GUEST'
cat > /tmp/m.py <<"E"
import mmap,signal,threading,os,time,sys
signal.signal(signal.SIGALRM,lambda *a:None); signal.setitimer(signal.ITIMER_REAL,0.0005,0.0005)
end=time.time()+12; n=[0]*3
def go(k):
    while time.time()<end:
        m=mmap.mmap(-1,65536); m[0]=1; m.close(); n[k]+=1
t=[threading.Thread(target=go,args=(k,)) for k in range(1,3)]
for x in t: x.start()
go(0)
for x in t: x.join()
print("maps",sum(n),flush=True)
E
cat > /tmp/r.py <<"E"
import sys,time
p=sys.argv[1]; end=time.time()+11; n=0
while time.time()<end:
    for f in ("cmdline","stat","statm","maps"):
        try: open("/proc/%s/%s"%(p,f),"rb").read()
        except OSError: pass
    n+=1
print("reads",n,flush=True)
E
python3 /tmp/m.py & M=$!; sleep 0.5; python3 /tmp/r.py $M & python3 /tmp/r.py $M & wait; echo done
GUEST
)"
