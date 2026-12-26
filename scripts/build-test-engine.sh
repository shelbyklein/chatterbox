#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib/build-lock.sh

opt_flag="-Onone"
cache_suffix=""
if [[ "${1:-}" == "--release" ]]; then
  opt_flag="-O"
  cache_suffix="-O"
  if [[ -n "${CHATTERBOX_TEST_ENGINE_RELEASE_DIR:-}" ]]; then
    printf '%s\n' "$CHATTERBOX_TEST_ENGINE_RELEASE_DIR"
    exit 0
  fi
elif [[ -n "${CHATTERBOX_TEST_ENGINE_DIR:-}" ]]; then
  printf '%s\n' "$CHATTERBOX_TEST_ENGINE_DIR"
  exit 0
fi

test_dir=$(mktemp -d /tmp/chatterbox-test-engine.XXXXXX)
trap 'rm -rf "$test_dir"' EXIT
find -L Chatterbox ChatterboxRuntime Shared -name '*.swift' ! -name 'ChatterboxApp.swift' | sort > "$test_dir/files.txt"
# Cache the unchanged engine, so iterating on tests does not recompile the app.
engine_key=$({ swiftc --version 2>/dev/null; printf '%s\n' "$opt_flag"; cat "$test_dir/files.txt"; while IFS= read -r source; do cat "$source"; done < "$test_dir/files.txt"; } | shasum -a 256 | cut -c 1-16)
engine_dir="/tmp/chatterbox-test-engine-cache${cache_suffix}.${engine_key}"
if [[ ! -f build/DerivedData/Build/Products/Debug/SwiftTerm.o ]]; then
  xcodebuild -project Chatterbox.xcodeproj -scheme Chatterbox -configuration Debug \
    -derivedDataPath build/DerivedData build -quiet >&2  # stdout is the folder's path, for the caller
fi
if [[ ! -f "$engine_dir/libChatterboxTestEngine.dylib" || ! -f "$engine_dir/ChatterboxTestEngine.swiftmodule" ]]; then
  mkdir -p "$test_dir/out"
  swiftc -I build/DerivedData/Build/Products/Debug build/DerivedData/Build/Products/Debug/SwiftTerm.o \
    -D DEBUG -whole-module-optimization "$opt_flag" -enable-testing \
    -emit-library -emit-module -module-name ChatterboxTestEngine \
    -Xlinker -install_name -Xlinker @rpath/libChatterboxTestEngine.dylib \
    -emit-module-path "$test_dir/out/ChatterboxTestEngine.swiftmodule" \
    -o "$test_dir/out/libChatterboxTestEngine.dylib" @"$test_dir/files.txt"
  if [[ ! -d "$engine_dir" ]]; then
    mv "$test_dir/out" "$engine_dir" 2>/dev/null || true
  fi
fi
printf '%s\n' "$engine_dir"
