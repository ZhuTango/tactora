#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
stage=$(mktemp -d "$PWD/.build/update-package.XXXXXXXX")
trap 'rm -r "$stage"' EXIT
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -parse-as-library \
    Sources/WallpaperApp/UpdatePackage.swift scripts/UpdatePackageChecks.swift -o "$stage/checks"
if [[ $# == 0 ]]; then
    if [[ -z "${SIGNING_IDENTITY:-}" ]]; then
        (cd "$stage" && codesign -d --extract-certificates "$HOME/Applications/方寸.app")
        SIGNING_IDENTITY=$(shasum -a 1 "$stage/codesign0" | cut -d' ' -f1)
    fi
    "$stage/checks" "$SIGNING_IDENTITY"
elif [[ $# == 5 ]]; then
    "$stage/checks" "$@"
else
    echo "Usage: bash scripts/test-update-package.sh [INSTALLED_APP ZIP SHA256 VERSION BUILD]" >&2
    exit 2
fi
