#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
tmp="$(mktemp -d .build/ime-layout.XXXXXXXX)"
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -D IME_TESTS -parse-as-library \
    Sources/ToolCore/{IMEPreferences,IMEHistory,IMEOptions,IMEModel,IMEArtwork,IMECandidateView}.swift \
    Sources/WallpaperApp/{AppLanguage,ActivityBench,IMEInstaller,IMEOfficialArtwork,IMEAppearanceSettings,IMEAdvancedSettings,IMESettingsView}.swift \
    scripts/IMELayoutChecks.swift -o "$tmp/checks"
for language in zh-Hans en; do
    mkdir -p "$tmp/$language"
    TACTORA_IME_ROOT="$PWD/$tmp/$language" "$tmp/checks" -appLanguage "$language"
done
