#!/bin/bash
# Stage a local signed update. The running app stays in control until the
# user selects Update Now. Never push a developer build to a public feed.
set -euo pipefail
cd "$(dirname "$0")/.."
if (( $# > 1 )); then echo 'Usage: bash scripts/package-update.sh [signed.app]' >&2; exit 2; fi
installed="$HOME/Applications/方寸.app"
inbox="$HOME/Library/Application Support/Tactora/Updates"
mkdir -p dist .build
work=$(mktemp -d "$PWD/.build/package-update.XXXXXXXX")
pending=
cleanup() {
    rm -rf "$work"
    if [[ -n "$pending" ]]; then rm -rf "$pending"; fi
}
trap cleanup EXIT
app="$work/方寸.app"
if (( $# )); then
    ditto "$1" "$app"
else
    OUTPUT_APP="$app" bash scripts/build.sh
fi
version=$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")
build=$(plutil -extract CFBundleVersion raw -o - "$app/Contents/Info.plist")
if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! $build =~ ^[0-9]+$ ]]; then exit 1; fi
name="Tactora-$version-build$build-$(uname -m).zip"
ditto -c -k --norsrc --keepParent "$app" "$work/$name"
sha=$(shasum -a 256 "$work/$name" | cut -d' ' -f1)
bash scripts/test-update-package.sh "$installed" "$work/$name" "$sha" "$version" "$build"
printf '%s  %s\n' "$sha" "$name" > "$work/$name.sha256"
mv "$work/$name" "$work/$name.sha256" dist/
umask 077
mkdir -p "$inbox"
pending=$(mktemp -d "$inbox/.prepare.XXXXXXXX")
cp "dist/$name" "$pending/$name"
printf '{"version":"%s","build":%s,"sha256":"%s"}\n' "$version" "$build" "$sha" > "$pending/latest.json"
mv "$pending/$name" "$inbox/$name"
mv "$pending/latest.json" "$inbox/latest.json"
printf '已打包并通过校验 %s/dist/%s\n在方寸菜单中点击带版本号的「立即升级到」，或选择「检查更新…」→「立即升级」。\n' "$PWD" "$name"
