#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${OUTPUT_APP:-.build/local.noindex/方寸.app}"
# A versioned .app in dist becomes another launcher entry on every release.
# Resolve aliases and ".." before creating any files or requesting a signature.
python3 - "$APP" <<'PYTHON'
from pathlib import Path
import sys
app = Path(sys.argv[1]).resolve()
if Path("dist").resolve() in app.parents:
    sys.exit("dist 只存放压缩包和校验文件。请改用 bash scripts/package-update.sh，或将 OUTPUT_APP 放在 .build/local.noindex/ 下。")
PYTHON
# Refuse accidental identity changes before compiling or touching the output.
identity_file="$HOME/Library/Application Support/Light Tools Signing/identity.sha1"
installed_app="$HOME/Applications/方寸.app"
local_update=0
if [[ -z "${SIGNING_IDENTITY:-}" && -d "$installed_app" ]]; then
    local_update=1
    cert_dir="$(mktemp -d)"
    trap 'rm -rf "$cert_dir"' EXIT
    codesign --verify --deep --strict "$installed_app"
    (cd "$cert_dir" && codesign -d --extract-certificates "$installed_app")
    SIGNING_IDENTITY="$(shasum -a 1 "$cert_dir/codesign0" | cut -d' ' -f1 | tr '[:lower:]' '[:upper:]')"
fi
if [[ -z "${SIGNING_IDENTITY:-}" && -f "$identity_file" ]]; then
    SIGNING_IDENTITY="$(cat "$identity_file")"
fi
if [[ -z "${SIGNING_IDENTITY:-}" ]]; then
    if [[ "${ALLOW_ADHOC_SIGNING:-0}" == 1 ]]; then SIGNING_IDENTITY="-"
    else
        echo 'No stable signing identity. Configure SIGNING_IDENTITY or install the local signing certificate. For disposable builds only: ALLOW_ADHOC_SIGNING=1.' >&2
        exit 1
    fi
fi
if [[ "$SIGNING_IDENTITY" == '-' && "${ALLOW_ADHOC_SIGNING:-0}" != 1 ]]; then
    echo 'Ad-hoc signing changes Accessibility identity on every build. Explicitly set ALLOW_ADHOC_SIGNING=1 for disposable builds.' >&2
    exit 1
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mkdir -p .build
source scripts/proxy-flags.sh
bash scripts/prepare-mihomo.sh
cp .build/mihomo/mihomo "$APP/Contents/MacOS/mihomo"
mkdir -p "$APP/Contents/Resources/Proxy"
cp Resources/Proxy/*.txt "$APP/Contents/Resources/Proxy/"
# Preserve the approved daemon across upgrades unrelated to routing.
routing_plist=Resources/LaunchDaemons/local.tango.macbglive.proxy-system.plist
routing_sources=(Sources/WallpaperApp/Proxy{System,UpdateLease,Routing,TunProtocol}.swift Sources/ProxyGuard/*.swift)
routing_flags=(-target "$(uname -m)-apple-macos13.0" -parse-as-library -O)
routing_id=$(
    { printf '%s\n' "${routing_flags[@]}" "$SIGNING_IDENTITY"; xcrun swiftc --version; xcrun --show-sdk-version
      shasum -a 256 "${routing_sources[@]}" "$routing_plist"; } | shasum -a 256 | cut -d' ' -f1
)
routing_binary=Contents/MacOS/TactoraProxyGuard
routing_stamp=Contents/Resources/ProxyGuard.sha256
if [[ "$local_update" == 1 && -f "$installed_app/$routing_stamp" && "$(cat "$installed_app/$routing_stamp")" == "$routing_id" ]]; then
    cp "$installed_app/$routing_binary" "$APP/$routing_binary"
else
    xcrun swiftc "${routing_flags[@]}" "${routing_sources[@]}" -o "$APP/$routing_binary"
    codesign --force --options runtime --sign "$SIGNING_IDENTITY" --identifier local.tango.macbglive.TactoraProxyGuard "$APP/$routing_binary"
fi
printf '%s\n' "$routing_id" > "$APP/$routing_stamp"
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -parse-as-library -O \
    Sources/WallpaperApp/{ProxyUpdateLease,UpdateTransaction,UpdatePackage}.swift Sources/Updater/main.swift -o "$APP/Contents/MacOS/TactoraUpdater"
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -parse-as-library -O Sources/ProxyRunner/main.swift -o "$APP/Contents/MacOS/TactoraProxyRunner"
for tool in mihomo TactoraProxyRunner TactoraUpdater; do
    codesign --force --sign "$SIGNING_IDENTITY" --identifier "local.tango.macbglive.$tool" "$APP/Contents/MacOS/$tool"
done
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -parse-as-library -O -whole-module-optimization "${proxy_flags[@]}" Sources/WallpaperCore/*.swift Sources/ToolCore/*.swift Sources/WallpaperApp/*.swift -o "$APP/Contents/MacOS/Tactora"
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -parse-as-library -O Sources/ToolCore/KeyboardControl.swift Sources/ToolCore/ToolFeatures.swift Sources/ToolCore/KeyboardHelperProtocol.swift Sources/WallpaperApp/KeyboardManager.swift Sources/WallpaperApp/KeyboardHelperBridge.swift Sources/KeyboardHelper/main.swift -o "$APP/Contents/MacOS/TactoraKeyboardHelper"
mkdir -p "$APP/Contents/Library/LaunchDaemons"
xcrun swiftc -target "$(uname -m)-apple-macos13.0" -parse-as-library -O \
    Sources/WallpaperApp/ProxyTunProtocol.swift Sources/ProxyTunHelper/*.swift -o "$APP/Contents/MacOS/TactoraProxyTunHelper"
cp Resources/LaunchDaemons/local.tango.macbglive.proxy-{system,tun}.plist "$APP/Contents/Library/LaunchDaemons/"
codesign --force --options runtime --sign "$SIGNING_IDENTITY" --identifier local.tango.macbglive.proxy-tun "$APP/Contents/MacOS/TactoraProxyTunHelper"
cp Resources/LaunchDaemons/local.tango.macbglive.keyboard-helper.plist "$APP/Contents/Library/LaunchDaemons/"
codesign --force --sign "$SIGNING_IDENTITY" --identifier local.tango.macbglive.keyboard-helper "$APP/Contents/MacOS/TactoraKeyboardHelper"
# Version the helper independently. Only reuse a verified local installation
# with the same signing identity, sources, launch policy, architecture and SDK.
fan_plist=Resources/LaunchDaemons/local.tango.macbglive.fan-helper.plist
fan_sources=(Sources/ToolCore/{FanControl,FanSMC,FanHelperProtocol}.swift Sources/FanHelper/main.swift)
fan_flags=(-target "$(uname -m)-apple-macos13.0" -parse-as-library -O)
fan_id=$(
    { printf '%s\n' "${fan_flags[@]}" "$SIGNING_IDENTITY"; xcrun swiftc --version; xcrun --show-sdk-version
      shasum -a 256 "${fan_sources[@]}" "$fan_plist"; } | shasum -a 256 | cut -d' ' -f1
)
fan_binary=Contents/MacOS/TactoraFanHelper
fan_stamp=Contents/Resources/FanHelper.sha256
if [[ "$local_update" == 1 && -f "$installed_app/$fan_stamp" && "$(cat "$installed_app/$fan_stamp")" == "$fan_id" ]]; then
    cp "$installed_app/$fan_binary" "$APP/$fan_binary"
    echo 'Reused verified fan helper'
else
    xcrun swiftc "${fan_flags[@]}" "${fan_sources[@]}" -o "$APP/$fan_binary"
    codesign --force --sign "$SIGNING_IDENTITY" --identifier local.tango.macbglive.fan-helper "$APP/$fan_binary"
fi
printf '%s\n' "$fan_id" > "$APP/$fan_stamp"
cp "$fan_plist" "$APP/Contents/Library/LaunchDaemons/"

xcrun swiftc Sources/WallpaperApp/ToolIcon.swift scripts/icon.swift -o .build/icon-builder
.build/icon-builder .build/AppIcon.iconset
iconutil -c icns .build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cp Resources/Info.plist "$APP/Contents/Info.plist"
SIGNING_IDENTITY="$SIGNING_IDENTITY" bash scripts/build-ime.sh "$APP"
# Default designated requirement is certificate-bound for a real signing identity.
# Never replace it with an identifier-only requirement (which would weaken trust).
codesign --force --options runtime --sign "$SIGNING_IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
if [[ "$local_update" == 1 ]]; then
    bash scripts/check-upgrade-identity.sh "$installed_app" "$APP"
fi
printf 'Built: %s/%s\n' "$PWD" "$APP"
