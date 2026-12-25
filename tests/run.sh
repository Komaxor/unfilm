#!/bin/bash
# Copyright (C) 2026 Mark Ambrus
# SPDX-License-Identifier: GPL-3.0-only
#
# On Linux, only the tracking tests run.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
flags=(-O -swift-version 5 -suppress-warnings)
swiftc "${flags[@]}" Sources/Core.swift Sources/Edges.swift tests/Scene.swift tests/main.swift -o "$out/tests"
"$out/tests"
if [ "$(uname)" = Darwin ]; then
  swiftc "${flags[@]}" -parse-as-library Sources/Core.swift Sources/Edges.swift Sources/Video.swift tests/Scene.swift tests/VideoTest.swift -o "$out/video"
  "$out/video"
fi
