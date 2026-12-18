#!/bin/bash
# Xcode Release and Dev target build phase. Runs inside the build slot already held by Xcode.
set -euo pipefail
[[ "$CONFIGURATION" == Release || "$CHATTERBOX_FLAVOR" == dev ]] || exit 0
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
export GOTOOLCHAIN=local GOPROXY=off CGO_ENABLED=0 GOMAXPROCS=2
out="$TARGET_BUILD_DIR/$WRAPPER_NAME/Contents/Helpers/ChatterboxRelay"
mkdir -p "$(dirname "$out")"
cd "$SRCROOT/relay"
go build -trimpath -buildvcs=false -o "$out" .
codesign --force --options runtime --identifier "$PRODUCT_BUNDLE_IDENTIFIER.Relay" --timestamp=none --sign "$EXPANDED_CODE_SIGN_IDENTITY" "$out"
