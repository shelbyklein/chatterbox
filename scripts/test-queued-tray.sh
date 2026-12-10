#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
products=build/DerivedData/Build/Products/Debug
test_dir=$(mktemp -d /tmp/chatterbox-queued-tray.XXXXXX)
trap 'rm -rf "$test_dir"' EXIT
compile_mac_engine_test "$test_dir/test" tests/queued-tray/main.swift
mkdir -p build/test-logs; "$test_dir/test" "$PWD/build/test-logs"
