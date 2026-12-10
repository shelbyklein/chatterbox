#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
artifacts=$(mktemp -d /tmp/chatterbox-pdf-mac.XXXXXX)
trap 'echo "PDF server artifacts: $artifacts"' EXIT
export CHATTERBOX_DATA_DIR="$artifacts/data"
export CHATTERBOX_HOST_DIR="$artifacts/host"
# A free port of this run's own (test-hygiene.sh), so two runs never collide.
export CHATTERBOX_COMPANION_PORT=$(free_port)
mkdir -p "$CHATTERBOX_DATA_DIR"
compile_mac_engine_test "$artifacts/test" tests/companion-pdf/main.swift
"$artifacts/test"
