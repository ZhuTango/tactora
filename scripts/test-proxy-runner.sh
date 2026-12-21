#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" -O Sources/ProxyRunner/main.swift -o .build/TactoraProxyRunner
python3 - <<'PY'
import http.client, json, os, pathlib, secrets, shutil, signal, socket, subprocess, tempfile, time

binary = os.environ.get('MIHOMO_BINARY', '.build/mihomo/mihomo')
if not os.path.isfile(binary):
    raise SystemExit('Set MIHOMO_BINARY or prepare .build/mihomo/mihomo before testing.')
def alive(pid):
    try: os.kill(pid, 0)
    except ProcessLookupError: return False
    return True

with tempfile.TemporaryDirectory() as directory:
    folder = pathlib.Path(directory)
    runner = shutil.copy2('.build/TactoraProxyRunner', folder)
    profile = folder / '临时 配置'
    profile.mkdir(mode=0o700)
    config = profile / 'config.yaml'
    config.write_text('mode: direct\n')
    core = folder / 'mihomo'
    core.symlink_to(os.path.abspath(binary))
    assert subprocess.run([runner, profile], timeout=3, stdin=subprocess.DEVNULL).returncode == 66
    core.unlink()
    shutil.copy2(binary, core)
    assert subprocess.run([runner, profile, 'extra'], timeout=3).returncode == 64
    for case in ['pipe-close', 'core-exit', 'signal', 'unresponsive']:
        with socket.socket() as s:
            s.bind(('127.0.0.1', 0))
            port = s.getsockname()[1]
        secret = secrets.token_hex(20)
        config.write_text(f"""external-controller: 127.0.0.1:{port}
secret: '{secret}'
allow-lan: false
mode: direct
log-level: info
rules: ["MATCH,DIRECT"]
""")
        proc = subprocess.Popen([runner, profile], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        child = None
        try:
            for _ in range(80):
                assert proc.poll() is None, 'runner failed during startup'
                conn = http.client.HTTPConnection('127.0.0.1', port, timeout=1)
                try:
                    conn.request('GET', '/version', headers={'Authorization': 'Bearer '+secret})
                    reply = conn.getresponse()
                    assert reply.status == 200 and json.load(reply)['version']
                    break
                except ConnectionRefusedError: time.sleep(0.05)
                finally: conn.close()
            else: raise RuntimeError('core did not start')
            child = int(subprocess.check_output(['pgrep', '-P', str(proc.pid)]).strip())
            if case == 'core-exit':
                os.kill(child, signal.SIGTERM)
            elif case == 'signal':
                proc.terminate()
            else:
                if case == 'unresponsive': os.kill(child, signal.SIGSTOP)
                proc.stdin.close()
            assert proc.wait(timeout=5) == 0
            assert not alive(child), 'orphaned core'
            assert proc.stdout.read() == b'' and proc.stderr.read() == b''
            print('PASS: isolated runner', case)
        finally:
            proc.stdin.close()
            if proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=5)
            if child and alive(child): os.kill(child, signal.SIGKILL)
PY
