#!/bin/bash
# The Desk, as the service runs it: built like chatterboxd (CHATTERBOX_HEADLESS), with a
# stand-in for each started request's first message, so no agent ever starts.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
python3 tests/desk/cli.py
fixture=$(mktemp -d /tmp/chatterbox-test-desk.XXXXXX)
trap 'echo "Desk test artifacts: $fixture"' EXIT
# The service's own files, but its main.swift: the test is the program.
compile_daemon_engine_test "$fixture/test" tests/desk/main.swift
mkdir -p "$fixture/data"
CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_HOST_DIR="$fixture/host" CHATTERBOX_PREFERENCES_SUITE="chatterbox.desk.$(basename "$fixture")" \
 CHATTERBOX_COMPANION_PORT=0 CHATTERBOX_CONNECTOR_PORT=0 CHATTERBOX_TEST_TRUST_UI=1 "$fixture/test"
