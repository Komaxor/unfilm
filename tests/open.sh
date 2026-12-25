#!/bin/bash
# Copyright (C) 2026 Mark Ambrus
# SPDX-License-Identifier: GPL-3.0-only
#
# Checks that the app from the disk image opens its window.
# Usage: bash tests/open.sh Unfilm.dmg
set -euo pipefail
dmg="$1"
work="$(mktemp -d)"
pid=""
finish() {
  if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi
  hdiutil detach -quiet "$work/disk" 2>/dev/null || true
  rm -rf "$work"
}
trap finish EXIT

mkdir "$work/disk"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/disk" "$dmg"
cp -R "$work/disk/Unfilm.app" "$work/"
codesign --verify --strict "$work/Unfilm.app"
lipo -archs "$work/Unfilm.app/Contents/MacOS/Unfilm"

"$work/Unfilm.app/Contents/MacOS/Unfilm" &
pid=$!
cat > "$work/window.swift" <<'SWIFT'
import CoreGraphics
import Foundation
let pid = Int(CommandLine.arguments[1])!
for _ in 0..<60 {
    if kill(pid_t(pid), 0) != 0 { print("The app stopped"); exit(1) }
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in all where w[kCGWindowOwnerPID as String] as? Int == pid {
        let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
        if let width = b["Width"], let height = b["Height"], width >= 700, height >= 520 {
            print("The window is open, \(Int(width)) x \(Int(height))")
            exit(0)
        }
    }
    usleep(500_000)
}
print("No window appeared")
exit(1)
SWIFT
swiftc -suppress-warnings "$work/window.swift" -o "$work/window"
"$work/window" "$pid"
sleep 3
kill -0 "$pid"
echo "The app is running"
