#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-image-review.XXXXXX)
products=build/DerivedData/Build/Products/Debug
mkdir -p "$products"
sed '/@testable import ChatterboxTestEngine$/d' tests/image-review-gallery/main.swift > "$fixture/main.swift"
export CHATTERBOX_LEGACY_RUNTIME=1
compile_mac_engine_test "$products/image-review-tests" tests/image-review-gallery/main.swift
CHATTERBOX_DATA_DIR="$fixture" CHATTERBOX_COMPANION_PORT=0 "$products/image-review-tests"
