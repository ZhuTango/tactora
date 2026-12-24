#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
source scripts/proxy-flags.sh
binary="${MIHOMO_BINARY:-.build/mihomo/mihomo}"
if [[ ! -x "$binary" ]]; then
    echo 'Set MIHOMO_BINARY or prepare .build/mihomo/mihomo before testing.' >&2
    exit 1
fi
stage="$(mktemp -d "$PWD/.build/proxy-engine.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
target="$(uname -m)-apple-macos13.0"
cp "$binary" "$stage/mihomo"
xcrun swiftc -parse-as-library -target "$target" -O Sources/ProxyRunner/main.swift -o "$stage/TactoraProxyRunner"
xcrun swiftc -parse-as-library -target "$target" "${proxy_flags[@]}" \
    Sources/WallpaperApp/Proxy{API,Library,Engine,System,Routing,TunProtocol,UpdateLease,Profile,TunBinding}.swift scripts/ProxyEngineChecks.swift -o "$stage/checks"
# The synthetic destination binds only to loopback. Keep the preferred port
# occupied to exercise fallback without disturbing an existing listener.
python3 - "$stage/checks" <<'PY'
import errno, socket, subprocess, sys, threading
with socket.socket() as reserved, socket.socket() as echo:
    try: reserved.bind(('127.0.0.1', 17890))
    except OSError as error:
        if error.errno != errno.EADDRINUSE: raise
    echo.bind(('127.0.0.1', 0))
    echo.listen()
    def respond():
        for _ in range(2):
            with echo.accept()[0] as peer:
                peer.settimeout(4)
                assert peer.recv(4, socket.MSG_WAITALL) == b'PING'
                peer.sendall(b'PONG')
    threading.Thread(target=respond, daemon=True).start()
    subprocess.run([sys.argv[1], str(echo.getsockname()[1])], check=True, timeout=60)
PY
