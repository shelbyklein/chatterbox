#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
# Empty chats that carry user intent (name, Studio, agent/model) survive a relaunch; blank ones don't.
# Needs a built app first: xcodebuild -scheme Chatterbox -derivedDataPath build/DerivedData build
set -euo pipefail
cd "$(dirname "$0")/.."
products=build/DerivedData/Build/Products/Debug
task_dir=$(mktemp -d /tmp/chatterbox-empty-chat.XXXXXX)
export CHATTERBOX_DATA_DIR="$task_dir/data"
export CHATTERBOX_HOST_DIR="$task_dir/host"
export CHATTERBOX_COMPANION_PORT=47440
mkdir -p "$CHATTERBOX_DATA_DIR" "$CHATTERBOX_HOST_DIR"
compile_mac_engine_test "$task_dir/test" tests/empty-chat-persistence/main.swift
"$task_dir/test"
# A real relaunch: a new process reads back what the first wrote.
"$task_dir/test" --relaunch
echo "Empty chat persistence artifacts: $task_dir"
