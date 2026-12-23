#!/bin/bash
# Taps from the phone reach the right button in real headless Chrome (tests/browser-taps): the
# service's own browser bridge, with a throwaway browser folder and port. `--mac` clicks the Mac
# app's pane instead.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-browser-taps.XXXXXX)
unset CHATTERBOX_CHAT_ID
export CHATTERBOX_BROWSER_DIR="$fixture/AgentBrowser" CHATTERBOX_BROWSER_PORT=$(free_port)
export CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_PREFERENCES_SUITE="chatterbox.browser-taps.$(basename "$fixture")"
trap 'bin/agent-browser stop >/dev/null 2>&1 || true; echo "Browser tap test artifacts: $fixture"' EXIT
if [[ "${1:-}" == --mac ]]; then
  compile_mac_engine_test "$fixture/test" tests/browser-taps/mac.swift
else
  compile_daemon_engine_test "$fixture/test" tests/browser-taps/main.swift
fi
bin/agent-browser open about:blank >/dev/null
"$fixture/test" "$fixture"
