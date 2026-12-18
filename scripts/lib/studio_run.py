#!/usr/bin/python3 -I
"""Remote build, test, and release runner targeting Shelby's M5 Max Mac Studio."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path

DEFAULT_HOST = "mac-studio"
DEFAULT_REMOTE_DIR = "~/Vibes/Chatterbox-builder"
DEFAULT_LOCK_DIR = "~/Library/Caches/Chatterbox/remote-builder.lock"
DEFAULT_SSH_TIMEOUT = 3
TEAM_OU = "9F3MKVW9C5"
JOB_NAME_RE = re.compile(r"^[A-Za-z0-9._-]+$")

# Explicit opt-in environment variables forwarded to remote builds/tests.
# All other CHATTERBOX_* daemon/session variables are stripped.
SAFE_FORWARD_ENV = (
    "MOBILE_TEST_ONLY",
    "MOBILE_SCROLL_ONLY",
    "CHATTERBOX_WMO",
    "MAC_CONFIGURATION",
    "CHATTERBOX_SIM_SLOTS",
    "CHATTERBOX_BUILD_JOBS",
    "CHATTERBOX_BUILD_SLOTS",
    "CHATTERBOX_COMPILE_CACHE",
    "CHATTERBOX_REUSE_SIMULATOR",
    "CHATTERBOX_TEST_ALLOWANCE",
    "CHATTERBOX_LOCAL_ONLY",
    "CHATTERBOX_BUILD_IGNORE_PRESSURE",
    "KEEP_TEST_BUILDS",
)

# Source paths checked for cleanliness under --sync=git (mirrors scripts/check-release.py).
CLEAN_SOURCE_PATHS = (
    "Chatterbox",
    "ChatterboxMobile",
    "ChatterboxDaemon",
    "ChatterboxHost",
    "ChatterboxRuntime",
    "Shared",
    "ChatterboxWidget",
    "ChatterboxShare",
    "prompts",
    "relay",
    "bin",
    "scripts",
    "tests",
    "project.yml",
    "Chatterbox.xcodeproj",
)

RSYNC_ROOT_EXCLUDES = (
    ".git",
    "/Core/",
    "/build/",
    "/.build/",
    "/DerivedData*",
    "/output/",
    "/.swiftpm/",
    ".DS_Store",
    ".studio-sync-manifest.json",
    "*.xcresult",
)

RSYNC_CORE_EXCLUDES = (
    ".git",
    "/build/",
    "/.build/",
    "/DerivedData*",
    "/.swiftpm/",
    ".DS_Store",
)

EX_UNAVAILABLE = 69


class StudioError(RuntimeError):
    def __init__(self, message: str, code: int = 1):
        super().__init__(message)
        self.code = code


class StudioConfig:
    def __init__(self, host: str | None = None, remote_dir: str | None = None,
                 lock_dir: str | None = None, timeout: int | None = None,
                 local_root: Path | None = None):
        self.host = host or os.environ.get("CHATTERBOX_STUDIO_SSH", DEFAULT_HOST)
        self.remote_dir = remote_dir or os.environ.get("CHATTERBOX_STUDIO_DIR", DEFAULT_REMOTE_DIR)
        self.lock_dir = lock_dir or os.environ.get("CHATTERBOX_STUDIO_LOCK_DIR", DEFAULT_LOCK_DIR)
        self.timeout = timeout if timeout is not None else int(os.environ.get("CHATTERBOX_STUDIO_SSH_TIMEOUT", str(DEFAULT_SSH_TIMEOUT)))
        self.ssh_bin = os.environ.get("CHATTERBOX_STUDIO_SSH_BIN", "ssh")
        self.rsync_bin = os.environ.get("CHATTERBOX_STUDIO_RSYNC_BIN", "rsync")
        env_root = os.environ.get("CHATTERBOX_STUDIO_LOCAL_ROOT")
        if local_root is not None:
            self.local_root = local_root.resolve()
        elif env_root:
            self.local_root = Path(env_root).resolve()
        else:
            self.local_root = Path(__file__).resolve().parents[2]

    def ssh_base(self) -> list[str]:
        return [
            self.ssh_bin,
            "-o", f"ConnectTimeout={self.timeout}",
            "-o", "BatchMode=yes",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
            self.host,
        ]

    def remote_path_expr(self, path: str) -> str:
        """Turn ~/foo into "$HOME/foo" for remote bash expansion, quoting safely."""
        if path == "~":
            return '"$HOME"'
        if path.startswith("~/"):
            return '"$HOME/"' + shlex.quote(path[2:])
        return shlex.quote(path)


def run_ssh(cfg: StudioConfig, script: str, *, capture: bool = True, check: bool = False,
            stdin_data: str | None = None) -> subprocess.CompletedProcess:
    cmd = cfg.ssh_base() + ["/bin/bash", "-s"]
    proc = subprocess.run(
        cmd,
        input=script if stdin_data is None else stdin_data,
        text=True,
        capture_output=capture,
    )
    if proc.returncode == 255:
        raise StudioError(
            f"Mac Studio ({cfg.host}) unreachable — re-run without --studio to build locally.",
            code=EX_UNAVAILABLE,
        )
    if check and proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip()
        raise StudioError(detail or f"Remote command failed (exit {proc.returncode})", code=proc.returncode)
    return proc


def check_ssh_reachable(cfg: StudioConfig) -> None:
    proc = subprocess.run(
        cfg.ssh_base() + ["true"],
        text=True,
        capture_output=True,
    )
    if proc.returncode != 0:
        raise StudioError(
            f"Mac Studio ({cfg.host}) unreachable — re-run without --studio to build locally.",
            code=EX_UNAVAILABLE,
        )


def git_out(repo: Path, *args: str) -> str:
    r = subprocess.run(["git", "-C", str(repo), *args], text=True, capture_output=True)
    if r.returncode != 0:
        return ""
    return r.stdout.strip()


def compute_project_signature(root: Path) -> str:
    """Fast SHA-256 of project.yml + source file paths (root & Core) to detect xcodegen needs."""
    h = hashlib.sha256()
    proj = root / "project.yml"
    if proj.is_file():
        h.update(b"project.yml\0")
        h.update(hashlib.sha256(proj.read_bytes()).digest())
    for rel_repo, prefix in ((root, ""), (root / "Core", "Core/")):
        if not (rel_repo / ".git").exists():
            continue
        r = subprocess.run(
            ["git", "-C", str(rel_repo), "ls-files", "-co", "--exclude-standard"],
            text=True,
            capture_output=True,
        )
        if r.returncode != 0:
            continue
        paths = sorted(
            p for p in r.stdout.splitlines()
            if p.endswith((".swift", ".m", ".mm", ".h", ".c", ".cpp", ".metal", ".storyboard", ".xib"))
            or p == "project.yml"
        )
        for p in paths:
            h.update((prefix + p + "\n").encode())
    return h.hexdigest()


def verify_clean_git(root: Path) -> tuple[str, str]:
    core = root / "Core"
    root_sha = git_out(root, "rev-parse", "HEAD")
    if not root_sha:
        raise StudioError(f"Not a git checkout: {root}")
    core_sha = git_out(core, "rev-parse", "HEAD") if (core / ".git").exists() else ""
    if core_sha:
        pin = git_out(root, "rev-parse", ":Core")
        if pin and pin != core_sha:
            raise StudioError("Clean git sync refused: staged Core gitlink differs from Core HEAD.")
    for repo in [root] + ([core] if core_sha else []):
        existing = [p for p in CLEAN_SOURCE_PATHS if (repo / p).exists()]
        if not existing:
            continue
        base = ["HEAD"] if repo == core else []
        changed = git_out(repo, "diff", "--name-only", *base, "--", *existing)
        untracked = git_out(repo, "ls-files", "--others", "--exclude-standard", "--", *existing)
        if changed or untracked:
            dirty = "\n".join(x for x in (changed, untracked) if x)
            raise StudioError(f"Clean git sync refused: uncommitted changes in {repo}:\n{dirty}")
    return root_sha, core_sha


class RemoteBuilderLock:
    """Holds ~/Library/Caches/Chatterbox/remote-builder.lock on Studio via a live SSH process.

    Closing stdin releases the lock cleanly; writing 'HANDOFF <pid>' transfers ownership to a
    detached Studio process whose own EXIT trap releases it (or dead-PID takeover reclaims it).
    """

    def __init__(self, cfg: StudioConfig, mode: str, job: str = ""):
        self.cfg = cfg
        self.mode = mode
        self.job = job
        self.token = uuid.uuid4().hex
        self.proc: subprocess.Popen | None = None
        self.holder_pid: str | None = None
        self._handed_off = False

    def acquire(self) -> None:
        lock_expr = self.cfg.remote_path_expr(self.cfg.lock_dir)
        worktree_q = shlex.quote(str(self.cfg.local_root))
        mode_q = shlex.quote(self.mode)
        job_q = shlex.quote(self.job)
        token_q = shlex.quote(self.token)
        script = f"""set -euo pipefail
lock={lock_expr}
mkdir -p "$(dirname "$lock")"
token={token_q}
handed_off=0
release() {{
  if (( ! handed_off )) && [[ -f "$lock/token" ]] && [[ "$(cat "$lock/token" 2>/dev/null || true)" == "$token" ]]; then
    rm -rf "$lock"
  fi
}}
trap release EXIT HUP INT TERM

announced=0
while ! mkdir "$lock" 2>/dev/null; do
  owner_pid=$(cat "$lock/pid" 2>/dev/null || true)
  owner_wt=$(cat "$lock/worktree" 2>/dev/null || true)
  owner_job=$(cat "$lock/job" 2>/dev/null || true)
  if [[ -z "$owner_pid" ]]; then
    mtime=$(stat -f %m "$lock" 2>/dev/null || echo 0)
    age=$(( $(date +%s) - mtime ))
    if (( age >= 5 )); then
      rm -rf "$lock" 2>/dev/null || true
      continue
    fi
    sleep 0.5
    continue
  fi
  if ! kill -0 "$owner_pid" 2>/dev/null; then
    echo "reclaimed stale remote builder lock (dead pid $owner_pid, worktree ${{owner_wt:-unknown}})" >&2
    rm -rf "$lock" 2>/dev/null || true
    continue
  fi
  if (( ! announced )); then
    extra=""
    [[ -n "$owner_job" ]] && extra=", job $owner_job"
    echo "waiting for remote builder (pid $owner_pid, worktree ${{owner_wt:-unknown}}$extra)" >&2
    announced=1
  fi
  sleep 1
done

printf '%s\\n' "$$" > "$lock/pid"
printf '%s\\n' {worktree_q} > "$lock/worktree"
printf '%s\\n' {mode_q} > "$lock/mode"
printf '%s\\n' {job_q} > "$lock/job"
printf '%s\\n' "$token" > "$lock/token"
date +%s > "$lock/started"
printf 'LOCKED %s %s\\n' "$$" "$token"

while IFS= read -r line; do
  case "$line" in
    HANDOFF\\ *)
      new_pid="${{line#HANDOFF }}"
      if [[ -n "$new_pid" ]]; then
        printf '%s\\n' "$new_pid" > "$lock/pid"
        handed_off=1
        echo "HANDED_OFF $new_pid"
        exit 0
      fi
      ;;
    RELEASE)
      exit 0
      ;;
  esac
done
"""
        cmd = self.cfg.ssh_base() + ["/bin/bash", "-c", script]
        self.proc = subprocess.Popen(
            cmd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=sys.stderr,
            text=True,
            bufsize=1,
        )
        assert self.proc.stdout is not None
        line = self.proc.stdout.readline()
        if not line:
            rc = self.proc.wait()
            if rc == 255:
                raise StudioError(
                    f"Mac Studio ({self.cfg.host}) unreachable — re-run without --studio to build locally.",
                    code=EX_UNAVAILABLE,
                )
            raise StudioError(f"Failed to acquire remote builder lock (exit {rc})", code=rc or 1)
        line = line.strip()
        if not line.startswith("LOCKED "):
            raise StudioError(f"Unexpected lock response from Studio: {line}")
        parts = line.split()
        self.holder_pid = parts[1] if len(parts) > 1 else None

    def handoff(self, detached_pid: str) -> None:
        if not self.proc or self._handed_off:
            return
        assert self.proc.stdin is not None and self.proc.stdout is not None
        self.proc.stdin.write(f"HANDOFF {detached_pid}\n")
        self.proc.stdin.flush()
        ack = self.proc.stdout.readline().strip()
        self._handed_off = True
        try:
            self.proc.stdin.close()
        except OSError:
            pass
        self.proc.wait(timeout=5)
        if not ack.startswith("HANDED_OFF "):
            raise StudioError(f"Remote lock handoff failed: {ack}")

    def release(self) -> None:
        if not self.proc:
            return
        if self._handed_off:
            self.proc = None
            return
        try:
            if self.proc.stdin and not self.proc.stdin.closed:
                self.proc.stdin.write("RELEASE\n")
                self.proc.stdin.flush()
                self.proc.stdin.close()
        except OSError:
            pass
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                self.proc.kill()
        self.proc = None


def build_keychain_unlock_snippet() -> str:
    """Unlock dedicated chatterbox-build.keychain-db over non-interactive SSH when configured."""
    return """_cb_kc="$HOME/Library/Keychains/chatterbox-build.keychain-db"
_cb_kp="$HOME/.config/chatterbox/build-keychain.pass"
if [[ -f "$_cb_kc" && -f "$_cb_kp" ]]; then
  _cb_pw=$(<"$_cb_kp")
  security unlock-keychain -p "$_cb_pw" "$_cb_kc" 2>/dev/null || true
  security list-keychains -d user -s "$_cb_kc" "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null || true
  unset _cb_pw
fi"""


def build_remote_env_exports() -> str:
    """Build bash snippet that scrubs all CHATTERBOX_* vars and re-exports only safe selectors."""
    lines = [
        'export PATH="${CHATTERBOX_STUDIO_PATH_PREFIX:-/opt/homebrew/bin:/usr/local/bin}:$PATH"',
        'for _cb_var in $(compgen -e CHATTERBOX_ || true); do unset "$_cb_var"; done',
        "export CHATTERBOX_STUDIO_REMOTE=1",
    ]
    sim_slots = os.environ.get("CHATTERBOX_SIM_SLOTS", "1")
    lines.append(f"export CHATTERBOX_SIM_SLOTS={shlex.quote(sim_slots)}")
    for key in SAFE_FORWARD_ENV:
        if key == "CHATTERBOX_SIM_SLOTS":
            continue
        val = os.environ.get(key)
        if val is not None:
            lines.append(f"export {key}={shlex.quote(val)}")
    lines.append(build_keychain_unlock_snippet())
    return "\n".join(lines)


def sync_working(cfg: StudioConfig, xcodegen_mode: str) -> None:
    remote_expr = cfg.remote_path_expr(cfg.remote_dir)
    # Resolve remote absolute directory and read previous manifest signature.
    prep = run_ssh(
        cfg,
        f"""set -euo pipefail
dir={remote_expr}
mkdir -p "$dir" "$dir/Core" "$dir/build/test-logs" "$dir/build/runs"
printf 'REMOTE_DIR=%s\\n' "$dir"
if [[ -f "$dir/.studio-sync-manifest.json" ]]; then
  cat "$dir/.studio-sync-manifest.json"
fi
""",
        check=True,
    )
    remote_abs = None
    manifest_lines: list[str] = []
    for line in prep.stdout.splitlines():
        if line.startswith("REMOTE_DIR=") and remote_abs is None:
            remote_abs = line.split("=", 1)[1]
        else:
            manifest_lines.append(line)
    if not remote_abs:
        raise StudioError("Could not resolve remote builder directory.")
    prev_sig = ""
    if manifest_lines:
        try:
            prev_sig = json.loads("\n".join(manifest_lines)).get("project_sig", "")
        except json.JSONDecodeError:
            prev_sig = ""

    ssh_rsh = f"{shlex.quote(cfg.ssh_bin)} -o ConnectTimeout={cfg.timeout} -o BatchMode=yes"

    def run_rsync(src_dir: Path, dst_path: str, excludes: tuple[str, ...]) -> None:
        cmd = [cfg.rsync_bin, "-az", "--delete", "-e", ssh_rsh]
        for ex in excludes:
            cmd.extend(["--exclude", ex])
        cmd.extend([str(src_dir).rstrip("/") + "/", f"{cfg.host}:{dst_path.rstrip('/')}/"])
        r = subprocess.run(cmd, text=True, capture_output=True)
        if r.returncode != 0:
            detail = (r.stderr or r.stdout or "").strip()
            raise StudioError(f"rsync failed ({src_dir} -> {dst_path}): {detail}", code=r.returncode)

    run_rsync(cfg.local_root, remote_abs, RSYNC_ROOT_EXCLUDES)
    if (cfg.local_root / "Core").is_dir():
        run_rsync(cfg.local_root / "Core", remote_abs + "/Core", RSYNC_CORE_EXCLUDES)

    project_sig = compute_project_signature(cfg.local_root)
    manifest = {
        "mode": "working",
        "source_worktree": str(cfg.local_root),
        "branch": git_out(cfg.local_root, "rev-parse", "--abbrev-ref", "HEAD"),
        "root_head": git_out(cfg.local_root, "rev-parse", "HEAD"),
        "core_head": git_out(cfg.local_root / "Core", "rev-parse", "HEAD") if (cfg.local_root / "Core/.git").exists() else "",
        "dirty": bool(git_out(cfg.local_root, "status", "--porcelain")),
        "project_sig": project_sig,
        "synced_at": int(time.time()),
    }
    need_xcodegen = (
        xcodegen_mode == "always"
        or (xcodegen_mode == "auto" and bool(prev_sig) and prev_sig != project_sig)
    )
    manifest_json = json.dumps(manifest, indent=2) + "\n"
    run_xcodegen_flag = "1" if need_xcodegen else "0"
    auto_missing_flag = "1" if xcodegen_mode == "auto" else "0"
    post = f"""set -euo pipefail
export PATH="${{CHATTERBOX_STUDIO_PATH_PREFIX:-/opt/homebrew/bin:/usr/local/bin}}:$PATH"
dir={shlex.quote(remote_abs)}
cd "$dir"
cat > "$dir/.studio-sync-manifest.json" <<'MANIFEST_EOF'
{manifest_json}MANIFEST_EOF
if [[ {run_xcodegen_flag} == 1 ]] || ([[ {auto_missing_flag} == 1 ]] && [[ -f project.yml && ! -f Chatterbox.xcodeproj/project.pbxproj ]]); then
  if command -v xcodegen >/dev/null 2>&1; then
    echo "Regenerating Xcode project on Mac Studio…" >&2
    xcodegen generate >/dev/null
  else
    echo "Warning: project.yml or source list changed, but xcodegen is not installed on Mac Studio." >&2
  fi
fi
"""
    run_ssh(cfg, post, check=True)


def sync_git(cfg: StudioConfig, xcodegen_mode: str) -> None:
    root_sha, core_sha = verify_clean_git(cfg.local_root)
    remote_expr = cfg.remote_path_expr(cfg.remote_dir)
    xcodegen_flag = "1" if xcodegen_mode == "always" else "0"
    script = f"""set -euo pipefail
export PATH="${{CHATTERBOX_STUDIO_PATH_PREFIX:-/opt/homebrew/bin:/usr/local/bin}}:$PATH"
dir={remote_expr}
if [[ ! -d "$dir/.git" ]]; then
  echo "Remote builder repo missing at $dir. Initialize it first (Phase 0)." >&2
  exit 1
fi
cd "$dir"
git fetch --quiet origin
if ! git cat-file -e {shlex.quote(root_sha)}^{{commit}} 2>/dev/null; then
  echo "Commit {root_sha[:10]} is not on origin yet. Push your commit before running --sync=git." >&2
  exit 1
fi
git checkout --force --quiet --detach {shlex.quote(root_sha)}
git reset --quiet --hard {shlex.quote(root_sha)}
git clean -fdq -e build/ -e .studio-sync-manifest.json
"""
    if core_sha:
        script += f"""if [[ ! -e "$dir/Core/.git" ]]; then
  git submodule update --init --quiet Core
fi
git -C "$dir/Core" fetch --quiet origin
if ! git -C "$dir/Core" cat-file -e {shlex.quote(core_sha)}^{{commit}} 2>/dev/null; then
  echo "Core commit {core_sha[:10]} is not on origin yet. Push Core before running --sync=git." >&2
  exit 1
fi
git -C "$dir/Core" checkout --force --quiet --detach {shlex.quote(core_sha)}
git -C "$dir/Core" reset --quiet --hard {shlex.quote(core_sha)}
git -C "$dir/Core" clean -fdq
"""
    script += f"""if [[ {xcodegen_flag} == 1 ]] && command -v xcodegen >/dev/null 2>&1; then
  xcodegen generate >/dev/null
fi
"""
    run_ssh(cfg, script, check=True)


def pull_logs(cfg: StudioConfig, marker_name: str, extra_files: list[str] | None = None) -> Path | None:
    remote_expr = cfg.remote_path_expr(cfg.remote_dir)
    extra_expr = " ".join(shlex.quote(f) for f in (extra_files or []))
    find_script = f"""set -euo pipefail
dir={remote_expr}
cd "$dir"
marker="build/{shlex.quote(marker_name)}"
files=()
if [[ -f "$marker" ]]; then
  while IFS= read -r f; do
    [[ -n "$f" ]] && files+=("$f")
  done < <(find build/test-logs build/mobile-* -type f \\( -path 'build/test-logs/*' -o -path '*/screenshots/*.png' -o -name '*.log' \\) -newer "$marker" 2>/dev/null || true)
  rm -f "$marker"
fi
for extra in {extra_expr}; do
  [[ -n "$extra" && -f "$extra" ]] && files+=("$extra")
done
if (( ${{#files[@]}} == 0 )); then
  exit 0
fi
tar -cf - "${{files[@]}}"
"""
    cmd = cfg.ssh_base() + ["/bin/bash", "-s"]
    proc = subprocess.run(cmd, input=find_script.encode(), capture_output=True)
    if proc.returncode != 0 or not proc.stdout:
        return None
    stamp = time.strftime("%Y%m%d-%H%M%S")
    dest = cfg.local_root / "build" / "test-logs" / f"studio-{stamp}"
    dest.mkdir(parents=True, exist_ok=True)
    unpack = subprocess.run(["tar", "-xf", "-", "-C", str(dest)], input=proc.stdout, capture_output=True)
    if unpack.returncode != 0:
        return None
    pulled = sorted(p for p in dest.rglob("*") if p.is_file())
    if not pulled:
        return None
    print(f"Pulled {len(pulled)} artifact(s) from Mac Studio to {dest}:", file=sys.stderr)
    for p in pulled[:15]:
        print(f"  {p}", file=sys.stderr)
    if len(pulled) > 15:
        print(f"  … and {len(pulled) - 15} more", file=sys.stderr)
    return dest


def run_foreground(cfg: StudioConfig, command: list[str], should_pull: bool) -> int:
    remote_expr = cfg.remote_path_expr(cfg.remote_dir)
    env_exports = build_remote_env_exports()
    marker_name = f".studio-run-start.{uuid.uuid4().hex}"
    cmd_str = " ".join(shlex.quote(a) for a in command)
    script = f"""set -uo pipefail
{env_exports}
dir={remote_expr}
cd "$dir"
mkdir -p build/test-logs build/runs
touch "build/{marker_name}"
{cmd_str}
"""
    proc = subprocess.run(cfg.ssh_base() + ["/bin/bash", "-s"], input=script, text=True)
    rc = proc.returncode
    if rc == 255:
        raise StudioError(
            f"Mac Studio ({cfg.host}) connection dropped during run.",
            code=EX_UNAVAILABLE,
        )
    if should_pull:
        pull_logs(cfg, marker_name)
    else:
        run_ssh(cfg, f'rm -f {remote_expr}/"build/{marker_name}"', check=False)
    return rc


def run_detached(cfg: StudioConfig, lock: RemoteBuilderLock, job_name: str, command: list[str]) -> int:
    if not JOB_NAME_RE.match(job_name):
        raise StudioError("Detached job NAME must contain only letters, digits, ., _, -", code=2)
    remote_expr = cfg.remote_path_expr(cfg.remote_dir)
    lock_expr = cfg.remote_path_expr(cfg.lock_dir)
    env_exports = build_remote_env_exports()
    cmd_str = " ".join(shlex.quote(a) for a in command)
    token_q = shlex.quote(lock.token)
    job_q = shlex.quote(job_name)
    # Build a small self-contained job script on Studio, launch it in its own session (setsid),
    # and hand the remote builder lock over to the detached wrapper's PID.
    launcher = f"""set -euo pipefail
dir={remote_expr}
lock={lock_expr}
cd "$dir"
mkdir -p build/runs build/test-logs
log="build/runs/{job_name}.log"
status="build/runs/{job_name}.status"
wrapper="build/runs/.{job_name}.runner.sh"
if [[ -f "$status" ]] && read -r st pid < "$status" && [[ "$st" == running ]] && kill -0 "$pid" 2>/dev/null; then
  echo "Detached job {job_name} is already running on Mac Studio (pid $pid)." >&2
  exit 1
fi
touch "build/.studio-detach-start.{job_name}"
cat > "$wrapper" <<'WRAPPER_EOF'
#!/bin/bash
set -uo pipefail
{env_exports}
dir={remote_expr}
lock={lock_expr}
token={token_q}
status="$dir/build/runs/{job_name}.status"
cleanup_lock() {{
  if [[ -f "$lock/token" ]] && [[ "$(cat "$lock/token" 2>/dev/null || true)" == "$token" ]]; then
    rm -rf "$lock"
  fi
}}
trap cleanup_lock EXIT
cd "$dir"
{cmd_str}
rc=$?
printf 'exit %s\\n' "$rc" > "$status"
exit "$rc"
WRAPPER_EOF
chmod +x "$wrapper"
py=""
if [[ -x "$HOME/.local/share/chatterbox-tools/runtime/bin/python3.14" ]]; then
  py="$HOME/.local/share/chatterbox-tools/runtime/bin/python3.14"
elif command -v python3 >/dev/null 2>&1; then
  py="$(command -v python3)"
fi
if [[ -n "$py" ]]; then
  "$py" -I - "$log" "$status" "$wrapper" <<'PY'
import os, sys
log, status, wrapper = sys.argv[1], sys.argv[2], sys.argv[3]
r_fd, w_fd = os.pipe()
if os.fork():
    os.close(w_fd)
    pid_bytes = os.read(r_fd, 64)
    os.close(r_fd)
    print("DETACHED_PID=" + pid_bytes.decode().strip(), flush=True)
    os._exit(0)
os.close(r_fd)
os.setsid()
pid = os.fork()
if pid:
    os.write(w_fd, f"{{pid}}\\n".encode())
    os.close(w_fd)
    os._exit(0)
os.close(w_fd)
fd = os.open(log, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)
os.dup2(fd, 1)
os.dup2(fd, 2)
os.dup2(os.open(os.devnull, os.O_RDONLY), 0)
with open(status, "w") as f:
    f.write(f"running {{os.getpid()}}\\n")
os.execv("/bin/bash", ["/bin/bash", wrapper])
PY
else
  nohup /bin/bash "$wrapper" >"$log" 2>&1 </dev/null &
  dpid=$!
  printf 'running %s\\n' "$dpid" > "$status"
  printf 'DETACHED_PID=%s\\n' "$dpid"
fi
"""
    res = run_ssh(cfg, launcher, check=True)
    dpid = ""
    for line in res.stdout.splitlines():
        if line.startswith("DETACHED_PID="):
            dpid = line.split("=", 1)[1].strip()
    if not dpid:
        raise StudioError("Failed to start detached job on Mac Studio.")
    lock.handoff(dpid)
    print(f"Started detached job '{job_name}' on {cfg.host} (pid {dpid}).")
    print(f"  Status: scripts/studio-run.sh --status {job_name}")
    print(f"  Attach: scripts/studio-run.sh --attach {job_name}")
    print(f"  Cancel: scripts/studio-run.sh --cancel {job_name}")
    return 0


def cmd_lock_status(cfg: StudioConfig) -> int:
    lock_expr = cfg.remote_path_expr(cfg.lock_dir)
    res = run_ssh(
        cfg,
        f"""set -euo pipefail
lock={lock_expr}
if [[ ! -d "$lock" ]]; then
  echo "Remote builder lock: free"
  exit 0
fi
pid=$(cat "$lock/pid" 2>/dev/null || true)
wt=$(cat "$lock/worktree" 2>/dev/null || true)
mode=$(cat "$lock/mode" 2>/dev/null || true)
job=$(cat "$lock/job" 2>/dev/null || true)
if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
  echo "Remote builder lock: held (pid $pid, mode ${{mode:-?}}, worktree ${{wt:-?}}${{job:+, job $job}})"
else
  echo "Remote builder lock: stale (dead pid ${{pid:-none}}, worktree ${{wt:-?}})"
fi
""",
        check=True,
    )
    print(res.stdout.strip())
    return 0


def cmd_status(cfg: StudioConfig, job_name: str) -> int:
    if not JOB_NAME_RE.match(job_name):
        raise StudioError("Invalid job name.", code=2)
    remote_expr = cfg.remote_path_expr(cfg.remote_dir)
    res = run_ssh(
        cfg,
        f"""set -euo pipefail
dir={remote_expr}
status="$dir/build/runs/{job_name}.status"
log="$dir/build/runs/{job_name}.log"
if [[ ! -f "$status" ]]; then
  echo "No job named '{job_name}' on Mac Studio." >&2
  exit 1
fi
st=$(cat "$status")
echo "Job {job_name}: $st"
if [[ -f "$log" ]]; then
  echo "--- tail ($log) ---"
  tail -n 20 "$log"
fi
""",
        check=True,
    )
    print(res.stdout, end="")
    return 0


def cmd_attach(cfg: StudioConfig, job_name: str, should_pull: bool) -> int:
    if not JOB_NAME_RE.match(job_name):
        raise StudioError("Invalid job name.", code=2)
    remote_expr = cfg.remote_path_expr(cfg.remote_dir)
    script = f"""set -euo pipefail
dir={remote_expr}
status="$dir/build/runs/{job_name}.status"
log="$dir/build/runs/{job_name}.log"
if [[ ! -f "$status" ]]; then
  echo "No job named '{job_name}' on Mac Studio." >&2
  exit 1
fi
lines=0
while true; do
  if [[ -f "$log" ]]; then
    total=$(wc -l < "$log" | tr -d ' ')
    if (( total > lines )); then
      sed -n "$((lines + 1)),${{total}}p" "$log"
      lines=$total
    fi
  fi
  if grep -q '^exit ' "$status" 2>/dev/null; then
    if [[ -f "$log" ]]; then
      total=$(wc -l < "$log" | tr -d ' ')
      if (( total > lines )); then
        sed -n "$((lines + 1)),${{total}}p" "$log"
      fi
    fi
    rc=$(awk '{{print $2}}' "$status")
    exit "${{rc:-1}}"
  fi
  sleep 1
done
"""
    proc = subprocess.run(cfg.ssh_base() + ["/bin/bash", "-s"], input=script, text=True)
    if proc.returncode == 255:
        raise StudioError(f"Mac Studio ({cfg.host}) connection dropped while attaching to '{job_name}'.", code=EX_UNAVAILABLE)
    if should_pull:
        pull_logs(cfg, f".studio-detach-start.{job_name}", extra_files=[f"build/runs/{job_name}.log"])
    return proc.returncode


def cmd_cancel(cfg: StudioConfig, job_name: str) -> int:
    if not JOB_NAME_RE.match(job_name):
        raise StudioError("Invalid job name.", code=2)
    remote_expr = cfg.remote_path_expr(cfg.remote_dir)
    lock_expr = cfg.remote_path_expr(cfg.lock_dir)
    res = run_ssh(
        cfg,
        f"""set -euo pipefail
dir={remote_expr}
lock={lock_expr}
status="$dir/build/runs/{job_name}.status"
if [[ ! -f "$status" ]]; then
  echo "No job named '{job_name}' on Mac Studio." >&2
  exit 1
fi
read -r st pid < "$status" || true
if [[ "$st" == running && -n "${{pid:-}}" ]]; then
  kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
  sleep 0.5
  kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null || true
  printf 'exit 143\\n' > "$status"
  if [[ -d "$lock" && "$(cat "$lock/pid" 2>/dev/null || true)" == "$pid" ]]; then
    rm -rf "$lock"
  fi
  echo "Cancelled '{job_name}' (pid $pid)."
else
  echo "Job '{job_name}' is not running ($st ${{pid:-}})."
fi
""",
        check=True,
    )
    print(res.stdout.strip())
    return 0


def local_xcode_info() -> tuple[str, list[str]]:
    ver = ""
    r = subprocess.run(["xcodebuild", "-version"], text=True, capture_output=True)
    if r.returncode == 0:
        ver = " ".join(line.strip() for line in r.stdout.splitlines()[:2])
    runtimes: list[str] = []
    r2 = subprocess.run(["xcrun", "simctl", "list", "runtimes"], text=True, capture_output=True)
    if r2.returncode == 0:
        seen: set[str] = set()
        for line in r2.stdout.splitlines():
            s = line.strip()
            if s.startswith("iOS "):
                label = s.split(" (")[0].split(" - ")[0].strip()
                if label and label not in seen:
                    seen.add(label)
                    runtimes.append(label)
    return ver, runtimes


def cmd_doctor(cfg: StudioConfig) -> int:
    check_ssh_reachable(cfg)
    local_xcode, local_ios = local_xcode_info()
    remote_expr = cfg.remote_path_expr(cfg.remote_dir)
    lock_expr = cfg.remote_path_expr(cfg.lock_dir)
    probe = f"""set -u
export PATH="${{CHATTERBOX_STUDIO_PATH_PREFIX:-/opt/homebrew/bin:/usr/local/bin}}:$PATH"
echo "HOSTNAME=$(scutil --get LocalHostName 2>/dev/null || hostname)"
echo "MACOS=$(sw_vers -productVersion 2>/dev/null || echo unknown)"
echo "CORES=$(sysctl -n hw.ncpu 2>/dev/null || echo 0)"
echo "MEM_BYTES=$(sysctl -n hw.memsize 2>/dev/null || echo 0)"
echo "DISK_FREE_GB=$(df -g / 2>/dev/null | awk 'NR==2 {{print $4}}')"
echo "XCODE_APP=$([[ -d /Applications/Xcode.app ]] && echo yes || echo no)"
xv=$(xcodebuild -version 2>&1 || true)
if printf '%s' "$xv" | grep -qi "license"; then
  echo "XCODE_LICENSE=unsigned"
else
  echo "XCODE_LICENSE=ok"
fi
echo "XCODE_VER=$(printf '%s\\n' "$xv" | head -n 2 | tr '\\n' ' ' | sed 's/ *$//')"
rt=$(xcrun simctl list runtimes 2>&1 || true)
if printf '%s' "$rt" | grep -qi "license"; then
  echo "IOS_RUNTIMES=LICENSE_BLOCKED"
else
  echo "IOS_RUNTIMES=$(printf '%s\\n' "$rt" | grep -E '^iOS ' | sed -E 's/ \\(.*//; s/ - .*//' | awk '!seen[$0]++' | paste -sd ';' -)"
fi
for b in git rsync xcodegen ccache zstd; do
  echo "TOOL_$b=$(command -v "$b" 2>/dev/null || echo missing)"
done
_cb_kc="$HOME/Library/Keychains/chatterbox-build.keychain-db"
_cb_kp="$HOME/.config/chatterbox/build-keychain.pass"
if [[ -f "$_cb_kc" && -f "$_cb_kp" ]]; then
  _cb_pw=$(<"$_cb_kp")
  if security unlock-keychain -p "$_cb_pw" "$_cb_kc" 2>/dev/null; then
    security list-keychains -d user -s "$_cb_kc" "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null || true
    echo "KEYCHAIN=build_unlocked"
  else
    echo "KEYCHAIN=build_locked"
  fi
  unset _cb_pw
  ids=$(security find-identity -v -p codesigning "$_cb_kc" 2>&1 || true)
  _smoke_hash=$(printf '%s\\n' "$ids" | awk '/Apple Development:/ {{print $2; exit}}')
  if [[ -n "$_smoke_hash" && -x /usr/bin/true ]]; then
    _smoke_bin=$(mktemp "${{TMPDIR:-/tmp}}/cb-sign-smoke.XXXXXX")
    cp /usr/bin/true "$_smoke_bin" 2>/dev/null || true
    if codesign --force --sign "$_smoke_hash" "$_smoke_bin" >/dev/null 2>&1; then
      echo "CODESIGN_SMOKE=ok"
    else
      echo "CODESIGN_SMOKE=fail"
    fi
    rm -f "$_smoke_bin"
  else
    echo "CODESIGN_SMOKE=skip"
  fi
else
  kc_out=$(security show-keychain-info "$HOME/Library/Keychains/login.keychain-db" 2>&1 || true)
  if printf '%s' "$kc_out" | grep -qi "not allowed\\|locked"; then
    echo "KEYCHAIN=locked"
  else
    echo "KEYCHAIN=unlocked"
  fi
  ids=$(security find-identity -v -p codesigning 2>&1 || true)
  echo "CODESIGN_SMOKE=skip"
fi
echo "CERT_DEV=$(printf '%s\\n' "$ids" | grep -c 'Apple Development:' || true)"
echo "CERT_TEAM=$(printf '%s\\n' "$ids" | grep -c '{TEAM_OU}' || true)"
if [[ -f "$HOME/.appstoreconnect/config" ]]; then
  kid=$(sed -n 's/^KEY_ID=//p' "$HOME/.appstoreconnect/config" | tr -d '"' | tr -d "'" | head -n 1)
  if [[ -n "$kid" && -f "$HOME/.appstoreconnect/private_keys/AuthKey_${{kid}}.p8" ]]; then
    echo "ASC=ok:$kid"
  else
    echo "ASC=missing_key"
  fi
else
  echo "ASC=missing"
fi
dir={remote_expr}
if [[ -d "$dir/.git" ]]; then
  echo "BUILDER=ok"
  echo "BUILDER_CORE=$([[ -e "$dir/Core/.git" ]] && echo ok || echo missing)"
else
  echo "BUILDER=missing"
  echo "BUILDER_CORE=missing"
fi
echo "CACHE=$([[ -d "$HOME/Library/Caches/Chatterbox/CompilationCache" ]] && echo present || echo cold)"
lock={lock_expr}
if [[ -d "$lock" ]]; then
  lpid=$(cat "$lock/pid" 2>/dev/null || true)
  if [[ -n "$lpid" ]] && kill -0 "$lpid" 2>/dev/null; then
    echo "LOCK=held:$lpid"
  else
    echo "LOCK=stale:${{lpid:-none}}"
  fi
else
  echo "LOCK=free"
fi
pf="$HOME/Library/Caches/Chatterbox/pressure.json"
if [[ -f "$pf" ]]; then
  lvl=$(plutil -extract level raw -o - "$pf" 2>/dev/null || echo unknown)
  echo "PRESSURE=$lvl"
else
  echo "PRESSURE=none"
fi
dev=$(xcrun devicectl list devices 2>&1 || true)
if printf '%s' "$dev" | grep -qi "license"; then
  echo "DUO=license_blocked"
elif printf '%s' "$dev" | grep -i "Shelby.*Duo" | grep -qi "paired\\|connected\\|available"; then
  echo "DUO=paired"
else
  echo "DUO=unpaired"
fi
"""
    res = run_ssh(cfg, probe, check=True)
    info: dict[str, str] = {}
    for line in res.stdout.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            info[k.strip()] = v.strip()

    failures = 0
    warnings = 0

    def report(level: str, label: str, detail: str) -> None:
        nonlocal failures, warnings
        if level == "FAIL":
            failures += 1
        elif level == "WARN":
            warnings += 1
        print(f"[{level}] {label}: {detail}")

    mem_gb = int(info.get("MEM_BYTES", "0") or 0) // (1024 ** 3)
    cores = info.get("CORES", "?")
    report("PASS", "SSH & Host", f"{cfg.host} ({info.get('HOSTNAME', '?')}) · macOS {info.get('MACOS', '?')} · {cores} cores · {mem_gb} GB RAM")

    disk_gb = int(info.get("DISK_FREE_GB", "0") or 0)
    if disk_gb >= 30:
        report("PASS", "Disk space", f"{disk_gb} GB free on /")
    elif disk_gb > 0:
        report("WARN", "Disk space", f"Only {disk_gb} GB free on / (recommend >= 30 GB)")
    else:
        report("WARN", "Disk space", "Could not read free disk space")

    if info.get("XCODE_APP") != "yes":
        report("FAIL", "Xcode", "/Applications/Xcode.app not found on Mac Studio")
    elif info.get("XCODE_LICENSE") != "ok" or info.get("IOS_RUNTIMES") == "LICENSE_BLOCKED":
        report("FAIL", "Xcode license", "Not accepted yet — run `sudo xcodebuild -license accept` on Mac Studio")
    else:
        sx = info.get("XCODE_VER", "")
        if local_xcode and sx and sx != local_xcode:
            report("WARN", "Xcode version", f"Studio has {sx} vs MacBook {local_xcode}")
        else:
            report("PASS", "Xcode", sx or "installed")

    runtimes_raw = info.get("IOS_RUNTIMES", "")
    if runtimes_raw == "LICENSE_BLOCKED":
        report("FAIL", "iOS Runtimes", "Blocked until Xcode license is accepted")
    elif not runtimes_raw:
        report("FAIL", "iOS Runtimes", "No iOS Simulator runtimes installed — run `xcodebuild -downloadPlatform iOS`")
    else:
        studio_ios = [x for x in runtimes_raw.split(";") if x]
        missing_local = [r for r in local_ios if r not in studio_ios]
        if missing_local:
            report("WARN", "iOS Runtimes", f"Studio has {', '.join(studio_ios)} (MacBook also has {', '.join(missing_local)})")
        else:
            report("PASS", "iOS Runtimes", ", ".join(studio_ios))

    for tool, required in (("git", True), ("rsync", True), ("xcodegen", False), ("ccache", False), ("zstd", False)):
        path = info.get(f"TOOL_{tool}", "missing")
        if path != "missing":
            report("PASS", f"Tool {tool}", path)
        elif required:
            report("FAIL", f"Tool {tool}", "missing")
        else:
            report("WARN", f"Tool {tool}", "missing (install via Homebrew on Mac Studio)")

    kc = info.get("KEYCHAIN", "locked")
    smoke = info.get("CODESIGN_SMOKE", "skip")
    cert_dev = int(info.get("CERT_DEV", "0") or 0)
    cert_team = int(info.get("CERT_TEAM", "0") or 0)
    if kc == "build_unlocked":
        if smoke == "fail":
            report("FAIL", "Build keychain", "chatterbox-build.keychain-db unlocked, but headless codesign failed — re-run scripts/studio-setup-signing.sh on Mac Studio")
        elif smoke == "ok":
            report("PASS", "Build keychain", "chatterbox-build.keychain-db unlocked over SSH (codesign verified)")
        else:
            report("PASS", "Build keychain", "chatterbox-build.keychain-db unlocked over SSH")
    elif kc == "build_locked":
        report("FAIL", "Build keychain", "Failed to unlock chatterbox-build.keychain-db — re-run scripts/studio-setup-signing.sh on Mac Studio")
    elif kc == "unlocked":
        report("PASS", "Login keychain", "unlocked")
    else:
        report("FAIL", "Signing keychain", "Locked over non-interactive SSH — run ~/Vibes/Chatterbox-builder/scripts/studio-setup-signing.sh in Mac Studio Terminal")
    if cert_team > 0 and cert_dev > 0:
        report("PASS", "Signing certs", f"Apple Development ({cert_dev}) + Team {TEAM_OU} ({cert_team})")
    elif cert_team > 0 or cert_dev > 0:
        report("WARN", "Signing certs", f"Partial identities (Apple Development={cert_dev}, Team {TEAM_OU}={cert_team})")
    else:
        report("FAIL", "Signing certs", f"No valid codesigning identities found for Team {TEAM_OU}")

    asc = info.get("ASC", "missing")
    if asc.startswith("ok:"):
        report("PASS", "ASC API key", f"configured (KEY_ID {asc.split(':', 1)[1]})")
    else:
        report("FAIL", "ASC API key", "Missing ~/.appstoreconnect/config or AuthKey_*.p8 on Mac Studio")

    if info.get("BUILDER") == "ok" and info.get("BUILDER_CORE") == "ok":
        report("PASS", "Builder repo", f"{cfg.remote_dir} (Core initialized, CompilationCache {info.get('CACHE', 'cold')})")
    else:
        report("WARN", "Builder repo", f"{cfg.remote_dir} not initialized yet (working sync will create dir; --sync=git needs git clone)")

    lock_state = info.get("LOCK", "free")
    if lock_state == "free":
        report("PASS", "Remote lock", "free")
    elif lock_state.startswith("stale:"):
        report("WARN", "Remote lock", f"stale lock ({lock_state}); will be reclaimed automatically on next run")
    else:
        report("WARN", "Remote lock", f"currently held ({lock_state})")

    pressure = info.get("PRESSURE", "none")
    if pressure in ("ok", "none"):
        report("PASS", "Studio pressure", pressure if pressure != "none" else "no pressure.json (idle/default)")
    else:
        report("WARN", "Studio pressure", f"Mac Studio reports '{pressure}'")

    duo = info.get("DUO", "unpaired")
    if duo == "paired":
        report("PASS", "Shelby's Duo", "paired and reachable from Mac Studio")
    elif duo == "license_blocked":
        report("WARN", "Shelby's Duo", "blocked until Xcode license is accepted")
    else:
        report("WARN", "Shelby's Duo", "not paired directly to Studio (copy-back to MacBook fallback will be used)")

    print(f"\nDoctor summary: {failures} failure(s), {warnings} warning(s).")
    return 1 if failures else 0


def pull_release_receipts(cfg: StudioConfig) -> list[Path]:
    """Copy release-checks/*.passed receipts from Studio's builder git common dir to local."""
    remote_expr = cfg.remote_path_expr(cfg.remote_dir)
    script = f"""set -euo pipefail
dir={remote_expr}
cd "$dir"
common=$(git rev-parse --git-common-dir)
rc_dir="$common/release-checks"
if [[ ! -d "$rc_dir" ]]; then
  exit 0
fi
files=()
while IFS= read -r f; do
  [[ -n "$f" ]] && files+=("$(basename "$f")")
done < <(find "$rc_dir" -maxdepth 1 -type f -name '*.passed' 2>/dev/null || true)
if (( ${{#files[@]}} == 0 )); then
  exit 0
fi
tar -cf - -C "$rc_dir" "${{files[@]}}"
"""
    proc = subprocess.run(cfg.ssh_base() + ["/bin/bash", "-s"], input=script.encode(), capture_output=True)
    if proc.returncode != 0 or not proc.stdout:
        return []
    local_common = git_out(cfg.local_root, "rev-parse", "--git-common-dir")
    if not local_common:
        return []
    dest = (cfg.local_root / local_common).resolve() / "release-checks"
    dest.mkdir(parents=True, exist_ok=True)
    unpack = subprocess.run(["tar", "-xf", "-", "-C", str(dest)], input=proc.stdout, capture_output=True)
    if unpack.returncode != 0:
        return []
    synced = sorted(dest.glob("*.passed"))
    if synced:
        names = ", ".join(p.name for p in synced)
        print(f"Synced release check receipt(s) from Mac Studio: {names}", file=sys.stderr)
    return synced


def record_local_mobile_release(cfg: StudioConfig, expected_tree: str) -> None:
    """Record a successful remote TestFlight upload into local refs/chatterbox/deployed/mobile."""
    check_release = cfg.local_root / "scripts" / "check-release.py"
    if not check_release.is_file():
        return
    env = os.environ.copy()
    env["CHATTERBOX_SKIP_FETCH"] = "1"
    r = subprocess.run(
        ["/usr/bin/python3", "-I", str(check_release), "mobile", "record", expected_tree],
        cwd=str(cfg.local_root),
        env=env,
        text=True,
        capture_output=True,
    )
    if r.returncode != 0:
        detail = (r.stderr or r.stdout or "").strip()
        raise StudioError(f"TestFlight succeeded on Mac Studio, but updating local mobile ref failed: {detail}", code=r.returncode)
    print("Updated local refs/chatterbox/deployed/mobile to match Studio upload.", file=sys.stderr)


def cmd_testflight(cfg: StudioConfig, args: argparse.Namespace) -> int:
    """Offload scripts/testflight.sh to Mac Studio with clean git sync, detached default, and receipt sync."""
    if args.attach:
        rc = cmd_attach(cfg, args.attach, should_pull=not args.no_pull_logs)
        if rc == 0:
            pull_release_receipts(cfg)
            tree = git_out(cfg.local_root, "write-tree")
            if tree and tree == git_out(cfg.local_root, "rev-parse", "HEAD^{tree}"):
                record_local_mobile_release(cfg, tree)
        return rc

    root_sha, _ = verify_clean_git(cfg.local_root)
    local_tree = git_out(cfg.local_root, "write-tree")
    if local_tree != git_out(cfg.local_root, "rev-parse", "HEAD^{tree}"):
        raise StudioError("Clean git sync refused: staged changes exist; commit before TestFlight.")

    detached = not args.no_detach
    job_name = args.detach or f"testflight-{time.strftime('%Y%m%d-%H%M%S')}"
    lock = RemoteBuilderLock(cfg, mode="git", job=job_name if detached else "testflight")
    lock.acquire()
    try:
        sync_git(cfg, xcodegen_mode="never")
        if not detached:
            rc = run_foreground(cfg, ["scripts/testflight.sh"], should_pull=not args.no_pull_logs)
        else:
            run_detached(cfg, lock, job_name, ["scripts/testflight.sh"])
            print(f"Tailing detached TestFlight run '{job_name}' (safe to close lid; re-attach with: scripts/testflight.sh --studio --attach {job_name})", file=sys.stderr)
            try:
                rc = cmd_attach(cfg, job_name, should_pull=not args.no_pull_logs)
            except StudioError as exc:
                if exc.code == EX_UNAVAILABLE:
                    print(
                        f"MacBook disconnected, but '{job_name}' continues on {cfg.host}. "
                        f"Re-attach later with: scripts/testflight.sh --studio --attach {job_name}",
                        file=sys.stderr,
                    )
                raise
    finally:
        lock.release()

    if rc == 0:
        pull_release_receipts(cfg)
        # Only advance local MOBILE_REF if local HEAD still matches what we uploaded.
        if git_out(cfg.local_root, "rev-parse", "HEAD") == root_sha:
            record_local_mobile_release(cfg, local_tree)
    return rc


def parse_args(argv: list[str]) -> argparse.Namespace:
    # Support `studio-run.sh test ...` and `studio-run.sh testflight ...` subcommands.
    sub_test = False
    sub_testflight = False
    if argv and argv[0] == "test":
        sub_test = True
        argv = argv[1:]
    elif argv and argv[0] == "testflight":
        sub_testflight = True
        argv = argv[1:]

    parser = argparse.ArgumentParser(
        prog="scripts/studio-run.sh",
        description="Run heavy Chatterbox builds/tests on Shelby's M5 Max Mac Studio.",
    )
    parser.add_argument("--doctor", action="store_true", help="Verify Mac Studio build/test/signing readiness")
    parser.add_argument("--lock-status", action="store_true", help="Check remote builder lock status")
    parser.add_argument("--status", metavar="NAME", help="Show status and recent log of detached Studio job NAME")
    parser.add_argument("--attach", metavar="NAME", help="Tail detached Studio job NAME until exit and pull logs")
    parser.add_argument("--cancel", metavar="NAME", help="Cancel detached Studio job NAME")
    parser.add_argument("--host", help=f"SSH host (default: {DEFAULT_HOST})")
    parser.add_argument("--remote-dir", help=f"Remote builder directory (default: {DEFAULT_REMOTE_DIR})")
    parser.add_argument("--sync", choices=("working", "git", "none"), default="working",
                        help="Sync mode before running command (default: working)")
    parser.add_argument("--xcodegen", choices=("auto", "always", "never"), default="auto",
                        help="When to regenerate Chatterbox.xcodeproj on Studio (default: auto)")
    parser.add_argument("--detach", metavar="NAME", help="Run detached on Studio under build/runs/NAME.{log,status}")
    parser.add_argument("--no-detach", action="store_true", help="Run testflight in foreground instead of detached")
    parser.add_argument("--pull-logs", action="store_true", default=sub_test or sub_testflight,
                        help="Pull new build/test-logs and failure screenshots back to MacBook")
    parser.add_argument("--no-pull-logs", action="store_true", help="Skip pulling logs/screenshots back")
    parser.add_argument("command", nargs=argparse.REMAINDER, help="Command to execute on Mac Studio")

    args = parser.parse_args(argv)
    args.sub_testflight = sub_testflight
    if args.command and args.command[0] == "--":
        args.command = args.command[1:]
    if args.no_pull_logs:
        args.pull_logs = False
    return args


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    cfg = StudioConfig(host=args.host, remote_dir=args.remote_dir)

    try:
        if args.sub_testflight:
            return cmd_testflight(cfg, args)
        if args.doctor:
            return cmd_doctor(cfg)
        if args.lock_status:
            return cmd_lock_status(cfg)
        if args.status:
            return cmd_status(cfg, args.status)
        if args.attach:
            return cmd_attach(cfg, args.attach, should_pull=not args.no_pull_logs)
        if args.cancel:
            return cmd_cancel(cfg, args.cancel)

        if not args.command:
            raise StudioError("No remote command given. Pass `-- <cmd>...` or `--doctor`.", code=2)

        lock = RemoteBuilderLock(cfg, mode=args.sync, job=args.detach or "")
        lock.acquire()
        try:
            if args.sync == "working":
                sync_working(cfg, args.xcodegen)
            elif args.sync == "git":
                sync_git(cfg, args.xcodegen)
            if args.detach:
                return run_detached(cfg, lock, args.detach, args.command)
            return run_foreground(cfg, args.command, should_pull=args.pull_logs)
        finally:
            lock.release()
    except StudioError as exc:
        print(f"studio-run: {exc}", file=sys.stderr)
        return exc.code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
