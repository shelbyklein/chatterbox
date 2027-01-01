# Unified, stable Xcode project for all 8 mobile UI test suites (build/MobileTests/MobileTests.xcodeproj).
#
# Instead of each test script generating a random mktemp .xcodeproj with a distinct bundle ID
# (which wiped Xcode's incremental .swiftdeps and forced a full 59-file clean compile on every
# edit and across every suite), all 8 UI test targets share one stable ChatterboxTestHost app
# target in build/DerivedData-MobileTests. Per-run test products, logs, xcresult bundles, and
# screenshots still live in each script's own mktemp artifacts directory so parallel runs never
# collide.
#
# Usage (after sourcing scripts/lib/test-hygiene.sh):
#   source "$(dirname "$0")/lib/mobile-test-project.sh"
#   mobile_test_build <SchemeName> <testProductsPath>
#   # Schemes: HomeNavTests, ScrollTests, ImageTests, ComposerTests,
#   #          ConversationTests, PDFTests, PushUITests, RefreshTests

CHATTERBOX_MOBILE_TEST_BUNDLE_ID="com.shelbyklein.Chatterbox.TestHost"

mobile_test_ensure_project() {
  local root="$PWD"
  local proj_dir="$root/build/MobileTests"
  mkdir -p "$proj_dir"
  local spec_tmp="$proj_dir/project.yml.tmp.$$"
  local plist_tmp="$proj_dir/ChatterboxTestHost-Info.plist.tmp.$$"

  /usr/bin/python3 - "$root" "$spec_tmp" "$plist_tmp" <<'PY'
from pathlib import Path
import plistlib, sys

root = Path(sys.argv[1])
spec_out = Path(sys.argv[2])
plist_out = Path(sys.argv[3])

host_sources = [
    ('ChatterboxMobile', '        excludes: [Info.plist, Assets.xcassets/AppIcon.appiconset, "*.swift"]\n'),
    ('ChatterboxMobile/ChatterboxMobileApp.swift', ''),
    ('Core/ChatterboxMobile', ''),
    ('Shared', ''),
    ('Chatterbox/Views/MarkdownText.swift', ''),
    ('Chatterbox/Views/ReaderStyle.swift', ''),
    ('Chatterbox/Views/PathLinks.swift', ''),
]

suites = [
    ('HomeNavTests', 'tests/mobile-home-nav', True),
    ('ScrollTests', 'tests/mobile-scroll/ScrollTests.swift', False),
    ('ImageTests', 'tests/mobile-images/ImageTests.swift', False),
    ('ComposerTests', 'tests/mobile-composer/ComposerTests.swift', False),
    ('ConversationTests', 'tests/mobile-conversation/ConversationTests.swift', False),
    ('PDFTests', 'tests/mobile-pdf/PDFTests.swift', False),
    ('PushUITests', 'tests/mobile-push/PushUITests.swift', False),
    ('RefreshTests', 'tests/mobile-refresh/HistoryTests.swift', False),
]

lines = [
    'name: MobileTests',
    'options:',
    '  deploymentTarget:',
    "    iOS: '17.0'",
    'settings:',
    '  base:',
    "    SWIFT_VERSION: '5.0'",
    '    CODE_SIGNING_ALLOWED: NO',
    '    DEBUG_INFORMATION_FORMAT: dwarf',
    'targets:',
    '  ChatterboxTestHost:',
    '    type: application',
    '    platform: iOS',
    '    sources:',
]
for rel, extra in host_sources:
    lines.append(f'      - path: {root / rel}')
    if extra:
        lines.append(extra.rstrip('\n'))
lines += [
    '    settings:',
    '      base:',
    '        PRODUCT_BUNDLE_IDENTIFIER: com.shelbyklein.Chatterbox.TestHost',
    '        GENERATE_INFOPLIST_FILE: YES',
    '        INFOPLIST_KEY_UILaunchScreen_Generation: YES',
    '        INFOPLIST_KEY_NSLocalNetworkUsageDescription: Isolated test server',
    '        INFOPLIST_KEY_NSPhotoLibraryAddUsageDescription: Saves test pictures',
    "        TARGETED_DEVICE_FAMILY: '1,2'",
    '        INFOPLIST_FILE: ChatterboxTestHost-Info.plist',
]

for target, src_rel, is_dir in suites:
    lines += [
        f'  {target}:',
        '    type: bundle.ui-testing',
        '    platform: iOS',
        '    sources:',
        f'      - path: {root / src_rel}',
    ]
    if is_dir:
        lines.append('        includes: ["*.swift"]')
    lines += [
        '    dependencies:',
        '      - target: ChatterboxTestHost',
        '    settings:',
        '      base:',
        f'        PRODUCT_BUNDLE_IDENTIFIER: com.shelbyklein.Chatterbox.TestHost.{target}',
        '        GENERATE_INFOPLIST_FILE: YES',
    ]

lines.append('schemes:')
for target, _, _ in suites:
    lines += [
        f'  {target}:',
        '    build:',
        '      targets:',
        '        ChatterboxTestHost: all',
        f'        {target}: [test]',
        '    test:',
        '      targets:',
        f'        - {target}',
    ]

spec_out.write_text('\n'.join(lines) + '\n')

info = {'NSAppTransportSecurity': {'NSAllowsLocalNetworking': True}, 'UILaunchScreen': {}}
info['CFBundleURLTypes'] = [{'CFBundleURLSchemes': ['chatterbox']}]
real = plistlib.load((root / 'ChatterboxMobile/Info.plist').open('rb'))
for key in ('UISupportedInterfaceOrientations', 'UISupportedInterfaceOrientations~ipad'):
    if key in real:
        info[key] = real[key]
with plist_out.open('wb') as f:
    plistlib.dump(info, f)
PY

  # Key combines project.yml + plist + the sorted list of Swift files (not contents, so
  # Xcode incremental .swiftdeps handles edits without regenerating the .xcodeproj).
  local spec_key
  spec_key=$({
    cat "$spec_tmp" "$plist_tmp"
    find -L ChatterboxMobile Core/ChatterboxMobile Shared tests/mobile-home-nav -name '*.swift' 2>/dev/null | sort
  } | shasum -a 256 | cut -c 1-16)

  local key_file="$proj_dir/.spec.key"
  if [[ -d "$proj_dir/MobileTests.xcodeproj" && -f "$key_file" && "$(cat "$key_file")" == "$spec_key" ]]; then
    rm -f "$spec_tmp" "$plist_tmp"
    return 0
  fi

  mv -f "$spec_tmp" "$proj_dir/project.yml"
  mv -f "$plist_tmp" "$proj_dir/ChatterboxTestHost-Info.plist"
  xcodegen generate --spec "$proj_dir/project.yml" >/dev/null
  printf '%s\n' "$spec_key" > "$key_file"
}

mobile_test_build() {
  local scheme=$1 products=$2
  rm -rf "$products"
  # Ensure project generation + build-for-testing share the build lock so parallel runs don't race.
  local had_lock=${_build_lock_held:-}
  build_lock
  mobile_test_ensure_project
  local rc=0
  xcodebuild -project "$PWD/build/MobileTests/MobileTests.xcodeproj" -scheme "$scheme" \
    -configuration Debug -destination "generic/platform=iOS Simulator" \
    -derivedDataPath "$PWD/build/DerivedData-MobileTests" -testProductsPath "$products" \
    ARCHS="$(uname -m)" DEBUG_INFORMATION_FORMAT=dwarf build-for-testing || rc=$?
  [[ -z "$had_lock" ]] && build_unlock
  return $rc
}
