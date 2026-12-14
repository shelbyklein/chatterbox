#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-recovery.XXXXXX)
mkdir -p "$fixture/data" build/DerivedData/Build/Products/Debug
binary=build/DerivedData/Build/Products/Debug/recently-deleted-tests
compile_daemon_engine_test "$binary" tests/recently-deleted/main.swift
CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_HOST_DIR="$fixture/host" CHATTERBOX_PREFERENCES_SUITE="chatterbox.recovery.$(basename "$fixture")" \
 CHATTERBOX_COMPANION_PORT=0 CHATTERBOX_CONNECTOR_PORT=0 CHATTERBOX_TEST_TRUST_UI=1 "$binary"
