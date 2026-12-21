#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -parse-as-library \
  Sources/ToolCore/ToolFeatures.swift Sources/WallpaperApp/{AppLanguage,ActivityWatch,ActivityWatchView}.swift \
  scripts/WatchChecks.swift -o .build/watch-checks
.build/watch-checks
