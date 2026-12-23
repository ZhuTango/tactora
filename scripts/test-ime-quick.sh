#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 scripts/prepare-ime.py
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -swift-version 5 -D IME_TESTS -parse-as-library \
    Sources/ToolCore/{BoundedFileReader,FileSearch,QuickActionHighlightIndex,QuickCalculator,QuickCurrency}.swift \
    Sources/WallpaperApp/QuickInputActions.swift Sources/TactoraIME/Frontend/QuickInput*.swift \
    scripts/IMEQuickInputChecks.swift -o "$work/check"
TACTORA_IME_ROOT="$work" TACTORA_IME_RESOURCES="$PWD/.build/ime/prepared" "$work/check"
