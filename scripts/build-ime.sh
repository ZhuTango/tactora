#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
host="${1:?host bundle required}"
: "${SIGNING_IDENTITY:?signing identity required}"
python3 scripts/prepare-ime.py
source scripts/ime-flags.sh
prepared="$PWD/.build/ime/prepared"
app="$host/Contents/Helpers/TactoraIME.app"
resources="$app/Contents/Resources"
frameworks="$app/Contents/Frameworks"
mkdir -p "$app/Contents/MacOS" "$resources/Rime" "$frameworks"
# The settings gallery reads the same originals from the embedded IME.
mkdir -p "$resources/Artwork"
cp Resources/InputMethod/Artwork/*.png "$resources/Artwork/"
cp Resources/InputMethod/Info.plist "$app/Contents/Info.plist"
for key in CFBundleShortVersionString CFBundleVersion; do
    value=$(plutil -extract "$key" raw -o - "$host/Contents/Info.plist")
    plutil -replace "$key" -string "$value" "$app/Contents/Info.plist"
done
cp -R Resources/InputMethod/*.lproj "$resources/"
cp "$host/Contents/Resources/AppIcon.icns" "$resources/"
swift Resources/InputMethod/drawMenuIcon.swift "$resources"
cp -R "$prepared/build" "$resources/Rime/"
cp Resources/InputMethod/*.txt "$prepared/GPL-3.0.txt" "$resources/"
cp -L "$ime_dist/lib/librime.1.dylib" "$ime_dist/lib/rime-plugins/librime-octagram.dylib" "$frameworks/"
# llama-completion runs only on explicit AI requests. Its @loader_path
# dependencies live beside it, outside the input method's own link graph.
if [[ "$(uname -m)" == arm64 ]]; then
    llama="$prepared/llama"
    cp "$llama/LICENSE" "$resources/llama.cpp-LICENSE.txt"
    cp -L "$llama"/{libggml*.1.dylib,libllama*.1.dylib,libllama-completion-impl.dylib,llama-completion} "$frameworks/"
    codesign --force --sign "$SIGNING_IDENTITY" --identifier local.tango.macbglive.inputmethod.llama "$frameworks/llama-completion"
fi
for lib in "$frameworks"/*.dylib; do
    codesign --force --sign "$SIGNING_IDENTITY" "$lib"
done
xcrun swiftc -O "${ime_flags[@]}" "${ime_sources[@]}" Sources/TactoraIME/Frontend/main.swift \
    -o "$app/Contents/MacOS/TactoraIME"
codesign --force --sign "$SIGNING_IDENTITY" "$app"
codesign --verify --strict --deep "$app"
