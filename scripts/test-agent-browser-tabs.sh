#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-agent-browser-tabs.XXXXXX)
engine_dir=$(./scripts/build-test-engine.sh)
products=build/DerivedData/Build/Products/Debug
swiftc -I "$products" -I "$engine_dir" -L "$engine_dir" -lChatterboxTestEngine -Xlinker -rpath -Xlinker "$engine_dir" -D DEBUG -o "$fixture/test" tests/agent-browser-tabs/main.swift
# Its own browser folder and a closed port: the test never touches the real Agent Browser.
CHATTERBOX_DATA_DIR="$fixture" CHATTERBOX_BROWSER_DIR="$fixture/browser" CHATTERBOX_BROWSER_PORT=1 "$fixture/test" "$fixture"
mkdir -p build/test-logs; cp "$fixture"/*.png build/test-logs/ 2>/dev/null || true
