#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export TACTORA_IME_ROOT="$work/settings"
unset TACTORA_IME_TEST_LLAMA
if [[ "${1:-}" == "--standalone" ]]; then
    export TACTORA_IME_TEST_LLAMA="${2:?supply a llama-completion executable and Qwen GGUF path}"
fi
swiftc -swift-version 5 -D IME_TESTS -target "$(uname -m)-apple-macosx13.0" \
    Sources/ToolCore/IMEPreferences.swift Sources/ToolCore/IMEModel.swift \
    Sources/TactoraIME/AI/*.swift scripts/IMEAIChecks.swift -o "$work/ime-ai"
"$work/ime-ai" "$@"
