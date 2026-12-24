#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
stage=$(mktemp -d "$PWD/.build/routing.XXXXXXXX")
trap 'rm -r "$stage"' EXIT
installed="$HOME/Applications/方寸.app"
codesign --verify --deep --strict "$installed"
(cd "$stage" && codesign -d --extract-certificates "$installed")
identity=$(shasum -a 1 "$stage/codesign0" | cut -d' ' -f1)
sources=(Sources/WallpaperApp/Proxy{UpdateLease,System,Routing,TunProtocol}.swift Sources/ProxyGuard/RoutingDaemon.swift)
xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" -warnings-as-errors "${sources[@]}" scripts/ProxyRoutingChecks.swift -o "$stage/checks"
codesign --force --options runtime --sign "$identity" --identifier local.tango.routing-check "$stage/checks"
"$stage/checks" "$stage" "$installed/Contents/MacOS/TactoraProxyRunner"
