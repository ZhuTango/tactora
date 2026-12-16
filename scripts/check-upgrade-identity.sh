#!/bin/bash
# Verify a local update against the identity used by existing macOS grants.
set -euo pipefail
if [[ $# != 2 ]]; then
    echo 'Usage: check-upgrade-identity.sh INSTALLED_APP UPDATE_APP' >&2
    exit 2
fi
installed_app=$1
update_app=$2
for bundle in "$installed_app" "$update_app"; do
    codesign --verify --deep --strict "$bundle"
done
for component in . Contents/MacOS/TactoraKeyboardHelper Contents/MacOS/TactoraFanHelper; do
    requirement=$(codesign --display -r- "$installed_app/$component" 2>&1 | sed -n 's/^designated => //p')
    if [[ -z "$requirement" ]]; then
        echo "无法读取已安装版本的签名要求：$component" >&2
        exit 1
    fi
    if ! codesign --verify -R="$requirement" "$update_app/$component"; then
        echo "升级包的签名身份与已安装版本不兼容：${component}。替换可能导致辅助功能或其他授权失效。" >&2
        exit 1
    fi
done
echo '升级包的主程序、键盘助手和风扇助手均符合已安装版本的签名要求。'
