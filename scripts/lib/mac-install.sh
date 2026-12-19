# Shared real-Mac delivery steps; sourced by the Bash delivery entry points.
# Caller holds the DerivedData lock through build, publication and bundle copy.
MAC_DERIVED_DATA=build/DerivedData
# The installed app is optimized (Release): the Debug build ran the sidebar and streaming
# replies several times slower (Shelby, 2026-11-19). MAC_CONFIGURATION=Debug installs Debug.
MAC_CONFIGURATION="${MAC_CONFIGURATION:-Release}"
BUILD="$MAC_DERIVED_DATA/Build/Products/$MAC_CONFIGURATION/Chatterbox.app"
# Shared path across all worktrees so any checkout sees the commit currently installed in /Applications/Chatterbox.app.
mac_installed_commit_file() {
  local common
  common=$(git rev-parse --git-common-dir 2>/dev/null || true)
  if [[ -n "$common" && -d "$common" ]]; then
    printf '%s/chatterbox-installed-commit\n' "$common"
  else
    printf 'build/previous/installed-commit\n'
  fi
}

# Refuses to overwrite /Applications/Chatterbox.app if another checkout or worktree installed a commit
# that isn't in this checkout's history, or if origin/main (root or Core) has moved ahead of HEAD.
# Set CHATTERBOX_ALLOW_OVERWRITE=1 to bypass intentionally (e.g. scripts/rollback.sh).
mac_check_no_overwrite() {
  if [[ "${CHATTERBOX_ALLOW_OVERWRITE:-0}" == 1 ]]; then
    return 0
  fi
  local cur_root cur_core installed_file installed_line inst_root inst_core
  cur_root=$(git rev-parse --short HEAD 2>/dev/null || true)
  cur_core=$(git -C Core rev-parse --short HEAD 2>/dev/null || true)

  installed_file=$(mac_installed_commit_file)
  if [[ -f "$installed_file" ]]; then
    installed_line=$(cat "$installed_file" 2>/dev/null || true)
  elif [[ -f build/previous/installed-commit ]]; then
    installed_line=$(cat build/previous/installed-commit 2>/dev/null || true)
  else
    installed_line=""
  fi

  if [[ -n "$installed_line" ]]; then
    inst_root=$(printf '%s\n' "$installed_line" | awk '{print $1}')
    inst_core=$(printf '%s\n' "$installed_line" | sed -n 's/.*(Core \([^)]*\)).*/\1/p')
    if [[ -n "$inst_root" ]] && git cat-file -e "${inst_root}^{commit}" 2>/dev/null; then
      if ! git merge-base --is-ancestor "$inst_root" HEAD 2>/dev/null; then
        echo "Refusing to overwrite /Applications/Chatterbox.app: installed commit '$installed_line' is not in this checkout's history (HEAD is $cur_root / Core $cur_core). Pull/rebase main first, or pass CHATTERBOX_ALLOW_OVERWRITE=1." >&2
        return 1
      fi
    fi
    if [[ -n "$inst_core" ]] && git -C Core cat-file -e "${inst_core}^{commit}" 2>/dev/null; then
      if ! git -C Core merge-base --is-ancestor "$inst_core" HEAD 2>/dev/null; then
        echo "Refusing to overwrite /Applications/Chatterbox.app: installed Core commit '$inst_core' is not in this checkout's Core history (Core HEAD is $cur_core). Pull/rebase Core main first, or pass CHATTERBOX_ALLOW_OVERWRITE=1." >&2
        return 1
      fi
    fi
  fi

  # Best-effort fetch so stale local refs don't hide a newer push; offline falls back to local origin/main.
  if [[ "${CHATTERBOX_SKIP_FETCH:-0}" != 1 && "${CHATTERBOX_LOCAL_ONLY:-0}" != 1 ]]; then
    git fetch --quiet origin main 2>/dev/null || true
    git -C Core fetch --quiet origin main 2>/dev/null || true
  fi
  if git rev-parse --verify --quiet origin/main >/dev/null 2>&1; then
    if ! git merge-base --is-ancestor origin/main HEAD 2>/dev/null; then
      local remote_root
      remote_root=$(git rev-parse --short origin/main 2>/dev/null || echo origin/main)
      echo "Refusing to ship/install: origin/main ($remote_root) has commits not in this checkout ($cur_root). Pull/rebase first, or pass CHATTERBOX_ALLOW_OVERWRITE=1." >&2
      return 1
    fi
  fi
  if git -C Core rev-parse --verify --quiet origin/main >/dev/null 2>&1; then
    if ! git -C Core merge-base --is-ancestor origin/main HEAD 2>/dev/null; then
      local remote_core
      remote_core=$(git -C Core rev-parse --short origin/main 2>/dev/null || echo origin/main)
      echo "Refusing to ship/install: Core origin/main ($remote_core) has commits not in this checkout ($cur_core). Pull/rebase Core first, or pass CHATTERBOX_ALLOW_OVERWRITE=1." >&2
      return 1
    fi
  fi
}

mac_build() {
  local extra=()
  # Local Release installs stay -O optimized while using incremental singlefile compilation and
  # dwarf debug info (re-enabling Xcode's compilation cache and avoiding 160s whole-module rebuilds).
  # Set CHATTERBOX_WMO=1 to force full whole-module optimization + dSYM.
  if [[ "$MAC_CONFIGURATION" == Release && "${CHATTERBOX_WMO:-0}" != 1 ]]; then
    extra+=(SWIFT_COMPILATION_MODE=singlefile DEBUG_INFORMATION_FORMAT=dwarf)
  fi
  if [[ "${CHATTERBOX_LOCAL_ONLY:-0}" == 1 ]]; then
    extra+=(-disableAutomaticPackageResolution -skipPackageUpdates)
  fi
  xcodebuild -project Chatterbox.xcodeproj -scheme Chatterbox -configuration "$MAC_CONFIGURATION" \
    -derivedDataPath "$MAC_DERIVED_DATA" ${extra[@]+"${extra[@]}"} build -quiet
  [[ -d "$BUILD" ]] || { echo "No build at $BUILD." >&2; return 1; }
  codesign --verify --deep --strict "$BUILD"
  # Opt-in Debug rebuild (tests build Debug lazily when they need SwiftTerm.o or Debug host).
  if [[ "$MAC_CONFIGURATION" != Debug && "${MAC_ALSO_BUILD_DEBUG:-0}" == 1 ]]; then
    xcodebuild -project Chatterbox.xcodeproj -scheme Chatterbox -configuration Debug \
      -derivedDataPath "$MAC_DERIVED_DATA" build -quiet || echo "The Debug build (for tests) failed; the install goes on." >&2
  fi
}

mac_install_bundle() {
  mac_check_no_overwrite || return 1
  osascript -e 'tell application "Chatterbox" to quit' 2>/dev/null || true
  # Up to 30 s: quitting can wait on windows saving. One that never quits keeps running the
  # old version, and opening it again only brings that copy forward (reported at the end).
  for i in {1..120}; do pgrep -xq Chatterbox || break; sleep 0.25; done
  local still_running
  still_running=$(pgrep -x Chatterbox || true)

  # Keep the app being replaced (its service is inside it) for scripts/rollback.sh: zipped, so
  # macOS doesn't offer a second Chatterbox, with the commit it was built from.
  if [[ -d /Applications/Chatterbox.app ]]; then
    mkdir -p build/previous
    rm -f build/previous/Chatterbox.app.zip.tmp
    # Best effort: a failed copy only means no rollback, never a failed install.
    if ditto -c -k --keepParent /Applications/Chatterbox.app build/previous/Chatterbox.app.zip.tmp \
       && mv -f build/previous/Chatterbox.app.zip.tmp build/previous/Chatterbox.app.zip; then
      cp -f build/previous/installed-commit build/previous/previous-commit 2>/dev/null || rm -f build/previous/previous-commit
    else
      echo "Couldn't keep the previous app for rollback; installing anyway." >&2
    fi
  fi
  rm -rf /Applications/Chatterbox.app
  ditto "$BUILD" /Applications/Chatterbox.app
  mkdir -p build/previous
  local recorded_commit
  recorded_commit="${MAC_INSTALL_COMMIT:-$(git rev-parse --short HEAD 2>/dev/null) (Core $(git -C Core rev-parse --short HEAD 2>/dev/null))}"
  printf '%s\n' "$recorded_commit" > build/previous/installed-commit || true
  local shared_commit_file
  shared_commit_file=$(mac_installed_commit_file)
  if [[ "$shared_commit_file" != "build/previous/installed-commit" ]]; then
    printf '%s\n' "$recorded_commit" > "$shared_commit_file" 2>/dev/null || true
  fi
  # Chats' agents publish web snippets with `snippet` (bin/snippet), from their shell's PATH.
  mkdir -p "$HOME/.local/bin"
  ln -sf /Applications/Chatterbox.app/Contents/Resources/bin/snippet "$HOME/.local/bin/snippet"
  # …and hand tasks to the other agent with `sidequest` (bin/sidequest).
  ln -sf /Applications/Chatterbox.app/Contents/Resources/bin/sidequest "$HOME/.local/bin/sidequest"
  # …and send work to Shelby-PC with `pc-errand` (the same script, by its other name).
  ln -sf /Applications/Chatterbox.app/Contents/Resources/bin/pc-errand "$HOME/.local/bin/pc-errand"
  # …and manage Hub Agents' scopes & avatars with `agent` (bin/agent); remove legacy `desk`.
  rm -f "$HOME/.local/bin/desk"
  ln -sf /Applications/Chatterbox.app/Contents/Resources/bin/agent "$HOME/.local/bin/agent"
  # …and start work threads from a front thread with `work` (bin/work, plans/work-threads.md).
  ln -sf /Applications/Chatterbox.app/Contents/Resources/bin/work "$HOME/.local/bin/work"
  # …and file and read a project's internal issues with `issue` (bin/issue, plans/project-issues.md).
  ln -sf /Applications/Chatterbox.app/Contents/Resources/bin/issue "$HOME/.local/bin/issue"
  # …and hand information to another session with `tell` (bin/tell).
  ln -sf /Applications/Chatterbox.app/Contents/Resources/bin/tell "$HOME/.local/bin/tell"
  # …and browse persistently-logged-in sites with `agent-browser` (bin/agent-browser).
  ln -sf /Applications/Chatterbox.app/Contents/Resources/bin/agent-browser "$HOME/.local/bin/agent-browser"
  # Chats' shells carry the background service's environment (CHATTERBOX_DATA_DIR and friends),
  # and `open` hands the caller's environment to the app. Launch it without any of them.
  clean_open() {
    local name unset_vars=()
    for name in ${!CHATTERBOX_@}; do unset_vars+=(-u "$name"); done
    env ${unset_vars[@]+"${unset_vars[@]}"} open "$@"
  }
  if (( $# )); then
    clean_open /Applications/Chatterbox.app --args "$@"
  else
    clean_open /Applications/Chatterbox.app
  fi
  if [[ -n "$still_running" ]] && kill -0 $still_running 2>/dev/null; then
    echo "Installed, but Chatterbox didn't quit (pid $still_running), so it's still running the old version. Quit it (⌘Q) and open it again." >&2
    return 3
  fi
  echo "Installed and opened Chatterbox."
}
