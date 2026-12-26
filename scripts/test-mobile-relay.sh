#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/mobile-test-project.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
artifacts=$(mktemp -d "$PWD/build/mobile-relay.XXXXXX")
trap 'rm -f "$artifacts/server.log.test" "$artifacts/studio.log.test"; echo "Relay test artifacts: $artifacts"' EXIT
products="$artifacts/tests.xctestproducts"
build_lock
mobile_test_ensure_project
helper="$PWD/build/DerivedData-Dev/relay-fixture"
mkdir -p build/DerivedData-Dev
(cd relay && GOTOOLCHAIN=local GOPROXY=off GOMAXPROCS=2 go build -o "$helper" .)
xcodebuild -project "$PWD/build/MobileTests/MobileTests.xcodeproj" -scheme HomeNavTests \
  -configuration Debug -destination "generic/platform=iOS Simulator" \
  -derivedDataPath "$PWD/build/DerivedData-MobileTests" -testProductsPath "$products" \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG CHATTERBOX_RELAY RELAY_TEST" \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- ARCHS="$(uname -m)" \
  DEBUG_INFORMATION_FORMAT=dwarf build-for-testing -quiet
build_unlock
scanner="$PWD/build/DerivedData-Dev/relay-scan-fixture"
swiftc -D CHATTERBOX_RELAY Core/Shared/Flavor.swift Core/Shared/RelayPairing.swift tests/local-relay/ScanFixture.swift -o "$scanner"
start_test_server "$artifacts/studio.log" python3 tests/local-relay/fixture.py "$helper" --studio
export TEST_RUNNER_STUDIO_PORT="$test_port"
export TEST_RUNNER_STUDIO_HTTP_PORT=$(sed -n '5p' "$artifacts/studio.log.test")
export TEST_RUNNER_STUDIO_INTERNET_PORT=$(sed -n '6p' "$artifacts/studio.log.test")
TEST_RUNNER_STUDIO_INVITE=$(sed -n '2p' "$artifacts/studio.log.test" | "$scanner")
export TEST_RUNNER_STUDIO_INVITE
start_test_server "$artifacts/server.log" python3 tests/local-relay/fixture.py "$helper"
export TEST_RUNNER_RELAY_PORT=$(sed -n '1p' "$artifacts/server.log.test")
TEST_RUNNER_RELAY_INVITE=$(sed -n '2p' "$artifacts/server.log.test" | "$scanner")
TEST_RUNNER_OTHER_INVITE=$(sed -n '2s/^CBPAIR1|/CBDEV1|/p' "$artifacts/server.log.test" | "$scanner")
export TEST_RUNNER_RELAY_INVITE TEST_RUNNER_OTHER_INVITE
export TEST_RUNNER_UNAVAILABLE_PORT=$(sed -n '3p' "$artifacts/server.log.test")
TEST_RUNNER_UPGRADE_INVITE=$(sed -n '4p' "$artifacts/server.log.test" | "$scanner")
export TEST_RUNNER_UPGRADE_INVITE
echo "PASS decoded fresh, upgrade and wrong-app QR images with Vision"
export TEST_RUNNER_LEGACY_PORT=$(sed -n '5p' "$artifacts/server.log.test")
export TEST_RUNNER_INTERNET_PORT=$(sed -n '6p' "$artifacts/server.log.test")
simulator=$(test_simulator duo)
xcrun simctl uninstall "$simulator" "$CHATTERBOX_MOBILE_TEST_BUNDLE_ID" 2>/dev/null || true
xcrun simctl ui "$simulator" appearance dark
status=0
# Each pairing test needs fresh single-use invitations.
case "${1:-}" in
  "") test_name=testDevRelayPairAndRestore ;;
  --cards) test_name=testChatComputerCards ;;
  --alerts) test_name=testAlertsFromBothMacs ;;
  *) echo "Usage: scripts/test-mobile-relay.sh [--cards|--alerts]" >&2; exit 2 ;;
esac
xcodebuild -testProductsPath "$products" -destination "platform=iOS Simulator,id=$simulator" \
  -resultBundlePath "$artifacts/results.xcresult" \
  -only-testing:HomeNavTests/HomeNavTests/"$test_name" test-without-building || status=$?
xcrun xcresulttool export attachments --path "$artifacts/results.xcresult" --output-path "$artifacts/screenshots"
exit "$status"
