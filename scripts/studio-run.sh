#!/bin/bash
# Offload heavy Chatterbox builds, simulator suites, and release tasks to the M5 Max Mac Studio.
#
#   scripts/studio-run.sh --doctor
#   scripts/studio-run.sh --lock-status
#   scripts/studio-run.sh test [--detach NAME] [--] CMD...
#   scripts/studio-run.sh [--sync=working|git|none] [--detach NAME] [--pull-logs] [--] CMD...
#   scripts/studio-run.sh --status NAME | --attach NAME | --cancel NAME
#
# All remote operations fail fast with a 3s SSH timeout if the Mac Studio is unreachable,
# scrub inherited CHATTERBOX_* daemon variables, default CHATTERBOX_SIM_SLOTS=1 on the 36 GB
# Studio, and serialize access to ~/Vibes/Chatterbox-builder with a dead-owner-safe lock.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
exec /usr/bin/python3 -I "$SCRIPT_DIR/lib/studio_run.py" "$@"
