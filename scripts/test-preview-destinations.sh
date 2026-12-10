#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
task_dir=$(mktemp -d /tmp/chatterbox-destinations.XXXXXX)
export CHATTERBOX_DATA_DIR="$task_dir/data"
export CHATTERBOX_HOST_DIR="$task_dir/host"
export CHATTERBOX_HOST_BINARY="$PWD/build/DerivedData/Build/Products/Debug/Chatterbox.app/Contents/Helpers/ChatterboxHost.app/Contents/MacOS/ChatterboxHost"
# A free port of this run's own (test-hygiene.sh), so two runs never collide.
export CHATTERBOX_COMPANION_PORT=$(free_port)
mkdir -p "$CHATTERBOX_DATA_DIR"
./scripts/build-test-engine.sh >/dev/null
mkdir -p "$task_dir/PushTest.app/Contents/MacOS" "$task_dir/PushTest.app/Contents/Resources"
cp build/DerivedData/Build/Products/Debug/Chatterbox.app/Contents/Resources/Assets.car "$task_dir/PushTest.app/Contents/Resources/"
/usr/bin/python3 - "$task_dir" <<'PYINFO'
import plistlib,sys
from pathlib import Path
p=Path(sys.argv[1])/'PushTest.app/Contents/Info.plist'
p.write_bytes(plistlib.dumps({'CFBundleExecutable':'test','CFBundlePackageType':'APPL','CFBundleName':'PushTest'}))
PYINFO
compile_mac_engine_test "$task_dir/PushTest.app/Contents/MacOS/test" tests/preview-destinations/main.swift
"$task_dir/PushTest.app/Contents/MacOS/test"
echo "Preview destination artifacts: $task_dir"
