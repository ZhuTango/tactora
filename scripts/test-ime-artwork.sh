#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
work="$(mktemp -d "$PWD/.build/ime-artwork.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
export TACTORA_IME_ROOT="$work/settings"
mkdir -p "$TACTORA_IME_ROOT/Artwork"
if [[ -n "${IME_OFFICIAL_ART_DIR:-}" ]]; then
    for name in changli-498d3608.png changli-72d264b6.png; do
        cp "$IME_OFFICIAL_ART_DIR/$name" "$TACTORA_IME_ROOT/Artwork/$name"
    done
fi

xcrun swiftc -target "$(uname -m)-apple-macos13.0" -D IME_TESTS -parse-as-library \
    Sources/ToolCore/{IMEPreferences,IMEArtwork,IMECandidateView}.swift \
    scripts/IMEArtworkChecks.swift -o "$work/checks"
"$work/checks"
