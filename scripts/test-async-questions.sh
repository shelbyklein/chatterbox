#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-async-questions.XXXXXX)
export CHATTERBOX_DATA_DIR="$fixture" CHATTERBOX_HOST_DIR="$fixture/host"
export CHATTERBOX_COMPANION_PORT=$(free_port)
export CHATTERBOX_HOST_BINARY="$PWD/build/DerivedData/Build/Products/Debug/Chatterbox.app/Contents/Helpers/ChatterboxHost.app/Contents/MacOS/ChatterboxHost"
export CHATTERBOX_HOST_NOTIFY=0 CHATTERBOX_HOST_IDLE_SECONDS=1 CHATTERBOX_HOST_DETACHED_IDLE_SECONDS=1 CHATTERBOX_LEGACY_RUNTIME=1
cp tests/async-questions/provider.py "$fixture/provider.py"
chmod +x "$fixture/provider.py"
compile_mac_engine_test "$fixture/test" tests/async-questions/main.swift
echo "Async question artifacts: $fixture"
if [[ "${1:-}" != --duo ]]; then "$fixture/test"; exit; fi
source scripts/lib/mobile-test-project.sh
artifacts=$(mktemp -d "$PWD/build/mobile-async.XXXXXX")
products="$artifacts/tests.xctestproducts"
mobile_test_build HomeNavTests "$products"
simulator=$(test_simulator duo)
xcrun simctl ui "$simulator" appearance dark
ASYNC_DUO=1 "$fixture/test" >"$artifacts/mac.log" 2>&1 &
mac_pid=$!
for _ in {1..160}; do [[ -s "$fixture/pair" ]] && break; sleep .1; done
read -r code chat < "$fixture/pair"
export TEST_RUNNER_CHATTERBOX_QUESTION_CODE="$code" TEST_RUNNER_CHATTERBOX_QUESTION_CHAT="$chat"
export TEST_RUNNER_CHATTERBOX_TEST_PORT="$CHATTERBOX_COMPANION_PORT"
status=0
xcodebuild -testProductsPath "$products" -destination "platform=iOS Simulator,id=$simulator" \
  -resultBundlePath "$artifacts/results.xcresult" -only-testing:HomeNavTests/HomeNavTests/testPairedAsyncQuestion test-without-building || status=$?
xcrun xcresulttool export attachments --path "$artifacts/results.xcresult" --output-path "$artifacts/screenshots"
echo "Paired artifacts: $artifacts"
wait "$mac_pid" || status=1
cat "$artifacts/mac.log"
exit "$status"
