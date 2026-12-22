#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/torrentflow-network-test.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT
"${CXX:-c++}" -std=c++17 -Wall -Wextra -Werror "$ROOT/Tests/NetworkProfileTests.cpp" -o "$OUT/network-profile-tests"
"$OUT/network-profile-tests"
