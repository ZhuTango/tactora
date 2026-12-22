#!/bin/bash
# Update the fixed local installation with a compatible, signed app bundle.
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
installed="$HOME/Applications/方寸.app"
check_only=0
if [[ ${1:-} == --check ]]; then check_only=1; shift; fi
if [[ $# -gt 1 || ! -d "$installed" || -L "$installed" ]]; then
    echo '需要已安装的 ~/Applications/方寸.app。用法：bash scripts/update.sh [--check] [新版.app]' >&2
    exit 1
fi
# A normal quit intentionally tears down proxy connections. Once the installed
# app understands the handoff, leave the actual restart to its Update button.
if [[ "$check_only" == 0 && -x "$installed/Contents/MacOS/TactoraUpdater" ]] && pgrep -x -u "$(id -u)" Tactora >/dev/null; then
    exec bash "$project/scripts/package-update.sh" "$@"
fi
stage=$(mktemp -d "$HOME/Applications/.tactora-update.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
candidate="$stage/方寸.app"
if [[ $# == 1 ]]; then
    ditto "$1" "$candidate"
else
    OUTPUT_APP="$candidate" bash "$project/scripts/build.sh"
fi
bash "$project/scripts/check-upgrade-identity.sh" "$installed" "$candidate"
build_number() { /usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$1/Contents/Info.plist"; }
old=$(build_number "$installed")
new=$(build_number "$candidate")
if [[ ! $old =~ ^[0-9]+$ || ! $new =~ ^[0-9]+$ ]] || (( 10#$new < 10#$old )); then
    echo "无法升级：已安装构建 ${old}，候选构建 ${new}。" >&2
    exit 1
fi
if (( check_only )); then echo "检查通过：构建 $old → ${new}。"; exit 0; fi
swift "$project/scripts/InstallLocalUpdate.swift" "$installed" "$candidate"
echo "已更新：构建 $old → ${new}。"
