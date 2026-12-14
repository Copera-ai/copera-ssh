#!/usr/bin/env bash
# Build, sign (Developer ID), notarize and package the macOS app, then Sparkle-sign the DMG
# and extend the appcast. Nothing is uploaded: scripts/publish.sh creates the GitHub release.
#
# Usage: scripts/release.sh <version> [--build N]
#        (or: make release VERSION=x.y.z [BUILD=N] [DRY_RUN=1])
#
# Env:   TEAM_ID         Apple team; else the gitignored .team-id. Never printed.
#        NOTARY_PROFILE  notarytool keychain profile name; else .notary-profile; else copera-notary
#        RELEASE_NOTES   Markdown notes file; else the CHANGELOG.md "## <version>" section
#        DRY_RUN=1       run the local steps (preflight, appcast self-check, xcodegen) and stop
#                        before the first network call, printing the rest of the plan
#
# Signing: no local Developer ID certificate is needed. The archive is signed automatically
# (-allowProvisioningUpdates), then `xcodebuild -exportArchive` (method developer-id)
# re-signs the app, Sparkle and Contents/Helpers with the cloud-managed Developer ID cert.
#
# Output (build/release/dist): <App>-<v>.dmg, <App>-<v>.zip, checksums.txt, appcast.xml.
# The build number is the git commit count by default, so it only ever grows.
set -euo pipefail

usage() {
  echo "usage: scripts/release.sh <version> [--build N]" >&2
  exit 64
}

VERSION=""
BUILD=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --build)
      [[ $# -ge 2 ]] || usage
      BUILD="$2"
      shift 2
      ;;
    --build=*) BUILD="${1#--build=}"; shift ;;
    -h|--help) usage ;;
    -*) echo "unknown option: $1" >&2; usage ;;
    *)
      [[ -z "$VERSION" ]] || usage
      VERSION="$1"
      shift
      ;;
  esac
done
[[ -n "$VERSION" ]] || usage

cd "$(dirname "$0")/.."
# shellcheck source=scripts/lib.sh
source scripts/lib.sh
# shellcheck source=scripts/appcast.sh
source scripts/appcast.sh
# shellcheck source=scripts/dmg.sh
source scripts/dmg.sh

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "version must be x.y.z (got \"$VERSION\")"

NOTARY="$(notary_profile)"
FILE_BASE="$ASSET_NAME-$VERSION"
BRANDING="$ROOT/Branding"
OUT="$ROOT/build/release"
ARCHIVE="$OUT/$APP_NAME.xcarchive"
EXPORT="$OUT/export"
DIST="$OUT/dist"
STAGE="$OUT/dmg-stage"
WORK="$OUT/work"
APP="$EXPORT/$APP_NAME.app"
ZIP="$DIST/$FILE_BASE.zip"
DMG="$DIST/$FILE_BASE.dmg"
APPCAST="$DIST/appcast.xml"
DMG_URL="https://github.com/$GH_REPO/releases/download/$TAG_PREFIX$VERSION/$FILE_BASE.dmg"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# Unregister this script's build products so LaunchServices doesn't list stale copies.
unregister() {
  {
    printf '%s\n' "$ARCHIVE/Products/Applications/$APP_NAME.app" "$APP" "$STAGE/$APP_NAME.app"
    "$LSREGISTER" -dump 2>/dev/null \
      | sed -n "s/^path: *\(.*\/$APP_NAME\.app\) (0x[0-9a-f]*)\$/\1/p" | grep -F "$OUT/" || true
  } | sort -u | while IFS= read -r p; do
    "$LSREGISTER" -u "$p" >/dev/null 2>&1 || true
  done
}
[[ "$DRY" == 1 ]] || trap unregister EXIT

# notarize <file>: NETWORK. Submits and waits; dies with Apple's log unless Accepted.
notarize() {
  local result id
  result="$(xcrun notarytool submit "$1" --keychain-profile "$NOTARY" --wait 2>&1 | mask)" || true
  printf '%s\n' "$result"
  id="$(sed -n 's/^ *id: *\([0-9a-f-]\{36\}\).*/\1/p' <<<"$result" | head -1)"
  if ! grep -qE '^ *status: *Accepted' <<<"$result"; then
    [[ -z "$id" ]] || masked xcrun notarytool log "$id" --keychain-profile "$NOTARY" || true
    die "notarization was not accepted${id:+ (submission $id)}"
  fi
}

# gatekeeper <app>: spctl must accept it as a notarized Developer ID app.
gatekeeper() {
  local out
  out="$(spctl -a -t exec -vv "$1" 2>&1 | mask)" || true
  printf '%s\n' "$out"
  [[ "$out" == *": accepted"* && "$out" == *"source=Notarized Developer ID"* ]] \
    || die "Gatekeeper did not accept $1 as a notarized Developer ID app"
}

# developer_id <path> <label>: Developer ID signature + hardened runtime, or die.
developer_id() {
  local info
  info="$(codesign -dvv "$1" 2>&1)"
  [[ "$info" == *"Authority=Developer ID Application"* && "$info" == *"(runtime)"* ]] \
    || die "$2 is not Developer ID signed with the hardened runtime"
}

# ---- Preflight (local) --------------------------------------------------------

if [[ "$DRY" == 1 ]]; then step "Preflight (DRY_RUN=1: local steps only)"; else step "Preflight"; fi
command -v xcodegen >/dev/null 2>&1 || die "xcodegen not found (brew install xcodegen)"
for tool in xcodebuild xcrun codesign ditto hdiutil lipo shasum spctl sips tiffutil xmllint curl; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool not found (install Xcode and select it with xcode-select)"
done
load_team_id
echo "app:            $APP_NAME ($BUNDLE_ID), repo $GH_REPO"
echo "team id:        set (not printed)"
echo "notary profile: $NOTARY (checked at the network boundary)"

if [[ -z "$BUILD" ]]; then
  BUILD="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || true)"
  if [[ -z "$BUILD" && "$DRY" == 1 ]]; then
    warn "no git commits yet: a real run needs them (or --build N); using build 0 for the dry run"
    BUILD=0
  fi
fi
[[ "$BUILD" =~ ^[0-9]+$ ]] || die "build number must be an integer (got \"$BUILD\"); pass --build N"
echo "version:        $VERSION (build $BUILD)"

PUB="$(sparkle_public_key)"
if is_public_key "$PUB"; then
  echo "Sparkle key:    public key from .sparkle-public-key (account $SPARKLE_ACCOUNT)"
elif [[ "$DRY" == 1 ]]; then
  warn "no valid .sparkle-public-key: a real release stops here (owner runs: make sparkle-key)"
else
  die "no valid .sparkle-public-key (44-char EdDSA public key). Owner: make sparkle-key"
fi

SPARKLE_BIN=""
if SPARKLE_BIN="$(SPARKLE_NO_DOWNLOAD=1 scripts/sparkle-tools.sh 2>/dev/null)"; then
  echo "Sparkle tools:  ${SPARKLE_BIN#"$ROOT"/}"
else
  SPARKLE_BIN=""
  echo "Sparkle tools:  not found locally (downloaded at the network boundary)"
fi
[[ -f "$BRANDING/dmg-background.png" ]] && echo "DMG background: Branding/dmg-background.png" \
  || echo "DMG background: none (plain DMG; make dmg-background draws it)"

step "Release notes + appcast self-check (local, placeholder signature)"
rm -rf "$WORK"
mkdir -p "$WORK"
release_notes "$VERSION" "$WORK/notes.md"
md_to_html <"$WORK/notes.md" >"$WORK/notes.html"
empty_appcast >"$WORK/appcast.base.xml"
appcast_item "$VERSION" "$BUILD" "$DMG_URL" 0 SELF_CHECK_SIGNATURE "$WORK/notes.html" >"$WORK/item.xml"
insert_item "$WORK/appcast.base.xml" "$WORK/item.xml" "$WORK/appcast.self-check.xml" || die "could not insert the appcast item"
xmllint --noout "$WORK/appcast.self-check.xml" || die "generated appcast is not well-formed XML"
echo "appcast template is well-formed (${WORK#"$ROOT"/}/appcast.self-check.xml)"

step "Generating project"
# Another `make build` may regenerate the project at the same time; retry once.
gen() { APP_NAME="$APP_NAME" BUNDLE_ID="$BUNDLE_ID" APP_REPO="$GH_REPO" xcodegen generate --spec project.yml --quiet; }
gen || { sleep 3; gen; }
echo "generated $APP_NAME.xcodeproj"

network_boundary "notarytool profile check" \
  "1. xcrun notarytool history --keychain-profile $NOTARY            (profile usable?)" \
  "2. sign_update key check: generate_keys --account $SPARKLE_ACCOUNT -p == .sparkle-public-key" \
  "3. xcodebuild archive -configuration Release -allowProvisioningUpdates MARKETING_VERSION=$VERSION CURRENT_PROJECT_VERSION=$BUILD" \
  "4. xcodebuild -exportArchive (developer-id, cloud-managed cert) -> ${APP#"$ROOT"/}" \
  "5. verify: codesign --deep --strict, Developer ID + runtime on the app, Contents/Helpers/*, Sparkle parts;" \
  "   bundle id, version, build, arm64, SUFeedURL, SUPublicEDKey" \
  "6. DMG with Branding/ background -> ${DMG#"$ROOT"/}" \
  "7. xcrun notarytool submit --wait; stapler staple (DMG + app); spctl Gatekeeper" \
  "8. zip -> ${ZIP#"$ROOT"/}; checksums.txt" \
  "9. sign_update --account $SPARKLE_ACCOUNT <dmg>; curl $FEED_URL; prepend item -> ${APPCAST#"$ROOT"/}" \
  "then: make publish VERSION=$VERSION (tag, push, gh release create)"

# ---- Preflight (network / keychain) -------------------------------------------

step "Notary profile"
xcrun notarytool history --keychain-profile "$NOTARY" >/dev/null 2>&1 || die \
"notary profile '$NOTARY' not found or not usable. Run in your own Terminal:
  xcrun notarytool store-credentials $NOTARY --apple-id <apple-id> --team-id <team-id>
(use an app-specific password), then re-run."
echo "notary profile: $NOTARY OK"

step "Sparkle key"
[[ -n "$SPARKLE_BIN" ]] || SPARKLE_BIN="$(scripts/sparkle-tools.sh)" || die "could not locate or download the Sparkle tools"
KEYCHAIN_PUB="$("$SPARKLE_BIN/generate_keys" --account "$SPARKLE_ACCOUNT" -p 2>/dev/null || true)"
[[ "$KEYCHAIN_PUB" == "$PUB" ]] || die "the '$SPARKLE_ACCOUNT' key in the login keychain is missing or does not match .sparkle-public-key
  (import the backup: $SPARKLE_BIN/generate_keys --account $SPARKLE_ACCOUNT -f ~/Desktop/termio-sparkle.key)"
echo "sign_update: checking keychain access (allow it if macOS asks)"
printf 'probe' >"$WORK/sign-probe"
"$SPARKLE_BIN/sign_update" --account "$SPARKLE_ACCOUNT" "$WORK/sign-probe" >/dev/null \
  || die "sign_update could not use the '$SPARKLE_ACCOUNT' key from the login keychain"
echo "keychain key matches .sparkle-public-key"

# ---- Build ----------------------------------------------------------------------

step "Archiving $APP_NAME $VERSION ($BUILD), arm64"
rm -rf "$ARCHIVE" "$EXPORT" "$STAGE" "$DIST"
mkdir -p "$DIST"
# project.yml sets DEVELOPMENT_TEAM = $(TEAM_ID): the team only lives on this command line.
masked xcodebuild archive -project "Termio.xcodeproj" -scheme Termio -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
  -derivedDataPath "$OUT/DerivedData" -allowProvisioningUpdates -skipPackagePluginValidation \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO TEAM_ID="$TEAM_ID" DEVELOPMENT_TEAM="$TEAM_ID" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" SPARKLE_PUBLIC_KEY="$PUB" \
  -quiet

step "Exporting (Developer ID)"
EXPORT_OPTIONS="$OUT/ExportOptions.plist"
cat >"$EXPORT_OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>developer-id</string>
<key>signingStyle</key><string>automatic</string>
<key>teamID</key><string>$TEAM_ID</string>
</dict></plist>
PLIST
export_status=0
masked xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT" \
  -exportOptionsPlist "$EXPORT_OPTIONS" -allowProvisioningUpdates -quiet || export_status=$?
rm -f "$EXPORT_OPTIONS"
[[ "$export_status" == 0 ]] || die "Developer ID export failed"

step "Verifying app"
[[ -d "$APP" ]] || die "export did not produce $APP"
masked codesign --verify --deep --strict --verbose=2 "$APP"
developer_id "$APP" "the app"
codesign -dvv "$APP" 2>&1 | grep -E '^(Authority|TeamIdentifier|Timestamp)=' | mask || true
plist() { /usr/libexec/PlistBuddy -c "Print $1" "$APP/Contents/Info.plist"; }
[[ "$(plist CFBundleIdentifier)" == "$BUNDLE_ID" ]] || die "bundle id is not $BUNDLE_ID"
[[ "$(plist CFBundleShortVersionString)" == "$VERSION" ]] || die "built version does not match $VERSION"
[[ "$(plist CFBundleVersion)" == "$BUILD" ]] || die "built build number does not match $BUILD"
[[ "$(plist SUFeedURL)" == "$FEED_URL" ]] || die "SUFeedURL is not $FEED_URL"
[[ "$(plist SUPublicEDKey)" == "$PUB" ]] || die "SUPublicEDKey does not match .sparkle-public-key"
ARCHS_BUILT="$(lipo -archs "$APP/Contents/MacOS/$APP_NAME")"
[[ "$ARCHS_BUILT" == "arm64" ]] || die "expected an arm64-only binary (got: $ARCHS_BUILT)"
echo "Developer ID, hardened runtime, $BUNDLE_ID $VERSION ($BUILD), $ARCHS_BUILT, feed + key: OK"
for helper in termio-askpass termio-pty; do
  [[ -x "$APP/Contents/Helpers/$helper" ]] || die "Contents/Helpers/$helper is missing"
  developer_id "$APP/Contents/Helpers/$helper" "Contents/Helpers/$helper"
done
echo "Contents/Helpers (termio-askpass, termio-pty): Developer ID + runtime OK"
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
[[ -d "$SPARKLE" ]] || die "Sparkle.framework is missing from the app"
for part in "$SPARKLE" "$SPARKLE/Autoupdate" "$SPARKLE/Updater.app" \
  "$SPARKLE/XPCServices/Downloader.xpc" "$SPARKLE/XPCServices/Installer.xpc"; do
  [[ -e "$part" ]] || die "Sparkle is missing ${part#"$SPARKLE"/}"
  developer_id "$part" "Sparkle ${part#"$APP"/}"
done
echo "Sparkle.framework, Autoupdate, Updater.app, Downloader.xpc, Installer.xpc: Developer ID + runtime OK"

step "Creating $(basename "$DMG")"
make_dmg
# DMG signing needs a local identity; an unsigned DMG still notarizes and staples.
IDENTITY="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:.*\)"/\1/p' | head -n 1)"
if [[ -n "$IDENTITY" ]]; then
  masked codesign --force --sign "$IDENTITY" --timestamp "$DMG"
  echo "DMG signed (Developer ID Application: <identity>)"
else
  echo "(no local Developer ID identity: DMG left unsigned; the app inside is signed)"
fi

step "Notarizing"
notarize "$DMG"
step "Stapling"
masked xcrun stapler staple "$DMG"
masked xcrun stapler validate "$DMG"
masked xcrun stapler staple "$APP"
masked xcrun stapler validate "$APP"
step "Gatekeeper"
gatekeeper "$APP"

step "Checking DMG contents"
MNT="$(mktemp -d "${TMPDIR:-/tmp}/$SLUG-dmg.XXXXXX")"
hdi attach "$DMG" -nobrowse -readonly -noautoopen -mountpoint "$MNT" >/dev/null
dmg_ok=1
[[ -d "$MNT/$APP_NAME.app" ]] || dmg_ok=0
[[ -L "$MNT/Applications" && "$(readlink "$MNT/Applications")" == /Applications ]] || dmg_ok=0
[[ "$dmg_ok" == 0 ]] || (gatekeeper "$MNT/$APP_NAME.app") || dmg_ok=0
hdi detach "$MNT" >/dev/null 2>&1 || hdi detach -force "$MNT" >/dev/null
rmdir "$MNT" 2>/dev/null || true
[[ "$dmg_ok" == 1 ]] || die "DMG does not contain a valid $APP_NAME.app and an Applications link"
echo "DMG has $APP_NAME.app and Applications -> /Applications"

step "Creating $(basename "$ZIP")"
ditto -c -k --keepParent "$APP" "$ZIP"
(cd "$DIST" && shasum -a 256 "$(basename "$DMG")" "$(basename "$ZIP")" >checksums.txt)
cat "$DIST/checksums.txt"

step "Sparkle appcast"
SIG="$("$SPARKLE_BIN/sign_update" --account "$SPARKLE_ACCOUNT" "$DMG")" || die "sign_update failed"
ED="$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' <<<"$SIG")"
LEN="$(sed -n 's/.*length="\([0-9]*\)".*/\1/p' <<<"$SIG")"
[[ -n "$ED" && "$LEN" == "$(stat -f %z "$DMG")" ]] || die "unexpected sign_update output"
fetch_appcast "$WORK/appcast.base.xml"
! grep -q "<sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>" "$WORK/appcast.base.xml" \
  || die "$VERSION is already in the live appcast"
appcast_item "$VERSION" "$BUILD" "$DMG_URL" "$LEN" "$ED" "$WORK/notes.html" >"$WORK/item.xml"
insert_item "$WORK/appcast.base.xml" "$WORK/item.xml" "$APPCAST" || die "could not insert the appcast item"
xmllint --noout "$APPCAST" || die "generated appcast is not well-formed XML ($APPCAST)"
cp "$WORK/notes.md" "$DIST/notes.md"
echo "appcast: $(grep -c '<item>' "$APPCAST") item(s), newest $VERSION ($BUILD)"

step "Summary"
echo "Version:  $VERSION ($BUILD)"
echo "DMG:      $DMG"
echo "Zip:      $ZIP"
echo "Appcast:  $APPCAST"
echo "Next:     make publish VERSION=$VERSION"
