#!/bin/bash
# Build once and keep the products locked until installation completes.
set -e
cd "$(dirname "$0")/.."
# Studio bootstrap or --studio-host --update OLD_DAEMON_SHA256, using a signed release prepared on the build Mac.
if [[ "${1:-}" == --studio-host ]]; then
  shift
  exec /bin/bash scripts/lib/install-studio-host.sh "$@"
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
