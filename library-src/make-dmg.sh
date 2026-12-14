#!/bin/zsh
set -e
SRC="${0:A:h}"
ROOT="${SRC:h}"
OUT="$SRC/build/dmg"
DEST_DIR=${1:-$SRC/build}
VERSION=${GL_VERSION:-$(<"$ROOT/VERSION")}
read -r NAME BID <<<"$(/usr/bin/python3 -I -c "import sys; sys.path.insert(0, '$ROOT'); import gamecfg as g; print(g.DEFAULTS['library']['name'].replace(' ', '_'), g.DEFAULTS['library']['bundleID'])")"
NAME=${NAME//_/ }

rm -rf "$OUT"; mkdir -p "$OUT"
zsh "$SRC/export.sh" "$OUT/clean" >/dev/null

TARGET=(-O -parse-as-library -swift-version 5 -target arm64-apple-macos14.0)
swiftc $TARGET "$SRC/GameLibrary.swift" "$SRC/GameSettings.swift" "$SRC/PerformanceView.swift" "$SRC/SnapshotsView.swift" \
  "$SRC/FocusHandoff.swift" "$SRC/EpicView.swift" "$SRC/Setup.swift" "$SRC/Extras.swift" "$SRC/Tools.swift" "$SRC/Config.swift" "$SRC/HomeView.swift" -o "$OUT/GameLibrary"
swiftc $TARGET "$SRC/PerfOverlay.swift" "$SRC/FocusHandoff.swift" "$SRC/Config.swift" -o "$OUT/PerfOverlay"
swiftc $TARGET "$SRC/PlayLauncher.swift" "$SRC/FocusHandoff.swift" "$SRC/Config.swift" -o "$OUT/PlayLauncher"
swiftc -O "$SRC/make-icon.swift" -o "$OUT/make-icon"
"$OUT/make-icon" "$OUT/icon1024.png"
mkdir "$OUT/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$OUT/icon1024.png" --out "$OUT/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$OUT/icon1024.png" --out "$OUT/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$OUT/AppIcon.iconset" -o "$OUT/AppIcon.icns"

plist() {
  local f=$1; shift
  cat > "$f" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
  while (( $# >= 2 )); do plutil -replace "$1" -string "$2" "$f"; shift 2; done
}

APP="$OUT/stage/$NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/scripts"
cp "$OUT/GameLibrary" "$APP/Contents/MacOS/GameLibrary"
cp "$OUT/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$OUT/clean"/*.py "$OUT/clean/steam.sh" "$OUT/clean/steamlib.sh" "$OUT/clean/defaults.json" "$OUT/clean/engines.json" "$APP/Contents/Resources/scripts/"
cp -R "$OUT/clean/profiles" "$APP/Contents/Resources/scripts/profiles"
cp "$OUT/clean/LICENSE" "$APP/Contents/Resources/LICENSE"
chmod 755 "$APP/Contents/Resources/scripts/steam.sh"
plist "$APP/Contents/Info.plist" CFBundleName "$NAME" CFBundleDisplayName "$NAME" CFBundleIdentifier "$BID" \
  CFBundleExecutable GameLibrary CFBundleShortVersionString "$VERSION" CFBundleVersion "$VERSION" \
  LSApplicationCategoryType public.app-category.games
HELPER="$APP/Contents/Helpers/Performance Overlay.app"
mkdir -p "$HELPER/Contents/MacOS" "$HELPER/Contents/Resources"
cp "$OUT/PerfOverlay" "$HELPER/Contents/MacOS/PerfOverlay"
cp "$OUT/AppIcon.icns" "$HELPER/Contents/Resources/AppIcon.icns"
plist "$HELPER/Contents/Info.plist" CFBundleName "Performance Overlay" CFBundleIdentifier "$BID.overlay" \
  CFBundleExecutable PerfOverlay CFBundleShortVersionString "$VERSION" CFBundleVersion "$VERSION"
plutil -replace LSUIElement -bool true "$HELPER/Contents/Info.plist"
codesign --force -s - "$HELPER"
TPL="$APP/Contents/Helpers/Play Launcher.app"
mkdir -p "$TPL/Contents/MacOS" "$TPL/Contents/Resources"
cp "$OUT/PlayLauncher" "$TPL/Contents/MacOS/PlayLauncher"
cp "$OUT/AppIcon.icns" "$TPL/Contents/Resources/AppIcon.icns"
plist "$TPL/Contents/Info.plist" CFBundleName "Play Launcher" CFBundleDisplayName "Play Launcher" CFBundleIdentifier "$BID.launcher" \
  CFBundleExecutable PlayLauncher CFBundleShortVersionString "$VERSION" CFBundleVersion "$VERSION"
codesign --force -s - "$TPL"
codesign --force --deep -s - "$APP"
codesign --verify --deep --strict "$APP"

cp "$SRC/release/How to open.txt" "$OUT/stage/How to open.txt"
ln -s /Applications "$OUT/stage/Applications"
mkdir -p "$DEST_DIR"
DMG="$DEST_DIR/${NAME// /-}-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -quiet -volname "$NAME" -srcfolder "$OUT/stage" -fs HFS+ -format UDZO -ov "$DMG"
if grep -rIl -E "/Users/[^/\"' ]+|@icloud|@gmail" "$OUT/stage" >/dev/null 2>&1; then
  print -r -- "make-dmg.sh: personal data found in the app; DMG not trusted" >&2; rm -f "$DMG"; exit 1
fi
print -r -- "built $DMG ($(du -h "$DMG" | cut -f1)), sha256 $(shasum -a 256 "$DMG" | cut -d' ' -f1)"
