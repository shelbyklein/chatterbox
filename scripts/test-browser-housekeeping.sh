#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-tab-library.XXXXXX)
export CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_BROWSER_DIR="$fixture/data/AgentBrowser"
export CHATTERBOX_HOST_DIR="$fixture/host" CHATTERBOX_TEST_TRUST_UI=1
export CHATTERBOX_BROWSER_PORT=$(free_port) CHATTERBOX_COMPANION_PORT=0
export CHATTERBOX_PREFERENCES_SUITE="chatterbox.tabs.$(basename "$fixture")"
unset CHATTERBOX_CHAT_ID
mkdir -p "$CHATTERBOX_DATA_DIR" build/DerivedData/Build/Products/Debug
target=build/DerivedData/Build/Products/Debug/browser-housekeeping-tests
compile_daemon_engine_test "$target" tests/browser-housekeeping/main.swift
trap 'bin/agent-browser stop >/dev/null 2>&1 || true' EXIT
echo '<title>Draft</title><textarea id="draft">empty</textarea><script>document.querySelector("textarea").value="unsaved"</script>' > "$fixture/draft.html"
echo '<title>Design notes</title><h1>Notes</h1>' > "$fixture/notes.html"
bin/agent-browser open "file://$fixture/draft.html" >/dev/null
bin/agent-browser open "file://$fixture/notes.html" --new-tab >/dev/null
bin/agent-browser open "file://$fixture/notes.html" --new-tab >/dev/null
"$target"
