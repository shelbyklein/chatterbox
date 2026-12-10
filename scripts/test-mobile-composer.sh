#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/mobile-test-project.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-iphone}" in
  iphone|ipad|duo) kind="${1:-iphone}" ;;
  *) echo 'Usage: scripts/test-mobile-composer.sh [iphone|ipad|duo]' >&2; exit 2 ;;
esac
artifacts=${CHATTERBOX_TEST_ARTIFACTS:-$(mktemp -d /tmp/chatterbox-mobile-composer.XXXXXX)}
results="$artifacts/results-$(date +%s).xcresult"
status=0
server_pid=''
cleanup() {
  if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; fi
  echo "Mobile composer artifacts: $artifacts"
}
trap cleanup EXIT
swiftc -parse-as-library ChatterboxMobile/MobileComposerDraft.swift tests/mobile-composer/DraftLifecycle.swift -o "$artifacts/draft-lifecycle"
"$artifacts/draft-lifecycle"
export CHATTERBOX_TEST_OUTPUT="$artifacts"
start_test_server "$artifacts/server.log" /usr/bin/python3 tests/mobile-composer/server.py
server_pid=$test_server_pid
products="$artifacts/tests.xctestproducts"
mobile_test_build ComposerTests "$products"
simulator=$(test_simulator "$kind")
xcodebuild -testProductsPath "$products" -destination "platform=iOS Simulator,id=$simulator" \
  -resultBundlePath "$results" "${@:2}" test-without-building || status=$?
xcrun xcresulttool export attachments --path "$results" --output-path "$artifacts/screenshots"
exit "${status:-0}"
