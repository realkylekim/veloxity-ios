"""Exercise real guest programs through VXLinux and connect to them from the Mac."""
import contextlib, errno, ipaddress, socket, subprocess, sys

host, disk, lan = sys.argv[1:]
assert not ipaddress.IPv4Address(lan).is_loopback
print('Mac address', lan)
python = '/usr/bin/python3'
local = '127.0.0.1'

class Guest:
    def __init__(self, process, args):
        self.process = process
        self.program = ' '.join(args).encode()[:400].hex()
        line = self.line()
        assert line.startswith('pid '), line
        self.pid = int(line.split()[1])
        self.observer = 'first'

    def send(self, command):
        self.process.stdin.write(command.encode())
        self.process.stdin.flush()

    def line(self):
        line = self.process.stdout.readline()
        assert line, ('host stopped', self.process.poll())
        return line.decode().rstrip('\n')

    def expect(self, expected):
        line = self.line()
        assert line == expected, (line, expected)

    def opened(self):
        line = self.line()
        self.port = int(line.split()[4])
        assert 0 < self.port <= 65535 and line == self.event(1), (line, self.event(1))
        return self.port

    def event(self, state):
        return f'{self.observer} {state} guest-1 {self.pid} {self.port} {self.program}'

    def replay(self):
        self.send('r')
        self.observer = 'second'
        self.expect(self.event(1))
        self.expect('replayed')

    def finish(self, command='', status=0, close=True):
        if command: self.send(command)
        if close: self.expect(self.event(0))
        self.expect(f'exit {status}')
        assert self.process.wait(timeout=10) == 0
        assert self.process.stdout.read() == b''

@contextlib.contextmanager
def run(*args, share=False):
    with subprocess.Popen([host, disk, str(int(share)), *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as p:
        try:
            yield Guest(p, args)
        finally:
            if p.poll() is None: p.kill()

def refused(port):
    with socket.socket() as s:
        s.settimeout(5)
        result = s.connect_ex((lan, port))
        assert result == errno.ECONNREFUSED, (lan, port, result)

def answer(port, address=local):
    with socket.create_connection((address, port), 10) as s:
        assert s.recv(32) == b'dot'

with run(python, '-m', 'http.server', '0', '--bind', '0.0.0.0') as g:
    port = g.opened()
    refused(port)
    with socket.create_connection((local, port), 10) as s:
        s.sendall(b'GET / HTTP/1.0\r\n\r\n')
        assert b' 200 ' in s.makefile('rb').readline()
    g.finish('k', 9)
    print('http.server', port, 'loopback only, killed with signal 9, one open and close')

with run('/usr/bin/node', '-e', 'require("net").createServer(c=>c.end("dot")).listen(0,"::")') as g:
    port = g.opened()
    refused(port)
    answer(port)
    g.finish('k', 9)
    print('Node.js ::', port, 'IPv4 loopback only, one open and close')

with run(python, '-c', '''
import asyncio
async def main():
    done = asyncio.Event()
    def reply(reader, writer):
        writer.write(b'dot')
        writer.close()
        done.set()
    async with await asyncio.start_server(reply, '127.0.0.1', 0):
        await done.wait()
asyncio.run(main())
''') as g:
    port = g.opened()
    refused(port)
    answer(port)
    g.finish()
    print('asyncio 127.0.0.1', port, 'loopback only, one open and close')

# The child waits for the parent to close its copy. While the descriptor is in transit
# there are no file table entries for it. Both the listener and its epoll interest survive.
with run(python, '-c', '''
import array, fcntl, os, select, socket
s = socket.socket()
s.setblocking(False)
opts = [(socket.SOL_SOCKET, opt, 1) for opt in (socket.SO_REUSEADDR, socket.SO_REUSEPORT, socket.SO_KEEPALIVE)]
opts += [(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1), (socket.SOL_SOCKET, socket.SO_RCVBUF, 65536),
         (socket.SOL_SOCKET, socket.SO_SNDBUF, 65536)]
for level, option, value in opts: s.setsockopt(level, option, value)
before = [s.getsockopt(level, option) for level, option, _ in opts]
s.bind(('0.0.0.0', 0))
name = s.getsockname()
ep = select.epoll()
ep.register(s, select.EPOLLIN | select.EPOLLET)
s.listen(1)
s.listen(20)
assert s.getsockname() == name and name[1] != 0
assert fcntl.fcntl(s, fcntl.F_GETFL) & os.O_NONBLOCK
assert [s.getsockopt(level, option) for level, option, _ in opts] == before
r, w = os.pipe()
pid = os.fork()
if pid:
    s.close()
    os.write(w, b'!')
    assert os.waitpid(pid, 0)[1] == 0
else:
    os.read(r, 1)
    a, b = socket.socketpair()
    d = s.dup()
    s.close()
    a.sendmsg([b'x'], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array('i', [d.fileno()]))])
    d.close()
    data, control, flags, address = b.recvmsg(1, socket.CMSG_SPACE(4))
    server = socket.socket(fileno=array.array('i', control[0][2])[0])
    assert not ep.poll(0)
    os.write(1, b'!')
    assert ep.poll(10)
    c, _ = server.accept()
    c.sendall(b'dot')
    c.close()
    input()
    server.close()
    os._exit(0)
''') as g:
    port = g.opened()
    g.send('s')
    g.expect('changed')
    g.expect('ready')
    refused(port)
    answer(port)
    g.finish('c')
    print('fork, duplicate, descriptor passing, options, backlog and epoll', port, 'one open and close')

with run(python, '-c', '''
import socket
s = socket.socket(socket.AF_INET6)
s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
s.bind(('::', 0))
s.listen()
assert s.getsockname()[0] == '::'
s.accept()[0].sendall(b'dot')
input()
''') as g:
    port = g.opened()
    refused(port)
    answer(port, '::1')
    g.replay()
    g.send('u')
    g.expect('stopped')
    g.finish('c', close=False)
    print('IPv6 only, replay and unsubscribe', port, 'passed')

with run(python, '-c', '''
import socket
s = socket.socket()
s.listen()
assert s.getsockname()[1] > 0
s.accept()[0].sendall(b'dot')
''', share=True) as g:
    port = g.opened()
    g.send('s')
    g.expect('changed')
    answer(port, lan)
    g.finish()
    print('sharing and implicit bind', port, 'reachable on', lan)

# Two distinct local addresses can bind the same port. Redirection must fail closed
# when the loopback address is taken, and release the old address for the next try.
with socket.socket() as occupied:
    occupied.bind((local, 0))
    occupied.listen()
    port = occupied.getsockname()[1]
    with run(python, '-c', f'''
import errno, socket
for _ in range(10):
    with socket.socket() as s:
        s.bind(({lan!r}, {port}))
        try: s.listen()
        except OSError as e: assert e.errno == errno.EADDRINUSE, e
        else: raise AssertionError('unexpected listener')
''') as g:
        g.finish(close=False)
        refused(port)
        print('occupied loopback port', port, 'returned address in use without events')

with socket.socket() as listener:
    listener.bind((lan, 0))
    listener.listen()
    listener.settimeout(15)
    with run(python, '-c', f'''
import socket
u = socket.socket(socket.AF_UNIX)
u.bind('\\0doors')
u.listen()
s = socket.socket()
s.bind(('0.0.0.0', 0))
s.connect({listener.getsockname()!r})
s.sendall(b'dot')
''') as g:
        c, peer = listener.accept()
        with c: assert peer[0] == lan and c.recv(32) == b'dot'
        g.finish(close=False)
        print('outgoing wildcard client', peer, 'and silent Unix socket passed')
