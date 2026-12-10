# Shared helpers for compiling single-file Mac and daemon test harnesses against the
# cached ChatterboxTestEngine / ChatterboxDaemonEngine dylibs (~1-2s instead of ~100-180s).
#
# Usage (after sourcing scripts/lib/test-hygiene.sh):
#   source "$(dirname "$0")/lib/compile-engine-test.sh"
#   compile_mac_engine_test [--release] OUTPUT_BIN SOURCE_SWIFT [EXTRA_SWIFTC_ARGS...]
#   compile_daemon_engine_test [--release] OUTPUT_BIN SOURCE_SWIFT [EXTRA_SWIFTC_ARGS...]

_prepare_engine_test_source() {
  local src=$1 module=$2 dst=$3
  if grep -qE "^[[:space:]]*(@testable[[:space:]]+)?import[[:space:]]+${module}([[:space:]]|$)" "$src"; then
    cp "$src" "$dst"
  elif grep -qE "^[[:space:]]*@testable[[:space:]]+import[[:space:]]+Chatterbox([[:space:]]|$)" "$src"; then
    sed -E "s/^([[:space:]]*)@testable[[:space:]]+import[[:space:]]+Chatterbox([[:space:]]|$)/\1@testable import ${module}\2/" "$src" > "$dst"
  else
    {
      printf '@testable import %s\n' "$module"
      cat "$src"
    } > "$dst"
  fi
}

compile_mac_engine_test() {
  local release=0 opt_flag="-Onone"
  if [[ "${1:-}" == "--release" ]]; then
    release=1
    opt_flag="-O"
    shift
  fi
  local out=$1 src=$2; shift 2
  local engine_dir products="build/DerivedData/Build/Products/Debug"
  if (( release )); then
    engine_dir=$(./scripts/build-test-engine.sh --release)
  else
    engine_dir=$(./scripts/build-test-engine.sh)
  fi
  local stage
  stage=$(command mktemp -d /tmp/chatterbox-test-stage.XXXXXX)
  _prepare_engine_test_source "$src" "ChatterboxTestEngine" "$stage/main.swift"
  local rc=0
  swiftc -D DEBUG "$opt_flag" \
    -I "$products" -I "$engine_dir" -L "$engine_dir" -lChatterboxTestEngine \
    -Xlinker -rpath -Xlinker "$engine_dir" \
    -framework AVKit -framework WebKit -framework PDFKit \
    "$@" -o "$out" "$stage/main.swift" || rc=$?
  command rm -rf "$stage"
  return $rc
}

compile_daemon_engine_test() {
  local release=0 opt_flag="-Onone"
  if [[ "${1:-}" == "--release" ]]; then
    release=1
    opt_flag="-O"
    shift
  fi
  local out=$1 src=$2; shift 2
  local engine_dir
  if (( release )); then
    engine_dir=$(./scripts/build-daemon-engine.sh --release)
  else
    engine_dir=$(./scripts/build-daemon-engine.sh)
  fi
  local stage
  stage=$(command mktemp -d /tmp/chatterbox-daemon-stage.XXXXXX)
  _prepare_engine_test_source "$src" "ChatterboxDaemonEngine" "$stage/main.swift"
  local rc=0
  swiftc -D DEBUG -D CHATTERBOX_HEADLESS "$opt_flag" \
    -I "$engine_dir" -L "$engine_dir" -lChatterboxDaemonEngine \
    -Xlinker -rpath -Xlinker "$engine_dir" \
    "$@" -o "$out" "$stage/main.swift" || rc=$?
  command rm -rf "$stage"
  return $rc
}
