#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/torrentflow-workload.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT
"${CXX:-c++}" -std=c++17 -Wall -Wextra -Werror "$ROOT/Tests/WorkloadTests.cpp" -o "$OUT/workload-cpp"
"$OUT/workload-cpp"
if command -v swiftc >/dev/null; then
 swiftc -swift-version 6 -parse-as-library "$ROOT/Sources/TorrentFlow/Workload.swift" "$ROOT/Tests/WorkloadTests.swift" -o "$OUT/workload-swift"
 "$OUT/workload-swift"
elif [ "$(uname -s)" = 'Darwin' ]; then
 echo 'Missing native Swift toolchain' >&2; exit 1
else
 echo 'SKIP Swift tests: no Swift toolchain'
fi
if [ "$(uname -s)" = 'Darwin' ]; then
 clang++ -std=c++17 -O1 -fobjc-arc -mmacosx-version-min=27.0 -DTORRENT_ABI_VERSION=2 -DTORRENT_USE_RTC=0 -DTORRENT_USE_LIBCRYPTO=1 -DTORRENT_USE_OPENSSL=1 -DTORRENT_SSL_PEERS=1 \
   -I"$ROOT/Vendor/include" -I"$ROOT/Sources/TorrentBridge/include" \
   "$ROOT/Sources/TorrentBridge/TorrentBridge.mm" "$ROOT/Tests/QueueIntegration.mm" \
   -L"$ROOT/Vendor/lib" -ltorrent-rasterbar -lssl -lcrypto -framework Foundation -framework Security -framework SystemConfiguration \
   -o "$OUT/queue-tests"
 "$OUT/queue-tests" "$OUT/fixture"
else
 echo 'SKIP native integration test: macOS and bundled libtorrent required'
fi
