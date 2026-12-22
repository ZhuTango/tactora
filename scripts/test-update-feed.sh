#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
    Sources/WallpaperApp/UpdateFeed.swift scripts/UpdateFeedChecks.swift -o .build/update-feed-checks
.build/update-feed-checks "$@"
