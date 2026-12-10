#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib/source-list.sh
task_dir=$(mktemp -d /tmp/chatterbox-test-runtime.XXXXXX)
trap 'echo "Runtime test artifacts: $task_dir"' EXIT
export CHATTERBOX_DATA_DIR="$task_dir/data" CHATTERBOX_HOST_DIR="$task_dir/host"
export CHATTERBOX_HOST_BINARY="$PWD/build/DerivedData/Build/Products/Debug/Chatterbox.app/Contents/Helpers/ChatterboxHost.app/Contents/MacOS/ChatterboxHost"
export CHATTERBOX_HOST_NOTIFY=0 CHATTERBOX_HOST_IDLE_SECONDS=1 CHATTERBOX_HOST_DETACHED_IDLE_SECONDS=1
export FAKE_PROVIDER="$PWD/tests/fixtures/fake-provider.py"
mkdir -p "$CHATTERBOX_DATA_DIR"
./scripts/runtime-sources.sh > "$task_dir/sources"
# The same service pieces the other service tests build with (DaemonContext needs DeskStore).
printf '%s\n' ChatterboxRuntime/RuntimeClient.swift Chatterbox/Engine/CompanionServer.swift Chatterbox/Engine/DeskStore.swift Chatterbox/Engine/ProjectIssues.swift Shared/PlaceSuggestion.swift Chatterbox/Engine/CompanionDocuments.swift Chatterbox/Engine/CompanionMutationLedger.swift Chatterbox/Engine/NextSteps.swift Chatterbox/Engine/MobilePush.swift Chatterbox/Engine/Pins.swift Chatterbox/Support/HTTPFileTransfer.swift Shared/CompanionRetry.swift ChatterboxDaemon/DaemonContext.swift ChatterboxDaemon/AutomationRunner.swift >> "$task_dir/sources"
cp tests/fixtures/daemon-core.swift "$task_dir/main.swift"
check_source_list "$task_dir/sources"
swiftc -D CHATTERBOX_HEADLESS -whole-module-optimization -Onone \
  -o "$task_dir/core" @"$task_dir/sources" "$task_dir/main.swift"
"$task_dir/core"
