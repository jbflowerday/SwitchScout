#!/bin/bash
# Regenerates Resources/AppIcon.icns using the same RJ45 drawing as the menu bar icon.
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
cp scripts/make-icon.swift "$TMP/main.swift"
swiftc "$TMP/main.swift" Sources/SwitchScout/EthernetIcon.swift -o "$TMP/make-icon"
"$TMP/make-icon"
rm -rf "$TMP"
