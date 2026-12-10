#!/bin/bash
# HostFrameReader: frames split across chunks, and one huge line read in linear time.
source "$(dirname "$0")/lib/test-hygiene.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
products=build/DerivedData/Build/Products/Debug
mkdir -p "$products"
swiftc -O -o "$products/host-frame-tests" \
  Core/Chatterbox/Support/JSON.swift Core/Chatterbox/Support/HostProtocol.swift Core/Shared/Flavor.swift \
  tests/host-frames/main.swift
"$products/host-frame-tests"
