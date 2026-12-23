#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 scripts/prepare-ime.py
source scripts/ime-flags.sh
if [[ -n "${IME_TEST_GGUF:-}" ]]; then
    export TACTORA_IME_TEST_LLAMA="$PWD/.build/ime/prepared/llama/llama-completion"
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swift Resources/InputMethod/drawMenuIcon.swift "$work"
swift scripts/IMEMenuIconChecks.swift "$work"
xcrun swiftc -parse-as-library Sources/TactoraIME/Frontend/ShiftTap.swift scripts/IMEShiftChecks.swift -o "$work/IMEShiftChecks"
"$work/IMEShiftChecks"
for check in IMEEngineChecks IMEFrontendChecks IMEPairChecks; do
    xcrun swiftc -D IME_TESTS -parse-as-library "${ime_flags[@]}" "${ime_sources[@]}" "scripts/$check.swift" -o "$work/$check"
    env DYLD_LIBRARY_PATH="$ime_dist/lib:$ime_dist/lib/rime-plugins" TACTORA_IME_ROOT="$work/$check-user" \
        TACTORA_IME_RESOURCES="$PWD/.build/ime/prepared" "$work/$check"
done
bash scripts/test-ime-artwork.sh
bash scripts/test-ime-layout.sh
bash scripts/test-ime-settings.sh
bash scripts/test-ime-ai.sh
bash scripts/test-ime-quick.sh
