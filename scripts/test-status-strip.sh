#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
work=$(mktemp -d "$PWD/.build/status-strip.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" \
    Sources/WallpaperApp/{ToolIcon,ProxyMenuReading}.swift scripts/StatusStripChecks.swift -o "$work/checks"
"$work/checks"
