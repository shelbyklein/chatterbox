#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
# Claude task tools (TaskCreate/TaskUpdate/TaskList) mirrored as the chat's plan: deleting
# by id, empty list clears the plan, status/subject/order updates. No live agents.
set -euo pipefail
cd "$(dirname "$0")/.."
products="$PWD/build/DerivedData/Build/Products/Debug"
task_dir=$(mktemp -d /tmp/chatterbox-claude-tasks.XXXXXX)
export CHATTERBOX_DATA_DIR="$task_dir/data"
export CHATTERBOX_HOST_DIR="$task_dir/host"
export CHATTERBOX_COMPANION_PORT=$(free_port)
mkdir -p "$CHATTERBOX_DATA_DIR"
engine_dir=$(./scripts/build-test-engine.sh)
swiftc -I "$engine_dir" -I "$products" -L "$engine_dir" -lChatterboxTestEngine \
  -Xlinker -rpath -Xlinker "$engine_dir" -o "$task_dir/test" tests/claude-tasks/main.swift
"$task_dir/test"
rm -rf "$task_dir"
