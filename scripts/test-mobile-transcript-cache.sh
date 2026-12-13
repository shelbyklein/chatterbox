#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/DerivedData/Build/Products/Debug
fixture=$(mktemp -d "$PWD/build/mobile-transcript-cache.XXXXXX")
trap 'rm -rf "$fixture"' EXIT
export CHATTERBOX_TEST_TRANSCRIPT_CACHE="$fixture/Transcripts"
binary=build/DerivedData/Build/Products/Debug/mobile-transcript-cache-tests
swiftc -parse-as-library -D DEBUG Core/Shared/Flavor.swift Core/Shared/CompanionAPI.swift \
  Core/ChatterboxMobile/MobileTranscriptCache.swift tests/mobile-transcript-cache/main.swift -o "$binary"
"$binary"
