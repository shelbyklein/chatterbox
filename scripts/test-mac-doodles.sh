#!/bin/bash
# Doodles in the Mac window (plans/doodles-mac.md): its model over two real services, a pretend
# MacBook and Studio, and what the page and an open doodle look like, side by side.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-doodles.XXXXXX)
suite="chatterbox.mac-doodles.$(basename "$fixture")"
trap 'echo "Mac doodles artifacts: $fixture"; for s in mine theirs window pictures app; do defaults delete "$suite.$s" >/dev/null 2>&1 || true; done' EXIT
products=build/DerivedData/Build/Products/Debug
if [[ ! -f "$products/Chatterbox.app/Contents/Resources/Assets.car" ]]; then
  xcodebuild -project Chatterbox.xcodeproj -scheme Chatterbox -configuration Debug -derivedDataPath build/DerivedData -quiet build
fi
compile_mac_engine_test "$fixture/test" tests/mac-doodles/main.swift
./scripts/build-chatterbox-daemon.sh
cp build/runtime/chatterboxd "$fixture/chatterboxd"
cp -R tests/mac-doodles/samples "$fixture/samples"
/usr/bin/python3 -I "$fixture/samples/make-poster-wall.py" "$fixture/samples/poster-wall.html"
cp "$products/Chatterbox.app/Contents/Resources/Assets.car" "$fixture/Assets.car"
mkdir -p "$fixture/one" "$fixture/two"
export DOODLE_SUITE="$suite" DOODLE_SAMPLES="$fixture/samples" DOODLE_SERVICE="$fixture/chatterboxd" CHATTERBOX_COMPANION_PORT=0
export CHATTERBOX_HOST_NOTIFY=0 CHATTERBOX_HOST_IDLE_SECONDS=1 CHATTERBOX_TEST_DISABLE_COMPUTER=1
CHATTERBOX_LEGACY_RUNTIME=1 CHATTERBOX_PREFERENCES_SUITE="$suite.app" CHATTERBOX_DATA_DIR="$fixture/one" "$fixture/test" services "$fixture/one" > "$fixture/services.log" 2>&1 & services=$!
rc=0
CHATTERBOX_LEGACY_RUNTIME=1 CHATTERBOX_PREFERENCES_SUITE="$suite.app" CHATTERBOX_DATA_DIR="$fixture/two" "$fixture/test" pictures "$fixture/two" || rc=1
wait "$services" || rc=1
cat "$fixture/services.log"
exit $rc
