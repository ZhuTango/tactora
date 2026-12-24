#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
test_dir="$(mktemp -d .build/proxy-system.XXXXXX)"
trap 'rm -rf "$test_dir"' EXIT
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -parse-as-library -D LEGACY_GUARD_TEST -O \
    Sources/WallpaperApp/Proxy{UpdateLease,System,Routing,TunProtocol}.swift scripts/ProxySystemChecks.swift -o "$test_dir/checks"
cp "$test_dir/checks" "$test_dir/TactoraProxyGuard"
"$test_dir/checks"
