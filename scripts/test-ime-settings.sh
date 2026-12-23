#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -D IME_TESTS -parse-as-library \
    Sources/ToolCore/{IMEPreferences,IMEHistory,IMEOptions,IMEModel,IMEArtwork,IMECandidateView}.swift \
    Sources/WallpaperApp/{AppLanguage,ActivityBench,IMEInstaller,IMEOfficialArtwork,IMEAppearanceSettings,IMEAdvancedSettings,IMESettingsView}.swift \
    scripts/IMESettingsChecks.swift -o .build/ime-settings-checks
for language in zh-Hans en; do
    mkdir -p "$tmp/$language/Artwork"
    if [[ -n "${IME_OFFICIAL_ART_DIR:-}" ]]; then
        cp "$IME_OFFICIAL_ART_DIR"/changli-{498d3608,72d264b6}.png "$tmp/$language/Artwork/"
    fi
    TACTORA_IME_ROOT="$tmp/$language" .build/ime-settings-checks -appLanguage "$language"
done
