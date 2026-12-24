#!/bin/bash
# Read-only verification after a local build or update.
set -euo pipefail
expected="$HOME/Applications/方寸.app"
indexed=$(mdfind 'kMDItemCFBundleIdentifier == "local.tango.macbglive"')
registered=$(xcrun swift -e '
import AppKit
for url in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: "local.tango.macbglive") {
    print(url.standardizedFileURL.path)
}')
if [[ ! -d "$expected" || "$indexed" != "$expected" || "$registered" != "$expected" ]]; then
    printf 'Expected only %s\nSpotlight:\n%s\nLaunch Services:\n%s\n' "$expected" "$indexed" "$registered" >&2
    exit 1
fi
printf 'PASS: Spotlight and Launch Services list only %s\n' "$expected"
