#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
dir=$(mktemp -d /tmp/chatterbox-studio-client.XXXXXX)
for edition in real dev; do
  mkdir "$dir/$edition"
  flags=(-O)
  if [[ "$edition" == dev ]]; then flags=(-D CHATTERBOX_DEV); fi
  swiftc -parse-as-library "${flags[@]}" Core/Shared/{Flavor,Backend,ContextEdit}.swift \
    Core/Chatterbox/Support/{JSON,HostProtocol}.swift Core/ChatterboxRuntime/PeerIdentity.swift Core/Shared/{ThreadPlace,ThreadDirectory}.swift Core/Chatterbox/Engine/{StudioClient,StudioLink}.swift Core/Chatterbox/Views/StudioWorkspace.swift \
    tests/studio-client/main.swift -o "$dir/$edition/test"
  "$dir/$edition/test" "$dir/$edition" "$edition"
done
echo "Mac Studio client artifacts: $dir"
