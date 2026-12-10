#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/mobile-test-project.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-iphone}" in
  iphone|ipad|duo) kind="${1:-iphone}" ;;
  *) echo 'Usage: scripts/test-mobile-scroll.sh [iphone|ipad|duo]' >&2; exit 2 ;;
esac
root=$(pwd)
mkdir -p build; artifacts=$(mktemp -d "$root/build/mobile-scroll.XXXXXX")
status=0
server_pid=''
cleanup() {
  if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; fi
  echo "Mobile scroll artifacts: $artifacts"
}
trap cleanup EXIT
export CHATTERBOX_TEST_OUTPUT="$artifacts"
start_test_server "$artifacts/server.log" /usr/bin/python3 tests/mobile-scroll/server.py
server_pid=$test_server_pid
products="$artifacts/tests.xctestproducts"
mobile_test_build ScrollTests "$products"
simulator=$(test_simulator "$kind")
printf '%s' "$simulator" > "$artifacts/simulator"
xcrun simctl ui "$simulator" appearance dark
selection=("-only-testing:ScrollTests")
if [[ -n "${MOBILE_SCROLL_ONLY:-}" ]]; then
  selection=()
  IFS=',' read -r -a selected_tests <<< "$MOBILE_SCROLL_ONLY"
  for selected_test in "${selected_tests[@]}"; do
    selection+=("-only-testing:ScrollTests/ScrollTests/$selected_test")
  done
fi
xcodebuild -testProductsPath "$products" -destination "platform=iOS Simulator,id=$simulator" \
  -resultBundlePath "$artifacts/results.xcresult" "${selection[@]}" test-without-building || status=$?
xcrun xcresulttool export attachments --path "$artifacts/results.xcresult" --output-path "$artifacts/screenshots"
exit "${status:-0}"
