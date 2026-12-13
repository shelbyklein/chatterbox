#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
# Checks the chat toolbar keeps its items across chat switches (#29), using fixtures or copies of a specified chat folder.
# Usage: scripts/test-chat-toolbar.sh [conversations dir]
set -euo pipefail
cd "$(dirname "$0")/.."
source_dir="${1:-}"
test_dir=$(mktemp -d /tmp/chatterbox-perf.XXXXXX)
trap 'rm -rf "$test_dir"' EXIT
export CHATTERBOX_DATA_DIR="$test_dir/data"
export CHATTERBOX_HOST_DIR="$test_dir/host"
export CHATTERBOX_COMPANION_PORT=0
export CHATTERBOX_PREFERENCES_SUITE="chatterbox.toolbar.$(basename "$test_dir")"
export CHATTERBOX_LEGACY_RUNTIME=1
mkdir -p "$CHATTERBOX_DATA_DIR/Conversations"
if [[ -n "$source_dir" ]]; then
# Copies only, with background-host links removed so no agent is reattached (single Python pass).
/usr/bin/python3 -I - "$source_dir" "$CHATTERBOX_DATA_DIR/Conversations" <<'PY'
import glob, json, os, sys
src, dst = sys.argv[1], sys.argv[2]
for path in glob.glob(os.path.join(src, "*.json")):
    with open(path) as f:
        r = json.load(f)
    r.pop("claudeHost", None)
    r.pop("codexHost", None)
    with open(os.path.join(dst, os.path.basename(path)), "w") as out:
        json.dump(r, out)
PY
fi
products=build/DerivedData/Build/Products/Debug
if [[ ! -f "$products/Chatterbox.app/Contents/Resources/Assets.car" ]]; then
  xcodebuild -project Chatterbox.xcodeproj -scheme Chatterbox -configuration Debug -derivedDataPath build/DerivedData build -quiet
fi
compile_mac_engine_test "$test_dir/test" tests/chat-toolbar/main.swift
export TOOLBAR_OUT="${TOOLBAR_OUT:-$HOME/Chatterbox/Screenshots/chat-toolbar}"
mkdir -p "$TOOLBAR_OUT"
"$test_dir/test"
