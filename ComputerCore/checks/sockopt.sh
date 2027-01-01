#!/bin/bash
# sockopt.sh <host> <private disk clone>
# The options npm, curl and Go set on every connection, and a length that must not reach our stack.
set -euo pipefail
out=$(perl -e 'alarm 60; exec @ARGV' "$1" run "$2" 'cat > /tmp/o.py <<"E"
import socket,ctypes
s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_KEEPALIVE,1)
for name,value in (("TCP_KEEPIDLE",37),("TCP_KEEPINTVL",11),("TCP_KEEPCNT",5),("TCP_NODELAY",1)):
    n=getattr(socket,name); s.setsockopt(socket.IPPROTO_TCP,n,value); got=s.getsockopt(socket.IPPROTO_TCP,n)
    print(name,got,"right" if (bool(got) if value==1 else got==value) else "WRONG")
s.setsockopt(socket.IPPROTO_TCP,socket.TCP_QUICKACK,1)
c=ctypes.CDLL(None,use_errno=True); b=ctypes.create_string_buffer(64<<20)
print("huge",c.setsockopt(s.fileno(),1,9,b,64<<20),ctypes.get_errno())
n=ctypes.c_uint(64<<20); print("huge",c.getsockopt(s.fileno(),1,9,b,ctypes.byref(n)),n.value)
print("through")
E
python3 /tmp/o.py; rm /tmp/o.py' 2>&1) || true
echo "$out"
[[ $out == *through* && $out != *WRONG* ]] && echo PASS || { echo FAIL; exit 1; }
