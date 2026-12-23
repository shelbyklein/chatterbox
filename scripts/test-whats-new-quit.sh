#!/bin/bash
# The Mac app can quit (and so update) with the What's New note open (tests/whats-new-quit).
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-whats-new.XXXXXX)
export CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_PREFERENCES_SUITE="chatterbox.whats-new.$(basename "$fixture")"
compile_mac_engine_test "$fixture/test" tests/whats-new-quit/main.swift
note=$("$fixture/test" note || true); other=$("$fixture/test" other || true)
[[ "$note" == QUIT ]] || { echo "FAIL: with the What's New note open, quitting gave: $note"; exit 1; }
echo "PASS: the app quits with the What's New note open"
[[ "$other" == "STILL OPEN" ]] || { echo "FAIL: with another sheet open, quitting gave: $other"; exit 1; }
echo "PASS: another sheet still holds it open"
