#!/usr/bin/env bash
# shellcheck disable=SC2034 # variables are used by the scripts that source this file
# Shared helpers for scripts/release.sh, publish.sh and sparkle-key.sh. Source it after
# `cd apps/macos`. Sets: ROOT, APP_NAME, ASSET_NAME, BUNDLE_ID, GH_REPO, SLUG, SPARKLE_ACCOUNT,
# DRY. APP_NAME may contain spaces ("Copera SSH"): always quote it.
#
# Never prints the team id, certificate names or keys: everything that could carry them
# goes through `mask`.

ROOT="$PWD"
BRAND="$ROOT/../../brand/brand.json"
DRY="${DRY_RUN:-0}"

step() { printf '\n==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

brand() { /usr/bin/plutil -extract "$1" raw -o - "$BRAND" 2>/dev/null; }
[[ -f "$BRAND" ]] || die "brand/brand.json not found at $BRAND"
APP_NAME="$(brand name)"
BUNDLE_ID="$(brand bundleId)"
GH_REPO="${GH_REPO:-$(brand repo)}"
SLUG="$(brand slug)"
[[ -n "$APP_NAME" && -n "$BUNDLE_ID" && -n "$GH_REPO" && -n "$SLUG" ]] || die "brand.json needs name, bundleId, repo and slug"
# Release asset base name: the display name with spaces as dashes ("Copera-SSH"). GitHub rewrites
# spaces in asset names, which would break the appcast enclosure URL and the asset checks.
ASSET_NAME="${APP_NAME// /-}"

# Sparkle key account in the login keychain. Protocol constant: it never changes after the
# first release, whatever the display name becomes (installed copies trust this key).
SPARKLE_ACCOUNT="termio"
FEED_URL="https://github.com/$GH_REPO/releases/latest/download/appcast.xml"

# Notarytool keychain profile name (not a secret): $NOTARY_PROFILE, else the gitignored
# .notary-profile file, else copera-notary (the Copera team profile on the owner's Mac).
notary_profile() {
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    echo "$NOTARY_PROFILE"
  elif [[ -s "$ROOT/.notary-profile" ]]; then
    tr -d '[:space:]' <"$ROOT/.notary-profile"
  else
    echo "copera-notary"
  fi
}

# Sparkle public key from the gitignored .sparkle-public-key (empty when absent).
sparkle_public_key() {
  [[ -s "$ROOT/.sparkle-public-key" ]] && tr -d '[:space:]' <"$ROOT/.sparkle-public-key" || true
}
is_public_key() { [[ "$1" =~ ^[A-Za-z0-9+/]{43}=$ ]]; }

# Team id from $TEAM_ID or .team-id; validated, never printed.
load_team_id() {
  TEAM_ID="${TEAM_ID:-}"
  if [[ -z "$TEAM_ID" && -f "$ROOT/.team-id" ]]; then
    TEAM_ID="$(tr -d '[:space:]' <"$ROOT/.team-id")"
  fi
  [[ -n "$TEAM_ID" ]] || die "set TEAM_ID or create .team-id (gitignored) with your Apple team id"
  [[ "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || die "TEAM_ID must be a 10-character Apple team id"
}

# mask: hides the team id, any "(XXXXXXXXXX)" team suffix and certificate names.
mask() {
  sed -E -e "s/${TEAM_ID:-__no_team__}/<team>/g" -e 's/\([A-Z0-9]{10}\)/(<team>)/g' \
    -e 's/(Apple Development|Developer ID Application|Apple Distribution): [^"]*/\1: <identity>/g'
}
# masked <cmd...>: runs a command with stdout + stderr masked, keeping its status.
masked() {
  "$@" 2>&1 | mask
}

# network_boundary <description> [remaining plan lines...]: in DRY_RUN, stops here, before
# the first step that would reach the network, and prints what a real run would do next.
network_boundary() {
  [[ "$DRY" == 1 ]] || return 0
  local what="$1"
  shift
  step "DRY_RUN: stopped before \"$what\" (network)"
  if [[ $# -gt 0 ]]; then
    echo "A real run would continue with:"
    printf '  %s\n' "$@"
  fi
  exit 0
}
