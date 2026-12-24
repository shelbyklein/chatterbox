#!/bin/bash
# One version number on every device (tests/app-version): how it's read off What's New, and how
# the service hears it from phones, the Mac app and the other Mac, and tells its own.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
task_dir=$(mktemp -d /tmp/chatterbox-test-app-version.XXXXXX)
export CHATTERBOX_DATA_DIR="$task_dir/data" CHATTERBOX_HOST_DIR="$task_dir/host"
export CHATTERBOX_HOST_NOTIFY=0 CHATTERBOX_COMPANION_PORT=$(free_port) CHATTERBOX_TEST_TRUST_UI=1
export CHATTERBOX_PREFERENCES_SUITE="chatterbox.app-version.$(basename "$task_dir")"
trap 'defaults delete "$CHATTERBOX_PREFERENCES_SUITE" >/dev/null 2>&1 || true; echo "App version artifacts: $task_dir"' EXIT
mkdir -p "$CHATTERBOX_DATA_DIR" build/DerivedData/Build/Products/Debug
defaults write "$CHATTERBOX_PREFERENCES_SUITE" companionEnabled -bool true
# The service's own sources, with the test in place of its main.swift.
compile_daemon_engine_test build/DerivedData/Build/Products/Debug/app-version-tests tests/app-version/main.swift
build/DerivedData/Build/Products/Debug/app-version-tests 2>"$task_dir/service.log"
