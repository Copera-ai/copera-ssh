#!/usr/bin/env bash
# Tests publish.sh without GitHub: a stand-in `gh` keeps the release in a folder, and a local web server is the public URL.
# The feeds are signed with a key made here. Usage: windows/scripts/test-publish.sh    (needs bash, jq, curl, python3 and .NET)
set -euo pipefail

# shellcheck source=windows/scripts/lib.sh
source "$(dirname "$0")/lib.sh"
T="$(mktemp -d)"
SERVER=""
trap '[[ -z "$SERVER" ]] || { kill "$SERVER"; wait "$SERVER" 2>/dev/null || true; }' EXIT
mkdir -p "$T/bin" "$T/www/feed" "$T/www/mac" "$T/state"
export TRASH="$T/trash" MAC="$T/www/mac" STORE="$T/www/feed" STATE="$T/state" GH_REPO=test/test RETRY_DELAY=0 PUBLISH_TEST=1
export PATH="$T/bin:$PATH"

# discard <path>: out of the way, without deleting.
cat >"$T/bin/discard" <<'DISCARD'
#!/usr/bin/env bash
set -euo pipefail
[[ -e "$1" ]] || exit 0
mkdir -p "$TRASH"
mv "$1" "$(mktemp -d "$TRASH/XXXXXX")/"
DISCARD
chmod +x "$T/bin/discard"

cat >"$T/bin/gh" <<'GH'
#!/usr/bin/env bash
# state: "latest" = tag; "created" exists once windows-feed does; "log" = every write; "fail" = name whose uploads fail;
# "undo" = a feed that somebody puts back right after each upload of the feed.
set -euo pipefail
case "$1 $2" in
  "api repos/test/test/releases/latest") echo "{\"tag_name\":\"$(cat "$STATE/latest")\"}" ;;
  "api repos/test/test/releases/tags/windows-feed")
    [[ -f "$STATE/created" ]] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    ls "$STORE" | jq -R '{name: ., state: "uploaded"}' | jq -s '{prerelease: true, immutable: false, assets: .}' ;;
  "release create")
    [[ " $* " == *" --prerelease "* && " $* " == *" --latest=false "* ]] || echo windows-feed >"$STATE/latest"
    [[ ! -f "$STATE/steal" ]] || echo windows-feed >"$STATE/latest"
    [[ ! -f "$STATE/no-appcast" ]] || discard "$MAC/appcast.xml"
    touch "$STATE/created"; echo create >>"$STATE/log" ;;
  "release upload")
    name="$(basename "$4")"
    if [[ -f "$STORE/$name" ]]; then
      [[ " $* " == *" --clobber "* ]] || { echo "asset exists: $name" >&2; exit 1; }
      discard "$STORE/$name"
    fi
    [[ "$(cat "$STATE/fail" 2>/dev/null)" != "$name" ]] || { echo "upload failed" >&2; exit 1; }
    cp "$4" "$STORE/$name"
    [[ "$(cat "$STATE/corrupt" 2>/dev/null)" != "$name" ]] || echo x >>"$STORE/$name"
    [[ ! -f "$STATE/undo" || "$name" != updates.win-x64.signed ]] || cp "$STATE/undo" "$STORE/$name"
    echo "upload $name" >>"$STATE/log" ;;
  "release delete-asset") discard "$STORE/$4"; echo "delete $4" >>"$STATE/log" ;;
  *) echo "unexpected gh $*" >&2; exit 2 ;;
esac
GH
chmod +x "$T/bin/gh"

# The key, and the library of the app built to trust it and built as for a release.
build_feed_tool
export UPDATE_TEST_KEY_FILE="$T/test.key"
KEY="$(feed_tool test-key "$UPDATE_TEST_KEY_FILE")"
library() {
  (cd "$ROOT/windows" && dotnet build src/CoperaSSH.Updates -c Release --nologo --artifacts-path "$T/$1" "${@:2}") >"$T/build.log" 2>&1 || { tail -20 "$T/build.log"; exit 1; }
}
library test "-p:UpdateTestKey=$KEY"
library release
APP_LIBRARY="test"

python3 -u -m http.server 0 --bind 127.0.0.1 --directory "$T/www" >"$T/server.log" 2>&1 &
SERVER=$!
for _ in $(seq 50); do grep -q 'port ' "$T/server.log" && break; sleep 0.1; done
BASE="http://127.0.0.1:$(sed -n 's/.* port \([0-9]*\) .*/\1/p' "$T/server.log")"
export FEED_URL="$BASE/feed" APPCAST_URL="$BASE/mac/appcast.xml" FEED_RECORD="$T/record/updates.win-x64.signed"

reset() {
  discard "$STORE"; discard "$STATE"; discard "$T/record"; mkdir -p "$STORE" "$STATE"
  echo v9.9.9 >"$STATE/latest"; echo '<rss>9.9.9</rss>' >"$MAC/appcast.xml"; : >"$STATE/log"
}

# pack <version> [<previous folder>]: a fake result of pack.sh in $T/<version>.
pack() {
  local dir="$T/$1" kinds="full" older='[]' contents='{}' after=0 kind file entries='[]'
  discard "$dir"; mkdir -p "$dir"
  [[ ! -f "$FEED_RECORD" ]] || after="$(number "$FEED_RECORD")"
  if [[ -n "${2:-}" ]]; then
    kinds="full delta"; older="$(jq .Assets "$T/$2/releases.win-x64.json")"; contents="$(jq .contents "$T/$2/contents.win-x64.json")"
  fi
  for kind in $kinds; do
    file="$PACK_ID-$1-win-x64-$kind.nupkg"
    python3 - "$dir/$file" "$1 $kind ${CONTENT:-}" "$T/$APP_LIBRARY/bin/CoperaSSH.Updates/release/CoperaSSH.Updates.dll" <<'ZIP'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr(zipfile.ZipInfo("lib/app/version.txt"), sys.argv[2])
    z.writestr(zipfile.ZipInfo("lib/app/CoperaSSH.Updates.dll"), open(sys.argv[3], "rb").read())
ZIP
    entries="$(jq --arg v "$1" --arg f "$file" --arg k "$kind" --arg s "$(sha256 "$dir/$file" | tr a-f A-F)" --argjson z "$(($(wc -c <"$dir/$file")))" \
      '. + [{Version: $v, Type: (if $k == "full" then "Full" else "Delta" end), FileName: $f, SHA256: $s, Size: $z}]' <<<"$entries")"
  done
  jq -n --argjson a "$entries" --argjson b "$older" '{Assets: ($a + $b)}' >"$dir/releases.win-x64.json"
  jq -n --argjson after "$after" --argjson c "$contents" --arg v "$1" --arg d "$(feed_tool contents "$dir/$PACK_ID-$1-win-x64-full.nupkg")" \
    '{after: $after, contents: ($c + {($v): $d})}' >"$dir/contents.win-x64.json"
  echo "setup $1" >"$dir/$SETUP"
  (cd "$dir" && for file in *; do [[ "$file" == *.json ]] || echo "$(sha256 "$file")  $file"; done >"$T/sums" && mv "$T/sums" "$SUMS")
}
number() { feed_tool read "$1" "$KEY" win-x64 | jq .release; }
# live <jq filter>: something of the public feed, which must have a good signature.
live() { feed_tool read "$STORE/updates.win-x64.signed" "$KEY" win-x64 | jq -r "$1"; }
versions() { live '[.feed.Assets[] | select(.Type == "Full") | .Version] | join(" ")'; }
is() { [[ "$1" == "$2" ]] || { echo "FAILED: \"$1\", expected \"$2\""; exit 1; }; }
run() { "$ROOT/windows/scripts/publish.sh" "$@" >"$T/out" 2>&1; }
ok() { run "$@" || { cat "$T/out"; echo "FAILED: publish.sh $*"; exit 1; }; }
fails() { local text="$1"; shift; if run "$@" || ! grep -q -- "$text" "$T/out"; then cat "$T/out"; echo "FAILED: expected \"$text\""; exit 1; fi; }
# log_is <writes so far, short names>
log_is() {
  local log
  log="$(sed -e "s/$PACK_ID-//" -e 's/-win-x64-\([a-z]*\)\.nupkg/-\1/' \
    -e 's/updates.win-x64.signed/feed/' -e "s/$SETUP/setup/" -e "s/$SUMS/sums/" "$STATE/log" | paste -sd, -)"
  [[ "$log" == "$1" ]] || { cat "$T/out"; echo "FAILED: wrote \"$log\", expected \"$1\""; exit 1; }
}
passed() { echo "ok - $*"; }

pack 1.0.0; pack 1.0.1 1.0.0; pack 1.0.2 1.0.1

reset
fails "needs --first-release" "$T/1.0.0" --publish
ok "$T/1.0.0" --first-release
grep -q "Dry run" "$T/out"; log_is ""
passed "a dry run writes nothing, and a missing feed needs --first-release"

ok "$T/1.0.0" --first-release --publish
log_is "create,upload 1.0.0-full,upload feed,upload setup,upload sums"
is "$(live '.format, .kind, .app, .channel' | paste -sd' ' -)" "1 windows-updates $PACK_ID win-x64"
is "$(live '.contents["1.0.0"]')" "$(feed_tool contents "$STORE/$PACK_ID-1.0.0-win-x64-full.nupkg")"
FIRST="$(live .release)"
passed "first release, in the safe order"

: >"$STATE/log"; ok "$T/1.0.1" --publish
log_is "upload 1.0.1-full,upload 1.0.1-delta,upload feed,upload setup,upload sums"
: >"$STATE/log"; ok "$T/1.0.2" --publish
log_is "upload 1.0.2-full,upload 1.0.2-delta,upload feed,upload setup,upload sums,delete 1.0.0-full"
[[ -f "$STORE/$PACK_ID-1.0.1-win-x64-delta.nupkg" && -f "$STORE/$PACK_ID-1.0.1-win-x64-full.nupkg" ]]
is "$(versions)" "1.0.2 1.0.1 1.0.0"
[[ "$(live .release)" -gt "$FIRST" ]] || { echo "FAILED: the feed number did not grow"; exit 1; }
passed "the current and previous full packages stay, and every delta; the feed number grows"

: >"$STATE/log"
fails "not greater" "$T/1.0.1" --publish
fails "not the first release" "$T/1.0.0" --first-release --publish
pack 1.0.3 1.0.0
fails "changed since this was packed" "$T/1.0.3" --publish
log_is ""
passed "refuses an old version, a second first release and a stale feed"

pack 1.0.3 1.0.2
echo "$PACK_ID-1.0.3-win-x64-delta.nupkg" >"$STATE/corrupt"
fails "Nothing is live yet" "$T/1.0.3" --publish
is "$(versions)" "1.0.2 1.0.1 1.0.0"
discard "$STATE/corrupt"
fails "already published with other contents" "$T/1.0.3" --publish
passed "a damaged upload never goes live and is never replaced"

reset
ok "$T/1.0.0" --first-release --publish
pack 1.0.1 1.0.0
echo updates.win-x64.signed >"$STATE/fail"
fails "could not upload updates.win-x64.signed" "$T/1.0.1" --publish
discard "$STATE/fail"; : >"$STATE/log"
fails "not the first release" "$T/1.0.0" --first-release --publish
fails "add --finish-upload" "$T/1.0.1" --publish
log_is ""
ok "$T/1.0.1" --publish --finish-upload
log_is "upload feed,upload setup,upload sums"
passed "a failed feed upload is finished by running again"

: >"$STATE/log"; echo "$SETUP" >"$STATE/fail"
fails "could not upload $SETUP" "$T/1.0.2" --publish
discard "$STATE/fail"; : >"$STATE/log"
ok "$T/1.0.2" --publish
log_is "upload setup,upload sums,delete 1.0.0-full"
passed "a failed installer upload is finished by running again"

# A rollback withdraws 1.0.2 from the feed; its number cannot be used again, the next one works.
cp "$STORE/updates.win-x64.signed" "$T/replay"
BEFORE="$(live .release)"; : >"$STATE/log"
ok --withdraw 1.0.2; log_is ""; is "$(versions)" "1.0.2 1.0.1 1.0.0"
fails "has no version 1.0.9" --withdraw 1.0.9 --publish
fails "goes alone" --withdraw 1.0.2 "$T/1.0.2" --publish
ok --withdraw 1.0.2 --publish
log_is "upload feed"
is "$(versions)" "1.0.1 1.0.0"; is "$(live '.contents | keys | join(" ")')" "1.0.0 1.0.1"
[[ "$(live .release)" -gt "$BEFORE" ]] || { echo "FAILED: the feed number did not grow"; exit 1; }
passed "--withdraw signs a feed without the version, and only with --publish"
: >"$STATE/log"; fails "never publish it again" "$T/1.0.2" --publish
log_is ""
passed "a withdrawn version does not go live again"

# Somebody without the key puts back the genuine feed from before the withdrawal, or removes the new one.
cp "$STORE/updates.win-x64.signed" "$T/newest"; is "$(number "$FEED_RECORD")" "$(live .release)"
cp "$T/replay" "$STORE/updates.win-x64.signed"
pack 1.0.3 1.0.2
fails "was published from this Mac" "$T/1.0.3"
fails "was published from this Mac" "$T/1.0.3" --publish
fails "was published from this Mac" --withdraw 1.0.1 --publish
discard "$STORE/updates.win-x64.signed"
cp "$T/1.0.3/$PACK_ID-1.0.3-win-x64-full.nupkg" "$STORE/"
jq --argjson n "$BEFORE" '.after = $n' "$T/1.0.3/contents.win-x64.json" >"$T/c"; cp "$T/c" "$T/1.0.3/contents.win-x64.json"
fails "was published from this Mac" "$T/1.0.3" --publish --finish-upload
discard "$STORE/$PACK_ID-1.0.3-win-x64-full.nupkg"
cp "$FEED_RECORD" "$STORE/updates.win-x64.signed"; cmp "$FEED_RECORD" "$T/newest"
echo x >>"$FEED_RECORD"
fails "is damaged" --withdraw 1.0.1
cp "$T/newest" "$FEED_RECORD"
log_is ""
passed "nothing is signed on top of an older feed, and the kept copy restores the newest"

CONTENT=other pack 1.0.2 1.0.1
fails "already published with other contents" "$T/1.0.2" --publish
pack 1.0.3 1.0.1; : >"$STATE/log"; ok "$T/1.0.3" --publish
log_is "upload 1.0.3-full,upload 1.0.3-delta,upload feed,upload setup,upload sums,delete 1.0.2-full"
passed "publishing after a rollback"

is "$(versions)" "1.0.3 1.0.1 1.0.0"

pack 1.0.4 1.0.3
sed 's/1\.0\.1/1.0.7/' "$STORE/updates.win-x64.signed" >"$T/changed"
cp "$STORE/updates.win-x64.signed" "$T/good"; cp "$T/changed" "$STORE/updates.win-x64.signed"; : >"$STATE/log"
fails "not signed by us" "$T/1.0.4" --publish
fails "not signed by us" --withdraw 1.0.3 --publish
cp "$T/good" "$STORE/updates.win-x64.signed"
jq '.contents["1.0.1"] = "0"' "$T/1.0.4/contents.win-x64.json" >"$T/c"; cp "$T/c" "$T/1.0.4/contents.win-x64.json"
fails "changed since this was packed" "$T/1.0.4" --publish
jq '.contents["1.0.4"] = "0"' "$T/1.0.4/contents.win-x64.json" >"$T/c"; cp "$T/c" "$T/1.0.4/contents.win-x64.json"
fails "does not match contents" "$T/1.0.4" --publish
log_is ""
passed "nothing is signed on top of a changed feed or with other digests"

APP_LIBRARY=release pack 1.0.4 1.0.3
fails "does not trust the key" "$T/1.0.4" --publish
pack 1.0.4 1.0.3
UPDATE_TEST_KEY_FILE='' fails "built with a test key" "$T/1.0.4"
log_is ""
passed "an app that trusts another key is refused, a rehearsal build too"

# As after publishing with a clock that was years ahead: the numbers go on from there.
jq -cn --argjson p "$(live .)" '$p | .release = 9999999999' >"$T/ahead"
{ feed_tool test-sign "$UPDATE_TEST_KEY_FILE" "$T/ahead"; cat "$T/ahead"; } >"$STORE/updates.win-x64.signed"
ok "$T/1.0.4" --publish
is "$(live .release)" 10000000000
passed "after a number that was much too high, the next one is higher still"

reset; ok "$T/1.0.0" --first-release --publish; ok "$T/1.0.1" --publish
cp "$STORE/updates.win-x64.signed" "$STATE/undo"
fails "is not the new one" --withdraw 1.0.1 --publish
discard "$STATE/undo"; is "$(versions)" "1.0.1 1.0.0"
pack 1.0.2 1.0.1; : >"$STATE/log"
fails "was published from this Mac" "$T/1.0.2" --publish
log_is ""
cp "$FEED_RECORD" "$STORE/updates.win-x64.signed"; is "$(versions)" "1.0.0"
passed "an old feed put back while the new one is still being checked is noticed"

reset; ok "$T/1.0.0" --first-release --publish
fails "is the only version" --withdraw 1.0.0 --publish
passed "the only version cannot be withdrawn"

echo x >>"$T/1.0.3/$SETUP"
fails "does not match" "$T/1.0.3"
passed "a changed file is refused"

pack 1.0.3 1.0.1
echo x >>"$T/1.0.3/$SETUP"; grep -v "$SETUP" "$T/1.0.3/$SUMS" >"$T/sums"; mv "$T/sums" "$T/1.0.3/$SUMS"
fails "$SETUP is not listed" "$T/1.0.3"
passed "a file without a checksum is refused"

pack 1.0.0; reset
PUBLISH_TEST='' fails "unset FEED_URL APPCAST_URL UPDATE_TEST_KEY_FILE" "$T/1.0.0" --first-release --publish
APPCAST_URL='' UPDATE_TEST_KEY_FILE='' PUBLISH_TEST='' fails "unset FEED_URL" "$T/1.0.0" --first-release --publish
log_is ""
PUBLISH_TEST='' ok "$T/1.0.0" --first-release
passed "a leftover test address is refused with --publish, and allowed in a dry run"

pack 1.0.0; reset; touch "$STATE/steal"
fails "Mac updates are broken" "$T/1.0.0" --first-release --publish
log_is "create"
passed "stops at once when latest changes"

reset; touch "$STATE/no-appcast"
fails "appcast.xml changed" "$T/1.0.0" --first-release --publish
log_is "create"
passed "stops at once when the macOS feed no longer answers"

reset; discard "$MAC/appcast.xml"
fails "missing already" "$T/1.0.0" --first-release --publish
log_is ""
passed "a macOS feed that is already broken stops the publication"

echo none >"$STATE/latest"
ok "$T/1.0.0" --first-release --publish
passed "publishes before there is any macOS release"
