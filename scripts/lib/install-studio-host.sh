#!/bin/bash
# One-time production Studio bootstrap from scripts/install.sh. The signed
# release and a checked, offline import are prepared before any live changes.
set -euo pipefail
umask 077
[[ "$(id -un)" == sk-mac-studio && "$(scutil --get LocalHostName)" == Shelbys-Mac-Studio ]] || {
  echo 'This installation is only for the configured Mac Studio.' >&2; exit 1;
}
app=/Applications/Chatterbox.app
src=build/DerivedData/Build/Products/Release/Chatterbox.app
imp=build/StudioImport
label=com.shelbyklein.chatterboxd
agent="$HOME/Library/LaunchAgents/$label.plist"
domain="gui/$(id -u)"
data="$HOME/Library/Application Support/Chatterbox"
work="$HOME/Chatterbox"
sync="$HOME/Library/Application Support/Chatterbox Studio Sync/Production"
fresh() {
  for path in "$app" "$agent" "$data" "$work" "$sync"; do
    if [[ -e "$path" || -L "$path" ]]; then echo "Existing installation at $path" >&2; exit 1; fi
  done
  if launchctl print "$domain/$label" >/dev/null 2>&1 || pgrep -xq chatterboxd || pgrep -xq Chatterbox; then
    echo 'Production already running.' >&2; exit 1
  fi
}
fresh
validate() {
  local bundle="$1" check='anchor apple generic and certificate leaf[subject.OU] = "9F3MKVW9C5"'
  codesign --verify --strict --deep "$bundle"
  codesign --verify --strict -R="$check and identifier \"com.shelbyklein.Chatterbox\"" "$bundle"
  codesign --verify --strict -R="$check and identifier \"chatterboxd\"" "$bundle/Contents/MacOS/chatterboxd"
  codesign --verify --strict -R="$check and identifier \"com.shelbyklein.Chatterbox.Host\"" "$bundle/Contents/Helpers/ChatterboxHost.app"
  [[ "$(plutil -extract ChatterboxFlavor raw -o - "$bundle/Contents/Info.plist")" == real ]]
  [[ "$(plutil -extract ChatterboxFlavor raw -o - "$bundle/Contents/Helpers/ChatterboxHost.app/Contents/Info.plist")" == real ]]
}
validate "$src"
tools="$HOME/.local/share/chatterbox-tools"
[[ -x "$tools/runtime/bin/python3.14" && ! -e "$tools/bin" && ! -L "$tools/bin" ]]
"$tools/runtime/bin/python3.14" -I -B -c 'import socket, json, ssl, sqlite3'
/usr/bin/ruby scripts/lib/check-studio-import.rb "$imp" backup/data
if [[ "${1:-}" == --verify-only ]]; then echo 'Signed Studio release and import verified.'; exit 0; fi
[[ $# -eq 0 ]]
mkdir -p "$HOME/Library/LaunchAgents"
file="$imp/service.plist"
plutil -create xml1 "$file"
plutil -insert Label -string "$label" "$file"
plutil -insert ProgramArguments -array "$file"
plutil -insert ProgramArguments.0 -string "$app/Contents/MacOS/chatterboxd" "$file"
plutil -insert EnvironmentVariables -dictionary "$file"
plutil -insert EnvironmentVariables.CHATTERBOX_STUDIO_HOST -string 1 "$file"
plutil -insert EnvironmentVariables.CHATTERBOX_DATA_DIR -string "$data" "$file"
plutil -insert EnvironmentVariables.CHATTERBOX_HOST_DIR -string "$data/Host" "$file"
plutil -insert EnvironmentVariables.CHATTERBOX_HOST_BINARY -string "$app/Contents/Helpers/ChatterboxHost.app/Contents/MacOS/ChatterboxHost" "$file"
plutil -insert EnvironmentVariables.PATH -string "$tools/bin:$app/Contents/Resources/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" "$file"
plutil -insert RunAtLoad -bool YES "$file"
plutil -insert KeepAlive -dictionary "$file"
plutil -insert KeepAlive.SuccessfulExit -bool NO "$file"
plutil -insert ThrottleInterval -integer 30 "$file"
plutil -insert ProcessType -string Background "$file"
plutil -insert StandardErrorPath -string "$data/chatterboxd.log" "$file"
plutil -insert StandardOutPath -string "$data/chatterboxd.log" "$file"
plutil -lint "$file"
fresh
# Move the verified copy without replacing the pilot or its LaunchAgent.
mv -n "$src" "$app"
validate "$app"
mv -n "$imp/Chatterbox" "$work"
mv -n "$imp/Library/Application Support/Chatterbox" "$data"
mv -n "$imp/Library/Application Support/Chatterbox Studio Sync/Production" "$sync"
mkdir -p "$data/Host"
mkdir -m 700 "$tools/bin"
ln -s ../runtime/bin/python3.14 "$tools/bin/python3"
for tool in desk issue work tell sidequest pc-errand snippet sidechat-tools; do
  [[ -x "$app/Contents/Resources/bin/$tool" ]]
  printf '%s\n' '#!/bin/sh' 'exec "$HOME/.local/share/chatterbox-tools/bin/python3" -I -B "/Applications/Chatterbox.app/Contents/Resources/bin/'"$tool"'" "$@"' > "$tools/bin/$tool"
  chmod 700 "$tools/bin/$tool"
done
ln -s "$app/Contents/Resources/bin/agent-browser" "$tools/bin/agent-browser"
mv -n "$file" "$agent"
launchctl bootstrap "$domain" "$agent"
for i in {1..30}; do [[ -S "$data/daemon.sock" ]] && break; sleep 1; done
[[ -S "$data/daemon.sock" ]]
# Never pass the initiating chat's service settings to the app.
unset_vars=()
for key in ${!CHATTERBOX_@}; do unset_vars+=(-u "$key"); done
env ${unset_vars[@]+"${unset_vars[@]}"} open "$app"
echo 'Installed and opened Chatterbox on Mac Studio.'
