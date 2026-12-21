#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -parse-as-library Sources/WallpaperApp/ProxyAPI.swift scripts/ProxyAPIChecks.swift -o .build/proxy-api-checks
python3 - <<'PY'
import http.server, json, os, pathlib, secrets, socket, struct, subprocess, tempfile, threading, time, urllib.parse

secret = secrets.token_hex(20)
def check(kind, port, *extra):
    subprocess.run(['.build/proxy-api-checks', kind, str(port), *extra], input=secret+'\n',
                   text=True, timeout=20, check=True)

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass

    def do_DELETE(self):
        assert self.headers.get('Authorization') == 'Bearer '+secret
        assert self.path in ('/connections/first', '/connections/second')
        self.server.closed.append(self.path)
        self.send_response(204)
        self.end_headers()

    def do_POST(self):
        assert self.headers.get('Authorization') == 'Bearer '+secret and self.path == '/cache/dns/flush'
        self.send_response(204)
        self.end_headers()

    def do_GET(self):
        assert self.headers.get('Authorization') == 'Bearer '+secret
        if self.path == '/dns/query?name=test.invalid&type=A':
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b'{"Status":0,"Answer":[{"data":"127.0.0.1"}]}')
            return
        if self.path == '/version':
            self.server.versions += 1
            self.send_response([302, 200, 500][self.server.versions-1])
            self.send_header('Location', '/forbidden')
            self.end_headers()
            self.wfile.write(b'PRIVATE')
            return
        path = urllib.parse.urlsplit(self.path)
        parts = path.path.split('/')
        if len(parts) != 4 or parts[1] != 'proxies' or parts[3] != 'delay':
            self.server.unexpected = True
            self.send_error(400)
            return
        assert urllib.parse.parse_qs(path.query) == {'timeout':['5000'], 'url':['https://www.gstatic.com/generate_204']}
        name = urllib.parse.unquote(parts[2])
        with self.server.lock:
            self.server.names.append(name)
            self.server.pending += 1
            self.server.peak = max(self.server.peak, self.server.pending)
        time.sleep(0.05)
        with self.server.lock: self.server.pending -= 1
        self.send_response(504 if name == 'timeout' else 200)
        self.end_headers()
        self.wfile.write(json.dumps({'delay':42}).encode())

with http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
    server.lock = threading.Lock()
    server.versions = server.pending = server.peak = 0
    server.names = []
    server.closed = []
    server.unexpected = False
    threading.Thread(target=server.serve_forever, daemon=True).start()
    check('mock', server.server_port)
    server.shutdown()
    assert not server.unexpected and server.versions == 3 and 1 <= server.peak <= 4
    assert sorted(server.names) == sorted([f'节点/ #?+%{i}' for i in range(10)] + ['timeout'])
    assert sorted(server.closed) == ['/connections/first', '/connections/second']

# The integration case opens only an ephemeral loopback listener and connects
# through a throwaway mixed proxy. No real subscription or network changes.
binary = os.environ.get('MIHOMO_BINARY', '.build/mihomo/mihomo')
if not os.path.isfile(binary):
    print('SKIP: set MIHOMO_BINARY for the isolated core integration check')
    raise SystemExit

class Probe(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_HEAD(self):
        assert self.path == '/generate_204?x=1&y=two'
        time.sleep(0.02)
        self.send_response(204)
        self.end_headers()
    do_GET = do_HEAD

with tempfile.TemporaryDirectory() as directory, socket.socket() as echo, socket.socket(type=socket.SOCK_DGRAM) as dns, \
        http.server.ThreadingHTTPServer(('127.0.0.1', 0), Probe) as probe:
    threading.Thread(target=probe.serve_forever, daemon=True).start()
    dns.bind(('127.0.0.1', 0))
    def resolve():
        packet, sender = dns.recvfrom(4096)
        end = packet.index(b'\0', 12) + 5
        assert packet[12:end] == b'\x05probe\x07invalid\x00\x00\x01\x00\x01'
        answer = packet[:2] + struct.pack('!HHHHH', 0x8180, 1, 1, 0, 0) + packet[12:end]
        answer += b'\xc0\x0c' + struct.pack('!HHIH', 1, 1, 60, 4) + socket.inet_aton('127.0.0.1')
        dns.sendto(answer, sender)
    threading.Thread(target=resolve, daemon=True).start()
    echo.bind(('127.0.0.1', 0))
    echo.listen()
    echo.settimeout(3)
    target = echo.getsockname()[1]
    with socket.socket() as a, socket.socket() as b:
        a.bind(('127.0.0.1', 0))
        b.bind(('127.0.0.1', 0))
        controller, mixed = a.getsockname()[1], b.getsockname()[1]
    base = f"""external-controller: 127.0.0.1:{controller}
secret: '{secret}'
mixed-port: {mixed}
allow-lan: false
find-process-mode: always
dns:
  enable: true
  nameserver: ['udp://127.0.0.1:{dns.getsockname()[1]}']
  default-nameserver: ['127.0.0.1']
  fallback-filter: {{geoip: false}}
log-level: silent
proxy-groups:
  - name: '选择 /?+⚡️'
    type: select
    proxies: [DIRECT, REJECT]
"""
    first = pathlib.Path(directory) / 'first.yaml'
    second = pathlib.Path(directory) / 'second.yaml'
    first.write_text(base + 'mode: rule\nrules:\n  - DOMAIN-SUFFIX,test.invalid,REJECT\n  - MATCH,DIRECT\n')
    second.write_text(base + 'mode: direct\nrules:\n  - MATCH,REJECT\n')
    core = subprocess.Popen([binary, '-d', directory, '-f', str(first)], stdout=subprocess.DEVNULL)
    try:
        for _ in range(60):
            assert core.poll() is None
            try:
                client = socket.create_connection(('127.0.0.1', mixed), timeout=3)
                break
            except ConnectionRefusedError: time.sleep(0.05)
        else: raise RuntimeError('isolated core did not start')
        with client:
            client.sendall(f'CONNECT 127.0.0.1:{target} HTTP/1.1\r\nHost: 127.0.0.1:{target}\r\n\r\n'.encode())
            assert client.recv(1024).startswith(b'HTTP/1.1 200')
            client.sendall(b'test')
            with echo.accept()[0] as peer:
                peer.settimeout(3)
                assert peer.recv(4, socket.MSG_WAITALL) == b'test'
                check('real', controller, str(second), f'http://127.0.0.1:{probe.server_port}/generate_204?x=1&y=two')
    finally:
        core.terminate()
        core.wait(timeout=5)
        probe.shutdown()
PY
