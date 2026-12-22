#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/test-status-strip.sh
source scripts/proxy-flags.sh
stage=$(mktemp -d "$PWD/.build/proxy-ui.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
if [[ $# -eq 0 ]]; then
    cp .build/mihomo/mihomo "$stage/mihomo"
    xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" Sources/ProxyRunner/main.swift -o "$stage/TactoraProxyRunner"
fi
xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" "${proxy_flags[@]}" \
    Sources/WallpaperApp/{AppLanguage,ToolIcon}.swift Sources/WallpaperApp/Proxy*.swift scripts/ProxyUIChecks.swift -o "$stage/checks"
"$stage/checks" "${1:-$stage}"
