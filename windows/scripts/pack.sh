#!/usr/bin/env bash
# Signs and packs a release built by build.ps1, on a Mac (docs/windows-release.md). Uploads nothing.
#
# Usage: windows/scripts/pack.sh <build-folder> [--first-release] [--out <folder>]
#
# Leaves in <out> (default build/windows-<version>) exactly what publish.sh uploads:
#   <bundle id>-<version>-win-x64-full.nupkg
#   <bundle id>-<version>-win-x64-delta.nupkg   (not on the first release)
#   releases.win-x64.json                       (this version plus every entry of the live feed; publish.sh signs it)
#   contents.win-x64.json                       (for publish.sh: digests of what is in the full packages)
#   <Name>-Windows-Setup.exe
#   <Name>-Windows-checksums.txt
# The name, the bundle id and the repository come from brand/brand.json.
#
# The signing account comes from the gitignored .azure-signing (KEY=value lines):
#   AZURE_SIGN_ENDPOINT   host only, such as <region>.codesigning.azure.net
#   AZURE_SIGN_PROFILE    <account>/<certificate profile>
#   AZURE_SIGN_PUBLISHER  the validated name in the certificate
# Needs: az (logged in), jsign, osslsigncode, jq, .NET, and vpk in the version of windows/Directory.Packages.props.
# Env: FEED_URL            the live feed (tests)
#      UPDATE_TEST_KEY_FILE  a rehearsal: the feed and the app use this test key, and the signed feed is made here, because
#                          publish.sh refuses such a package. Only with a FEED_URL on this machine.
#      FEED_RECORD         another place for the newest feed published from this Mac (lib.sh)
#      AZURE_SIGNING_FILE  another place for .azure-signing
set -euo pipefail

# shellcheck source=windows/scripts/lib.sh
source "$(dirname "$0")/lib.sh"
HERE="$ROOT/windows/scripts"
ICON="$ROOT/windows/Branding/AppIcon.ico"
SIGNING="${AZURE_SIGNING_FILE:-$ROOT/.azure-signing}"
export DOTNET_ROOT="${DOTNET_ROOT:-$HOME/.dotnet}" DOTNET_ROLL_FORWARD=Major

setting() { sed -n "s/^$1=//p" "$SIGNING"; }

# signature <file>: what osslsigncode says. It exits 1 even for good signatures: Microsoft's root is not on a Mac.
signature() { osslsigncode verify -in "$1" 2>&1 || true; }

# signed_by_us <file>: our certificate, and contents that match the signature.
signed_by_us() {
  local text
  text="$(signature "$1")"
  grep -q "Subject: CN=$AZURE_SIGN_PUBLISHER," <<<"$text" || return 1
  awk -F' : ' '/^Current message digest/ {a=$2} /^Calculated message digest/ {b=$2} END {exit !(a != "" && a == b)}' <<<"$text"
}

main() {
  local build="" out="" first=0 cmd file name version wanted code newest="" base count=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --first-release) first=1 ;;
      --out) out="${2:?--out needs a folder}"; shift ;;
      -*) die "unknown option $1" ;;
      *) [[ -z "$build" ]] || die "one folder only"; build="$1" ;;
    esac
    shift
  done
  [[ -n "$build" && -f "$build/version.txt" && -d "$build/app" ]] || die "usage: pack.sh <folder made by build.ps1> [--first-release] [--out <folder>]"
  for cmd in az jsign osslsigncode curl unzip vpk; do command -v "$cmd" >/dev/null || die "'$cmd' is required"; done
  version="$(tr -d '\r\n' <"$build/version.txt")"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "bad version in $build/version.txt"
  [[ -f "$build/app/$MAIN_EXE" ]] || die "$build/app has no $MAIN_EXE"
  [[ -f "$ICON" ]] || die "missing ${ICON#"$ROOT/"}"
  out="${out:-$ROOT/build/windows-$version}"
  [[ ! -e "$out" ]] || die "$out already exists"
  wanted="$(sed -n 's/.*Include="Velopack" Version="\([^"]*\)".*/\1/p' "$ROOT/windows/Directory.Packages.props")"
  [[ "$(vpk --skip-updates -h)" == *"Velopack CLI $wanted,"* ]] || die "vpk $wanted is required: dotnet tool update -g vpk --version $wanted"

  [[ -z "${UPDATE_TEST_KEY_FILE:-}" || "$FEED_URL" == http://127.0.0.1:* ]] || die "UPDATE_TEST_KEY_FILE is only for a rehearsal with FEED_URL=http://127.0.0.1:<port>"
  choose_key
  assert_app_key "$build/app/CoperaSSH.Updates.dll"

  [[ -f "$SIGNING" ]] || die "missing .azure-signing (see the top of this script)"
  AZURE_SIGN_ENDPOINT="$(setting AZURE_SIGN_ENDPOINT)"
  AZURE_SIGN_PROFILE="$(setting AZURE_SIGN_PROFILE)"
  AZURE_SIGN_PUBLISHER="$(setting AZURE_SIGN_PUBLISHER)"
  [[ -n "$AZURE_SIGN_ENDPOINT" && -n "$AZURE_SIGN_PROFILE" && -n "$AZURE_SIGN_PUBLISHER" ]] || die ".azure-signing is incomplete"
  AZURE_SIGN_TOKEN="$(az account get-access-token --resource https://codesigning.azure.net --query accessToken -o tsv 2>/dev/null)" \
    || die "no Azure login: az login"
  export AZURE_SIGN_ENDPOINT AZURE_SIGN_PROFILE AZURE_SIGN_TOKEN

  local work live_release=0
  work="$(mktemp -d)"
  mkdir "$work/pack" "$work/upload" "$work/check"

  step "Reading the live feed"
  code="$(curl -sSL -o "$work/live.signed" -w '%{http_code}' "$FEED_URL/$SIGNED")" || die "cannot reach $FEED_URL"
  if [[ "$code" == 200 ]]; then
    [[ "$first" == 0 ]] || die "there is a live feed: not the first release"
    # Its entries are signed again with the next release, so they must be ours.
    feed_tool read "$work/live.signed" "$TRUSTED_KEY" "$CHANNEL" >"$work/live.payload" || die "the live feed is not signed by us. Somebody may have changed it: do not publish before you know who"
    jq -c .feed "$work/live.payload" >"$work/live.json"
    live_release="$(jq .release "$work/live.payload")"
    newest="$(newest "$work/live.json")"
    assert_not_older "$live_release" "the live feed"
    [[ -n "$newest" ]] || die "the live feed lists no full package"
    version_gt "$version" "$newest" || die "$version is not greater than the live version $newest"
    # vpk makes the delta from the newest full package in its output folder.
    base="$(jq -r --arg v "$newest" 'first(.Assets[] | select(.Type == "Full" and .Version == $v)) | .FileName' "$work/live.json")"
    [[ "$base" == "$PACK_ID-$newest-$CHANNEL-full.nupkg" ]] || die "unexpected package name $base"
    curl -fsSL -o "$work/pack/$base" "$FEED_URL/$base" || die "cannot download $base"
    jq -e --arg f "$base" --arg s "$(sha256 "$work/pack/$base")" 'any(.Assets[]; .FileName == $f and (.SHA256 | ascii_downcase) == $s)' \
      "$work/live.json" >/dev/null || die "$base does not match the live feed"
    echo "live version: $newest"
  elif [[ "$code" == 404 ]]; then
    [[ "$first" == 1 ]] || die "no feed at $FEED_URL/$SIGNED. Only the very first release may start one (--first-release)"
    assert_not_older 0 "a first feed"
    echo '{"Assets":[]}' >"$work/live.json"
    echo '{"contents":{}}' >"$work/live.payload"
  else
    die "$FEED_URL/$SIGNED answered $code"
  fi

  step "Signing and packing $version"
  # vpk takes quotes in the template literally, so a path with spaces cannot be written there: find sign.sh through PATH.
  PATH="$HERE:$PATH" vpk '[win]' --skip-updates pack --packId "$PACK_ID" --packVersion "$version" --packDir "$build/app" --mainExe "$MAIN_EXE" \
    --packTitle "$APP_NAME" --packAuthors "$AZURE_SIGN_PUBLISHER" --icon "$ICON" \
    --channel "$CHANNEL" --runtime "$CHANNEL" --shortcuts StartMenuRoot --noPortable --outputDir "$work/pack" \
    --signTemplate 'sign.sh {{file}}' >"$work/vpk.log" 2>&1 || { tail -20 "$work/vpk.log" >&2; die "vpk failed ($work/vpk.log)"; }
  unset AZURE_SIGN_TOKEN

  step "Checking the signatures"
  unzip -q "$work/pack/$PACK_ID-$version-$CHANNEL-full.nupkg" -d "$work/check"
  while IFS= read -r -d '' file; do
    count=$((count + 1))
    [[ "$(signature "$file")" == *"Signature Index: 0"* ]] || die "not signed: ${file#"$work/check/"}"
  done < <(find "$work/check" -type f \( -iname '*.exe' -o -iname '*.dll' \) -print0)
  [[ "$count" -gt 0 ]] || die "the package has no program files"
  while IFS= read -r -d '' file; do
    signed_by_us "$file" || die "not signed by the publisher in .azure-signing: $(basename "$file")"
  done < <(find "$work/check" -type f \( -name 'CoperaSSH*.exe' -o -name 'CoperaSSH*.dll' -o -name 'Squirrel.exe' \) -print0)
  signed_by_us "$work/pack/$PACK_ID-$CHANNEL-Setup.exe" || die "Setup.exe is not signed by the publisher in .azure-signing"
  assert_app_key "$work/pack/$PACK_ID-$version-$CHANNEL-full.nupkg"
  echo "$count program files and $SETUP; updates trust $([[ -z "${UPDATE_TEST_KEY_FILE:-}" ]] && echo "the release key" || echo "a TEST key: rehearsal only")"

  step "Collecting the files to publish"
  # vpk lists only what is in its folder. A client that skipped a release needs every delta since its version.
  jq -c --arg v "$version" --slurpfile live "$work/live.json" '{Assets: ([.Assets[] | select(.Version == $v)] + $live[0].Assets)}' \
    "$work/pack/$JSON" >"$work/upload/$JSON"
  [[ "$(jq --arg v "$version" '[.Assets[] | select(.Version == $v and .Type == "Full")] | length' "$work/upload/$JSON")" == 1 ]] || die "vpk made no full package"
  [[ -z "$newest" || "$(jq --arg v "$version" '[.Assets[] | select(.Version == $v and .Type == "Delta")] | length' "$work/upload/$JSON")" == 1 ]] \
    || die "vpk made no delta package"
  while IFS= read -r name; do cp "$work/pack/$name" "$work/upload/"; done \
    < <(jq -r --arg v "$version" '.Assets[] | select(.Version == $v) | .FileName' "$work/upload/$JSON")
  cp "$work/pack/$PACK_ID-$CHANNEL-Setup.exe" "$work/upload/$SETUP"
  jq --arg v "$version" --arg d "$(feed_tool contents "$work/pack/$PACK_ID-$version-$CHANNEL-full.nupkg")" --argjson after "$live_release" \
    '{after: $after, contents: (.contents + {($v): $d})}' "$work/live.payload" >"$work/upload/$CONTENTS"
  # Of the files people can download, so not of the JSON.
  (cd "$work/upload" && for name in *; do [[ "$name" == *.json ]] || echo "$(sha256 "$name")  $name"; done) >"$work/sums"
  mv "$work/sums" "$work/upload/$SUMS"
  if [[ -n "${UPDATE_TEST_KEY_FILE:-}" ]]; then
    jq .contents "$work/upload/$CONTENTS" >"$work/contents.json"
    make_payload "$work/upload/$JSON" "$work/contents.json" "$(next_release "$live_release")" "$work/payload.json"
    sign_feed "$work/payload.json" "$work/upload/$SIGNED"
  fi
  mkdir -p "$(dirname "$out")"
  mv "$work/upload" "$out"
  ls -l "$out"
  if [[ -n "${UPDATE_TEST_KEY_FILE:-}" ]]; then printf '\nRehearsal, never to be published: %s\n' "$out"; else printf '\nReady to publish: %s\n' "$out"; fi
}

main "$@"
