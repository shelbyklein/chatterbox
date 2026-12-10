#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
products=build/DerivedData/Build/Products/Debug
test_dir=$(mktemp -d /tmp/chatterbox-turn-outputs.XXXXXX)
trap 'rm -rf "$test_dir"' EXIT
export CHATTERBOX_DATA_DIR="$test_dir/data" CHATTERBOX_PREFERENCES_SUITE="chatterbox.turnoutputs.$(basename "$test_dir")"; mkdir -p "$CHATTERBOX_DATA_DIR"
compile_mac_engine_test "$test_dir/test" tests/turn-outputs/main.swift
mkdir -p build/test-logs; "$test_dir/test" "$PWD/build/test-logs/made-this-turn.png"
