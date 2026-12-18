#!/bin/bash
# Build once and keep the products locked until installation completes.
set -e
cd "$(dirname "$0")/.."
# Studio bootstrap or --studio-host --update OLD_DAEMON_SHA256, using a signed release prepared on the build Mac.
if [[ "${1:-}" == --studio-host ]]; then
  shift
  exec /bin/bash scripts/lib/install-studio-host.sh "$@"
fi
# Remote offload to Mac Studio (--studio, optionally --also-studio / --both-macs for dual-Mac single build).
studio=0 also_studio=0 pass_args=()
for arg in "$@"; do
  case "$arg" in
    --studio) studio=1 ;;
    --also-studio|--both-macs) studio=1; also_studio=1 ;;
    *) pass_args+=("$arg") ;;
  esac
done
if (( studio )); then
  cmd=(/usr/bin/python3 -I scripts/lib/studio_run.py install-mac)
  (( also_studio )) && cmd+=(--also-studio)
  if (( ${#pass_args[@]} )); then cmd+=(-- "${pass_args[@]}"); fi
  exec "${cmd[@]}"
fi
source scripts/lib/build-lock.sh
source scripts/lib/mac-install.sh
# Run outside the build lock: the checks acquire their own slots.
release_tree=$(scripts/check-release.py mac prepare)
mac_install() {
  mac_check_no_overwrite
  mac_build
  scripts/check-release.py mac verify "$release_tree"
  mac_install_bundle "$@"
}
with_derived_data_lock "$MAC_DERIVED_DATA" mac_install "$@"
