#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
# A report's pictures, styles, fonts and scripts, folded into the page the phone gets (PagePacker).
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d /tmp/chatterbox-page-packer.XXXXXX)
swiftc -D DEBUG -swift-version 5 -o "$work/test" Core/Chatterbox/Support/PagePacker.swift Core/Shared/Flavor.swift tests/page-packer/main.swift
mkdir "$work/pages"
"$work/test" "$work/pages"
