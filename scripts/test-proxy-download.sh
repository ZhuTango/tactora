#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" Sources/WallpaperApp/ProxyLibrary.swift scripts/ProxyDownloadChecks.swift -o .build/proxy-download-checks
python3 - <<'PY'
import http.server, threading, subprocess
seen = []
class Fixture(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_GET(self):
        path, _, query = self.path.partition('?')
        seen.append(path)
        if query != 'token=PRIVATE%2Btest&n=1' or self.headers.get('User-Agent') != 'clash.meta/Tactora':
            self.send_error(400)
            return
        self.send_response({'/redirect': 302, '/missing': 404}.get(path, 200))
        if path == '/profile': self.send_header('Subscription-Userinfo', 'upload=28; download=12; total=100; expire=2000000000')
        if path == '/redirect': self.send_header('Location','/forbidden')
        if path == '/large': self.send_header('Content-Length', str(8*1024*1024 + 1))
        self.end_headers()
        if path != '/empty': self.wfile.write(b'proxies: []')
with http.server.ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    subprocess.run(['.build/proxy-download-checks', 'http://127.0.0.1:%s'%server.server_port], check=True, timeout=20)
    assert seen == ['/profile','/redirect','/empty','/large','/missing'], seen
PY
