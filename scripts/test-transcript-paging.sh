#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
# Checks that drawing only the newest transcript rows matches grouping the whole history.
# Reads saved chats (read-only). Needs a built tree: xcodebuild -scheme Chatterbox -derivedDataPath build/DerivedData build
set -euo pipefail
cd "$(dirname "$0")/.."
products=build/DerivedData/Build/Products/Debug
test_dir=$(mktemp -d /tmp/chatterbox-paging.XXXXXX)
trap 'rm -rf "$test_dir"' EXIT
export CHATTERBOX_DATA_DIR="$test_dir/data" CHATTERBOX_HOST_DIR="$test_dir/host" CHATTERBOX_COMPANION_PORT=0
compile_mac_engine_test --release "$test_dir/test" tests/transcript-paging/main.swift
"$test_dir/test" "$@"
