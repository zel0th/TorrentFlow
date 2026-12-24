#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d "${TMPDIR:-/tmp/}TorrentFlow-tracker-tests.XXXXXX")"
SERVER_PID=""
trap 'if [[ -n "$SERVER_PID" ]]; then kill "$SERVER_PID" 2>/dev/null || true; fi; rm -rf "$OUT"' EXIT
mkdir -p "$OUT/cache"
swiftc -parse-as-library -swift-version 6 -module-cache-path "$OUT/cache" \
  "$ROOT/Sources/TorrentFlow/TrackerSearchPolicy.swift" "$ROOT/Sources/TorrentFlow/TrackerWebConfiguration.swift" \
  "$ROOT/Tests/TrackerSearchTests.swift" -framework WebKit -framework Network -framework AppKit \
  -o "$OUT/tracker-search-tests"
python3 "$ROOT/Tests/TrackerFixtures/metadata_server.py" "$OUT/fixture-port" &
SERVER_PID=$!
for _ in {1..100}; do
  [[ -s "$OUT/fixture-port" ]] && break
  sleep 0.1
done
[[ -s "$OUT/fixture-port" ]]
"$OUT/tracker-search-tests" "$ROOT" "$(cat "$OUT/fixture-port")"
