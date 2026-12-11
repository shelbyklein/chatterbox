#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-context-tags.XXXXXX)
products=build/DerivedData/Build/Products/Debug
export CHATTERBOX_LEGACY_RUNTIME=1
compile_mac_engine_test "$products/context-tags-tests" tests/context-tags/main.swift
CHATTERBOX_PREFERENCES_SUITE="chatterbox.test.contexttags.$(basename "$fixture")" CHATTERBOX_DATA_DIR="$fixture" "$products/context-tags-tests"
mkdir -p build/test-logs
cp -f "$fixture/context-tags-settings.png" build/test-logs/context-tags-settings.png 2>/dev/null || true
printf 'Context Tags test artifacts: %s\n' "$fixture"
