#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
task_dir=$(mktemp -d /tmp/chatterbox-documents.XXXXXX)
export DOC_TEST_DIR="$task_dir"
compile_mac_engine_test "$task_dir/test" tests/mac-documents/main.swift
"$task_dir/test"
echo "Document artifacts: $task_dir"
