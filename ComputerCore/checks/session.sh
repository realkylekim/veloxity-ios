#!/bin/bash
# session.sh <host> <private disk clone>
# The leader of a session with a terminal ends before the last program in it. The engine used to follow a null pointer then.
set -euo pipefail
host=$1; disk=$2
out=$(perl -e 'alarm 60; exec @ARGV' "$host" run "$disk" 'cat > /tmp/s.py <<"E"
import os,pty,time
for turn in range(20):
    pid,fd = pty.fork()
    if pid == 0:
        # The leader leaves a child in a group of its own behind, which does not mind that the terminal hangs up.
        if os.fork() == 0:
            import signal; signal.signal(signal.SIGHUP,signal.SIG_IGN); os.setpgid(0,0); time.sleep(0.15); os._exit(0)
        time.sleep(0.05); os._exit(0)
    os.waitpid(pid,0); time.sleep(0.2); os.close(fd)
print("survived",turn + 1)
E
python3 /tmp/s.py; rm /tmp/s.py' 2>&1) || true
echo "$out" | tail -3
[[ $out == *"survived 20"* ]] && echo PASS || { echo FAIL; exit 1; }
