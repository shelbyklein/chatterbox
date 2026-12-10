#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
products=build/DerivedData/Build/Products/Debug
test_dir=$(mktemp -d /tmp/chatterbox-a2ui.XXXXXX)
trap 'rm -rf "$test_dir"' EXIT
compile_mac_engine_test "$test_dir/test" tests/a2ui/main.swift
"$test_dir/test"
