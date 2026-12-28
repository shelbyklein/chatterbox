#!/bin/bash
# Builds Chatterbox Dev from this checkout and installs it beside the real Chatterbox
# (plans/dev-environment.md): /Applications/Chatterbox Dev.app, its own service
# (com.shelbyklein.chatterboxd.dev), host, data (Application Support/Chatterbox Dev) and ports.
# The real app, its service, data and ~/.local/bin links are never touched.
#
#   scripts/install-dev.sh          build, install, restart Dev's service once its replies
#                                   finish (scripts/restart-service.sh --dev), reopen Dev's app
#   scripts/install-dev.sh --now    restart Dev's service right away
#   scripts/install-dev.sh --no-open   leave Dev's app closed
#   scripts/install-dev.sh --studio [--also-studio] [--now] [--no-open]
#                                      build on Mac Studio, stream verified bundle back to MacBook
#                                      (and optionally update Studio Dev in the same build)
#   scripts/install-dev.sh --studio-pilot   first install from an already signed
#       Dev build on a second Mac without Xcode. No scheduled or external jobs.
set -euo pipefail
cd "$(dirname "$0")/.."
now=0 reopen=1 pilot=0 studio=0 also_studio=0
studio_update=""
for arg in "$@"; do
  case "$arg" in
    --now) now=1 ;;
    --no-open) reopen=0 ;;
    --studio) studio=1 ;;
    --also-studio|--both-macs) studio=1; also_studio=1 ;;
    --studio-pilot) pilot=1 ;;
    --studio-update=*) studio_update="${arg#*=}"; [[ "$studio_update" =~ ^[0-9a-f]{64}$ && $# -eq 1 ]] || exit 2 ;;
    *) echo "Unknown option $arg" >&2; exit 2 ;;
  esac
done
if (( studio )); then
  cmd=(/usr/bin/python3 -I scripts/lib/studio_run.py install-dev)
  (( also_studio )) && cmd+=(--also-studio)
  (( now )) && cmd+=(--now)
  (( !reopen )) && cmd+=(--no-open)
  exec "${cmd[@]}"
fi

NAME="Chatterbox Dev"
APP_ID=com.shelbyklein.Chatterbox.dev
LABEL=com.shelbyklein.chatterboxd.dev
DAEMON=chatterboxd-dev
APP="/Applications/$NAME.app"
BUILD="build/DerivedData-Dev/Build/Products/Dev/$NAME.app"
DATA="$HOME/Library/Application Support/$NAME"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
domain="gui/$(id -u)"

if [[ -n "$studio_update" ]]; then
  # Update only the signed Dev bundle on the existing Studio pilot.
  [[ "$(id -un)" == sk-mac-studio && "$(scutil --get LocalHostName)" == Shelbys-Mac-Studio ]]
  [[ "$(plutil -extract EnvironmentVariables.CHATTERBOX_DEV_PILOT raw -o - "$AGENT")" == 1 ]]
  [[ "$(plutil -extract ProgramArguments.0 raw -o - "$AGENT")" == "$APP/Contents/MacOS/$DAEMON" ]]
  [[ -d "$APP" && ! -L "$APP" && -d "$BUILD" && ! -L "$BUILD" ]]
elif (( pilot )); then
  # A copied runtime or existing LaunchAgent could own live jobs. Never replace either.
  for path in "$APP" "$AGENT" "$DATA" "$HOME/$NAME"; do
    if [[ -e "$path" || -L "$path" ]]; then
      echo "Studio pilot requires a fresh Dev install. Already present: $path" >&2
      exit 1
    fi
  done
  if (( now )) || launchctl print "$domain/$LABEL" >/dev/null 2>&1 || pgrep -xq "$NAME"; then
    echo "Studio pilot requires an unused Dev service and app." >&2
    exit 1
  fi
elif [[ "${CHATTERBOX_USE_EXISTING_BUILD:-0}" == 1 ]]; then
  # Pre-verified bundle already staged into build/DerivedData-Dev by studio_run.py.
  :
else
  source scripts/lib/build-lock.sh
  extra=()
  if [[ "${CHATTERBOX_LOCAL_ONLY:-0}" == 1 ]]; then
    extra=(-disableAutomaticPackageResolution -skipPackageUpdates)
  fi
  # Build first, so what's installed is always the current code.
  xcodebuild -project Chatterbox.xcodeproj -scheme Chatterbox -configuration Dev \
    -derivedDataPath build/DerivedData-Dev ${extra[@]+"${extra[@]}"} build -quiet
fi
[[ -d "$BUILD" ]] || { echo "No build at $BUILD." >&2; exit 1; }

# Only a Dev build goes in: every identity must be Dev's, or nothing is installed.
signed_id() { codesign -dv "$1" 2>&1 | sed -n 's/^Identifier=//p'; }
check() {  # check WHAT ACTUAL EXPECTED
  [[ "$2" == "$3" ]] || { echo "Not a Chatterbox Dev build ($1 is '$2', not '$3'); nothing installed." >&2; exit 1; }
}
check "the app's flavor" "$(/usr/libexec/PlistBuddy -c 'Print ChatterboxFlavor' "$BUILD/Contents/Info.plist")" dev
check "the app's id" "$(signed_id "$BUILD")" "$APP_ID"
check "the service's id" "$(signed_id "$BUILD/Contents/MacOS/$DAEMON")" "$APP_ID.Daemon"
check "the host's id" "$(signed_id "$BUILD/Contents/Helpers/ChatterboxHost.app")" "$APP_ID.Host"
check "the host's flavor" "$(/usr/libexec/PlistBuddy -c 'Print ChatterboxFlavor' "$BUILD/Contents/Helpers/ChatterboxHost.app/Contents/Info.plist")" dev
[[ ! -e "$BUILD/Contents/MacOS/chatterboxd" ]] || check "the service's name" chatterboxd "$DAEMON"
codesign --verify --deep --strict "$BUILD" || { echo "The Dev build's signature doesn't check out; nothing installed." >&2; exit 1; }

if (( pilot )) || [[ -n "$studio_update" ]]; then
  codesign --verify --strict -R='anchor apple generic and certificate leaf[subject.OU] = "9F3MKVW9C5"' "$BUILD"
fi

if [[ -n "$studio_update" ]]; then
  check "installed app" "$(signed_id "$APP")" "$APP_ID"
  codesign --verify --strict --deep "$APP"
  umask 077
  mkdir -p build/previous
  backup="build/previous/Chatterbox-Dev-$(date +%Y%m%d%H%M%S).app.zip"
  [[ ! -e "$backup" ]]
  ditto -c -k --keepParent "$APP" "$backup"
  "$HOME/.local/share/chatterbox-tools/runtime/bin/python3.14" -I -B - "$APP" "$BUILD" "$studio_update" <<'PY'
import ctypes, hashlib, os, pathlib, sys
app, new, expected = sys.argv[1:]
daemon = pathlib.Path(app) / "Contents/MacOS/chatterboxd-dev"
if hashlib.sha256(daemon.read_bytes()).hexdigest() != expected:
    sys.exit("Studio Dev changed while staging.")
if ctypes.CDLL(None, use_errno=True).renamex_np(os.fsencode(app), os.fsencode(new), 2):
    raise OSError(ctypes.get_errno(), "Could not swap Dev bundles")
PY
  codesign --verify --strict --deep "$APP"
  ./scripts/restart-service.sh --dev
  echo "Updated the Studio Dev app. Kept its prior bundle in $backup."
  exit 0
fi

# Dev's service LaunchAgent: the real one's shape, with Dev's program, folders and log.
new_agent=$(mktemp "build/DerivedData-Dev/launchagent.XXXXXX")
# Stock macOS includes plutil even when /usr/bin/python3 is only an Xcode stub.
plutil -create xml1 "$new_agent"
plutil -insert Label -string "$LABEL" "$new_agent"
plutil -insert ProgramArguments -array "$new_agent"
plutil -insert ProgramArguments.0 -string "$APP/Contents/MacOS/$DAEMON" "$new_agent"
plutil -insert EnvironmentVariables -dictionary "$new_agent"
plutil -insert EnvironmentVariables.CHATTERBOX_DATA_DIR -string "$DATA" "$new_agent"
plutil -insert EnvironmentVariables.CHATTERBOX_HOST_DIR -string "$DATA/Host" "$new_agent"
plutil -insert EnvironmentVariables.CHATTERBOX_HOST_BINARY -string "$APP/Contents/Helpers/ChatterboxHost.app/Contents/MacOS/ChatterboxHost" "$new_agent"
# The Studio's Dev has to know it's the Studio's: without this the two Dev copies can't link. A
# plain install there once dropped it.
if (( pilot )) || [[ "$(id -un)" == sk-mac-studio && "$(scutil --get LocalHostName)" == Shelbys-Mac-Studio ]]; then
  plutil -insert EnvironmentVariables.CHATTERBOX_DEV_PILOT -string 1 "$new_agent"
fi
plutil -insert KeepAlive -dictionary "$new_agent"
plutil -insert KeepAlive.SuccessfulExit -bool NO "$new_agent"
plutil -insert ProcessType -string Background "$new_agent"
plutil -insert RunAtLoad -bool YES "$new_agent"
plutil -insert StandardErrorPath -string "$DATA/chatterboxd.log" "$new_agent"
plutil -insert StandardOutPath -string "$DATA/chatterboxd.log" "$new_agent"
plutil -insert ThrottleInterval -integer 30 "$new_agent"
plutil -lint "$new_agent"

# Quit only Chatterbox Dev (by its own bundle id; `tell application id` would launch it if it
# weren't running, so only when it is).
if (( !pilot )) && pgrep -xq "$NAME"; then
  osascript -e "tell application id \"$APP_ID\" to quit" 2>/dev/null || true
  for _ in {1..40}; do pgrep -xq "$NAME" || break; sleep 0.25; done
fi

# Replace the bundle outright: copying over an existing one can leave stale files that break
# its signature. A running Dev service keeps its old copy until it restarts below.
if (( !pilot )); then rm -rf "$APP"; fi
ditto "$BUILD" "$APP"
codesign --verify --deep --strict "$APP"

mkdir -p "$DATA/Host" "$HOME/Library/LaunchAgents"
loaded=0; launchctl print "$domain/$LABEL" >/dev/null 2>&1 && loaded=1
if cmp -s "$new_agent" "$AGENT" && (( loaded )); then
  rm -f "$new_agent"
  # Same service setup: restart it on the new build, after its replies finish unless --now.
  if (( now )); then ./scripts/restart-service.sh --dev --now; else ./scripts/restart-service.sh --dev; fi
else
  mv "$new_agent" "$AGENT"
  if (( loaded )); then
    echo "Dev's service setup changed; reloading $LABEL."
    launchctl bootout "$domain/$LABEL" 2>/dev/null || true
    for _ in {1..40}; do launchctl print "$domain/$LABEL" >/dev/null 2>&1 || break; sleep 0.25; done
  fi
  launchctl bootstrap "$domain" "$AGENT"
  echo "Started Dev's service ($LABEL)."
fi

if (( reopen )); then
  # Chats' shells carry their service's CHATTERBOX_* variables, and `open` would hand them to
  # the app. Dev's app finds its own folder from how it was built; launch it with none of them.
  unset_vars=()
  while IFS= read -r var; do [[ -n "$var" ]] && unset_vars+=(-u "$var"); done < <(env | sed -n 's/^\(CHATTERBOX_[A-Z_]*\)=.*/\1/p')
  env ${unset_vars[@]+"${unset_vars[@]}"} open "$APP"
  echo "Installed and opened $NAME."
else
  echo "Installed $NAME."
fi
