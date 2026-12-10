#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-sidechat.XXXXXX)
products=build/DerivedData/Build/Products/Debug
sed '/@testable import Chatterbox$/d' tests/sidechat/main.swift > "$fixture/main.swift"
export CHATTERBOX_LEGACY_RUNTIME=1
compile_mac_engine_test "$products/sidechat-tests" tests/sidechat/main.swift
CHATTERBOX_DATA_DIR="$fixture" CHATTERBOX_COMPANION_PORT=0 CHATTERBOX_TEST_SIDEBAR_ONLY=280 "$products/sidechat-tests"
