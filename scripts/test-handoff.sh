#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" \
  Sources/WallpaperApp/{ActivityHandoff*,ActivityHardware,ActivitySampler,ActivityInsights}.swift \
  Sources/ToolCore/{FanControl,FanSMC}.swift scripts/HandoffChecks.swift -o .build/handoff-checks
.build/handoff-checks
