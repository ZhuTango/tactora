#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc -parse-as-library Sources/ToolCore/{CalendarMonth,Countdown}.swift scripts/CountdownChecks.swift -o .build/countdown-checks
for zone in Asia/Shanghai America/Los_Angeles; do TZ="$zone" .build/countdown-checks; done
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -parse-as-library Sources/ToolCore/{CalendarMonth,Countdown,ToolFeatures}.swift Sources/WallpaperApp/{ToolIcon,AppLanguage,CountdownTool}.swift scripts/CountdownUIChecks.swift -o .build/countdown-ui-checks
.build/countdown-ui-checks -appLanguage zh
