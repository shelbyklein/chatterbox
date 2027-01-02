#!/bin/bash
# Typing on the phone's keyboard goes straight to Agent Browser's page (tests/browser-typing): what
# the phone makes of iOS's typing, dictation and AutoFill, then the same keys in real headless Chrome
# through the service's browser bridge, with a throwaway browser folder and port.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-browser-typing.XXXXXX)
unset CHATTERBOX_CHAT_ID
export CHATTERBOX_BROWSER_DIR="$fixture/AgentBrowser" CHATTERBOX_BROWSER_PORT=$(free_port)
export CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_PREFERENCES_SUITE="chatterbox.browser-typing.$(basename "$fixture")"
trap 'bin/agent-browser stop >/dev/null 2>&1 || true; echo "Browser typing test artifacts: $fixture"' EXIT
compile_daemon_engine_test "$fixture/test" tests/browser-typing/main.swift Core/ChatterboxMobile/BrowserPageTyping.swift
bin/agent-browser open about:blank >/dev/null
"$fixture/test" "$fixture"
