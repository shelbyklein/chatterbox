#!/bin/bash
# The always-on Desk (plans/always-on-desk.md): its inbox, built as the service builds it.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
node tests/desk-inbox/outlook.js
fixture=$(mktemp -d /tmp/chatterbox-test-desk-inbox.XXXXXX)
trap 'echo "Desk inbox test artifacts: $fixture"' EXIT
compile_daemon_engine_test "$fixture/test" tests/desk-inbox/main.swift
mkdir -p "$fixture/data"
CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_HOST_DIR="$fixture/host" CHATTERBOX_PREFERENCES_SUITE="chatterbox.deskinbox.$(basename "$fixture")" "$fixture/test"
