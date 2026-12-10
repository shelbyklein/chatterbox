#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-tools-settings.XXXXXX); mkdir -p "$fixture/home"
products=build/DerivedData/Build/Products/Debug
sed '/@testable import ChatterboxTestEngine/d' tests/tools-settings/main.swift > "$fixture/main.swift"
export CHATTERBOX_LEGACY_RUNTIME=1
compile_mac_engine_test "$products/tools-settings-tests" tests/tools-settings/main.swift
CHATTERBOX_PREFERENCES_SUITE=chatterbox.test.toolssettings CHATTERBOX_TOOLS_HOME="$fixture/home" CHATTERBOX_DATA_DIR="$fixture" "$products/tools-settings-tests"
