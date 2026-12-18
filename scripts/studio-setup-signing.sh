#!/bin/bash
# One-time setup on Mac Studio: create a dedicated build signing keychain
# (~/Library/Keychains/chatterbox-build.keychain-db) holding only your Apple
# Development and Apple Distribution signing identities so non-interactive SSH
# builds can run `codesign` cleanly without touching your Mac login password.
#
# Run this directly in Terminal on Mac Studio:
#   ~/Vibes/Chatterbox-builder/scripts/studio-setup-signing.sh
# Or with an exported .p12 file:
#   ~/Vibes/Chatterbox-builder/scripts/studio-setup-signing.sh /path/to/certs.p12
set -euo pipefail
umask 077

kc="$HOME/Library/Keychains/chatterbox-build.keychain-db"
login_kc="$HOME/Library/Keychains/login.keychain-db"
cfg_dir="$HOME/.config/chatterbox"
pass_file="$cfg_dir/build-keychain.pass"

tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/chatterbox-signing.XXXXXX")
cleanup() { rm -rf "$tmp_dir"; }
trap cleanup EXIT

p12_file=""
p12_pass=""

if [[ $# -gt 1 ]]; then
  echo "Usage: $0 [/path/to/certs.p12]" >&2
  exit 2
elif [[ $# -eq 1 ]]; then
  p12_file="$1"
  [[ -f "$p12_file" ]] || { echo "File not found: $p12_file" >&2; exit 1; }
  read -r -s -p "Enter the export password for $p12_file: " p12_pass
  echo
else
  # Export signing identities directly from the desktop login keychain.
  if [[ ! -f "$login_kc" ]]; then
    echo "Login keychain not found at $login_kc" >&2
    exit 1
  fi
  echo "Checking signing identities in login.keychain-db…"
  identities=$(security find-identity -v -p codesigning "$login_kc" 2>&1 || true)
  if ! printf '%s\n' "$identities" | grep -q "Apple Development:\|Apple Distribution:"; then
    echo "No valid Apple Development or Apple Distribution identities found in login.keychain-db." >&2
    echo "Open Xcode → Settings → Accounts → Manage Certificates first, then re-run this script." >&2
    exit 1
  fi
  p12_file="$tmp_dir/identities.p12"
  p12_pass=$(openssl rand -hex 24)
  echo "Exporting signing identities from login.keychain-db (click Allow if macOS prompts)…"
  security unlock-keychain "$login_kc"
  security export -k "$login_kc" -t identities -f pkcs12 -P "$p12_pass" -o "$p12_file"
fi

# Generate a fresh build-only random password (completely separate from Mac login password).
mkdir -p "$cfg_dir"
chmod 700 "$cfg_dir"
kc_pass=$(openssl rand -hex 32)
printf '%s' "$kc_pass" > "$pass_file"
chmod 600 "$pass_file"

# Recreate dedicated build keychain cleanly.
if [[ -f "$kc" ]]; then
  security delete-keychain "$kc" 2>/dev/null || rm -f "$kc"
fi
security create-keychain -p "$kc_pass" "$kc"
security set-keychain-settings "$kc"
security unlock-keychain -p "$kc_pass" "$kc"

# Import Apple WWDR intermediate certificates so chain validation works inside this keychain.
wwdr_pem="$tmp_dir/wwdr.pem"
security find-certificate -a -c "Apple Worldwide Developer Relations" -p "$login_kc" /Library/Keychains/System.keychain > "$wwdr_pem" 2>/dev/null || true
if [[ -s "$wwdr_pem" ]]; then
  /usr/bin/python3 - "$wwdr_pem" "$tmp_dir" <<'PY'
import pathlib, re, sys
pem = pathlib.Path(sys.argv[1]).read_text()
out = pathlib.Path(sys.argv[2])
for i, blk in enumerate(re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", pem, re.S), 1):
    (out / f"wwdr_{i}.pem").write_text(blk + "\n")
PY
  for cert in "$tmp_dir"/wwdr_*.pem; do
    [[ -f "$cert" ]] && security add-certificates -k "$kc" "$cert" 2>/dev/null || true
  done
fi

# Import signing identities and grant codesign / security / productbuild access.
security import "$p12_file" -k "$kc" -P "$p12_pass" -f pkcs12 \
  -T /usr/bin/codesign -T /usr/bin/security -T /usr/bin/productbuild -T /usr/bin/xcodebuild
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$kc_pass" "$kc" >/dev/null

# Add dedicated build keychain ahead of login keychain in the user search list.
security list-keychains -d user -s "$kc" "$login_kc"

echo
echo "Valid signing identities in chatterbox-build.keychain-db:"
security find-identity -v -p codesigning "$kc"

# Smoke-test real codesigning on a disposable binary copy.
smoke_bin="$tmp_dir/smoke-sign"
cp /usr/bin/true "$smoke_bin"
dev_hash=$(security find-identity -v -p codesigning "$kc" | awk '/Apple Development:/ {print $2; exit}')
if [[ -n "$dev_hash" ]]; then
  codesign --force --sign "$dev_hash" "$smoke_bin" >/dev/null
  codesign --verify --strict "$smoke_bin"
  echo
  echo "PASS: Headless codesign verified with Apple Development ($dev_hash)."
else
  echo
  echo "WARN: No Apple Development identity found for smoke test." >&2
fi

echo "Done! You can now re-run 'scripts/studio-run.sh --doctor' from your MacBook."
