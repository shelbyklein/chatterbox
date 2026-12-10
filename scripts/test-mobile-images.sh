#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/mobile-test-project.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-iphone}" in
  iphone|ipad|duo) kind="${1:-iphone}" ;;
  *) echo 'Usage: scripts/test-mobile-images.sh [iphone|ipad|duo]' >&2; exit 2 ;;
esac
root=$(pwd)
mkdir -p build; artifacts=$(mktemp -d "$root/build/mobile-images.XXXXXX")
status=0
server_pid=''
cleanup() {
  if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; fi
  echo "Mobile image artifacts: $artifacts"
}
trap cleanup EXIT
export CHATTERBOX_TEST_OUTPUT="$artifacts"
start_test_server "$artifacts/server.log" /usr/bin/python3 tests/mobile-images/server.py
server_pid=$test_server_pid
products="$artifacts/tests.xctestproducts"
mobile_test_build ImageTests "$products"
simulator=$(test_simulator "$kind")
printf '%s' "$simulator" > "$artifacts/simulator"
xcrun simctl ui "$simulator" appearance dark
# The test device is reused run to run (test-hygiene.sh), and the app's image cache with it: a
# cached image is never requested, so the retry checks would see nothing. Start each run clean.
xcrun simctl uninstall "$simulator" "$CHATTERBOX_MOBILE_TEST_BUNDLE_ID" 2>/dev/null || true
selection=("-only-testing:ImageTests")
if [[ -n "${MOBILE_IMAGES_ONLY:-}" ]]; then selection=("-only-testing:ImageTests/ImageTests/$MOBILE_IMAGES_ONLY"); fi
xcodebuild -testProductsPath "$products" -destination "platform=iOS Simulator,id=$simulator" \
  -resultBundlePath "$artifacts/results.xcresult" "${selection[@]}" test-without-building || status=$?
xcrun xcresulttool export attachments --path "$artifacts/results.xcresult" --output-path "$artifacts/screenshots"
exit "${status:-0}"
