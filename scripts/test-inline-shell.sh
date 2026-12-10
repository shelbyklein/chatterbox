#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
# Stress-tests "!" shell commands: bounded output, Stop/shutdown killing the process tree,
# and normal commands. Uses an isolated data dir; builds the engine library into /tmp.
# Needs a prior `xcodebuild -scheme Chatterbox -derivedDataPath build/DerivedData build` (for SwiftTerm).
set -euo pipefail
cd "$(dirname "$0")/.."
task_dir=$(mktemp -d /tmp/chatterbox-inline-shell.XXXXXX)
export CHATTERBOX_DATA_DIR="$task_dir/data"
export CHATTERBOX_HOST_DIR="$task_dir/host"
export CHATTERBOX_COMPANION_PORT=47421
mkdir -p "$CHATTERBOX_DATA_DIR"
compile_mac_engine_test "$task_dir/inline-shell-test" tests/inline-shell/main.swift
"$task_dir/inline-shell-test"
echo "Inline shell test artifacts: $task_dir"
