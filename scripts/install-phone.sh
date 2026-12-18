#!/bin/bash
# Builds the iPhone app and installs it straight onto a paired phone, over Wi-Fi once it has
# been paired by cable (no TestFlight wait). Signing is automatic: the App Store Connect API key
# lets Xcode register the phone and make the development profile.
#
#   scripts/install-phone.sh                 the first paired phone with Developer Mode on
#   scripts/install-phone.sh "Shelby's Duo"  a phone by name (or its UDID)
#   scripts/install-phone.sh --dev [PHONE]   Chatterbox Dev (com.shelbyklein.Chatterbox.mobile.dev),
#                                            beside the real app; it finds only Chatterbox Dev
#   scripts/install-phone.sh --studio [--dev] [PHONE]
#                                            Build on Mac Studio (install directly if paired there,
#                                            else stream signed .app back and install from MacBook)
#
# One-time on the phone: trust this Mac, then Settings → Privacy & Security → Developer Mode.
set -euo pipefail
cd "$(dirname "$0")/.."
studio=0 dev_flag=0 phone_arg=""
for arg in "$@"; do
  case "$arg" in
    --studio) studio=1 ;;
    --dev) dev_flag=1 ;;
    *) phone_arg="$arg" ;;
  esac
done
if (( studio )); then
  cmd=(/usr/bin/python3 -I scripts/lib/studio_run.py install-phone)
  (( dev_flag )) && cmd+=(--dev)
  [[ -n "$phone_arg" ]] && cmd+=(--phone "$phone_arg")
  exec "${cmd[@]}"
fi
source scripts/lib/build-lock.sh
# Chatterbox Dev: the Dev configuration (Debug-based, so Mac Screen is slower there), in its own
# build folder. The real app keeps Release in build/DerivedDataMobile.
build_config=Release derived=build/DerivedDataMobile
if (( dev_flag )); then build_config=Dev derived=build/DerivedDataMobile-Dev; fi
set -- ${phone_arg:+"$phone_arg"}
if [[ "$build_config" == Release ]]; then
  release_tree=$(scripts/check-release.py mobile prepare)
fi
config="$HOME/.appstoreconnect/config"
auth=(-allowProvisioningUpdates)
# For local-only Dev trials, use the profiles and Swift packages already on this Mac.
if [[ "${CHATTERBOX_LOCAL_ONLY:-0}" == 1 ]]; then
  auth=(-disableAutomaticPackageResolution -skipPackageUpdates)
elif [[ -f "$config" ]]; then
  # shellcheck disable=SC1090
  source "$config"
  auth+=(-authenticationKeyPath "$HOME/.appstoreconnect/private_keys/AuthKey_${KEY_ID}.p8" -authenticationKeyID "$KEY_ID" -authenticationKeyIssuerID "$ISSUER_ID")
fi
list=$(mktemp /tmp/chatterbox-devices.XXXXXX); trap 'rm -f "$list"' EXIT
xcrun devicectl list devices --json-output "$list" >/dev/null
device=$(/usr/bin/python3 - "$list" "${1:-}" <<'PY'
import json, sys
devices = json.load(open(sys.argv[1]))["result"]["devices"]
want = sys.argv[2]
for d in devices:
    p, h, c = d.get("deviceProperties", {}), d.get("hardwareProperties", {}), d.get("connectionProperties", {})
    if h.get("reality") != "physical" or h.get("platform") != "iOS" or c.get("pairingState") != "paired": continue
    if want and want not in (p.get("name"), h.get("udid")): continue
    if p.get("developerModeStatus") != "enabled":
        print("ERR " + p.get("name", "?") + " has Developer Mode off (Settings → Privacy & Security → Developer Mode)"); sys.exit()
    print(h["udid"] + " " + p.get("name", "")); sys.exit()
print("ERR no paired phone" + (" named " + want if want else ""))
PY
)
[[ "$device" == ERR* ]] && { echo "${device#ERR }" >&2; exit 1; }
udid=${device%% *}
# A phone new to the developer account is registered first, so its profile can include it.
[[ "${CHATTERBOX_LOCAL_ONLY:-0}" != 1 && -f "$config" ]] && /usr/bin/python3 -I scripts/register-device.py "$udid" "${device#* }"
echo "Building for ${device#* }…"
# Release: Debug runs the Screen Sharing decoding and sign-in maths about 25 times slower.
# Local Release installs use singlefile -O + dwarf so Xcode compiles incrementally and hits the
# compilation cache (TestFlight archives in scripts/testflight.sh keep wholemodule + dSYM).
extra=()
if [[ "$build_config" == Release && "${CHATTERBOX_WMO:-0}" != 1 ]]; then
  extra+=(SWIFT_COMPILATION_MODE=singlefile DEBUG_INFORMATION_FORMAT=dwarf)
fi
xcodebuild -project Chatterbox.xcodeproj -scheme ChatterboxMobile -configuration "$build_config" \
  -destination "id=$udid" -derivedDataPath "$derived" "${auth[@]}" \
  ${extra[@]+"${extra[@]}"} \
  APNS_ENVIRONMENT=development -quiet build   # Development-signed, so its push tokens are the sandbox's.
app=$(ls -d "$derived/Build/Products/$build_config-iphoneos/"*.app | head -1)
if [[ "$build_config" == Dev ]]; then
  flavor=$(/usr/libexec/PlistBuddy -c 'Print ChatterboxFlavor' "$app/Info.plist")
  [[ "$flavor" == dev && ! -e "$app/PlugIns/ChatterboxWidget.appex" ]] || { echo "Not a Chatterbox Dev build: $app" >&2; exit 1; }
fi
source scripts/lib/check-embedded.sh
check_embedded "$app"
if [[ "$build_config" == Release ]]; then
  scripts/check-release.py mobile verify "$release_tree"
fi
xcrun devicectl device install app --device "$udid" "$app" | tail -3
if [[ "$build_config" == Release ]]; then
  scripts/check-release.py mobile record "$release_tree"
fi
bundle=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")
xcrun devicectl device process launch --device "$udid" "$bundle" >/dev/null 2>&1 && echo "Installed and opened on ${device#* }." || echo "Installed on ${device#* } (open it there)."
