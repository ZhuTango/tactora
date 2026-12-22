#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -D IME_TESTS -parse-as-library \
    Sources/ToolCore/{IMEPreferences,IMEModel,IMECandidateView}.swift \
    Sources/WallpaperApp/{AppLanguage,ActivityBench,IMEInstaller,IMEAppearanceSettings,IMESettingsView}.swift \
    scripts/IMESettingsChecks.swift -o .build/ime-settings-checks
for language in zh-Hans en; do
    mkdir -p "$tmp/$language"
    TACTORA_IME_ROOT="$tmp/$language" .build/ime-settings-checks -appLanguage "$language"
done
