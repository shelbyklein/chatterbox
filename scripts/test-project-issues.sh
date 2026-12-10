#!/bin/bash
# Project issue boards (plans/project-issues.md), as the service runs them: built like chatterboxd,
# with a stand-in for a started issue's first message, so no agent ever starts.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-issues.XXXXXX)
trap 'echo "Issue board test artifacts: $fixture"' EXIT
# The service's own files, but its main.swift: the test is the program.
compile_daemon_engine_test "$fixture/test" tests/project-issues/main.swift
mkdir -p "$fixture/data"
CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_HOST_DIR="$fixture/host" CHATTERBOX_PREFERENCES_SUITE="chatterbox.issues.$(basename "$fixture")" \
 CHATTERBOX_COMPANION_PORT=0 CHATTERBOX_CONNECTOR_PORT=0 CHATTERBOX_TEST_TRUST_UI=1 "$fixture/test"
