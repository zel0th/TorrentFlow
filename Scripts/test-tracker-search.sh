#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d "${TMPDIR:-/tmp/}TorrentFlow-tracker-tests.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT
mkdir -p "$OUT/cache"
swiftc -parse-as-library -swift-version 6 -module-cache-path "$OUT/cache" \
  "$ROOT/Sources/TorrentFlow/TrackerSearchPolicy.swift" "$ROOT/Sources/TorrentFlow/TrackerWebConfiguration.swift" \
  "$ROOT/Tests/TrackerSearchTests.swift" -framework WebKit -framework Network -framework AppKit \
  -o "$OUT/tracker-search-tests"
"$OUT/tracker-search-tests" "$ROOT"
