#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib/source-list.sh
source scripts/lib/build-lock.sh
mkdir -p build/runtime
manifest=$(mktemp /tmp/chatterbox-test-daemon-sources.XXXXXX)
trap 'rm -f "$manifest"' EXIT
./scripts/runtime-sources.sh > "$manifest"
printf '%s\n' ChatterboxRuntime/RuntimeClient.swift >> "$manifest"
printf '%s\n' \
 Chatterbox/Engine/CompanionServer.swift Chatterbox/Engine/BrowserHousekeeping.swift Chatterbox/Engine/ConnectorServer.swift Chatterbox/Engine/ConnectorTools.swift Chatterbox/Engine/ProjectIssues.swift Chatterbox/Engine/CompanionDocuments.swift Chatterbox/Engine/ReportLibrary.swift \
 Chatterbox/Engine/CompanionMutationLedger.swift Chatterbox/Engine/NextSteps.swift \
 Chatterbox/Engine/MobilePush.swift Chatterbox/Engine/Pins.swift \
 Chatterbox/Support/HTTPFileTransfer.swift Chatterbox/Support/PagePacker.swift Shared/CompanionRetry.swift Shared/PlaceSuggestion.swift >> "$manifest"
find -L ChatterboxDaemon -name '*.swift' | sort >> "$manifest"
check_source_list "$manifest"

daemon_key=$({ swiftc --version 2>/dev/null; cat "$manifest"; while IFS= read -r source; do cat "$source"; done < "$manifest"; } | shasum -a 256 | cut -c 1-16)
key_file="build/runtime/.chatterboxd.key"
if [[ -x build/runtime/chatterboxd && -f "$key_file" && "$(cat "$key_file")" == "$daemon_key" ]]; then
  exit 0
fi

tmp_bin="build/runtime/chatterboxd.tmp.$$"
swiftc -D DEBUG -D CHATTERBOX_HEADLESS -whole-module-optimization -Onone -o "$tmp_bin" @"$manifest"
mv -f "$tmp_bin" build/runtime/chatterboxd
printf '%s\n' "$daemon_key" > "$key_file"
