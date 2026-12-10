#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/mobile-test-project.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-iphone}" in
  iphone|ipad|duo) kind="${1:-iphone}" ;;
  *) echo 'Usage: scripts/test-mobile-conversation.sh [iphone|ipad|duo]' >&2; exit 2 ;;
esac
artifacts=$(mktemp -d /tmp/chatterbox-mobile-conversation.XXXXXX)
status=0
server_pid=''
cleanup() {
  if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; fi
  echo "Mobile conversation artifacts: $artifacts"
}
trap cleanup EXIT
export CHATTERBOX_TEST_OUTPUT="$artifacts"
start_test_server "$artifacts/server.log" /usr/bin/python3 tests/mobile-conversation/server.py
server_pid=$test_server_pid
products="$artifacts/tests.xctestproducts"
mobile_test_build ConversationTests "$products"
simulator=$(test_simulator "$kind")
printf '%s' "$simulator" > "$artifacts/simulator"
xcrun simctl ui "$simulator" appearance dark
xcodebuild -testProductsPath "$products" -destination "platform=iOS Simulator,id=$simulator" \
  -resultBundlePath "$artifacts/results.xcresult" test-without-building || status=$?
xcrun xcresulttool export attachments --path "$artifacts/results.xcresult" --output-path "$artifacts/screenshots"
exit "${status:-0}"
