#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-/tmp/chatterbox-fade-proof}"
fixture=$(mktemp -d /tmp/chatterbox-columns.XXXXXX)
trap 'cp "$fixture"/*.png "$out/" 2>/dev/null || true; rm -rf "$fixture"' EXIT
mkdir -p "$out"
swiftc Chatterbox/Views/ChatSwitchTransition.swift tests/chat-switch/Coordinator.swift -o "$fixture/policy"
"$fixture/policy"
/usr/bin/python3 scripts/lib/project-chat-fixture.py "$fixture" /tmp/chatterbox-chat-switch-fixture-last
export CHATTERBOX_DATA_DIR="$fixture" CHATTERBOX_HOST_DIR="$fixture/host"
CHATTERBOX_COMPANION_PORT=$(free_port)
export CHATTERBOX_COMPANION_PORT
compile_mac_engine_test "$fixture/test" tests/chat-switch/main.swift tests/support/ProjectChats.swift
cp "$fixture/test" "$out/test-bin"
"$fixture/test"
cp "$fixture"/*.png "$out/"
