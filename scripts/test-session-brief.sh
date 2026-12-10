#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
task_dir=$(mktemp -d /tmp/chatterbox-session-brief.XXXXXX)
export CHATTERBOX_DATA_DIR="$task_dir/data" CHATTERBOX_HOST_DIR="$task_dir/host"
export CHATTERBOX_HOST_BINARY="$PWD/build/DerivedData/Build/Products/Debug/Chatterbox.app/Contents/Helpers/ChatterboxHost.app/Contents/MacOS/ChatterboxHost"
export CHATTERBOX_HOST_NOTIFY=0 CHATTERBOX_HOST_IDLE_SECONDS=1 CHATTERBOX_HOST_DETACHED_IDLE_SECONDS=1
export FAKE_PROVIDER="$PWD/tests/fixtures/fake-provider.py"
# The agents' own configs: an empty home, so no real MCP servers count.
export CHATTERBOX_TOOLS_HOME="$task_dir/home"
mkdir -p "$CHATTERBOX_DATA_DIR" "$CHATTERBOX_TOOLS_HOME"
compile_daemon_engine_test "$task_dir/core" tests/session-brief/core.swift
"$task_dir/core"
