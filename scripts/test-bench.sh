#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -D BENCH_TEST -parse-as-library Sources/WallpaperApp/ActivityBench*.swift scripts/BenchChecks.swift -o .build/bench-checks
python3 - <<'PY'
import http.server, json, subprocess, threading, time

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass

    def send(self, response):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(response).encode())

    def do_GET(self):
        assert self.path.startswith('/api/')
        if self.path == '/api/ps':
            self.send({'models': []})
        elif self.path == '/api/tags':
            self.server.tags += 1
            if self.server.tags == 3:
                self.send_response(302)
                self.send_header('Location', '/api/forbidden')
                self.end_headers()
            elif self.server.tags == 4:
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"models":[')
                time.sleep(8)
            else:
                model = dict(name="test:local", digest="a"*64, size=1000,
                             details=dict(format='gguf',quantization_level='Q4_0'))
                self.send({'models':[model, model, dict(model, name='test:cloud'),
                                     dict(model, name='sky', remote_host='external'),
                                     dict(model, name='x', size=0), dict(model, name='y', digest='')]})
        else:
            self.server.unexpected = True
            self.send_error(400)

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert body['model'] == 'test:local'
        if self.path == '/api/show':
            self.send({'details':{'format':'gguf','quantization_level':'Q4_0'},
                       'model_info':{'general.architecture':'test'}})
        elif self.path == '/api/generate':
            assert body['stream'] and body['options']['num_predict'] == 64
            assert body['prompt'].startswith('List the integers')
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b'{"response":"1","done":false}\n')
            time.sleep(.05)
            self.wfile.write(b'{"model":"test:local","done":true,"eval_count":8,"eval_duration":1000000000}')
        else:
            self.server.unexpected = True
            self.send_error(400)

with http.server.ThreadingHTTPServer(('127.0.0.1',0), Handler) as server:
    server.tags = 0
    server.unexpected = False
    threading.Thread(target=server.serve_forever, daemon=True).start()
    subprocess.run(['.build/bench-checks', str(server.server_port)], check=True, timeout=20)
    server.shutdown()
    assert not server.unexpected and server.tags == 4
PY
