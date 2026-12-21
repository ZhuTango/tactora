#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -parse-as-library Sources/WallpaperApp/Activity*.swift Sources/WallpaperApp/{AppLanguage,ToolIcon}.swift Sources/ToolCore/{FanControl,FanSMC,ToolFeatures}.swift scripts/ActivityChecks.swift -o .build/activity-checks
.build/activity-checks "$@"
