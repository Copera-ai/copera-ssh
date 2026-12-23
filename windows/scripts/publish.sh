#!/usr/bin/env bash
# Publishes a release packed by pack.sh to the fixed "windows-feed" release (docs/windows-release.md).
#
# Usage: windows/scripts/publish.sh <upload-folder> [--publish] [--first-release] [--finish-upload]
#        windows/scripts/publish.sh --withdraw <version> [--publish]
#
# Without --publish it is a dry run: every check, then the plan. Nothing is written and nothing is signed.
#
# With --publish it signs the feed with the key of the macOS updates, in the login keychain. ONLY WITH THE OWNER'S YES.
# Apps believe nothing else than that signature, so --withdraw, which takes a version out of the feed, needs it too.
#
# The order keeps every client working at each step: packages under new names (never overwritten), checked through the
# public URL; then updates.win-x64.signed, the publish moment; then Setup.exe and the checksums; then old full packages go.
# Stopped before the signed feed, run it again with the same folder and --finish-upload: packages already there and identical are kept.
# The flag is needed because a version withdrawn by a rollback looks the same, and that one must never go live again.
#
# "latest" belongs to the macOS app: Sparkle reads releases/latest/download/appcast.xml. windows-feed is created with
# --prerelease --latest=false. Afterwards "latest" must be the same release, and that address must give the same bytes.
#
# Env: GH_REPO      default: "repo" in brand/brand.json
#      FEED_URL     default https://github.com/$GH_REPO/releases/download/windows-feed
#      APPCAST_URL  default https://github.com/$GH_REPO/releases/latest/download/appcast.xml
#      UPDATE_TEST_KEY_FILE  signs with a test key instead
#      FEED_RECORD  another place for the newest feed published from this Mac (lib.sh)
#                   With --publish these four are refused, so that a leftover of a rehearsal does no harm. Only
#                   test-publish.sh, which sets PUBLISH_TEST=1, may use them.
#      RETRY_DELAY  seconds between attempts (default 5)
# Needs gh (logged in), jq, curl and .NET, and Sparkle's sign_update to publish.
set -euo pipefail

OVERRIDDEN="${FEED_URL:+FEED_URL }${APPCAST_URL:+APPCAST_URL }${UPDATE_TEST_KEY_FILE:+UPDATE_TEST_KEY_FILE }${FEED_RECORD:+FEED_RECORD }"
# shellcheck source=windows/scripts/lib.sh
source "$(dirname "$0")/lib.sh"
APPCAST_URL="${APPCAST_URL:-https://github.com/$GH_REPO/releases/latest/download/appcast.xml}"
RETRY_DELAY="${RETRY_DELAY:-5}"

lower() { tr '[:upper:]' '[:lower:]'; }

# api_or_404 <out> <path>: the API answer. Returns 1 for a 404; any other failure stops the script.
api_or_404() {
  if gh api "$2" >"$1" 2>"$WORK/api.err"; then return 0; fi
  grep -q 'HTTP 404' "$WORK/api.err" && return 1
  die "gh api $2: $(cat "$WORK/api.err")"
}

# The tag GitHub calls "latest"; "none" when the repository has no such release.
latest_tag() { if api_or_404 "$WORK/latest.json" "repos/$GH_REPO/releases/latest"; then jq -r .tag_name "$WORK/latest.json"; else echo none; fi; }

# The macOS feed as Sparkle reads it: the SHA-256 of its bytes, or "none" when there is no macOS release yet.
appcast() {
  if fetch_url "$APPCAST_URL" "$WORK/appcast.xml"; then
    grep -q '<rss' "$WORK/appcast.xml" || die "$APPCAST_URL is not an appcast"
    sha256 "$WORK/appcast.xml"
  else
    echo none
  fi
}

# Nothing changed for the macOS app.
assert_mac_feed() {
  local now
  now="$(latest_tag)"
  [[ "$now" == "$LATEST" ]] || die "\"latest\" changed from $LATEST to $now. If no macOS release was published meanwhile, Mac updates are broken: gh release edit $LATEST --repo $GH_REPO --latest"
  now="$(appcast)"
  [[ "$now" == "$APPCAST" ]] || die "$APPCAST_URL changed. If no macOS release was published meanwhile, Mac updates are broken: check the assets of $LATEST"
  echo "latest is still $LATEST, and its appcast.xml is the same"
}

# fetch <name> <out>: a file of the public feed.
fetch() { fetch_url "$FEED_URL/$1" "$2"; }

# fetch_url <url> <out>: 1 when absent (404). Other failures stop the script after a few attempts.
fetch_url() {
  local code="" i
  for i in 1 2 3 4 5; do
    code="$(curl -sSL -o "$2" -w '%{http_code}' "$1")" || code=000
    case "$code" in 200) return 0 ;; 404) return 1 ;; esac
    [[ "$i" == 5 ]] || sleep "$RETRY_DELAY"
  done
  die "$1 answered $code"
}

# verify <name> <sha256>: the public bytes match. GitHub can repeat an answer from before the upload, such as a 404, for about
# a minute (seen 2026-12-22), so this waits up to three.
verify() {
  local i
  for ((i = 1; i <= 36; i++)); do
    if fetch "$1" "$WORK/verify" && [[ "$(sha256 "$WORK/verify")" == "$2" ]]; then
      echo "verified $1"
      return 0
    fi
    [[ "$i" == 36 ]] || sleep "$RETRY_DELAY"
  done
  return 1
}

# replace <file>: upload over the old asset. gh deletes the old one first, so a failure must be retried here.
replace() {
  local i
  for i in 1 2 3 4 5; do
    gh release upload "$TAG" "$1" --repo "$GH_REPO" --clobber && return 0
    sleep "$RETRY_DELAY"
  done
  die "could not upload $(basename "$1"); it may be missing from the release now. $RETRY_HINT"
}

has_asset() { jq -e --arg n "$1" 'any(.assets[]; .name == $n)' "$WORK/release.json" >/dev/null; }

# read_release: sets LATEST, APPCAST and EXISTS, and leaves the state of the release in release.json.
read_release() {
  local name
  EXISTS=0
  LATEST="$(latest_tag)"
  APPCAST="$(appcast)"
  [[ "$LATEST" == none || "$APPCAST" != none ]] || die "$APPCAST_URL is missing already: Mac updates are broken. Fix the macOS release $LATEST first"
  echo "latest release: $LATEST (macOS appcast: $APPCAST)"
  if api_or_404 "$WORK/release.json" "repos/$GH_REPO/releases/tags/$TAG"; then
    EXISTS=1
    [[ "$(jq -r .prerelease "$WORK/release.json")" == true ]] || die "$TAG is not marked as a prerelease: gh release edit $TAG --repo $GH_REPO --prerelease --latest=false"
    [[ "$(jq -r .immutable "$WORK/release.json")" != true ]] || die "$TAG is immutable: turn immutable releases off and create it again"
    name="$(jq -r '[.assets[] | select(.state != "uploaded") | .name] | join(" ")' "$WORK/release.json")"
    [[ -z "$name" ]] || die "unfinished upload of $name: delete it with gh release delete-asset $TAG <name> --repo $GH_REPO, then run this again"
  else
    echo '{"assets":[]}' >"$WORK/release.json"
  fi
}

# fetch_live: the live feed, only when it is signed by us and not older than the last one published here. Leaves live.json (the feed) and live.payload. Returns 1 for a 404.
fetch_live() {
  fetch "$SIGNED" "$WORK/live.signed" || return 1
  feed_tool read "$WORK/live.signed" "$TRUSTED_KEY" "$CHANNEL" >"$WORK/live.payload" \
    || die "the live feed is not signed by us. Somebody may have changed it: do not publish before you know who"
  assert_not_older "$(jq .release "$WORK/live.payload")" "the live feed"
  jq -c .feed "$WORK/live.payload" >"$WORK/live.json"
  echo "live feed: number $(jq .release "$WORK/live.payload"), versions $(jq -r '[.Assets[] | select(.Type == "Full") | .Version] | join(" ")' "$WORK/live.json")"
}

# publish_feed <feed.json> <contents.json> <number of the feed before it>: signs, uploads and checks it.
publish_feed() {
  local release
  release="$(next_release "$3")"
  make_payload "$1" "$2" "$release" "$WORK/payload.json"
  sign_feed "$WORK/payload.json" "$WORK/$SIGNED"
  replace "$WORK/$SIGNED"
  # Before the check: somebody could put the old feed back during it, or it could be stopped.
  remember_feed "$WORK/$SIGNED"
  verify "$SIGNED" "$(sha256 "$WORK/$SIGNED")" || die "the public $SIGNED is not the new one ($WORK/$SIGNED)"
  echo "feed number $release"
}

# withdraw <version> <publish 0|1>
withdraw() {
  local bad="$1"
  step "Checking the live feed"
  read_release
  fetch_live || die "no live feed at $FEED_URL/$SIGNED"
  jq -e --arg v "$bad" 'any(.Assets[]; .Version == $v)' "$WORK/live.json" >/dev/null || die "the live feed has no version $bad"
  jq -c --arg v "$bad" '.Assets |= map(select(.Version != $v))' "$WORK/live.json" >"$WORK/feed.json"
  jq --arg v "$bad" '.contents | del(.[$v])' "$WORK/live.payload" >"$WORK/contents.json"
  [[ -n "$(newest "$WORK/feed.json")" ]] || die "$bad is the only version: a feed needs one. Publish a fixed, higher version instead"

  step "Plan"
  echo "- sign a feed without $bad; its newest version is $(newest "$WORK/feed.json")"
  echo "- replace $SIGNED: apps that have not installed $bad drop it"
  echo "- its packages stay, and its number is never used again"
  if [[ "$2" == 0 ]]; then
    printf '\nDry run: nothing was signed or written. Add --publish to do it, with the owner'"'"'s yes.\n'
    return 0
  fi
  RETRY_HINT="Upload it by hand: gh release upload $TAG $WORK/$SIGNED --repo $GH_REPO --clobber"
  step "Withdrawing $bad"
  publish_feed "$WORK/feed.json" "$WORK/contents.json" "$(jq .release "$WORK/live.payload")"
  assert_mac_feed
  printf '\n%s was withdrawn. Now put back the older %s and %s (docs/windows-release.md).\n' "$bad" "$SETUP" "$SUMS"
}

main() {
  local dir="" publish=0 first=0 finish=0 bad="" cmd
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --publish) publish=1 ;;
      --first-release) first=1 ;;
      --finish-upload) finish=1 ;;
      --withdraw) bad="${2:?--withdraw needs a version}"; shift ;;
      -*) die "unknown option $1" ;;
      *) [[ -z "$dir" ]] || die "one folder only"; dir="$1" ;;
    esac
    shift
  done
  if [[ -n "$bad" ]]; then
    [[ -z "$dir" && "$first$finish" == 00 ]] || die "--withdraw goes alone, or with --publish"
  else
    [[ -d "$dir" ]] || die "usage: publish.sh <upload-folder> [--publish] [--first-release] [--finish-upload], or publish.sh --withdraw <version> [--publish]"
  fi
  [[ "$publish" == 0 || -z "$OVERRIDDEN" || "${PUBLISH_TEST:-}" == 1 ]] || die "--publish does not take another address: unset ${OVERRIDDEN% }"
  for cmd in gh curl; do command -v "$cmd" >/dev/null || die "'$cmd' is required"; done
  WORK="$(mktemp -d)"
  choose_key
  RETRY_HINT="Run this again with the same folder and --finish-upload"
  if [[ -n "$bad" ]]; then withdraw "$bad" "$publish"; return; fi

  step "Checking the packed files"
  local file name sum version
  for file in "$JSON" "$CONTENTS" "$SETUP" "$SUMS"; do [[ -s "$dir/$file" ]] || die "$dir has no $file"; done
  while read -r sum name; do
    [[ -f "$dir/$name" && "$(sha256 "$dir/$name")" == "$sum" ]] || die "$name does not match $SUMS"
  done <"$dir/$SUMS"
  for file in "$dir"/*; do
    name="$(basename "$file")"
    [[ "$name" == "$SUMS" || "$name" == "$JSON" || "$name" == "$CONTENTS" ]] || awk -v n="$name" '$2 == n { found = 1 } END { exit !found }' "$dir/$SUMS" || die "$name is not listed in $SUMS"
  done
  version="$(newest "$dir/$JSON")"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "$JSON lists no version"
  local packages=() size
  while IFS=$'\t' read -r name sum size; do
    [[ "$name" == "$PACK_ID-$version-$CHANNEL-full.nupkg" || "$name" == "$PACK_ID-$version-$CHANNEL-delta.nupkg" ]] || die "unexpected package name $name"
    [[ -f "$dir/$name" ]] || die "$JSON lists $name, which is not in $dir"
    [[ "$(sha256 "$dir/$name")" == "$(lower <<<"$sum")" && "$(wc -c <"$dir/$name" | tr -d ' ')" == "$size" ]] || die "$name does not match $JSON"
    packages+=("$name")
  done < <(jq -r --arg v "$version" '.Assets[] | select(.Version == $v) | [.FileName, .SHA256, .Size] | @tsv' "$dir/$JSON")
  [[ ${#packages[@]} -gt 0 ]] || die "$JSON lists no package of $version"
  name="$PACK_ID-$version-$CHANNEL-full.nupkg"
  assert_app_key "$dir/$name"
  [[ "$(jq -r --arg v "$version" '.contents[$v]' "$dir/$CONTENTS")" == "$(feed_tool contents "$dir/$name")" ]] || die "$name does not match $CONTENTS"
  echo "version $version: ${packages[*]}"

  step "Checking the live feed"
  local is_live=0 previous="" live="$WORK/live.json" before
  before="$(jq .after "$dir/$CONTENTS")"
  read_release
  if fetch_live; then
    before="$(jq .release "$WORK/live.payload")"
    # An interrupted run can leave this version live with the last steps missing: finish them.
    if [[ "$(cat "$live")" != "$(jq -c . "$dir/$JSON")" ]]; then
      previous="$(newest "$live")"
      [[ "$first" == 0 ]] || die "there is a live feed: not the first release"
      version_gt "$version" "$previous" \
        || die "$version is not greater than the live version $previous"
      jq -en --slurpfile l "$live" --slurpfile n "$dir/$JSON" --arg v "$version" \
        '($n[0].Assets | map(select(.Version != $v)) | sort_by(.FileName)) == ($l[0].Assets | sort_by(.FileName))' >/dev/null \
        || die "the live feed changed since this was packed: pack again"
      jq -en --slurpfile l "$WORK/live.payload" --slurpfile n "$dir/$CONTENTS" --arg v "$version" \
        '($n[0].contents | del(.[$v])) == $l[0].contents' >/dev/null || die "the live feed changed since this was packed: pack again"
      jq -e --arg v "$version" 'any(.Assets[]; .Version == $v and .Type == "Delta")' "$dir/$JSON" >/dev/null || die "no delta package"
    else
      previous="$(jq --arg v "$version" '.Assets |= map(select(.Version != $v))' "$live" >"$WORK/older.json"; newest "$WORK/older.json")"
      is_live=1
      echo "$version is already live: finishing the remaining steps"
    fi
  else
    # Also the state after a failed JSON upload, when the old file is already gone.
    if [[ "$first" == 0 ]]; then
      { [[ "$EXISTS" == 1 ]] && has_asset "${packages[0]}"; } || die "no live feed at $FEED_URL/$SIGNED. The very first release needs --first-release"
      echo "the feed file is missing but $version was being published: continuing"
    fi
    previous="$(jq --arg v "$version" '.Assets |= map(select(.Version != $v))' "$dir/$JSON" >"$WORK/older.json"; newest "$WORK/older.json")"
    if [[ "$first" == 1 ]]; then
      [[ -z "$previous" ]] || die "$JSON has older versions: not the first release"
      jq -e --arg v "$PACK_ID-$version-" 'all(.assets[].name | select(endswith(".nupkg")); startswith($v))' \
        "$WORK/release.json" >/dev/null || die "$TAG has packages of other versions: not the first release"
    fi
  fi
  # Without a live feed, the one this was packed on must be the last one.
  assert_not_older "$before" "the feed that $version was packed on"
  echo "live version: ${previous:-none}"

  local upload=() old=()
  for name in "${packages[@]}"; do
    if has_asset "$name"; then
      sum="$(sha256 "$dir/$name")"
      fetch "$name" "$WORK/existing" && [[ "$(sha256 "$WORK/existing")" == "$sum" ]] \
        || die "$name is already published with other contents. Never replace a package: use a new version number"
      echo "already there and identical: $name"
    else
      upload+=("$name")
    fi
  done
  if [[ "$is_live" == 0 && "$finish" == 0 && ${#upload[@]} -lt ${#packages[@]} ]]; then
    die "$version was uploaded before and is not in the feed. If it was withdrawn, never publish it again: use a new version number. If its upload was interrupted, add --finish-upload"
  fi
  # Only clients one version behind can use a delta built from the previous full package, so two are enough.
  while read -r name; do
    [[ "$name" == "$PACK_ID-$version-"* || ( -n "$previous" && "$name" == "$PACK_ID-$previous-"* ) ]] || old+=("$name")
  done < <(jq -r --arg re "^$PACK_ID-[0-9]+\\.[0-9]+\\.[0-9]+-$CHANNEL-full\\.nupkg\$" '.assets[].name | select(test($re))' "$WORK/release.json")

  step "Plan"
  [[ "$EXISTS" == 1 ]] || echo "- create the release $TAG (prerelease, never latest)"
  for name in ${upload[@]+"${upload[@]}"}; do echo "- upload $name ($(wc -c <"$dir/$name" | tr -d ' ') bytes) and verify it"; done
  [[ "$is_live" == 1 ]] || echo "- sign the feed and replace $SIGNED: $version goes live"
  echo "- replace $SETUP and $SUMS"
  for name in ${old[@]+"${old[@]}"}; do echo "- delete $name"; done
  echo "- check that latest is still $LATEST and that its appcast.xml did not change"
  if [[ "$publish" == 0 ]]; then
    printf '\nDry run: nothing was signed or written. Add --publish to do it, with the owner'"'"'s yes.\n'
    return 0
  fi

  if [[ "$EXISTS" == 0 ]]; then
    step "Creating $TAG"
    gh release create "$TAG" --repo "$GH_REPO" --prerelease --latest=false --title "$APP_NAME for Windows" \
      --notes "Files the Windows app updates itself from. To install $APP_NAME for Windows, download $SETUP."
    assert_mac_feed
  fi

  step "Packages"
  for name in ${upload[@]+"${upload[@]}"}; do gh release upload "$TAG" "$dir/$name" --repo "$GH_REPO"; done
  for name in "${packages[@]}"; do
    verify "$name" "$(sha256 "$dir/$name")" || die "$name is not what was uploaded. Nothing is live yet"
  done

  step "Publishing $version"
  if [[ "$is_live" == 1 ]]; then
    remember_feed "$WORK/live.signed"
    echo "already live"
  else
    jq .contents "$dir/$CONTENTS" >"$WORK/contents.json"
    publish_feed "$dir/$JSON" "$WORK/contents.json" "$before"
  fi

  step "Installer"
  for name in "$SETUP" "$SUMS"; do
    replace "$dir/$name"
    verify "$name" "$(sha256 "$dir/$name")" || die "the public $name is not the new one"
  done

  step "Cleaning up"
  for name in ${old[@]+"${old[@]}"}; do gh release delete-asset "$TAG" "$name" --repo "$GH_REPO" --yes; done
  assert_mac_feed
  printf '\n%s %s for Windows is live: %s/%s\n' "$APP_NAME" "$version" "$FEED_URL" "$SETUP"
}

main "$@"
