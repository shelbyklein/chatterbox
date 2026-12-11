#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-chat-categories.XXXXXX)
products=build/DerivedData/Build/Products/Debug
export CHATTERBOX_LEGACY_RUNTIME=1
compile_mac_engine_test "$products/chat-categories-tests" tests/chat-categories/main.swift
CHATTERBOX_PREFERENCES_SUITE="chatterbox.test.chatcats.$(basename "$fixture")" CHATTERBOX_DATA_DIR="$fixture" "$products/chat-categories-tests"
