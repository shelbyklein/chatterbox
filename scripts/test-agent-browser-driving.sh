#!/bin/bash
# How agents read and drive pages with bin/agent-browser, against real headless Chrome: compact
# snapshots and differences, locators, covered buttons, change reports, frames, pop-ups, private
# values. Groups run side by side; name some to run only those (snapshots, modals, …).
set -euo pipefail
cd "$(dirname "$0")/.."
source "$(dirname "$0")/lib/test-hygiene.sh"

TMP=$(mktemp -d /tmp/chatterbox-agent-browser-driving.XXXXXX)
unset CHATTERBOX_CHAT_ID
export CHATTERBOX_BROWSER_DIR="$TMP/AgentBrowser"
export CHATTERBOX_BROWSER_PORT=$(free_port)
trap 'bin/agent-browser stop >/dev/null 2>&1 || true' EXIT
NODE_BIN=$([[ -x /opt/homebrew/bin/node ]] && echo /opt/homebrew/bin/node || command -v node)
"$NODE_BIN" tests/agent-browser/driving.js "$@"
echo "PASS: agents can read and drive pages."
