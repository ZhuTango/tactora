#!/bin/bash
# Download once, verify on every build, never use a running third-party client's binary.
set -euo pipefail
cd "$(dirname "$0")/.."
version=v1.19.35
digest=82964a173f0c8741e22cf361dd9b78da1e8840c02ec0a1af6b5aa849a684aed7
[[ $(uname -m) == arm64 ]] || { echo '方寸内置的 Mihomo 仅支持 Apple Silicon。' >&2; exit 1; }
mkdir -p .build/mihomo
cd .build/mihomo
stage=$(mktemp -d ./prepare.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
verify() { echo "$digest  $1" | shasum -a 256 -c - >/dev/null; }
if [[ ! -f mihomo.gz ]] || ! verify mihomo.gz; then
    curl --proto '=https' --proto-redir '=https' -fLsS --retry 2 --max-time 180 \
      "https://github.com/MetaCubeX/mihomo/releases/download/$version/mihomo-darwin-arm64-$version.gz" -o "$stage/mihomo.gz"
    verify "$stage/mihomo.gz"
    mv "$stage/mihomo.gz" mihomo.gz
fi
gzip -dc mihomo.gz > "$stage/mihomo"
chmod 755 "$stage/mihomo"
mv "$stage/mihomo" mihomo
