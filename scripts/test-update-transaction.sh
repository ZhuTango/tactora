#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
    Sources/WallpaperApp/{ProxyUpdateLease,UpdateTransaction}.swift scripts/UpdateTransactionChecks.swift -o .build/update-transaction-checks
.build/update-transaction-checks
