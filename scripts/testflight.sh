#!/bin/bash
# Archives the iPhone app and uploads it to TestFlight, so it installs from the TestFlight app
# instead of over a cable from Xcode.
#
# One-time setup (see docs/testflight.md): the app record in App Store Connect, and either the
# Apple ID signed in to Xcode or an App Store Connect API key:
#   ~/.appstoreconnect/config                 KEY_ID=… and ISSUER_ID=…
#   ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8
# Signing is automatic: Xcode makes the distribution certificate and profile.
# Each upload gets a new build number (the date and time); the newest archive is kept in
# build/TestFlight, older ones are removed.
#
#   scripts/testflight.sh --studio                 offload to Mac Studio (detached + live tail + receipt sync)
#   scripts/testflight.sh --studio --no-detach     offload to Mac Studio in foreground
#   scripts/testflight.sh --studio --attach NAME   re-attach to a running/finished Studio upload
set -euo pipefail
cd "$(dirname "$0")/.."
use_studio=0
studio_args=()
for arg in "$@"; do
  if [[ "$arg" == --studio ]]; then
    use_studio=1
  else
    studio_args+=("$arg")
  fi
done
if (( use_studio )); then
  exec scripts/studio-run.sh testflight ${studio_args[@]+"${studio_args[@]}"}
fi
source scripts/lib/build-lock.sh
release_tree=$(scripts/check-release.py mobile prepare)
# Signs and uploads with an App Store Connect API key when one is set up, otherwise with the
# Apple ID signed in to Xcode (Xcode → Settings → Accounts).
config="$HOME/.appstoreconnect/config"
auth=(-allowProvisioningUpdates)
if [[ -f "$config" ]]; then
  # shellcheck disable=SC1090
  source "$config"
  key="$HOME/.appstoreconnect/private_keys/AuthKey_${KEY_ID}.p8"
  [[ -f "$key" ]] || { echo "Missing $key" >&2; exit 1; }
  auth+=(-authenticationKeyPath "$key" -authenticationKeyID "$KEY_ID" -authenticationKeyIssuerID "$ISSUER_ID")
else
  echo "No API key set up; using the Apple ID signed in to Xcode."
fi

build=$(date +%Y%m%d%H%M)
out=build/TestFlight
mkdir -p "$out"
find "$out" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
archive="$out/Chatterbox-$build.xcarchive"

echo "Archiving build ${build}…"
xcodebuild -project Chatterbox.xcodeproj -scheme ChatterboxMobile -configuration Release \
  -destination generic/platform=iOS -derivedDataPath build/DerivedDataMobile \
  -archivePath "$archive" CURRENT_PROJECT_VERSION="$build" "${auth[@]}" -quiet archive

# Every framework the app links must be inside it, or the build crashes at launch.
source scripts/lib/check-embedded.sh
check_embedded "$(ls -d "$archive"/Products/Applications/*.app | head -1)"
cat > "$out/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>9F3MKVW9C5</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST

scripts/check-release.py mobile verify "$release_tree"
echo "Uploading to App Store Connect…"
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$out/ExportOptions.plist" \
  -exportPath "$out/export" "${auth[@]}"
scripts/check-release.py mobile record "$release_tree"
echo "Uploaded build $build. It appears in TestFlight once Apple finishes processing (usually 5–15 minutes)."
