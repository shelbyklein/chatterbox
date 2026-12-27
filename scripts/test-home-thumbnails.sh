#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
# Renders the Studios page against copies of your chats (read-only) and checks thread image thumbnails,
# on a sample Studio whose threads all have an image. THUMB_STUDIO="Name" opens one of yours instead.
# Usage: scripts/test-home-thumbnails.sh [conversations dir]
set -euo pipefail
cd "$(dirname "$0")/.."
source_dir="${1:-$HOME/Library/Application Support/Chatterbox/Conversations}"
test_dir=$(mktemp -d /tmp/chatterbox-perf.XXXXXX)
trap 'rm -rf "$test_dir"' EXIT
export CHATTERBOX_DATA_DIR="$test_dir/data"
export CHATTERBOX_HOST_DIR="$test_dir/host"
export CHATTERBOX_COMPANION_PORT=0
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
cp "$source_dir/../Studios.json" "$CHATTERBOX_DATA_DIR/" 2>/dev/null || true
compile_mac_engine_test "$test_dir/test" tests/home-thumbnails/main.swift
mkdir -p "$HOME/Chatterbox/Screenshots/home-thumbnails"
THUMB_OUT="$HOME/Chatterbox/Screenshots/home-thumbnails" "$test_dir/test"
