#!/bin/bash
# Links that open one Agent Browser tab (tests/browser-links), in real headless Chrome with
# throwaway folders and ports: `--mac`, the shared rules and the Mac app's browser; `--phone`, what
# the phone sends to the service. Both without either.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-browser-links.XXXXXX)
unset CHATTERBOX_CHAT_ID
export CHATTERBOX_BROWSER_DIR="$fixture/AgentBrowser" CHATTERBOX_BROWSER_PORT=$(free_port)
export CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_PREFERENCES_SUITE="chatterbox.browser-links.$(basename "$fixture")"
trap 'bin/agent-browser stop >/dev/null 2>&1 || true; echo "Browser link test artifacts: $fixture"' EXIT
if [[ "${1:-}" != --phone ]]; then
  compile_mac_engine_test "$fixture/mac" tests/browser-links/mac.swift
  "$fixture/mac" "$fixture"
  bin/agent-browser stop >/dev/null 2>&1 || true
  rm -rf "$CHATTERBOX_BROWSER_DIR"
fi
if [[ "${1:-}" != --mac ]]; then
  compile_daemon_engine_test "$fixture/phone" tests/browser-links/main.swift
  bin/agent-browser open about:blank >/dev/null
  "$fixture/phone" "$fixture"
fi
