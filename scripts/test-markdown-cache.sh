#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
# Checks the markdown/path-link caches against the uncached functions, and times them.
# Needs a built tree: xcodebuild -scheme Chatterbox -derivedDataPath build/DerivedData build
set -euo pipefail
cd "$(dirname "$0")/.."
products=build/DerivedData/Build/Products/Debug
test_dir=$(mktemp -d /tmp/chatterbox-mdcache.XXXXXX)
trap 'echo "Test artifacts: $test_dir"' EXIT
export CHATTERBOX_MDCACHE_DIR="$test_dir"
compile_mac_engine_test "$test_dir/test" tests/markdown-cache/main.swift
"$test_dir/test"
