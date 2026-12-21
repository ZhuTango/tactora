#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
stage="$(mktemp -d "$PWD/.build/proxy-diagnostics.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -parse-as-library -swift-version 6 \
    Sources/WallpaperApp/Proxy{API,Traffic,Logs,Diagnostics,TrafficPage,LogsPage,DiagnosticsPage}.swift \
    scripts/ProxyDiagnosticsChecks.swift -o "$stage/checks"
mkdir "$stage/recordings"
python3 - "$stage" <<'PY'
import http.server, json, secrets, socket, subprocess, sys, threading, urllib.parse

root = sys.argv[1]
secret = secrets.token_hex(24)
release = threading.Event()
done = threading.Event()
def connection(index):
    return dict(id=str(index), upload=10*index, download=20, rule='DomainSuffix',
                rulePayload='private.invalid' if index < 3 else 'localhost', start='2026-12-21T16:00:00.152+08:00',
                chains=['SensitiveNode' if index == 1 else 'DIRECT', 'PrivateGroup'],
                metadata=dict(process='Browser' if index < 3 else 'VPN', network='tcp',
                              processPath='/Applications/Browser.app/Contents/MacOS/Browser' if index < 3 else '/usr/bin/VPN',
                              host='private.invalid' if index < 3 else 'localhost',
                              destinationIP='127.0.0.1', destinationPort='443'))

class Mock(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def send(self, obj):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(obj).encode())

    def do_POST(self):
        assert self.headers.get('Authorization') == 'Bearer '+secret
        assert self.path == '/cache/dns/flush'
        release.set()
        self.send_response(204)
        self.end_headers()

    def do_GET(self):
        assert self.headers.get('Authorization') == 'Bearer '+secret
        path = urllib.parse.urlsplit(self.path)
        if path.path == '/version':
            self.send(dict(version='v1.test'))
        elif path.path == '/connections':
            self.send(dict(uploadTotal=60, downloadTotal=60, connections=[connection(i) for i in range(1, 4)]))
        elif path.path == '/dns/query':
            assert urllib.parse.parse_qs(path.query) == {'name':['private.invalid'], 'type':['A']}
            self.send(dict(Status=0, Answer=[dict(data='127.0.0.1')]))
        elif path.path in ('/proxies/DIRECT/delay','/proxies/SensitiveNode/delay'):
            assert urllib.parse.parse_qs(path.query)['url'] == ['https://private.invalid/PRIVATE']
            self.send(dict(delay=20 if 'DIRECT' in path.path else 0))
        elif self.path == '/logs?level=debug':
            self.send_response(200)
            self.end_headers()
            def log(level, message):
                event = dict(type=level, payload=message)
                self.wfile.write(json.dumps(event).encode()+b'\n')
            for index in range(520):
                log('info',f'line {index} https://private.invalid/PRIVATE')
            log('error','final /Users/PRIVATE/path Authorization: Bearer PRIVATE')
            self.wfile.flush()
            assert release.wait(10)
            log('info','record-marker token=PRIVATE')
            self.wfile.flush()
            done.wait(10)
        else:
            self.send_error(404)

with http.server.ThreadingHTTPServer(('127.0.0.1',0), Mock) as server, socket.socket() as listener:
    listener.bind(('127.0.0.1',0))
    listener.listen()
    def socks():
        with listener.accept()[0] as client:
            client.settimeout(2)
            assert client.recv(3, socket.MSG_WAITALL)==bytes([5,1,0])
            client.sendall(bytes([5,0]))
    threading.Thread(target=socks, daemon=True).start()
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        subprocess.run([root+'/checks', str(server.server_port), str(listener.getsockname()[1]), root+'/recordings'],
                       input=secret+'\n', text=True, timeout=30, check=True)
    finally:
        done.set()
        release.set()
        server.shutdown()
PY
