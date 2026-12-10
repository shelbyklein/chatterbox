#!/bin/bash
# Automations from the phone, as the service runs them: built like chatterboxd
# (CHATTERBOX_HEADLESS), with a stand-in for each run's session, so no agent ever starts.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-automation-routines.XXXXXX)
trap 'echo "Automation routines test artifacts: $fixture"' EXIT
# The service's own files, but its main.swift: the test is the program.
compile_daemon_engine_test "$fixture/test" tests/automation-routines/main.swift
mkdir -p "$fixture/data"
CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_HOST_DIR="$fixture/host" CHATTERBOX_PREFERENCES_SUITE="chatterbox.automations.$(basename "$fixture")" \
 CHATTERBOX_COMPANION_PORT=0 CHATTERBOX_CONNECTOR_PORT=0 CHATTERBOX_TEST_TRUST_UI=1 "$fixture/test"
