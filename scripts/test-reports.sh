#!/bin/bash
# The report library (plans/reports.md): what a turn keeps, its versions, and the phone's routes.
source "$(dirname "$0")/lib/test-hygiene.sh"
source "$(dirname "$0")/lib/compile-engine-test.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/chatterbox-test-reports.XXXXXX)
trap 'echo "Reports test artifacts: $fixture"' EXIT
compile_daemon_engine_test "$fixture/test" tests/reports/main.swift
CHATTERBOX_DATA_DIR="$fixture/data" CHATTERBOX_PREFERENCES_SUITE="chatterbox.reports.$(basename "$fixture")" CHATTERBOX_COMPANION_PORT=0 "$fixture/test"
