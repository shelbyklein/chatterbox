#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-history-on-scroll.XXXXXX)
products=build/DerivedData/Build/Products/Debug
sed '/@testable import Chatterbox$/d' tests/history-on-scroll/main.swift > "$fixture/main.swift"
export CHATTERBOX_LEGACY_RUNTIME=1
compile_mac_engine_test "$products/history-loading-tests" tests/history-on-scroll/main.swift
mkdir -p design/lazy-session-loading
CHATTERBOX_DATA_DIR="$fixture" CHATTERBOX_COMPANION_PORT=0 \
  HISTORY_CAPTURE="$PWD/design/lazy-session-loading/manual-history.png" "$products/history-loading-tests"
