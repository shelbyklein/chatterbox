#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
# Checks the chat toolbar keeps its items across chat switches (#29), against copies of your chats (read-only).
# Usage: scripts/test-chat-switch-perf.sh [conversations dir]
set -euo pipefail
cd "$(dirname "$0")/.."
source_dir="${1:-$HOME/Library/Application Support/Chatterbox/Conversations}"
test_dir=$(mktemp -d /tmp/chatterbox-perf.XXXXXX)
trap 'rm -rf "$test_dir"' EXIT
export CHATTERBOX_DATA_DIR="$test_dir/data"
export CHATTERBOX_HOST_DIR="$test_dir/host"
export CHATTERBOX_COMPANION_PORT=0
export CHATTERBOX_PREFERENCES_SUITE="chatterbox.toolbar.$(basename "$test_dir")"
export CHATTERBOX_LEGACY_RUNTIME=1
mkdir -p "$CHATTERBOX_DATA_DIR/Conversations"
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
find -L Chatterbox ChatterboxRuntime Shared -name '*.swift' ! -name ChatterboxApp.swift > "$test_dir/files.txt"
products=build/DerivedData/Build/Products/Debug
[ -f "$products/SwiftTerm.o" ] || xcodebuild -project Chatterbox.xcodeproj -scheme Chatterbox -configuration Debug \
  -derivedDataPath build/DerivedData build -quiet
# -O, like the shipped app's hot paths; Debug-only code paths stay on via -D DEBUG.
cp "$products/SwiftTerm.o" "$test_dir/SwiftTerm.o"
swiftc -I "$products" "$test_dir/SwiftTerm.o" -framework AVKit -framework WebKit -framework PDFKit -D DEBUG -whole-module-optimization -O -o "$test_dir/test" \
  @"$test_dir/files.txt" tests/chat-toolbar/main.swift
mkdir -p "$HOME/Chatterbox/Screenshots/chat-toolbar"
TOOLBAR_OUT="$HOME/Chatterbox/Screenshots/chat-toolbar" "$test_dir/test"
