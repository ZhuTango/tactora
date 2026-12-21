#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
source scripts/proxy-flags.sh
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -parse-as-library -O \
    "${proxy_flags[@]}" \
    Sources/WallpaperApp/{ProxyProfile,ProxyLibrary,ProxyRulesMatcher}.swift scripts/ProxyProfileChecks.swift -o .build/proxy-profile-checks
core="${MIHOMO_BIN:-.build/mihomo/mihomo}"
if [[ -x "$core" ]]; then
    .build/proxy-profile-checks "$core"
else
    .build/proxy-profile-checks
    echo "Mihomo -t skipped: build the app or set MIHOMO_BIN."
fi
