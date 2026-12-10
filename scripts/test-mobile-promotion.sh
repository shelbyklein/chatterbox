#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-promotion.XXXXXX)
trap 'echo "Promotion test artifacts: $fixture"' EXIT
compile_daemon_engine_test "$fixture/test" tests/mobile-promotion/main.swift
CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_PREFERENCES_SUITE="chatterbox.promotion.$(basename "$fixture")" CHATTERBOX_COMPANION_PORT=0 "$fixture/test"
