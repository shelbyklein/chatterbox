#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
products=build/DerivedData/Build/Products/Debug
test_dir=$(mktemp -d /tmp/chatterbox-account-usage.XXXXXX)
trap 'rm -rf "$test_dir"' EXIT
compile_mac_engine_test "$test_dir/test" tests/account-usage/main.swift
cp "$products/Chatterbox.app/Contents/Resources/Assets.car" "$test_dir/Assets.car" 2>/dev/null || true
mkdir -p build/test-logs; "$test_dir/test" "$PWD/build/test-logs/account-usage.png"
