#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
dir=$(mktemp -d /tmp/chatterbox-studio-client.XXXXXX)
swiftc -parse-as-library -D CHATTERBOX_DEV Core/Shared/{Flavor,Backend}.swift \
  Core/Chatterbox/Engine/{StudioClient,StudioLink}.swift Core/Chatterbox/Views/StudioWorkspace.swift \
  tests/studio-client/main.swift -o "$dir/test"
"$dir/test" "$dir"
echo "Mac Studio client artifacts: $dir"
