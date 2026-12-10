#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
task_dir=$(mktemp -d /tmp/chatterbox-seen-sync.XXXXXX)
export CHATTERBOX_DATA_DIR="$task_dir/data" CHATTERBOX_HOST_DIR="$task_dir/host"
export CHATTERBOX_COMPANION_PORT=0
export CHATTERBOX_PREFERENCES_SUITE="chatterbox.seen-sync.$(basename "$task_dir")"
mkdir -p "$CHATTERBOX_DATA_DIR" build/DerivedData/Build/Products/Debug
compile_daemon_engine_test build/DerivedData/Build/Products/Debug/seen-sync-tests tests/seen-sync/main.swift
build/DerivedData/Build/Products/Debug/seen-sync-tests
printf 'Seen-sync test artifacts: %s\n' "$task_dir"
