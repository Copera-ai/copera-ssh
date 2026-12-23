#!/usr/bin/env bash
# shellcheck disable=SC2034 # variables are used by the scripts that source this file
# Shared by pack.sh, publish.sh and test-publish.sh: names, helpers. Runs on macOS (bash 3.2) and Linux; needs jq and .NET.
#
# These scripts never delete a local file: work folders go to the system's temporary folder and stay there.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

step() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }

command -v jq >/dev/null || die "'jq' is required"
brand() { jq -er --arg k "$1" '.[$k]' "$ROOT/brand/brand.json" || die "brand/brand.json has no $1"; }

APP_NAME="$(brand name)"
# Frozen after the first release: installed copies look for packages with this id, and it names their program folder.
PACK_ID="$(brand bundleId)"
GH_REPO="${GH_REPO:-$(brand repo)}"

# The main program, a file name fixed in the App project: a new display name does not change it.
MAIN_EXE=CoperaSSH.exe

# A fixed release, never "latest": the macOS app reads releases/latest/download/appcast.xml.
TAG=windows-feed
CHANNEL=win-x64
FEED_URL="${FEED_URL:-https://github.com/$GH_REPO/releases/download/$TAG}"
# The feed as vpk writes it. Not published: apps read the signed file, which contains it.
JSON="releases.$CHANNEL.json"
SIGNED="updates.$CHANNEL.signed"
# What pack.sh learned for the signed file: the digest of the files of each version, and the number of the feed it read.
CONTENTS="contents.$CHANNEL.json"
# The files people download. GitHub changes spaces in asset names, so they become dashes, as in the macOS release.
SETUP="${APP_NAME// /-}-Windows-Setup.exe"
SUMS="${APP_NAME// /-}-Windows-checksums.txt"

# newest <feed.json>: its highest full version, empty when there is none.
newest() { jq -r '[.Assets[] | select(.Type == "Full") | .Version | split(".") | map(tonumber)] | max // [] | join(".")' "$1"; }

# version_gt <a> <b>: true when a > b.
version_gt() { jq -en --arg a "$1" --arg b "$2" '($a | split(".") | map(tonumber)) > ($b | split(".") | map(tonumber))' >/dev/null; }

export PATH="$PATH:$HOME/.dotnet:$HOME/.dotnet/tools"
export DOTNET_CLI_TELEMETRY_OPTOUT=1

# feed_tool <command> ...: the app's own code for the signature, the file list and the key (windows/tools/CoperaSSH.FeedTool).
FEED_TOOL="${FEED_TOOL:-}"
build_feed_tool() {
  [[ -z "$FEED_TOOL" ]] || return 0
  command -v dotnet >/dev/null || die "'dotnet' is required"
  local out log
  out="$(mktemp -d)"
  log="$out/build.log"
  # Apart from the obj folders of the repository, where another build may be running.
  (cd "$ROOT/windows" && dotnet build tools/CoperaSSH.FeedTool -c Release --nologo --artifacts-path "$out") >"$log" 2>&1 \
    || { tail -20 "$log" >&2; die "could not build the feed tool"; }
  export FEED_TOOL="$out/bin/CoperaSSH.FeedTool/release/CoperaSSH.FeedTool.dll"
}
feed_tool() { dotnet "$FEED_TOOL" "$@"; }

# choose_key: sets TRUSTED_KEY, the public key that the feed and the app must have. Tests and rehearsals set
# UPDATE_TEST_KEY_FILE, a private key made by `feed_tool test-key`; the callers decide when that is allowed.
choose_key() {
  build_feed_tool
  if [[ -n "${UPDATE_TEST_KEY_FILE:-}" ]]; then
    TRUSTED_KEY="$(feed_tool test-public "$UPDATE_TEST_KEY_FILE")" || die "bad UPDATE_TEST_KEY_FILE"
  else
    TRUSTED_KEY="$(feed_tool release-key)"
  fi
}

# The newest signed feed published from this Mac, outside the repository so that every clone uses the same. Anybody who can write to
# the release can put back an old feed, which is genuine too; signed again, it would bring back what was withdrawn. A rehearsal
# with a test key has none, unless FEED_RECORD names one.
if [[ -n "${UPDATE_TEST_KEY_FILE:-}" ]]; then RECORD="${FEED_RECORD:-}"; else RECORD="${FEED_RECORD:-$HOME/.config/$PACK_ID/$SIGNED}"; fi

# assert_not_older <number of a feed> <what it is>: nothing newer was published from this Mac.
assert_not_older() {
  local known
  [[ -n "$RECORD" && -e "$RECORD" ]] || return 0
  known="$(feed_tool read "$RECORD" "$TRUSTED_KEY" "$CHANNEL" | jq -e .release)" || die "$RECORD is damaged. Compare the live feed with what you published last, then move that file away"
  [[ "$1" -lt "$known" ]] || return 0
  die "$2 has number $1, but number $known was published from this Mac. Within minutes of a publication, wait and try again. Otherwise somebody put back an old feed or removed the new one: find out who, then restore it with gh release upload $TAG $RECORD --repo $GH_REPO --clobber, and pack again"
}

# remember_feed <signed feed>: it was uploaded, or found live.
remember_feed() {
  [[ -n "$RECORD" ]] || return 0
  mkdir -p "$(dirname "$RECORD")"
  cp "$1" "$RECORD.new"
  mv -f "$RECORD.new" "$RECORD"
}

# assert_app_key <full package or CoperaSSH.Updates.dll>: that app trusts TRUSTED_KEY.
assert_app_key() {
  local key
  key="$(feed_tool app-key "$1")" || die "cannot read the update key of $(basename "$1")"
  [[ "$key" == "$TRUSTED_KEY" ]] && return 0
  [[ -n "${UPDATE_TEST_KEY_FILE:-}" ]] || die "this app was built with a test key for updates: build it without -UpdateTestKey"
  die "this app does not trust the key of UPDATE_TEST_KEY_FILE: build it with -UpdateTestKey"
}

# next_release <number of the live feed, 0 when there is none>: seconds since 1970, so that it grows even when the live file
# is lost, and always above the live one.
next_release() {
  local now
  now="$(date +%s)"
  if [[ "$now" -gt "$1" ]]; then echo "$now"; else echo $(($1 + 1)); fi
}

# sign_feed <payload.json> <out>: the signature on the first line, then the payload. Checked as the app does.
sign_feed() {
  local signature tools
  if [[ -n "${UPDATE_TEST_KEY_FILE:-}" ]]; then
    signature="$(feed_tool test-sign "$UPDATE_TEST_KEY_FILE" "$1")" || die "could not sign the feed"
  else
    # The key of the macOS updates, in the login keychain (SPARKLE_ACCOUNT in apps/macos/scripts/lib.sh).
    tools="$("$ROOT/apps/macos/scripts/sparkle-tools.sh")" || die "no Sparkle tools"
    signature="$("$tools/sign_update" --account termio -p "$1")" || die "sign_update could not use the key in the login keychain"
  fi
  { printf '%s\n' "$signature"; cat "$1"; } >"$2"
  feed_tool read "$2" "$TRUSTED_KEY" "$CHANNEL" | cmp -s - "$1" || die "the feed was not signed with the key that the app trusts"
}

# make_payload <feed.json> <contents.json> <release number> <out>: what is signed (docs/windows-release.md).
make_payload() {
  jq -cn --slurpfile feed "$1" --slurpfile contents "$2" --argjson release "$3" --arg app "$PACK_ID" --arg channel "$CHANNEL" \
    '{format: 1, kind: "windows-updates", app: $app, channel: $channel, release: $release, feed: $feed[0], contents: $contents[0]}' >"$4"
}
