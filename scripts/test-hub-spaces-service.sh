#!/bin/bash
# The phone's New Space on the background service: POST /v1/hubs/<id>/spaces (tests/hub-spaces-service).
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-hub-spaces.XXXXXX)
trap 'echo "Hub Spaces test artifacts: $fixture"' EXIT
compile_daemon_engine_test "$fixture/test" tests/hub-spaces-service/main.swift
CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_PREFERENCES_SUITE="chatterbox.hub-spaces.$(basename "$fixture")" CHATTERBOX_COMPANION_PORT=0 "$fixture/test"
