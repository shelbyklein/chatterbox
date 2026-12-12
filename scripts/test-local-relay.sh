#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
set -euo pipefail
cd "$(dirname "$0")/../relay"
with_build_lock env GOMAXPROCS=2 GOPROXY=off GOTOOLCHAIN=local go test -count=1 -timeout 45s -v .
cd ..
out=build/DerivedData-Dev/relay-invitation-tests
mkdir -p build/DerivedData-Dev
swiftc -D CHATTERBOX_RELAY Core/Shared/Flavor.swift Core/Shared/RelayPairing.swift tests/local-relay/main.swift -o "$out"
"$out"
