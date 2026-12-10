#!/bin/bash
# Tags in the service (tests/tags-service): the Mac's metadata op sets them, and they show at
# once in the socket's list and the phone's /v1/chats (both cached by revision) and on disk.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
task_dir=$(mktemp -d /tmp/chatterbox-test-tags-service.XXXXXX)
export CHATTERBOX_DATA_DIR="$task_dir/data" CHATTERBOX_HOST_DIR="$task_dir/host"
export CHATTERBOX_HOST_NOTIFY=0 CHATTERBOX_COMPANION_PORT=19662 CHATTERBOX_TEST_TRUST_UI=1
export CHATTERBOX_PREFERENCES_SUITE="chatterbox.tags-service.$(basename "$task_dir")"
trap 'defaults delete "$CHATTERBOX_PREFERENCES_SUITE" >/dev/null 2>&1 || true; echo "Tags service artifacts: $task_dir"' EXIT
mkdir -p "$CHATTERBOX_DATA_DIR" build/DerivedData/Build/Products/Debug
defaults write "$CHATTERBOX_PREFERENCES_SUITE" companionEnabled -bool true
# The service's own sources, with the test in place of its main.swift.
compile_daemon_engine_test build/DerivedData/Build/Products/Debug/tags-service-tests tests/tags-service/main.swift
build/DerivedData/Build/Products/Debug/tags-service-tests 2>"$task_dir/service.log"
