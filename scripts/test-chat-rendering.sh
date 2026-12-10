#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d /tmp/chatterbox-render.XXXXXX)
trap 'echo "Regression artifacts: $test_dir"' EXIT
export CHATTERBOX_DATA_DIR="$test_dir/data"
export CHATTERBOX_HOST_DIR="$test_dir/host"
export CHATTERBOX_COMPANION_PORT=0
mkdir -p "$CHATTERBOX_DATA_DIR"
compile_mac_engine_test "$test_dir/test" tests/chat-rendering/main.swift
"$test_dir/test"
