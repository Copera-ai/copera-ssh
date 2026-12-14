#!/usr/bin/env bash
# Publish a built release (scripts/release.sh output in build/release/dist) to GitHub
# Releases: tag v<x.y.z>, push the tag, `gh release create` with the DMG, zip, checksums.txt
# and appcast.xml, then verify the public feed lists the version.
#
# Usage: make publish VERSION=x.y.z [YES=1] [DRY_RUN=1]
# Env:   GH_REPO   GitHub repo (default: "repo" in brand/brand.json)
#        DRY_RUN=1 local checks only, then print the plan and stop before git fetch/push and gh
#
# The repo must be public, or Sparkle clients can't read
# https://github.com/<repo>/releases/latest/download/appcast.xml.
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck source=scripts/lib.sh
source scripts/lib.sh

TAG_PREFIX="v"
version="${VERSION:-}"
[[ -n "$version" ]] || die "usage: make publish VERSION=x.y.z [YES=1] [DRY_RUN=1]"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "VERSION must be x.y.z (got '$version')"
tag="$TAG_PREFIX$version"
DIST="$ROOT/build/release/dist"
dmg="$DIST/$ASSET_NAME-$version.dmg"
zip="$DIST/$ASSET_NAME-$version.zip"
sums="$DIST/checksums.txt"
appcast="$DIST/appcast.xml"
notes="$DIST/notes.md"

# In a dry run, problems that would block a real publish are only reported.
blocker() { if [[ "$DRY" == 1 ]]; then warn "$* (ignored in DRY_RUN)"; else die "$*"; fi; }

# version_gt <a> <b>: true when a > b (numeric x.y.z compare).
version_gt() {
  local IFS=. a b i
  read -r -a a <<<"$1"
  read -r -a b <<<"$2"
  for i in 0 1 2; do
    ((10#${a[i]} > 10#${b[i]})) && return 0
    ((10#${a[i]} < 10#${b[i]})) && return 1
  done
  return 1
}

step "Preflight (local)"
for cmd in git gh xmllint curl; do
  command -v "$cmd" >/dev/null 2>&1 || die "'$cmd' is required"
done
for f in "$dmg" "$zip" "$sums" "$appcast" "$notes"; do
  [[ -f "$f" ]] || blocker "missing ${f#"$ROOT"/}: run make release VERSION=$version first"
done
if [[ -f "$appcast" ]]; then
  xmllint --noout "$appcast" || die "appcast.xml is not well-formed"
  grep -q "<sparkle:shortVersionString>$version</sparkle:shortVersionString>" "$appcast" \
    || blocker "appcast.xml does not list $version"
fi

branch="$(git symbolic-ref --short -q HEAD 2>/dev/null || echo "(detached)")"
[[ "$branch" == main ]] || blocker "publish runs on main only (current branch: $branch)"
dirty="$(git status --porcelain --untracked-files=normal 2>/dev/null | head -5)"
[[ -z "$dirty" ]] || blocker "working tree is dirty; commit or stash first"
! git rev-parse -q --verify "refs/tags/$tag" >/dev/null 2>&1 || blocker "tag $tag already exists locally"
prev="$(git tag --list "${TAG_PREFIX}*" 2>/dev/null | sed "s/^$TAG_PREFIX//" \
  | { grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' || true; } | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)"
[[ -z "$prev" ]] || version_gt "$version" "$prev" || blocker "VERSION $version is not newer than $prev"
echo "repo:     $GH_REPO"
echo "previous: ${prev:-none (first release)}"
echo "next:     $version (tag $tag)"

network_boundary "git fetch origin" \
  "1. git fetch origin main --tags; HEAD == origin/main; tag $tag absent on origin" \
  "2. gh auth status; gh release view $tag (must not exist); confirm [y/N] unless YES=1" \
  "3. git tag -a $tag -m \"$APP_NAME $version\"; git push origin refs/tags/$tag" \
  "4. gh release create $tag $(basename "$dmg") $(basename "$zip") checksums.txt appcast.xml --repo $GH_REPO \\" \
  "     --title \"$APP_NAME $version\" --notes-file build/release/dist/notes.md --verify-tag --latest" \
  "5. verify assets; curl $FEED_URL lists $version"

step "Preflight (remote)"
gh auth status >/dev/null 2>&1 || die "gh is not logged in (gh auth login)"
git fetch --quiet origin main --tags || die "git fetch origin failed"
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] \
  || die "HEAD is not origin/main (push first so the tag points at a published commit)"
[[ -z "$(git ls-remote --tags origin "refs/tags/$tag")" ]] || die "tag $tag already exists on origin"
! gh release view "$tag" --repo "$GH_REPO" >/dev/null 2>&1 || die "release $tag already exists on $GH_REPO"

if [[ "${YES:-0}" != 1 ]]; then
  printf '\npublish %s %s to %s? [y/N] ' "$APP_NAME" "$version" "$GH_REPO"
  read -r answer </dev/tty || answer=""
  [[ "$answer" == [yY]* ]] || die "aborted"
fi

step "Tagging $tag"
git tag -a "$tag" -m "$APP_NAME $version"
git push origin "refs/tags/$tag" || die "tag push failed; retry: git push origin $tag"

step "Creating GitHub release $tag"
gh release create "$tag" "$dmg" "$zip" "$sums" "$appcast" --repo "$GH_REPO" \
  --title "$APP_NAME $version" --notes-file "$notes" --verify-tag --latest \
  || die "gh release create failed; the tag $tag is pushed. Fix and re-run gh release create by hand"

step "Verifying"
assets="$(gh release view "$tag" --repo "$GH_REPO" --json assets -q '.assets[].name')"
for name in "$(basename "$dmg")" "$(basename "$zip")" checksums.txt appcast.xml; do
  grep -qxF "$name" <<<"$assets" || die "release $tag is missing asset $name"
done
if [[ "$(gh repo view "$GH_REPO" --json visibility -q .visibility 2>/dev/null)" == PUBLIC ]]; then
  curl -fsSL "$FEED_URL" | grep -q "<sparkle:shortVersionString>$version</sparkle:shortVersionString>" \
    || die "$FEED_URL does not list $version"
  echo "feed OK: $FEED_URL lists $version"
else
  warn "$GH_REPO is private: the feed is not publicly reachable, so Sparkle clients cannot update yet"
fi

step "Published $APP_NAME $version"
echo "download: https://github.com/$GH_REPO/releases/download/$tag/$(basename "$dmg")"
echo "feed:     $FEED_URL"
