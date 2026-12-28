#!/bin/bash
# A Space's main thread on the background service (plans/space-main-thread.md): the mark,
# STATUS.md, what each thread is told, Start Fresh, the phone's routes and `tell --main`.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-space-main.XXXXXX)
trap 'echo "Space main thread test artifacts: $fixture"' EXIT
export CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_HOST_DIR="$fixture/host"
export CHATTERBOX_HOST_BINARY="$PWD/build/DerivedData/Build/Products/Debug/Chatterbox.app/Contents/Helpers/ChatterboxHost.app/Contents/MacOS/ChatterboxHost"
export CHATTERBOX_HOST_NOTIFY=0 CHATTERBOX_HOST_IDLE_SECONDS=1 CHATTERBOX_HOST_DETACHED_IDLE_SECONDS=1
export FAKE_PROVIDER="$PWD/tests/fixtures/fake-provider.py"
[[ -x "$CHATTERBOX_HOST_BINARY" ]] || { echo "No ChatterboxHost at $CHATTERBOX_HOST_BINARY: build the Mac app first." >&2; exit 1; }
mkdir -p "$CHATTERBOX_DATA_DIR"
compile_daemon_engine_test "$fixture/test" tests/space-main/main.swift
CHATTERBOX_PREFERENCES_SUITE="chatterbox.space-main.$(basename "$fixture")" CHATTERBOX_COMPANION_PORT=0 "$fixture/test"
