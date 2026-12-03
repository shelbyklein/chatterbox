#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${1:-}" == --wire ]]; then
    /usr/bin/python3 tests/secrets/wire.py
    exit
fi
source scripts/lib/source-list.sh
task_dir=$(mktemp -d /tmp/chatterbox-test-secrets.XXXXXX)
export CHATTERBOX_DATA_DIR="$task_dir/data" CHATTERBOX_HOST_DIR="$task_dir/host"
export CHATTERBOX_COMPANION_PORT=0
export CHATTERBOX_PREFERENCES_SUITE="chatterbox.secrets.$(basename "$task_dir")"
mkdir -p "$CHATTERBOX_DATA_DIR" build/DerivedData/Build/Products/Debug
./scripts/runtime-sources.sh > "$task_dir/sources"
printf '%s\n' ChatterboxRuntime/RuntimeClient.swift Chatterbox/Engine/CompanionServer.swift Chatterbox/Engine/DeskStore.swift Chatterbox/Engine/ProjectIssues.swift Shared/PlaceSuggestion.swift Chatterbox/Engine/CompanionDocuments.swift Chatterbox/Engine/CompanionMutationLedger.swift Chatterbox/Engine/NextSteps.swift Chatterbox/Engine/MobilePush.swift Chatterbox/Engine/ProxyQuota.swift Chatterbox/Engine/Pins.swift Chatterbox/Support/HTTPFileTransfer.swift Shared/CompanionRetry.swift ChatterboxDaemon/DaemonContext.swift ChatterboxDaemon/AutomationRunner.swift >> "$task_dir/sources"
check_source_list "$task_dir/sources"
cp tests/secrets/main.swift "$task_dir/main.swift"
swiftc -D CHATTERBOX_HEADLESS -whole-module-optimization -Onone \
  -o build/DerivedData/Build/Products/Debug/secrets-tests @"$task_dir/sources" "$task_dir/main.swift"
build/DerivedData/Build/Products/Debug/secrets-tests
printf 'Secret test artifacts: %s\n' "$task_dir"
