#!/usr/bin/env bash
# Sparkle appcast helpers, sourced by scripts/release.sh (needs lib.sh: APP_NAME, GH_REPO,
# FEED_URL). Every release carries the FULL appcast (all versions, newest first) as an asset,
# because the app reads https://github.com/<repo>/releases/latest/download/appcast.xml.

TAG_PREFIX="v"
MIN_SYSTEM_VERSION="${MIN_SYSTEM_VERSION:-26.0}"

# release_notes <version> <out.md>: $RELEASE_NOTES (a Markdown file), else the "## <version>"
# section of the repo's CHANGELOG.md, else a one-line default (with a warning).
release_notes() {
  local version="$1" out="$2" changelog="$ROOT/../../CHANGELOG.md"
  if [[ -n "${RELEASE_NOTES:-}" ]]; then
    cp "$RELEASE_NOTES" "$out"
  elif [[ -f "$changelog" ]]; then
    awk -v v="$version" '
      /^## / {
        if (found) exit
        h = substr($0, 4); sub(/^\[/, "", h)
        if (h == v || index(h, v " ") == 1 || index(h, v "]") == 1) { found = 1; next }
      }
      found { print }
    ' "$changelog" | sed -e '/./,$!d' >"$out"
  else
    : >"$out"
  fi
  if [[ ! -s "$out" ]]; then
    warn "no release notes for $version (set RELEASE_NOTES or add '## $version' to CHANGELOG.md); using a default line"
    printf -- '- %s %s\n' "$APP_NAME" "$version" >"$out"
  fi
}

# Minimal Markdown -> HTML (headings, bullets, paragraphs, `code`, **bold**). Input is escaped
# first, so "]]>" can't end the CDATA.
md_to_html() {
  sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' | awk '
    function inline(s) {
      while (match(s, /`[^`]+`/)) s = substr(s, 1, RSTART-1) "<code>" substr(s, RSTART+1, RLENGTH-2) "</code>" substr(s, RSTART+RLENGTH)
      while (match(s, /\*\*[^*]+\*\*/)) s = substr(s, 1, RSTART-1) "<b>" substr(s, RSTART+2, RLENGTH-4) "</b>" substr(s, RSTART+RLENGTH)
      return s
    }
    function close_list() { if (inlist) { print "</ul>"; inlist = 0 } }
    /^[[:space:]]*$/ { close_list(); next }
    /^#+ / { close_list(); sub(/^#+ /, ""); print "<h3>" inline($0) "</h3>"; next }
    /^[[:space:]]*[-*] / { if (!inlist) { print "<ul>"; inlist = 1 } sub(/^[[:space:]]*[-*] /, ""); print "<li>" inline($0) "</li>"; next }
    { close_list(); print "<p>" inline($0) "</p>" }
    END { close_list() }
  '
}

xml_escape() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'; }

empty_appcast() {
  cat <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>$APP_NAME</title>
    <link>$FEED_URL</link>
    <description>Updates for $APP_NAME</description>
    <language>en</language>
  </channel>
</rss>
XML
}

# appcast_item <version> <build> <dmg url> <length> <ed signature> <notes html file>
appcast_item() {
  local pub
  pub="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
  cat <<XML
    <item>
      <title>$APP_NAME $1</title>
      <link>https://github.com/$GH_REPO/releases/tag/$TAG_PREFIX$1</link>
      <pubDate>$pub</pubDate>
      <sparkle:version>$2</sparkle:version>
      <sparkle:shortVersionString>$1</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MIN_SYSTEM_VERSION</sparkle:minimumSystemVersion>
      <description><![CDATA[
$(cat "$6")
      ]]></description>
      <enclosure url="$(printf '%s' "$3" | xml_escape)" length="$4" type="application/octet-stream" sparkle:edSignature="$5"/>
    </item>
XML
}

# insert_item <appcast in> <item file> <appcast out>: the new item goes first (before the first
# existing <item>, or before </channel> in an empty feed).
insert_item() {
  awk -v itemfile="$2" '
    function emit(   l) { while ((getline l < itemfile) > 0) print l; close(itemfile); done = 1 }
    !done && /<item>/ { emit() }
    !done && /<\/channel>/ { emit() }
    { print }
  ' "$1" >"$3"
  grep -q "<sparkle:shortVersionString>" "$3" || return 1
}

# fetch_appcast <out>: NETWORK. The public feed of the latest release; a fresh feed when the
# repo has no release (404). Any other failure stops the release.
fetch_appcast() {
  local code
  code="$(curl -sSL -o "$1" -w '%{http_code}' "$FEED_URL" || true)"
  case "$code" in
    200) echo "appcast: extending the live feed ($(grep -c '<item>' "$1") item(s))" ;;
    404)
      empty_appcast >"$1"
      echo "appcast: no published feed yet; starting a fresh one"
      ;;
    *) die "could not fetch $FEED_URL (HTTP ${code:-error})" ;;
  esac
}
