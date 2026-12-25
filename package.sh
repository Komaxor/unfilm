#!/bin/bash
# Copyright (C) 2026 Mark Ambrus
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")"

bash build.sh --universal --no-open
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
cp -R Unfilm.app "$stage/"
cp LICENSE "$stage/License.txt"
ln -s /Applications "$stage/Applications"

# hdiutil is sometimes busy
for try in 1 2 3; do
  if hdiutil create -quiet -ov -volname Unfilm -srcfolder "$stage" -format UDZO Unfilm.dmg; then break; fi
  if [ "$try" = 3 ]; then echo "The disk image could not be made."; exit 1; fi
  sleep 5
done
echo "Done: $(pwd)/Unfilm.dmg"
