#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-hubs.XXXXXX)
products=build/DerivedData/Build/Products/Debug
export CHATTERBOX_LEGACY_RUNTIME=1
compile_mac_engine_test "$products/hubs-tests" tests/hubs/main.swift
CHATTERBOX_PREFERENCES_SUITE="chatterbox.test.hubs.$(basename "$fixture")" CHATTERBOX_DATA_DIR="$fixture" "$products/hubs-tests"
mkdir -p build/test-logs
cp -f "$fixture/hubs-view.png" build/test-logs/hubs-view.png 2>/dev/null || true
cp -f "$fixture"/space-*.png build/test-logs/ 2>/dev/null || true
printf 'Hubs test artifacts: %s\n' "$fixture"
