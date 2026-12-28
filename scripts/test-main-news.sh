#!/bin/bash
# News from the Studio's Hub Agents for main threads on the MacBook (plans/main-thread-news.md):
# the rules in one service (tests/main-news/main.swift), and two real services joined by a
# connection that breaks at the worst moments (tests/main-news/services.py), side by side.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-main-news.XXXXXX)
suite="chatterbox.main-news.$(basename "$fixture")"
trap 'echo "Main thread news artifacts: $fixture"; for s in "$suite" "$suite.studio" "$suite.macbook"; do defaults delete "$s" >/dev/null 2>&1 || true; done' EXIT
export CHATTERBOX_HOST_BINARY="$PWD/build/DerivedData/Build/Products/Debug/Chatterbox.app/Contents/Helpers/ChatterboxHost.app/Contents/MacOS/ChatterboxHost"
export CHATTERBOX_HOST_NOTIFY=0 CHATTERBOX_HOST_IDLE_SECONDS=1 CHATTERBOX_HOST_DETACHED_IDLE_SECONDS=1 CHATTERBOX_TEST_DISABLE_COMPUTER=1
export FAKE_PROVIDER="$PWD/tests/fixtures/fake-provider.py"
[[ -x "$CHATTERBOX_HOST_BINARY" ]] || { echo "No ChatterboxHost at $CHATTERBOX_HOST_BINARY: build the Mac app first." >&2; exit 1; }
mkdir -p "$fixture/data"
compile_daemon_engine_test "$fixture/test" tests/main-news/main.swift
./scripts/build-chatterbox-daemon.sh
cp build/runtime/chatterboxd "$fixture/chatterboxd"

NEWS_SUITE="$suite" /usr/bin/python3 -I tests/main-news/services.py "$fixture" "$PWD/bin/tell" > "$fixture/services.log" 2>&1 & services=$!
rc=0
CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_HOST_DIR="$fixture/host" CHATTERBOX_PREFERENCES_SUITE="$suite" CHATTERBOX_COMPANION_PORT=0 "$fixture/test" || rc=1
wait "$services" || rc=1
cat "$fixture/services.log"
exit $rc
