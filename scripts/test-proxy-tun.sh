#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
work=$(mktemp -d "$PWD/.build/proxy-tun.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
target="$(uname -m)-apple-macos13.0"
xcrun swiftc -target "$target" -parse-as-library -warnings-as-errors \
    Sources/WallpaperApp/ProxyTunProtocol.swift Sources/ProxyTunHelper/*.swift -o "$work/daemon-compile-only"
xcrun swiftc -target "$target" -parse-as-library -warnings-as-errors \
    Sources/WallpaperApp/ProxyTun*.swift Sources/WallpaperApp/Proxy{API,Logs,Traffic,Usage}.swift \
    Sources/ProxyTunHelper/Device.swift scripts/ProxyTunChecks.swift -o "$work/checks"
"$work/checks" "$work"
plutil -lint Resources/LaunchDaemons/local.tango.macbglive.proxy-tun.plist
python3 - "$work" "${MIHOMO_BINARY:-.build/mihomo/mihomo}" <<'PY'
# Supply a local datagram socket as descriptor 3 in an unprivileged, isolated
# child. No device, system authorization, outbound traffic or OS route calls.
import json, os, pathlib, socket, struct, subprocess, sys, time
work, core = map(lambda s: pathlib.Path(s).absolute(), sys.argv[1:])
assert os.geteuid() != 0
env = dict(HOME=str(work), TMPDIR=str(work), PATH="/var/empty")

def datagram(peer, host, src, dst, payload):
    # Emulate a Darwin utun datagram on a local socket pair only.
    peer.settimeout(3)
    udp = struct.pack("!4H", src, dst, 8 + len(payload), 0) + payload
    ip = struct.pack("!BBHHHBBH4s4s", 69, 0, 20 + len(udp), 1, 0, 64, 17, 0,
                     socket.inet_aton("198.18.0.1"), socket.inet_aton(host))
    checksum = sum(struct.unpack("!10H", ip))
    while checksum >> 16: checksum = (checksum & 65535) + (checksum >> 16)
    ip = ip[:10] + struct.pack("!H", 65535 - checksum) + ip[12:]
    peer.send(struct.pack("!I", socket.AF_INET) + ip + udp)

def check_dns(peer, resolver):
    # The only DNS server is a test process on loopback.
    resolver.settimeout(3)
    domain = b"\x06sample\x04test\0"
    query = struct.pack("!6H", 0x1234, 256, 1, 0, 0, 0) + domain + struct.pack("!HH", 1, 1)
    datagram(peer, "198.18.0.2", 51122, 53, query)
    request, addr = resolver.recvfrom(2048)
    assert domain in request
    answer = request[:2] + struct.pack("!5H", 0x8180, 1, 1, 0, 0) + query[12:]
    result = socket.inet_aton("192.0.2.44")
    answer += struct.pack("!HHHIH", 0xc00c, 1, 1, 60, len(result)) + result
    resolver.sendto(answer, addr)
    received = peer.recv(2048)
    assert received[32:34] == query[:2] and result in received
    print("PASS: isolated TUN DNS query and reply through loopback resolver")

def check_proxy(peer, listener):
    # A local SOCKS fixture terminates the synthetic datagram. It never opens
    # an outbound connection to the TEST-NET address in the packet metadata.
    listener.settimeout(3)
    datagram(peer, "192.0.2.71", 51123, 9999, b"TUN ping")
    with listener.accept()[0] as conn, socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as relay:
        conn.settimeout(3)
        relay.settimeout(3)
        relay.bind(("127.0.0.1", 0))
        assert conn.recv(64)[:1] == b"\x05"
        conn.sendall(b"\x05\x00")
        assert conn.recv(128)[:2] == b"\x05\x03"
        conn.sendall(b"\x05\x00\x00\x01" + socket.inet_aton("127.0.0.1") + struct.pack("!H", relay.getsockname()[1]))
        data, origin = relay.recvfrom(2048)
        assert data.endswith(b"TUN ping") and socket.inet_aton("192.0.2.71") in data
        relay.sendto(data[:-8] + b"TUN pong", origin)
        assert peer.recv(2048).endswith(b"TUN pong")
    print("PASS: TUN traffic forwarded both ways via local SOCKS fixture")

for name in ("gVisor", "Mixed", "System"):
    cfg = work / (name + ".json")
    args = [str(core), "-d", str(work), "-f", str(cfg)]
    value = json.loads(cfg.read_text())
    assert value["tun"]["file-descriptor"] == 3 and not value["tun"]["auto-route"]
    assert value["tun"]["dns-mode"] == "disabled" and value["interface-name"] == "lo0"
    subprocess.run(args + ["-t"], cwd=work, env=env, check=True, timeout=8, stdout=subprocess.DEVNULL)
    print("PASS: pinned Mihomo accepts", name)
    # System-stack listeners require an actual utun address on macOS. Only
    # exercise the userspace stack in this descriptor-only test.
    if name != 'gVisor': continue
    incoming, peer = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
    with incoming, peer, socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as resolver, socket.socket() as listener:
        assert incoming.fileno() == 3
        resolver.bind(("127.0.0.1", 0))
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        value["proxies"][0]["port"] = listener.getsockname()[1]
        value["dns"]["nameserver"] = ["127.0.0.1:%d" % resolver.getsockname()[1]]
        cfg.write_text(json.dumps(value))
        with (work / "core.txt").open("wb") as log:
            child = subprocess.Popen(args, pass_fds=(3,), cwd=work, env=env,
                                     stdin=subprocess.DEVNULL, stdout=log, stderr=log)
            try:
                for _ in range(80):
                    log_text = (work / "core.txt").read_text(errors="replace")
                    if "Tun adapter listening at: " in log_text and "(fd=3)" in log_text: break
                    if child.poll() is not None: raise RuntimeError(log_text)
                    time.sleep(0.05)
                else: raise RuntimeError(log_text)
                print("PASS: unprivileged datagram socket fd=3 and exact readiness marker")
                check_dns(peer, resolver)
                check_proxy(peer, listener)
            finally:
                if child.poll() is None: child.kill()
                child.wait(timeout=4)
PY
