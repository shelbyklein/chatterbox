#!/bin/bash
# scripts/tests-for.sh on known changes: each set of changed files maps to the tests that cover
# them, and not to tests that only happen to compile them.
source "$(dirname "$0")/lib/test-hygiene.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "FAIL $*"; exit 1; }

# expect "FILES…" -- tests that must be listed -- ! tests that must not be
expect() {
  local files=() want=() unwanted=() mode=files arg out
  for arg in "$@"; do
    case "$arg" in
      --) mode=want ;;
      !) mode=unwanted ;;
      *) case $mode in files) files+=("$arg") ;; want) want+=("$arg") ;; unwanted) unwanted+=("$arg") ;; esac ;;
    esac
  done
  out=$(scripts/tests-for.sh "${files[@]}")
  for arg in ${want[@]+"${want[@]}"}; do
    grep -qx "scripts/$arg" <<<"$out" || fail "${files[*]}: missing $arg in: $(echo $out)"
  done
  for arg in ${unwanted[@]+"${unwanted[@]}"}; do
    grep -qx "scripts/$arg" <<<"$out" && fail "${files[*]}: listed $arg"
  done
  echo "PASS ${files[*]} -> $(echo "$out" | sed 's|scripts/||' | tr '\n' ' ')"
}

# A type a test uses, given as Core/… or the checkout's own path.
expect Core/Chatterbox/Engine/WorkThreadStore.swift -- test-work-threads.sh ! test-pdf-flip.sh test-chat-find.sh
expect Chatterbox/Engine/WorkThreadStore.swift -- test-work-threads.sh
# A file of extensions: the functions it adds (not unrelated tests that only compile it).
expect Core/Chatterbox/Engine/ChatSession+Work.swift -- test-work-threads.sh ! test-pdf-flip.sh test-chat-find.sh
expect Core/ChatterboxRuntime/SimulatorSweep.swift -- test-simulator-sweeper.sh ! test-work-threads.sh
# Named by the script; the test itself; its own folder.
expect scripts/lib/safe-stop.sh -- test-host-handoff.sh ! test-work-threads.sh
expect scripts/test-work-threads.sh -- test-work-threads.sh ! test-hubs.sh
expect tests/work-threads/main.swift -- test-work-threads.sh ! test-hubs.sh
expect ChatterboxMobile/MobileComposerDraft.swift -- test-mobile-composer.sh ! test-work-threads.sh
# scripts/test-map.txt, and check-sources.sh for project changes.
expect ChatterboxHost/Host.swift -- test-host-handoff.sh test-host-upgrade.sh ! test-work-threads.sh
expect Core/Chatterbox/Views/AccountUsageView.swift -- test-account-usage.sh
expect Core/Chatterbox/Views/ChatView.swift -- test-queued-tray.sh
expect Core/ChatterboxWidget/ChatterboxWidget.swift -- test-widget.sh
expect project.yml -- check-sources.sh test-flavor.sh
expect scripts/tests-for.sh -- test-tests-for.sh
# Several at once: the union.
expect scripts/lib/safe-stop.sh tests/work-threads/main.swift -- test-host-handoff.sh test-work-threads.sh
# Nothing covers a README.
[[ -z "$(scripts/tests-for.sh README.md)" ]] || fail "README.md listed tests"
echo "PASS README.md -> (none)"

all=$(scripts/tests-for.sh --all | wc -l | tr -d ' ')
[[ "$all" == "$(ls scripts/test-*.sh | wc -l | tr -d ' ')" ]] || fail "--all listed $all"
echo "PASS --all lists every test script ($all)"
why=$(scripts/tests-for.sh --why Core/Chatterbox/Engine/WorkThreadStore.swift)
grep -q 'WorkThreadStore' <<<"$why" || fail "--why gave no reason"
echo "PASS --why gives reasons"
python3 tests/tests-for/main.py
echo "tests-for: all passed"
