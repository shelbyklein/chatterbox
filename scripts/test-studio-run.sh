#!/bin/bash
# Hermetic tests for scripts/studio-run.sh and scripts/lib/studio_run.py:
#   - --doctor: unreachable fast-fail (exit 69), missing/locked checks (exit 1), healthy Studio (exit 0)
#   - --sync=working: mirrors root + Core/ uncommitted edits, preserves build/, skips xcodegen when
#     unchanged and runs xcodegen automatically when project.yml or source file list changes
#   - --sync=git: refuses dirty working tree, checks out exact detached root + Core SHAs when clean
#   - env hygiene: scrubs CHATTERBOX_* daemon vars, forwards safe allowlist, defaults CHATTERBOX_SIM_SLOTS=1
#   - remote builder lock: serializes concurrent runs and reclaims dead-PID stale locks
#   - detached runs: --detach, --status, --attach (exit code + log pull), --cancel, lock handoff/release
#   - artifact pull-back: copies new build/test-logs and failure PNGs back on pass and failure
# Never touches real mac-studio, /Applications, or real Keychains.
source "$(dirname "$0")/lib/test-hygiene.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD

fixture=$(mktemp -d /tmp/chatterbox-test-studio-run.XXXXXX)
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

fake_bin="$fixture/fake-bin"
fake_home="$fixture/remote-home"
origin_root="$fixture/origin-root.git"
origin_core="$fixture/origin-core.git"
local_repo="$fixture/local-repo"
remote_builder="$fake_home/Vibes/Chatterbox-builder"
lock_dir="$fake_home/Library/Caches/Chatterbox/remote-builder.lock"
mkdir -p "$fake_bin" "$fake_home/Vibes" "$fake_home/Library/Caches/Chatterbox" "$fake_home/Library/Keychains"

# Create fake ssh that executes locally with HOME=$fake_home and fake tool PATH.
cat > "$fake_bin/fake-ssh" <<'EOF'
#!/bin/bash
set -euo pipefail
if [[ "${FAKE_SSH_UNREACHABLE:-0}" == 1 ]]; then
  echo "ssh: connect to host fake-studio port 22: Operation timed out" >&2
  exit 255
fi
# Strip -o Option pairs and target host.
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o) shift 2 ;;
    -*) shift ;;
    *) shift; break ;;
  esac
done
export HOME="$FAKE_REMOTE_HOME"
export CHATTERBOX_STUDIO_PATH_PREFIX="$FAKE_REMOTE_BIN"
export PATH="$FAKE_REMOTE_BIN:/usr/bin:/bin:/usr/sbin:/sbin"
# Mirror real OpenSSH behavior: join remote args with spaces and execute via remote login shell.
exec /bin/zsh -c "$*"
EOF
chmod +x "$fake_bin/fake-ssh"

# Create fake rsync that rewrites host:path -> path and delegates to real /usr/bin/rsync.
cat > "$fake_bin/fake-rsync" <<'EOF'
#!/bin/bash
set -euo pipefail
args=()
skip_next=0
for a in "$@"; do
  if (( skip_next )); then skip_next=0; continue; fi
  if [[ "$a" == "-e" ]]; then skip_next=1; continue; fi
  if [[ "$a" == *:* ]]; then
    args+=("${a#*:}")
  else
    args+=("$a")
  fi
done
exec /usr/bin/rsync "${args[@]}"
EOF
chmod +x "$fake_bin/fake-rsync"

# Stubbed remote toolchain binaries for --doctor and xcodegen tracking.
remote_tools="$fixture/remote-tools"
mkdir -p "$remote_tools"
cat > "$remote_tools/xcodegen" <<EOF
#!/bin/bash
echo "xcodegen_ran" >> "$fixture/xcodegen.log"
mkdir -p Chatterbox.xcodeproj
touch Chatterbox.xcodeproj/project.pbxproj
EOF
cat > "$remote_tools/go" <<'EOF'
#!/bin/bash
exit 0
EOF
cat > "$remote_tools/ccache" <<'EOF'
#!/bin/bash
exit 0
EOF
real_zstd=$(command -v zstd 2>/dev/null || true)
if [[ -n "$real_zstd" ]]; then
  cat > "$remote_tools/zstd" <<EOF
#!/bin/bash
exec "$real_zstd" "\$@"
EOF
else
  cat > "$remote_tools/zstd" <<'EOF'
#!/bin/bash
exit 0
EOF
fi
cat > "$remote_tools/xcodebuild" <<'EOF'
#!/bin/bash
if [[ "${FAKE_XCODE_LICENSE:-ok}" != ok ]]; then
  echo "You have not agreed to the Xcode license agreements." >&2
  exit 69
fi
echo "Xcode 27.2"
echo "Build version 27B52"
EOF
cat > "$remote_tools/xcrun" <<'EOF'
#!/bin/bash
if [[ "${FAKE_XCODE_LICENSE:-ok}" != ok ]]; then
  echo "You have not agreed to the Xcode license agreements." >&2
  exit 69
fi
if [[ "${1:-}" == simctl ]]; then
  echo "== Runtimes =="
  echo "iOS 27.2 (27.2 - 24B8117) - com.apple.CoreSimulator.SimRuntime.iOS-27-2"
elif [[ "${1:-}" == devicectl ]]; then
  if [[ "${FAKE_DUO_PAIRED:-0}" == 1 ]]; then
    echo "Shelby's Duo   00008160-000C11243440000A   available (paired)   iPhone   physical"
  else
    echo "No devices"
  fi
fi
EOF
cat > "$remote_tools/security" <<EOF
#!/bin/bash
if [[ "\${1:-}" == show-keychain-info ]]; then
  if [[ "\${FAKE_KEYCHAIN:-unlocked}" != unlocked ]]; then
    echo "security: SecKeychainCopySettings: User interaction is not allowed." >&2
    exit 36
  fi
  echo "Keychain info ok"
elif [[ "\${1:-}" == unlock-keychain ]]; then
  echo "unlocked:\$*" >> "$fixture/kc-unlock.log"
  [[ "\${FAKE_BUILD_KEYCHAIN_UNLOCK:-ok}" == ok ]]
elif [[ "\${1:-}" == list-keychains ]]; then
  exit 0
elif [[ "\${1:-}" == find-identity ]]; then
  if [[ "\${FAKE_CERTS:-ok}" == ok ]]; then
    echo '  1) AAAA "Apple Development: Shelby Klein (NS69RTAD2P)"'
    echo '  2) BBBB "Developer ID Application: Shelby Klein (9F3MKVW9C5)"'
    echo '     2 valid identities found'
  else
    echo '     0 valid identities found'
  fi
fi
EOF
cat > "$remote_tools/codesign" <<'EOF'
#!/bin/bash
[[ "${FAKE_CODESIGN_SMOKE:-ok}" == ok ]]
EOF
chmod +x "$remote_tools"/*

# Initialize real git origin + local + Studio builder repos with a Core submodule.
git init --bare --quiet "$origin_core"
git init --bare --quiet "$origin_root"

tmp_core="$fixture/seed-core"
git clone --quiet "$origin_core" "$tmp_core"
git -C "$tmp_core" config user.email test@example.com
git -C "$tmp_core" config user.name Test
mkdir -p "$tmp_core/Shared"
echo 'let version = 1' > "$tmp_core/Shared/App.swift"
git -C "$tmp_core" add . && git -C "$tmp_core" commit --quiet -m "init core"
git -C "$tmp_core" push --quiet origin HEAD:main
git --git-dir="$origin_core" symbolic-ref HEAD refs/heads/main

git clone --quiet "$origin_root" "$local_repo"
git -C "$local_repo" config user.email test@example.com
git -C "$local_repo" config user.name Test
mkdir -p "$local_repo/Chatterbox" "$local_repo/scripts" "$local_repo/build/test-logs" "$local_repo/Chatterbox.xcodeproj"
printf 'build/\noutput/\n' > "$local_repo/.gitignore"
echo 'name: Chatterbox' > "$local_repo/project.yml"
touch "$local_repo/Chatterbox.xcodeproj/project.pbxproj"
echo 'let mainVal = 1' > "$local_repo/Chatterbox/Main.swift"
git -C "$local_repo" -c protocol.file.allow=always submodule add --quiet "$origin_core" Core
git -C "$local_repo/Core" config user.email test@example.com
git -C "$local_repo/Core" config user.name Test
git -C "$local_repo" add . && git -C "$local_repo" commit --quiet -m "init root"
git -C "$local_repo" push --quiet origin HEAD:main
git --git-dir="$origin_root" symbolic-ref HEAD refs/heads/main

git -c protocol.file.allow=always clone --quiet --recurse-submodules "$origin_root" "$remote_builder"
mkdir -p "$remote_builder/build/DerivedData"
echo "warm-cache" > "$remote_builder/build/DerivedData/sentinel"

export FAKE_REMOTE_HOME="$fake_home"
export FAKE_REMOTE_BIN="$remote_tools"
export CHATTERBOX_STUDIO_SSH="fake-studio"
export CHATTERBOX_STUDIO_DIR="$remote_builder"
export CHATTERBOX_STUDIO_LOCK_DIR="$lock_dir"
export CHATTERBOX_STUDIO_SSH_BIN="$fake_bin/fake-ssh"
export CHATTERBOX_STUDIO_RSYNC_BIN="$fake_bin/fake-rsync"
export CHATTERBOX_STUDIO_LOCAL_ROOT="$local_repo"
export CHATTERBOX_STUDIO_SSH_TIMEOUT=1

run_studio() {
  "$root/scripts/studio-run.sh" "$@"
}

# 1. --doctor unreachable fast-fail (exit 69)
rc=0
out=$(FAKE_SSH_UNREACHABLE=1 run_studio --doctor 2>&1) || rc=$?
[[ "$rc" -eq 69 ]] && grep -q "re-run without --studio to build locally" <<< "$out" \
  || fail "unreachable --doctor (rc=$rc): $out"
pass "--doctor fails fast (exit 69) with clear fallback message when Studio is unreachable"

# 2. --doctor reports blockers (unsigned Xcode license, locked keychain, missing certs & ASC)
rc=0
out=$(FAKE_XCODE_LICENSE=unsigned FAKE_KEYCHAIN=locked FAKE_CERTS=none run_studio --doctor 2>&1) || rc=$?
[[ "$rc" -eq 1 ]] && grep -q "\[FAIL\] Xcode license" <<< "$out" \
  && grep -q "\[FAIL\] Signing keychain" <<< "$out" \
  && grep -q "\[FAIL\] ASC API key" <<< "$out" \
  || fail "blocked --doctor (rc=$rc): $out"
pass "--doctor detects unsigned Xcode license, locked keychain, missing certs, and missing ASC key"

# 3. --doctor passes cleanly when provisioned (including dedicated build signing keychain)
mkdir -p "$fake_home/.appstoreconnect/private_keys" "$fake_home/Library/Caches/Chatterbox/CompilationCache"
cat > "$fake_home/.appstoreconnect/config" <<'EOF'
KEY_ID=TESTKEY123
ISSUER_ID=00000000-0000-0000-0000-000000000000
EOF
touch "$fake_home/.appstoreconnect/private_keys/AuthKey_TESTKEY123.p8"
mkdir -p "$fake_home/Library/Keychains" "$fake_home/.config/chatterbox"
touch "$fake_home/Library/Keychains/chatterbox-build.keychain-db"
printf 'fake-build-pass' > "$fake_home/.config/chatterbox/build-keychain.pass"
rm -f "$fixture/kc-unlock.log"
rc=0
out=$(FAKE_XCODE_LICENSE=ok FAKE_KEYCHAIN=locked FAKE_CERTS=ok FAKE_DUO_PAIRED=1 run_studio --doctor 2>&1) || rc=$?
[[ "$rc" -eq 0 ]] && grep -q "Doctor summary: 0 failure(s)" <<< "$out" \
  && grep -q "\[PASS\] Build keychain: chatterbox-build.keychain-db unlocked over SSH (codesign verified)" <<< "$out" \
  && grep -q "\[PASS\] Shelby's Duo" <<< "$out" \
  && grep -q "chatterbox-build.keychain-db" "$fixture/kc-unlock.log" \
  || fail "healthy --doctor with build keychain (rc=$rc): $out"
pass "--doctor passes cleanly with dedicated build signing keychain even when login keychain is locked"

# 4. --sync=working mirrors dirty root + Core edits, preserves warm DerivedData, smart xcodegen
echo 'let dirtyRoot = true' > "$local_repo/Chatterbox/Main.swift"
echo 'let dirtyCore = true' > "$local_repo/Core/Shared/App.swift"
mkdir -p "$local_repo/output"
echo "skip-me" > "$local_repo/output/ignored.png"
rm -f "$fixture/xcodegen.log"

out=$(run_studio --sync=working -- /bin/bash -c 'cat Chatterbox/Main.swift; cat Core/Shared/App.swift; cat build/DerivedData/sentinel; [[ ! -e output/ignored.png ]] && echo NO_OUTPUT')
grep -q "dirtyRoot" <<< "$out" && grep -q "dirtyCore" <<< "$out" \
  && grep -q "warm-cache" <<< "$out" && grep -q "NO_OUTPUT" <<< "$out" \
  || fail "working sync output: $out"
# First sync generates project if missing; second unchanged sync must NOT rerun xcodegen.
rm -f "$fixture/xcodegen.log"
run_studio --sync=working -- true >/dev/null
[[ ! -f "$fixture/xcodegen.log" ]] || fail "xcodegen should not re-run when project.yml and sources are unchanged"
# Adding a new Swift source file MUST trigger xcodegen automatically.
echo 'let extra = 1' > "$local_repo/Core/Shared/NewFile.swift"
run_studio --sync=working -- true >/dev/null
[[ -f "$fixture/xcodegen.log" ]] && grep -q "xcodegen_ran" "$fixture/xcodegen.log" \
  || fail "xcodegen did not run after adding Core/Shared/NewFile.swift"
pass "--sync=working mirrors root + Core edits, preserves warm DerivedData, and runs xcodegen only on structural changes"

# 5. --sync=git refuses dirty working tree, then succeeds cleanly after commit + push
rc=0
out=$(run_studio --sync=git -- true 2>&1) || rc=$?
[[ "$rc" -ne 0 ]] && grep -q "Clean git sync refused" <<< "$out" \
  || fail "--sync=git should refuse dirty tree (rc=$rc): $out"

git -C "$local_repo/Core" add . && git -C "$local_repo/Core" commit --quiet -m "core v2"
git -C "$local_repo/Core" push --quiet origin HEAD:main
git -C "$local_repo" add Chatterbox/Main.swift Core && git -C "$local_repo" commit --quiet -m "root v2"
git -C "$local_repo" push --quiet origin HEAD:main
want_root=$(git -C "$local_repo" rev-parse HEAD)
want_core=$(git -C "$local_repo/Core" rev-parse HEAD)
out=$(run_studio --sync=git -- /bin/bash -c 'echo "R=$(git rev-parse HEAD) C=$(git -C Core rev-parse HEAD)"')
grep -q "R=$want_root C=$want_core" <<< "$out" || fail "--sync=git SHA mismatch: $out"
pass "--sync=git refuses dirty trees and checks out exact detached root + Core SHAs when clean"

# 6. Environment scrubbing & safe forward allowlist + CHATTERBOX_SIM_SLOTS=1 default
out=$(
  CHATTERBOX_SESSION_ID=leak-me \
  CHATTERBOX_DATA_DIR=/bad/data \
  CHATTERBOX_SOCKET=/bad/sock \
  MOBILE_TEST_ONLY="HomeNavTests/HomeNavTests/testA" \
  CHATTERBOX_WMO=1 \
  run_studio --sync=none -- /bin/bash -c \
    'echo "SID=${CHATTERBOX_SESSION_ID:-clean} DATA=${CHATTERBOX_DATA_DIR:-clean} SOCK=${CHATTERBOX_SOCKET:-clean} REMOTE=${CHATTERBOX_STUDIO_REMOTE:-} SIM=${CHATTERBOX_SIM_SLOTS:-} ONLY=${MOBILE_TEST_ONLY:-} WMO=${CHATTERBOX_WMO:-}"'
)
[[ "$out" == "SID=clean DATA=clean SOCK=clean REMOTE=1 SIM=1 ONLY=HomeNavTests/HomeNavTests/testA WMO=1" ]] \
  || fail "env scrubbing mismatch: $out"
pass "CHATTERBOX_* daemon vars are scrubbed, allowlist forwarded, and CHATTERBOX_SIM_SLOTS defaults to 1"

# 7. Single-owner remote builder lock: concurrent serialization + dead-PID stale lock takeover
timeline="$fixture/lock-timeline.log"
run_studio --sync=none -- /bin/bash -c "echo A_START >> '$timeline'; sleep 1.5; echo A_END >> '$timeline'" >/dev/null 2>"$fixture/a.err" &
pid_a=$!
sleep 0.4
run_studio --sync=none -- /bin/bash -c "echo B_START >> '$timeline'; echo B_END >> '$timeline'" >/dev/null 2>"$fixture/b.err" &
pid_b=$!
wait "$pid_a" "$pid_b"
seq_str=$(tr '\n' ' ' < "$timeline")
[[ "$seq_str" == "A_START A_END B_START B_END " ]] || fail "concurrent runs overlapped: $seq_str"
grep -q "waiting for remote builder" "$fixture/b.err" || fail "missing wait message: $(cat "$fixture/b.err")"

# Dead-PID stale lock takeover
mkdir -p "$lock_dir"
printf '999999\n' > "$lock_dir/pid"
printf '/stale/worktree\n' > "$lock_dir/worktree"
printf 'stale-token\n' > "$lock_dir/token"
out=$(run_studio --sync=none -- echo RECLAIMED 2>&1)
grep -q "reclaimed stale remote builder lock" <<< "$out" && grep -q "RECLAIMED" <<< "$out" \
  || fail "stale lock not reclaimed: $out"
[[ ! -d "$lock_dir" ]] || fail "lock dir left behind after foreground run"
pass "remote builder lock serializes concurrent runs and reclaims dead-PID stale locks"

# 8. Detached lifecycle: --detach, --lock-status, --status, --attach (with exit code + logs), --cancel
run_studio --sync=none --detach job-ok -- /bin/bash -c 'echo "step 1"; sleep 1.2; mkdir -p build/test-logs; echo "detached log" > build/test-logs/job-ok.log; echo "done"; exit 7' >"$fixture/detach.out"
grep -q "Started detached job 'job-ok'" "$fixture/detach.out" || fail "detach start output: $(cat "$fixture/detach.out")"
lstat=$(run_studio --lock-status)
grep -q "held" <<< "$lstat" || fail "expected lock held during detached run: $lstat"
jstat=$(run_studio --status job-ok)
grep -q "Job job-ok:" <<< "$jstat" || fail "unexpected status: $jstat"
rc=0
att=$(run_studio --attach job-ok 2>"$fixture/attach.err") || rc=$?
[[ "$rc" -eq 7 ]] && grep -q "step 1" <<< "$att" && grep -q "done" <<< "$att" \
  || fail "attach mismatch (rc=$rc): $att"
sleep 0.2
lstat2=$(run_studio --lock-status)
grep -q "free" <<< "$lstat2" || fail "lock should be free after detached job exits: $lstat2"
find "$local_repo/build/test-logs" -name "job-ok.log" | grep -q "job-ok.log" \
  || fail "attach did not pull back detached job logs"

# --cancel stops a running detached job and frees the lock
run_studio --sync=none --detach job-cancel -- /bin/bash -c 'sleep 30' >/dev/null
canc=$(run_studio --cancel job-cancel)
grep -q "Cancelled 'job-cancel'" <<< "$canc" || fail "cancel failed: $canc"
lstat3=$(run_studio --lock-status)
grep -q "free" <<< "$lstat3" || fail "lock not freed after cancel: $lstat3"
pass "detached lifecycle (--detach, --lock-status, --status, --attach, --cancel) and lock handoff work end-to-end"

# 9. `studio-run.sh test` pulls logs and failure screenshots back even on non-zero exit
rc=0
out=$(run_studio test -- /bin/bash -c 'sleep 1; mkdir -p build/test-logs build/mobile-scroll.fake/screenshots; echo "fail detail" > build/test-logs/suite-fail.log; echo "PNG" > build/mobile-scroll.fake/screenshots/fail.png; exit 3' 2>&1) || rc=$?
[[ "$rc" -eq 3 ]] || fail "expected exit 3 from failing test, got $rc"
find "$local_repo/build/test-logs" -name "suite-fail.log" | grep -q "suite-fail.log" \
  || fail "failing test log was not pulled back"
find "$local_repo/build/test-logs" -name "fail.png" | grep -q "fail.png" \
  || fail "failing screenshot was not pulled back"
pass "test mode pulls back test logs and failure screenshots even when the remote test fails"

# 10. Phase 2: scripts/tests-for.sh --studio (local selection + fail-fast + detached --all + log pull)
rm -rf "$local_repo/output"
mkdir -p "$local_repo/scripts/lib"
cat > "$local_repo/scripts/check-sources.sh" <<'EOF'
#!/bin/bash
echo "Sources check out."
EOF
chmod +x "$local_repo/scripts/check-sources.sh"
cp "$root/scripts/studio-run.sh" "$local_repo/scripts/studio-run.sh"
cp "$root/scripts/lib/studio_run.py" "$local_repo/scripts/lib/studio_run.py"
cp "$root/scripts/tests-for.sh" "$local_repo/scripts/tests-for.sh"
cp "$root/scripts/check-release.py" "$local_repo/scripts/check-release.py"
chmod +x "$local_repo/scripts/studio-run.sh" "$local_repo/scripts/lib/studio_run.py" "$local_repo/scripts/tests-for.sh" "$local_repo/scripts/check-release.py"
cat > "$local_repo/scripts/test-map.txt" <<'EOF'
Chatterbox/Main.swift test-alpha.sh
Core/Shared/App.swift test-beta.sh
EOF
cat > "$local_repo/scripts/test-alpha.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
echo "ALPHA_RAN remote=${CHATTERBOX_STUDIO_REMOTE:-0} sim=${CHATTERBOX_SIM_SLOTS:-0}"
grep -q "phase2Dirty" Chatterbox/Main.swift && echo "ALPHA_SAW_DIRTY"
if [[ -f "$PWD/.fail-alpha" ]]; then exit 1; fi
EOF
cat > "$local_repo/scripts/test-beta.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
echo "BETA_RAN remote=${CHATTERBOX_STUDIO_REMOTE:-0} sim=${CHATTERBOX_SIM_SLOTS:-0}"
EOF
chmod +x "$local_repo/scripts/test-alpha.sh" "$local_repo/scripts/test-beta.sh"

# Commit baseline scripts first so working-tree diff only contains our edit to Chatterbox/Main.swift.
git -C "$local_repo" add scripts && git -C "$local_repo" commit --quiet -m "add phase 2 scripts"
git -C "$local_repo" push --quiet origin HEAD:main

echo 'let phase2Dirty = true' > "$local_repo/Chatterbox/Main.swift"
rc=0
out=$("$local_repo/scripts/tests-for.sh" --studio --run --fail-fast 2>&1) || rc=$?
[[ "$rc" -eq 0 ]] && grep -q -- "--- scripts/test-alpha.sh" <<< "$out" && ! grep -q -- "--- scripts/test-beta.sh" <<< "$out" \
  && grep -q "1 passed, 0 failed" <<< "$out" \
  || fail "tests-for.sh --studio selection/run failed (rc=$rc): $out"
alpha_log=$(find "$local_repo/build/test-logs" -name "test-alpha.log" | head -n 1)
[[ -n "$alpha_log" ]] && grep -q "ALPHA_RAN remote=1 sim=1" "$alpha_log" && grep -q "ALPHA_SAW_DIRTY" "$alpha_log" \
  || fail "pulled test-alpha.log missing expected content: ${alpha_log:-none}"

# Verify --fail-fast stops after first failure on Studio
touch "$local_repo/.fail-alpha"
rc=0
out=$("$local_repo/scripts/tests-for.sh" --studio --run --fail-fast --all 2>&1) || rc=$?
rm -f "$local_repo/.fail-alpha"
[[ "$rc" -eq 1 ]] && grep -q "1 failed, 0 known flaky failed, 1 not run" <<< "$out" \
  || fail "tests-for.sh --studio --fail-fast did not stop early (rc=$rc): $out"

# Verify --studio --detach NAME --run --all
out=$("$local_repo/scripts/tests-for.sh" --studio --detach full-suite --run --all 2>&1)
grep -q "Started detached job 'full-suite'" <<< "$out" || fail "tests-for detached start: $out"
att=$(run_studio --attach full-suite 2>&1)
grep -q "2 passed, 0 failed" <<< "$att" || fail "tests-for detached attach: $att"
pass "tests-for.sh --studio computes selection locally, enforces --fail-fast, supports --detach, and pulls logs"

# 11. Phase 2: scripts/testflight.sh --studio (dirty refusal, failed upload guard, detached + receipt & MOBILE_REF sync)
cat > "$local_repo/scripts/testflight.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
use_studio=0
studio_args=()
for arg in "$@"; do
  if [[ "$arg" == --studio ]]; then use_studio=1; else studio_args+=("$arg"); fi
done
if (( use_studio )); then
  exec scripts/studio-run.sh testflight ${studio_args[@]+"${studio_args[@]}"}
fi
echo "STUDIO_TESTFLIGHT_RUNNING remote=${CHATTERBOX_STUDIO_REMOTE:-0}"
common=$(git rev-parse --git-common-dir)
mkdir -p "$common/release-checks" build/test-logs
echo "tf log output" > build/test-logs/tf-studio.log
if [[ -f "$HOME/.fail-tf" ]]; then
  echo "Simulated TestFlight upload error" >&2
  exit 1
fi
printf 'digest-pdf\n' > "$common/release-checks/mobile-pdf.passed"
printf 'digest-nav\n' > "$common/release-checks/mobile-home-nav.passed"
echo "Uploaded build 202612180800."
EOF
chmod +x "$local_repo/scripts/testflight.sh"

# Dirty working tree must be refused before touching Studio
rc=0
out=$("$local_repo/scripts/testflight.sh" --studio 2>&1) || rc=$?
[[ "$rc" -ne 0 ]] && grep -q "Clean git sync refused" <<< "$out" \
  || fail "testflight.sh --studio should refuse dirty tree (rc=$rc): $out"

# Commit & push clean tree
git -C "$local_repo" add Chatterbox/Main.swift scripts/testflight.sh
git -C "$local_repo" commit --quiet -m "clean release for testflight"
git -C "$local_repo" push --quiet origin HEAD:main
tf_head=$(git -C "$local_repo" rev-parse HEAD)

# Failed remote TestFlight must NOT sync receipts or advance refs/chatterbox/deployed/mobile
touch "$fake_home/.fail-tf"
rc=0
out=$("$local_repo/scripts/testflight.sh" --studio 2>&1) || rc=$?
rm -f "$fake_home/.fail-tf"
[[ "$rc" -eq 1 ]] || fail "failed testflight.sh --studio should exit 1 (got $rc): $out"
[[ -z "$(git -C "$local_repo" for-each-ref --format='%(objectname)' refs/chatterbox/deployed/mobile)" ]] \
  || fail "failed testflight must not update local MOBILE_REF"
[[ ! -f "$local_repo/.git/release-checks/mobile-pdf.passed" ]] \
  || fail "failed testflight must not sync receipts"

# Successful detached + live-tailed TestFlight syncs receipts and updates local MOBILE_REF
out=$("$local_repo/scripts/testflight.sh" --studio 2>&1)
grep -q "STUDIO_TESTFLIGHT_RUNNING remote=1" <<< "$out" \
  && grep -q "Uploaded build 202612180800." <<< "$out" \
  && grep -q "Synced release check receipt(s)" <<< "$out" \
  && grep -q "Updated local refs/chatterbox/deployed/mobile" <<< "$out" \
  || fail "testflight.sh --studio success output: $out"
[[ "$(cat "$local_repo/.git/release-checks/mobile-pdf.passed")" == "digest-pdf" ]] \
  && [[ "$(cat "$local_repo/.git/release-checks/mobile-home-nav.passed")" == "digest-nav" ]] \
  || fail "release-checks receipts did not sync back locally"
[[ "$(git -C "$local_repo" for-each-ref --format='%(objectname)' refs/chatterbox/deployed/mobile)" == "$tf_head" ]] \
  || fail "local refs/chatterbox/deployed/mobile did not advance to $tf_head"

# Foreground --no-detach also succeeds cleanly
out=$("$local_repo/scripts/testflight.sh" --studio --no-detach 2>&1)
grep -q "Uploaded build 202612180800." <<< "$out" || fail "testflight --no-detach failed: $out"
pass "testflight.sh --studio enforces clean git sync, guards failures, runs detached with live tail, and syncs receipts + MOBILE_REF"

# 12. Phase 3: scripts/install-phone.sh --studio (direct Studio install vs MacBook copy-back fallback)
cp "$root/scripts/install-phone.sh" "$local_repo/scripts/install-phone.sh"
chmod +x "$local_repo/scripts/install-phone.sh"
mkdir -p "$local_repo/scripts/lib"
cat > "$local_repo/scripts/lib/build-lock.sh" <<'EOF'
#!/bin/bash
with_derived_data_lock() { shift; "$@"; }
EOF
cat > "$local_repo/scripts/lib/check-embedded.sh" <<'EOF'
#!/bin/bash
check_embedded() { [[ -d "$1" ]]; }
EOF
chmod +x "$local_repo/scripts/lib/build-lock.sh" "$local_repo/scripts/lib/check-embedded.sh"

# Upgrade stubbed xcrun + xcodebuild to support devicectl --json-output and iOS/Mac bundle synthesis.
cat > "$remote_tools/xcrun" <<EOF
#!/bin/bash
if [[ "\${FAKE_XCODE_LICENSE:-ok}" != ok ]]; then
  echo "You have not agreed to the Xcode license agreements." >&2
  exit 69
fi
if [[ "\${1:-}" == simctl ]]; then
  echo "== Runtimes =="
  echo "iOS 27.2 (27.2 - 24B8117) - com.apple.CoreSimulator.SimRuntime.iOS-27-2"
elif [[ "\${1:-}" == devicectl ]]; then
  shift
  if [[ "\${1:-}" == list && "\${2:-}" == devices ]]; then
    out_json=""
    while [[ \$# -gt 0 ]]; do
      if [[ "\$1" == --json-output ]]; then out_json="\$2"; shift 2; else shift; fi
    done
    if [[ -n "\$out_json" ]]; then
      if [[ "\${FAKE_REMOTE_DUO_PAIRED:-0}" == 1 ]]; then
        cat > "\$out_json" <<'JSON'
{"result":{"devices":[{"deviceProperties":{"name":"Shelby's Duo","developerModeStatus":"enabled"},"hardwareProperties":{"reality":"physical","platform":"iOS","udid":"STUDIO-DUO-UDID"},"connectionProperties":{"pairingState":"paired"}}]}}
JSON
      else
        echo '{"result":{"devices":[]}}' > "\$out_json"
      fi
    elif [[ "\${FAKE_DUO_PAIRED:-0}" == 1 ]]; then
      echo "Shelby's Duo   00008160-000C11243440000A   available (paired)   iPhone   physical"
    else
      echo "No devices"
    fi
  elif [[ "\${1:-}" == device && "\${2:-}" == install ]]; then
    echo "REMOTE_DEVICECTL_INSTALL \$*" >> "$fixture/devicectl.log"
    echo "App installed."
  elif [[ "\${1:-}" == device && "\${2:-}" == process ]]; then
    echo "REMOTE_DEVICECTL_LAUNCH \$*" >> "$fixture/devicectl.log"
  fi
fi
EOF
cat > "$fake_bin/local-xcrun" <<EOF
#!/bin/bash
if [[ "\${1:-}" == devicectl ]]; then
  shift
  if [[ "\${1:-}" == list && "\${2:-}" == devices ]]; then
    out_json=""
    while [[ \$# -gt 0 ]]; do
      if [[ "\$1" == --json-output ]]; then out_json="\$2"; shift 2; else shift; fi
    done
    if [[ -n "\$out_json" ]]; then
      if [[ "\${FAKE_LOCAL_DUO_PAIRED:-1}" == 1 ]]; then
        cat > "\$out_json" <<'JSON'
{"result":{"devices":[{"deviceProperties":{"name":"Shelby's Duo","developerModeStatus":"enabled"},"hardwareProperties":{"reality":"physical","platform":"iOS","udid":"LOCAL-DUO-UDID"},"connectionProperties":{"pairingState":"paired"}}]}}
JSON
      else
        echo '{"result":{"devices":[]}}' > "\$out_json"
      fi
    fi
  elif [[ "\${1:-}" == device && "\${2:-}" == install ]]; then
    echo "LOCAL_DEVICECTL_INSTALL \$*" >> "$fixture/devicectl.log"
    echo "App installed locally."
  elif [[ "\${1:-}" == device && "\${2:-}" == process ]]; then
    echo "LOCAL_DEVICECTL_LAUNCH \$*" >> "$fixture/devicectl.log"
  fi
fi
EOF
cat > "$fake_bin/local-codesign" <<'EOF'
#!/bin/bash
[[ "${FAKE_LOCAL_CODESIGN_FAIL:-0}" == 0 ]]
EOF
cat > "$remote_tools/xcodebuild" <<'EOF'
#!/bin/bash
if [[ "${FAKE_XCODE_LICENSE:-ok}" != ok ]]; then
  echo "You have not agreed to the Xcode license agreements." >&2
  exit 69
fi
if [[ "${1:-}" == -version ]]; then
  echo "Xcode 27.2"
  echo "Build version 27B52"
  exit 0
fi
scheme="" config="" derived=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -scheme) scheme="$2"; shift 2 ;;
    -configuration) config="$2"; shift 2 ;;
    -derivedDataPath) derived="$2"; shift 2 ;;
    *) shift ;;
  esac
done
if [[ "$scheme" == ChatterboxMobile ]]; then
  flavor=$([[ "$config" == Dev ]] && echo dev || echo real)
  [[ -n "${FAKE_BUILT_FLAVOR:-}" ]] && flavor="$FAKE_BUILT_FLAVOR"
  app="$derived/Build/Products/$config-iphoneos/ChatterboxMobile.app"
  mkdir -p "$app"
  /usr/libexec/PlistBuddy -c "Add :ChatterboxFlavor string $flavor" "$app/Info.plist" >/dev/null 2>&1 || /usr/libexec/PlistBuddy -c "Set :ChatterboxFlavor $flavor" "$app/Info.plist"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string com.shelbyklein.Chatterbox.mobile.$flavor" "$app/Info.plist" >/dev/null 2>&1 || true
elif [[ "$scheme" == Chatterbox ]]; then
  flavor=$([[ "$config" == Dev ]] && echo dev || echo real)
  [[ -n "${FAKE_BUILT_FLAVOR:-}" ]] && flavor="$FAKE_BUILT_FLAVOR"
  app_name=$([[ "$config" == Dev ]] && echo "Chatterbox Dev.app" || echo "Chatterbox.app")
  daemon_name=$([[ "$config" == Dev ]] && echo "chatterboxd-dev" || echo "chatterboxd")
  app="$derived/Build/Products/$config/$app_name"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers/ChatterboxHost.app/Contents"
  printf '#!/bin/sh\necho daemon\n' > "$app/Contents/MacOS/$daemon_name"
  chmod +x "$app/Contents/MacOS/$daemon_name"
  /usr/libexec/PlistBuddy -c "Add :ChatterboxFlavor string $flavor" "$app/Contents/Info.plist" >/dev/null 2>&1 || /usr/libexec/PlistBuddy -c "Set :ChatterboxFlavor $flavor" "$app/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Add :ChatterboxFlavor string $flavor" "$app/Contents/Helpers/ChatterboxHost.app/Contents/Info.plist" >/dev/null 2>&1 || /usr/libexec/PlistBuddy -c "Set :ChatterboxFlavor $flavor" "$app/Contents/Helpers/ChatterboxHost.app/Contents/Info.plist"
fi
EOF
chmod +x "$remote_tools/xcrun" "$remote_tools/xcodebuild" "$fake_bin/local-xcrun" "$fake_bin/local-codesign"
export CHATTERBOX_STUDIO_XCRUN_BIN="$fake_bin/local-xcrun"
export CHATTERBOX_STUDIO_CODESIGN_BIN="$fake_bin/local-codesign"

# 12a. Direct install on Studio when Duo is paired there (never invokes local devicectl install)
rm -f "$fixture/devicectl.log"
rc=0
out=$(FAKE_REMOTE_DUO_PAIRED=1 CHATTERBOX_LOCAL_ONLY=1 "$local_repo/scripts/install-phone.sh" --studio --dev "Shelby's Duo" 2>&1) || rc=$?
[[ "$rc" -eq 0 ]] && grep -q "paired directly on fake-studio" <<< "$out" \
  && grep -q "REMOTE_DEVICECTL_INSTALL" "$fixture/devicectl.log" \
  && ! grep -q "LOCAL_DEVICECTL_INSTALL" "$fixture/devicectl.log" \
  || fail "direct Studio phone install failed (rc=$rc): $out | log: $(cat "$fixture/devicectl.log" 2>/dev/null || true)"

# 12b. Copy-back fallback when Duo is paired only on MacBook
rm -f "$fixture/devicectl.log"
rc=0
out=$(FAKE_REMOTE_DUO_PAIRED=0 FAKE_LOCAL_DUO_PAIRED=1 CHATTERBOX_LOCAL_ONLY=1 "$local_repo/scripts/install-phone.sh" --studio --dev "Shelby's Duo" 2>&1) || rc=$?
[[ "$rc" -eq 0 ]] && grep -q "installing via copy-back" <<< "$out" \
  && grep -q "LOCAL_DEVICECTL_INSTALL" "$fixture/devicectl.log" \
  && ! grep -q "REMOTE_DEVICECTL_INSTALL" "$fixture/devicectl.log" \
  && [[ -d "$local_repo/build/DerivedDataMobile-Dev/Build/Products/Dev-iphoneos/ChatterboxMobile.app" ]] \
  || fail "copy-back phone install fallback failed (rc=$rc): $out | log: $(cat "$fixture/devicectl.log" 2>/dev/null || true)"
pass "install-phone.sh --studio installs directly when paired on Studio and falls back cleanly to copy-back on MacBook"

# 13. Phase 3: install.sh --studio --also-studio (dual-Mac single build) + signature/flavor rejection + install-dev.sh --studio
cp "$root/scripts/install.sh" "$local_repo/scripts/install.sh"
cat > "$local_repo/scripts/check-release.py" <<'EOF'
#!/usr/bin/python3 -I
import pathlib, subprocess, sys
root = pathlib.Path(__file__).resolve().parents[1]
platform, action = sys.argv[1], sys.argv[2]
tree = subprocess.check_output(["git", "-C", str(root), "write-tree"], text=True).strip()
if action == "prepare":
    common = pathlib.Path(subprocess.check_output(["git", "-C", str(root), "rev-parse", "--git-common-dir"], text=True).strip())
    rc = (root / common).resolve() / "release-checks"
    rc.mkdir(parents=True, exist_ok=True)
    (rc / "seen-sync.passed").write_text("fake-seen-digest\n")
    print(tree)
elif action == "verify":
    if sys.argv[3] != tree:
        sys.exit("Release inputs changed during the build.")
EOF
chmod +x "$local_repo/scripts/check-release.py"
cat > "$local_repo/scripts/lib/install-studio-host.sh" <<EOF
#!/bin/bash
echo "STUDIO_HOST_UPDATE \$*" >> "$fixture/mac-install.log"
EOF
cat > "$local_repo/scripts/restart-service.sh" <<EOF
#!/bin/bash
echo "STUDIO_RESTART \$*" >> "$fixture/mac-install.log"
EOF
cat > "$local_repo/scripts/lib/mac-install.sh" <<EOF
#!/bin/bash
MAC_DERIVED_DATA=build/DerivedData
MAC_CONFIGURATION="\${MAC_CONFIGURATION:-Release}"
BUILD="\$MAC_DERIVED_DATA/Build/Products/\$MAC_CONFIGURATION/Chatterbox.app"
mac_check_no_overwrite() {
  if [[ "\${FAKE_NO_OVERWRITE_FAIL:-0}" == 1 ]]; then
    echo "Refusing to overwrite /Applications/Chatterbox.app: simulated newer install" >&2
    return 1
  fi
}
mac_install_bundle() {
  echo "MACBOOK_INSTALL_BUNDLE commit=\${MAC_INSTALL_COMMIT:-} build=\$BUILD args=\$*" >> "$fixture/mac-install.log"
  [[ -d "\$BUILD" ]]
}
EOF
cat > "$local_repo/scripts/install-dev.sh" <<EOF
#!/bin/bash
set -euo pipefail
cd "\$(dirname "\$0")/.."
studio=0 also_studio=0 now=0 reopen=1 studio_update=""
for arg in "\$@"; do
  case "\$arg" in
    --studio) studio=1 ;;
    --also-studio|--both-macs) studio=1; also_studio=1 ;;
    --now) now=1 ;;
    --no-open) reopen=0 ;;
    --studio-update=*) studio_update="\${arg#*=}" ;;
  esac
done
if (( studio )); then
  cmd=(/usr/bin/python3 -I scripts/lib/studio_run.py install-dev)
  (( also_studio )) && cmd+=(--also-studio)
  (( now )) && cmd+=(--now)
  (( !reopen )) && cmd+=(--no-open)
  exec "\${cmd[@]}"
fi
if [[ -n "\$studio_update" ]]; then
  echo "STUDIO_DEV_UPDATE \$studio_update" >> "$fixture/mac-install.log"
  exit 0
fi
echo "MACBOOK_DEV_INSTALL existing=\${CHATTERBOX_USE_EXISTING_BUILD:-0} now=\$now reopen=\$reopen" >> "$fixture/mac-install.log"
[[ -d build/DerivedData-Dev/Build/Products/Dev/"Chatterbox Dev.app" ]]
EOF
chmod +x "$local_repo/scripts/install.sh" "$local_repo/scripts/lib/install-studio-host.sh" \
         "$local_repo/scripts/restart-service.sh" "$local_repo/scripts/lib/mac-install.sh" "$local_repo/scripts/install-dev.sh"

# Commit & push all Phase 3 scripts into fake origin for clean --sync=git Release tests
git -C "$local_repo" add scripts/
git -C "$local_repo" commit --quiet -m "add phase 3 scripts"
git -C "$local_repo" push --quiet origin HEAD:main
mac_head=$(git -C "$local_repo" rev-parse --short HEAD)

# Fake existing Studio apps for --also-studio digest check
fake_studio_apps="$fixture/studio-apps"
mkdir -p "$fake_studio_apps/Chatterbox.app/Contents/MacOS" "$fake_studio_apps/Chatterbox Dev.app/Contents/MacOS"
printf 'old-real-daemon' > "$fake_studio_apps/Chatterbox.app/Contents/MacOS/chatterboxd"
printf 'old-dev-daemon' > "$fake_studio_apps/Chatterbox Dev.app/Contents/MacOS/chatterboxd-dev"
want_real_sha=$(shasum -a 256 "$fake_studio_apps/Chatterbox.app/Contents/MacOS/chatterboxd" | awk '{print $1}')
want_dev_sha=$(shasum -a 256 "$fake_studio_apps/Chatterbox Dev.app/Contents/MacOS/chatterboxd-dev" | awk '{print $1}')
export CHATTERBOX_STUDIO_APP_DIR="$fake_studio_apps"

# 13a. Rejection: mac_check_no_overwrite blocks before touching Studio
rm -f "$fixture/mac-install.log"
rc=0
out=$(FAKE_NO_OVERWRITE_FAIL=1 "$local_repo/scripts/install.sh" --studio 2>&1) || rc=$?
[[ "$rc" -ne 0 ]] && grep -q "Refusing to overwrite" <<< "$out" && [[ ! -f "$fixture/mac-install.log" ]] \
  || fail "mac_check_no_overwrite did not block install.sh --studio (rc=$rc): $out"

# 13b. Rejection: local codesign failure aborts BEFORE installing on MacBook or Studio
rm -f "$fixture/mac-install.log"
rc=0
out=$(FAKE_LOCAL_CODESIGN_FAIL=1 "$local_repo/scripts/install.sh" --studio --also-studio 2>&1) || rc=$?
[[ "$rc" -ne 0 ]] && grep -q "failed deep signature verification" <<< "$out" && [[ ! -f "$fixture/mac-install.log" ]] \
  || fail "failed signature did not abort install.sh --studio (rc=$rc): $out"

# 13c. Rejection: mismatched flavor aborts BEFORE installing
rm -f "$fixture/mac-install.log"
rc=0
out=$(FAKE_BUILT_FLAVOR=dev "$local_repo/scripts/install.sh" --studio 2>&1) || rc=$?
[[ "$rc" -ne 0 ]] && grep -q "Flavor mismatch" <<< "$out" && [[ ! -f "$fixture/mac-install.log" ]] \
  || fail "mismatched flavor did not abort install.sh --studio (rc=$rc): $out"

# 13d. Dual-Mac single build: install.sh --studio --also-studio updates Studio AND installs on MacBook
rm -f "$fixture/mac-install.log"
rc=0
out=$("$local_repo/scripts/install.sh" --studio --also-studio 2>&1) || rc=$?
[[ "$rc" -eq 0 ]] && grep -q "STUDIO_HOST_UPDATE --update $want_real_sha" "$fixture/mac-install.log" \
  && grep -q "STUDIO_RESTART" "$fixture/mac-install.log" \
  && grep -q "MACBOOK_INSTALL_BUNDLE commit=$mac_head" "$fixture/mac-install.log" \
  && grep -q "Dual-Mac install: Mac Studio updated" <<< "$out" \
  || fail "install.sh --studio --also-studio failed (rc=$rc): $out | log: $(cat "$fixture/mac-install.log" 2>/dev/null || true)"

# 13e. install-dev.sh --studio --also-studio --no-open works with working-tree edits and skips local xcodebuild
echo '// dirty dev edit' >> "$local_repo/Chatterbox/Main.swift"
rm -f "$fixture/mac-install.log"
rc=0
out=$("$local_repo/scripts/install-dev.sh" --studio --also-studio --no-open 2>&1) || rc=$?
[[ "$rc" -eq 0 ]] && grep -q "STUDIO_DEV_UPDATE $want_dev_sha" "$fixture/mac-install.log" \
  && grep -q "MACBOOK_DEV_INSTALL existing=1 now=0 reopen=0" "$fixture/mac-install.log" \
  || fail "install-dev.sh --studio --also-studio failed (rc=$rc): $out | log: $(cat "$fixture/mac-install.log" 2>/dev/null || true)"
pass "install.sh --studio and install-dev.sh --studio verify signatures/flavor/overwrite, support --also-studio dual-Mac builds, and hand off cleanly"

echo "All studio-run.sh hermetic tests passed."
