#!/usr/bin/env bash
# DMG helpers, sourced by scripts/release.sh (needs APP_NAME, DMG, STAGE, OUT, FILE_BASE,
# BRANDING). Styled DMG: Branding/dmg-background.png (+ @2x, merged into a HiDPI tiff), icon
# positions saved by Finder into the volume's .DS_Store, optional Branding/VolumeIcon.icns.

# hdi <args...>: hdiutil without its "is deprecated" warnings (stdout untouched).
hdi() {
  { hdiutil "$@" 2>&1 1>&3 3>&- | sed '/is deprecated/d' >&2; } 3>&1
}

plain_dmg() {
  hdi create -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
}

styled_dmg() {
  local rw="$OUT/$FILE_BASE-rw.dmg" bg="$BRANDING/dmg-background.png" bg2x="$BRANDING/dmg-background@2x.png"
  local w h mnt app_pos apps_pos
  w="$(sips -g pixelWidth "$bg" | awk '/pixelWidth/ {print $2}')"
  h="$(sips -g pixelHeight "$bg" | awk '/pixelHeight/ {print $2}')"
  [[ "$w" =~ ^[0-9]+$ && "$h" =~ ^[0-9]+$ ]] || return 1
  # Icons on one row at 160/500 x 190 on the 660 x 400 background (Branding/render-dmg-background.swift).
  app_pos="${DMG_APP_POS:-$((w * 160 / 660)) $((h * 190 / 400))}"
  apps_pos="${DMG_APPLICATIONS_POS:-$((w * 500 / 660)) $((h * 190 / 400))}"
  mkdir -p "$STAGE/.background"
  if [[ -f "$bg2x" ]]; then
    tiffutil -cathidpicheck "$bg" "$bg2x" -out "$STAGE/.background/background.tiff" >/dev/null 2>&1 || return 1
  else
    sips -s format tiff "$bg" --out "$STAGE/.background/background.tiff" >/dev/null || return 1
  fi
  rm -f "$rw"
  hdi create -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$rw" >/dev/null || return 1
  mnt="$(hdi attach "$rw" -readwrite -noverify -noautoopen | sed -n 's:.*\(/Volumes/.*\)$:\1:p' | tail -1)"
  [[ -d "$mnt" ]] || { rm -f "$rw"; return 1; }
  local ok=0
  # shellcheck disable=SC2086 # positions are "x y" pairs
  osascript - "$mnt" "$w" "$h" "$APP_NAME.app" $app_pos $apps_pos <<'OSA' >/dev/null || ok=1
on run argv
  set mnt to item 1 of argv
  set w to (item 2 of argv) as integer
  set h to (item 3 of argv) as integer
  set appItem to item 4 of argv
  set appPos to {(item 5 of argv) as integer, (item 6 of argv) as integer}
  set applicationsPos to {(item 7 of argv) as integer, (item 8 of argv) as integer}
  tell application "Finder"
    set d to (POSIX file mnt as alias)
    open d
    set win to container window of d
    set current view of win to icon view
    set toolbar visible of win to false
    set statusbar visible of win to false
    set bounds of win to {200, 120, 200 + w, 120 + h + 32} -- + title bar
    set opts to icon view options of win
    set arrangement of opts to not arranged
    set icon size of opts to 128
    set text size of opts to 13
    set background picture of opts to (POSIX file (mnt & "/.background/background.tiff") as alias)
    set position of item appItem of d to appPos
    set position of item "Applications" of d to applicationsPos
    update d without registering applications
    delay 2
    close win
  end tell
end run
OSA
  # hdiutil -srcfolder and Finder's layout pass drop .VolumeIcon.icns, so add it last;
  # FinderInfo with only kHasCustomIcon (0x0400 in fdFlags) enables it.
  if [[ "$ok" == 0 && -f "$BRANDING/VolumeIcon.icns" ]]; then
    cp "$BRANDING/VolumeIcon.icns" "$mnt/.VolumeIcon.icns"
    xattr -wx com.apple.FinderInfo "$(printf '%064d' 0 | sed 's/^\(.\{16\}\)00/\104/')" "$mnt"
  fi
  rm -rf "$mnt/.fseventsd"
  sync
  sleep 2
  hdi detach "$mnt" >/dev/null 2>&1 || { sleep 3; hdi detach -force "$mnt" >/dev/null; }
  [[ "$ok" == 0 ]] || { rm -f "$rw"; return 1; }
  rm -f "$DMG"
  hdi convert "$rw" -format UDZO -o "$DMG" >/dev/null || { rm -f "$rw"; return 1; }
  rm -f "$rw"
}

# make_dmg: styled when the background exists, plain otherwise or when styling fails.
make_dmg() {
  mkdir -p "$STAGE"
  ditto "$APP" "$STAGE/$APP_NAME.app"
  ln -s /Applications "$STAGE/Applications"
  rm -f "$DMG"
  if [[ -f "$BRANDING/dmg-background.png" ]] && styled_dmg; then
    echo "styled DMG (background from Branding/)"
  else
    echo "(no background or styling failed: plain DMG)"
    rm -rf "$STAGE/.background"
    plain_dmg
  fi
  rm -rf "$STAGE"
}
