#!/bin/bash
# HostClient never blocks on a host that stops reading (HostOutbox): writes return at once,
# the stuck connection is let go after the stall limit, and a reading host gets every request
# whole and in order. HostClient compiled alone against an in-process fake host.
source "$(dirname "$0")/lib/test-hygiene.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
task_dir=$(mktemp -d /tmp/chatterbox-test-host-write-stall.XXXXXX)
products=build/DerivedData/Build/Products/Debug
mkdir -p "$products"
swiftc -o "$products/host-write-stall-tests" \
  Core/Chatterbox/Support/JSON.swift Core/Chatterbox/Support/HostProtocol.swift Core/Shared/Flavor.swift \
  "${HOST_WRITE_STALL_CLIENT:-Core/Chatterbox/Engine/HostClient.swift}" tests/host-write-stall/main.swift
CHATTERBOX_HOST_DIR="$task_dir/host" CHATTERBOX_HOST_WRITE_STALL=2 "$products/host-write-stall-tests"
