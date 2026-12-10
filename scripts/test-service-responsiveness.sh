#!/bin/bash
# The service's main thread stays responsive while a very long session streams: each save's
# main-thread time, and how fast the phone's and the Mac's list requests are answered meanwhile.
# BENCH_ROWS (20000), BENCH_SECONDS (8); BENCH_ENFORCE=0 only reports.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
task_dir=$(mktemp -d /tmp/chatterbox-test-responsiveness.XXXXXX)
export CHATTERBOX_DATA_DIR="$task_dir/data" CHATTERBOX_HOST_DIR="$task_dir/host"
export CHATTERBOX_HOST_NOTIFY=0 CHATTERBOX_COMPANION_PORT=19661
export CHATTERBOX_PREFERENCES_SUITE="chatterbox.responsiveness.$(basename "$task_dir")"
export BENCH_ENFORCE="${BENCH_ENFORCE:-1}"
trap 'defaults delete "$CHATTERBOX_PREFERENCES_SUITE" >/dev/null 2>&1 || true; echo "Responsiveness artifacts: $task_dir"' EXIT
mkdir -p "$CHATTERBOX_DATA_DIR" build/DerivedData/Build/Products/Debug
defaults write "$CHATTERBOX_PREFERENCES_SUITE" companionEnabled -bool true
# The service's own sources, with the benchmark in place of its main.swift.
# Optimized, as the installed service is.
compile_daemon_engine_test --release build/DerivedData/Build/Products/Debug/service-responsiveness tests/service-responsiveness/main.swift
build/DerivedData/Build/Products/Debug/service-responsiveness 2>"$task_dir/service.log"
