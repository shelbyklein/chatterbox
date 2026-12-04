#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
set -euo pipefail
cd "$(dirname "$0")/.."

task_dir=$(mktemp -d /tmp/chatterbox-test-lazy-startup.XXXXXX)
trap 'echo "Lazy-daemon-startup artifacts: $task_dir"; defaults delete "$CHATTERBOX_PREFERENCES_SUITE" >/dev/null 2>&1 || true' EXIT

export CHATTERBOX_DATA_DIR="$task_dir/data"
export CHATTERBOX_HOST_DIR="$task_dir/host"
export CHATTERBOX_PREFERENCES_SUITE="com.shelbyklein.Chatterbox.lazy-startup.$RANDOM.$$"
export CHATTERBOX_COMPANION_PORT="$(free_port)"
export CHATTERBOX_CONNECTOR_PORT="$(free_port)"
export CHATTERBOX_HOST_NOTIFY=0
export CHATTERBOX_TEST_TRUST_UI=1
export CHATTERBOX_TEST_DISABLE_COMPUTER=1
export FAKE_PROVIDER="$PWD/tests/fixtures/fake-provider.py"
mkdir -p "$CHATTERBOX_DATA_DIR" "$CHATTERBOX_HOST_DIR"

if [[ "${LAZY_DAEMON_SKIP_BUILD:-0}" != 1 ]]; then
  ./scripts/build-chatterbox-daemon.sh
fi
export CHATTERBOX_DAEMON_BIN="$PWD/build/runtime/chatterboxd"

mkdir -p build/DerivedData/Build/Products/Debug
harness=build/DerivedData/Build/Products/Debug/lazy-daemon-startup-tests
swiftc -Onone -o "$harness" tests/lazy-daemon-startup/main.swift
"$harness"
