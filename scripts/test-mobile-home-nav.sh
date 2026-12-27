#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/mobile-test-project.sh"
set -euo pipefail
# Edge swipes, Back still working, and the list/cards toggle, against
# an isolated mock companion server (tests/mobile-home-nav/server.py).
cd "$(dirname "$0")/.."
case "${1:-iphone}" in
  iphone|ipad|duo) kind="${1:-iphone}" ;;
  *) echo 'Usage: scripts/test-mobile-home-nav.sh [iphone|ipad|duo]' >&2; exit 2 ;;
esac
root=$(pwd)
mkdir -p build; artifacts=$(mktemp -d "$root/build/mobile-home-nav.XXXXXX")
status=0
server_pid=''
cleanup() {
  if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; fi
  echo "Mobile home navigation artifacts: $artifacts"
}
trap cleanup EXIT
export CHATTERBOX_TEST_OUTPUT="$artifacts"
start_test_server "$artifacts/server.log" /usr/bin/python3 tests/mobile-home-nav/server.py
server_pid=$test_server_pid
products="$artifacts/tests.xctestproducts"
mobile_test_build HomeNavTests "$products"
simulator=$(test_simulator "$kind")
printf '%s' "$simulator" > "$artifacts/simulator"
xcrun simctl ui "$simulator" appearance dark
# A document in the simulated phone's own Files, for testNewChatFile to pick. The folder is there once
# Files has been used on the device; without it that test skips.
for group in "$HOME/Library/Developer/CoreSimulator/Devices/$simulator/data/Containers/Shared/AppGroup"/*/; do
  id=$(plutil -extract MCMMetadataIdentifier raw "$group/.com.apple.mobile_container_manager.metadata.plist" 2>/dev/null || true)
  if [[ "$id" == group.com.apple.FileProvider.LocalStorage && -d "$group/File Provider Storage" ]]; then
    printf 'Quarterly numbers' > "$group/File Provider Storage/Fixture report.docx"
    export TEST_RUNNER_CHATTERBOX_TEST_FILE="Fixture report"
  fi
done
# Comma-separated identifiers allow focused phone/tablet runs. Always keep a filter
# so macOS Bash 3's nounset handling cannot reject an empty array.
IFS=',' read -r -a test_ids <<< "${MOBILE_TEST_ONLY:-HomeNavTests}"
test_filter=()
for test_id in "${test_ids[@]}"; do test_filter+=("-only-testing:$test_id"); done
# Skip the 4-minute 27-screenshot UX design tour on default unfiltered runs; run it explicitly
# via MOBILE_TEST_ONLY=HomeNavTests/HomeNavTests/testUXPanelTour when needed.
if [[ -z "${MOBILE_TEST_ONLY:-}" ]]; then
  test_filter+=("-skip-testing:HomeNavTests/HomeNavTests/testUXPanelTour")
fi
xcodebuild -testProductsPath "$products" -destination "platform=iOS Simulator,id=$simulator" \
  -resultBundlePath "$artifacts/results.xcresult" "${test_filter[@]}" test-without-building || status=$?
xcrun xcresulttool export attachments --path "$artifacts/results.xcresult" --output-path "$artifacts/screenshots"
exit "${status:-0}"
