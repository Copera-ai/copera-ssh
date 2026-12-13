#!/usr/bin/env bash
# Print the directory holding Sparkle 2's command-line tools (generate_keys, sign_update,
# generate_appcast), downloading the pinned release into build/sparkle/ when needed.
# Sparkle is never vendored in git.
#
# Usage: BIN="$(scripts/sparkle-tools.sh)" && "$BIN/sign_update" --account termio <file>
#        SPARKLE_NO_DOWNLOAD=1 scripts/sparkle-tools.sh   -> exit 2 instead of downloading
#
# Lookup order: $SPARKLE_BIN, the SPM artifacts xcodebuild resolved for this project in any
# build/*/ derived data folder, then the pinned tarball (sha256-checked).
set -euo pipefail

SPARKLE_VERSION="2.10.0" # keep in sync with project.yml (packages.Sparkle.exactVersion)
SPARKLE_SHA256="c2bf58aa8387266ac179357b1415d6f2635f044da8be41042af32425dae6da0c"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

cd "$(dirname "$0")/.."
ROOT="$PWD"

has_tools() { [[ -x "$1/sign_update" && -x "$1/generate_keys" && -x "$1/generate_appcast" ]]; }

if [[ -n "${SPARKLE_BIN:-}" ]]; then
  has_tools "$SPARKLE_BIN" || die "SPARKLE_BIN=$SPARKLE_BIN has no sign_update/generate_keys/generate_appcast"
  echo "$SPARKLE_BIN"
  exit 0
fi

for bin in "$ROOT"/build/release/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin \
  "$ROOT"/build/*/SourcePackages/artifacts/sparkle/Sparkle/bin; do
  if has_tools "$bin"; then echo "$bin"; exit 0; fi
done

DEST="$ROOT/build/sparkle/$SPARKLE_VERSION"
if ! has_tools "$DEST/bin"; then
  if [[ "${SPARKLE_NO_DOWNLOAD:-0}" == 1 ]]; then
    echo "Sparkle tools not found locally; a real run downloads Sparkle-$SPARKLE_VERSION.tar.xz from GitHub" >&2
    exit 2
  fi
  command -v curl >/dev/null 2>&1 || die "curl is required to download Sparkle"
  url="https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/sparkle.XXXXXX")"
  trap 'rm -rf "$tmp"' EXIT
  echo "downloading Sparkle $SPARKLE_VERSION tools into build/sparkle/" >&2
  curl -fsSL "$url" -o "$tmp/sparkle.tar.xz" || die "could not download $url"
  sum="$(shasum -a 256 "$tmp/sparkle.tar.xz" | cut -d' ' -f1)"
  [[ "$sum" == "$SPARKLE_SHA256" ]] || die "Sparkle tarball sha256 mismatch (got $sum)"
  mkdir -p "$tmp/x"
  tar -xJf "$tmp/sparkle.tar.xz" -C "$tmp/x"
  has_tools "$tmp/x/bin" || die "Sparkle tarball has no bin/sign_update"
  rm -rf "$DEST"
  mkdir -p "$(dirname "$DEST")"
  mv "$tmp/x" "$DEST"
fi
echo "$DEST/bin"
