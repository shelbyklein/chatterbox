#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib/source-list.sh
source scripts/lib/build-lock.sh

opt_flag="-Onone"
cache_suffix=""
if [[ "${1:-}" == "--release" ]]; then
  opt_flag="-O"
  cache_suffix="-O"
  if [[ -n "${CHATTERBOX_DAEMON_ENGINE_RELEASE_DIR:-}" ]]; then
    printf '%s\n' "$CHATTERBOX_DAEMON_ENGINE_RELEASE_DIR"
    exit 0
  fi
elif [[ -n "${CHATTERBOX_DAEMON_ENGINE_DIR:-}" ]]; then
  printf '%s\n' "$CHATTERBOX_DAEMON_ENGINE_DIR"
  exit 0
fi

work_dir=$(mktemp -d /tmp/chatterbox-daemon-engine.XXXXXX)
trap 'rm -rf "$work_dir"' EXIT
manifest="$work_dir/files.txt"
./scripts/runtime-sources.sh > "$manifest"
printf '%s\n' ChatterboxRuntime/RuntimeClient.swift >> "$manifest"
printf '%s\n' \
  Chatterbox/Engine/CompanionServer.swift Chatterbox/Engine/BrowserHousekeeping.swift Chatterbox/Engine/ConnectorServer.swift Chatterbox/Engine/ConnectorTools.swift \
  Chatterbox/Engine/ProjectIssues.swift Chatterbox/Engine/CompanionDocuments.swift Chatterbox/Engine/ReportLibrary.swift \
  Chatterbox/Engine/CompanionMutationLedger.swift Chatterbox/Engine/NextSteps.swift \
  Chatterbox/Engine/MobilePush.swift Chatterbox/Engine/Pins.swift \
  Chatterbox/Support/HTTPFileTransfer.swift Chatterbox/Support/PagePacker.swift Shared/CompanionRetry.swift Shared/PlaceSuggestion.swift >> "$manifest"
find -L ChatterboxDaemon -name '*.swift' ! -name 'main.swift' | sort >> "$manifest"
check_source_list "$manifest"

engine_key=$({ swiftc --version 2>/dev/null; printf '%s\n' "$opt_flag"; cat "$manifest"; while IFS= read -r source; do cat "$source"; done < "$manifest"; } | shasum -a 256 | cut -c 1-16)
engine_dir="/tmp/chatterbox-daemon-engine-cache${cache_suffix}.${engine_key}"

if [[ ! -f "$engine_dir/libChatterboxDaemonEngine.dylib" || ! -f "$engine_dir/ChatterboxDaemonEngine.swiftmodule" ]]; then
  mkdir -p "$work_dir/out"
  swiftc -D DEBUG -D CHATTERBOX_HEADLESS -whole-module-optimization "$opt_flag" -enable-testing \
    -emit-library -emit-module -module-name ChatterboxDaemonEngine \
    -Xlinker -install_name -Xlinker @rpath/libChatterboxDaemonEngine.dylib \
    -emit-module-path "$work_dir/out/ChatterboxDaemonEngine.swiftmodule" \
    -o "$work_dir/out/libChatterboxDaemonEngine.dylib" @"$manifest"
  if [[ ! -d "$engine_dir" ]]; then
    mv "$work_dir/out" "$engine_dir" 2>/dev/null || true
  fi
fi
printf '%s\n' "$engine_dir"
