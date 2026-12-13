#!/bin/zsh
set -e
SRC="${0:A:h}"
TOOLS="${SRC:h}"
VERSION=$(<"$TOOLS/VERSION")
OUT="$SRC/build"
usage() { print "usage: build.sh [--launcher ID [NAME] [ICON.icns]]" >&2; exit 2; }

ONE=()
if [[ $1 == --launcher ]]; then
  [[ $2 == <-> || $2 =~ '^epic-[A-Za-z0-9_.-]{1,80}$' ]] || usage
  ONE=("$2" "$3" "${4:+${4:A}}")
elif [[ -n $1 ]]; then
  usage
fi

if ! CFG_OUT=$(/usr/bin/python3 -I "$TOOLS/gamecfg.py" shell 2>&1); then print -r -- "build.sh: $CFG_OUT" >&2; exit 2; fi
eval "$CFG_OUT"; unset CFG_OUT
for p in $CFG_PROBLEMS; do print -r -- "warning (config): $p" >&2; done
mkdir -p "$OUT"

if [[ ! -f "$OUT/AppIcon.icns" ]]; then
  swiftc -O "$SRC/make-icon.swift" -o "$OUT/make-icon"
  "$OUT/make-icon" "$OUT/icon1024.png"
  rm -rf "$OUT/AppIcon.iconset"; mkdir "$OUT/AppIcon.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$OUT/icon1024.png" --out "$OUT/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$OUT/icon1024.png" --out "$OUT/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$OUT/AppIcon.iconset" -o "$OUT/AppIcon.icns"
fi

write_plist() {
  local f=$1; shift
  cat > "$f" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0</string>
  <key>CFBundleVersion</key><string>0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
  plutil -replace CFBundleShortVersionString -string "$VERSION" "$f"
  plutil -replace CFBundleVersion -string "$VERSION" "$f"
  while (( $# >= 2 )); do plutil -replace "$1" -string "$2" "$f"; shift 2; done
  plutil -lint -s "$f"
}

if (( ! $#ONE )); then
  APP="$CFG_LIBRARY_FOLDER/$CFG_LIBRARY_NAME.app"
  swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macos14.0 \
    "$SRC/GameLibrary.swift" "$SRC/GameSettings.swift" "$SRC/PerformanceView.swift" "$SRC/SnapshotsView.swift" \
    "$SRC/FocusHandoff.swift" "$SRC/EpicView.swift" "$SRC/Setup.swift" "$SRC/Extras.swift" "$SRC/Tools.swift" "$SRC/Config.swift" "$SRC/HomeView.swift" -o "$OUT/GameLibrary"
  DEST=$APP
  APP="$OUT/app/$CFG_LIBRARY_NAME.app"
  rm -rf "$APP"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  cp "$OUT/GameLibrary" "$APP/Contents/MacOS/GameLibrary"
  cp "$OUT/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
  write_plist "$APP/Contents/Info.plist" CFBundleName "$CFG_LIBRARY_NAME" CFBundleDisplayName "$CFG_LIBRARY_NAME" \
    CFBundleIdentifier "$CFG_LIBRARY_BUNDLE_ID" CFBundleExecutable GameLibrary \
    LSApplicationCategoryType public.app-category.games GameLibraryScripts "$TOOLS"
  swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macos14.0 \
    "$SRC/PerfOverlay.swift" "$SRC/FocusHandoff.swift" "$SRC/Config.swift" -o "$OUT/PerfOverlay"
  HELPER="$APP/Contents/Helpers/Performance Overlay.app"
  mkdir -p "$HELPER/Contents/MacOS" "$HELPER/Contents/Resources"
  cp "$OUT/PerfOverlay" "$HELPER/Contents/MacOS/PerfOverlay"
  cp "$OUT/AppIcon.icns" "$HELPER/Contents/Resources/AppIcon.icns"
  write_plist "$HELPER/Contents/Info.plist" CFBundleName "Performance Overlay" CFBundleDisplayName "Performance Overlay" \
    CFBundleIdentifier "$CFG_LIBRARY_BUNDLE_ID.overlay" CFBundleExecutable PerfOverlay GameLibraryScripts "$TOOLS"
  plutil -replace LSUIElement -bool true "$HELPER/Contents/Info.plist"
  codesign --force -s - "$HELPER"
  swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macos14.0 \
    "$SRC/PlayLauncher.swift" "$SRC/FocusHandoff.swift" "$SRC/Config.swift" -o "$OUT/PlayLauncher"
  TPL="$APP/Contents/Helpers/Play Launcher.app"
  mkdir -p "$TPL/Contents/MacOS" "$TPL/Contents/Resources"
  cp "$OUT/PlayLauncher" "$TPL/Contents/MacOS/PlayLauncher"
  cp "$OUT/AppIcon.icns" "$TPL/Contents/Resources/AppIcon.icns"
  write_plist "$TPL/Contents/Info.plist" CFBundleName "Play Launcher" CFBundleDisplayName "Play Launcher" \
    CFBundleIdentifier "$CFG_LIBRARY_BUNDLE_ID.launcher" CFBundleExecutable PlayLauncher
  codesign --force -s - "$TPL"
  codesign --force --deep -s - "$APP"
  if [[ ! -e "$DEST" ]] || [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DEST/Contents/Info.plist" 2>/dev/null)" == "$CFG_LIBRARY_BUNDLE_ID" ]]; then
    mkdir -p "$CFG_LIBRARY_FOLDER"
    rm -rf "$DEST"
    ditto "$APP" "$DEST"
    touch "$DEST"
    echo "built $DEST"
  else
    echo "built $APP ($CFG_LIBRARY_FOLDER has a different \"$CFG_LIBRARY_NAME.app\"; not replaced. Change library.name or library.folder in the config.)" >&2
    exit 1
  fi
fi

build_launcher() {
  local id=$1 name=$2 icon=$3 bid=$4 folder=${5:-$HOME/Desktop}
  [[ -n $name ]] || name=$(/usr/bin/python3 -I "$TOOLS/gamecfg.py" game-name "$id") || name=$id
  [[ -n $bid ]] || bid="$CFG_LIBRARY_BUNDLE_ID.launcher.$id"
  local file="${name//\//-}.app"
  local built="$OUT/launchers/$file" dest="$folder/$file"
  if [[ -n $icon && ! -f $icon ]]; then print -r -- "warning: icon $icon not found; using the Game Library icon" >&2; icon=; fi
  rm -rf "$built"
  mkdir -p "$built/Contents/MacOS" "$built/Contents/Resources"
  cp "$OUT/PlayLauncher" "$built/Contents/MacOS/PlayLauncher"
  cp "${icon:-$OUT/AppIcon.icns}" "$built/Contents/Resources/AppIcon.icns"
  write_plist "$built/Contents/Info.plist" CFBundleName "$name" CFBundleDisplayName "$name" \
    CFBundleIdentifier "$bid" CFBundleExecutable PlayLauncher GameAppID "$id" GameLibraryScripts "$TOOLS"
  codesign --force -s - "$built"
  if [[ ! -e "$dest" ]] || [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$dest/Contents/Info.plist" 2>/dev/null)" == "$bid" ]]; then
    mkdir -p "$folder"
    rm -rf "$dest"
    ditto "$built" "$dest"
    touch "$dest"
    echo "built $dest ($id)"
  else
    echo "built $built ($folder has a different \"$file\"; not replaced)"
  fi
}

typeset -a LAUNCHERS
if (( $#ONE )); then
  LAUNCHERS=("${ONE[1]}"$'\t'"${ONE[2]}"$'\t'"$CFG_LIBRARY_BUNDLE_ID.launcher.${ONE[1]}"$'\t'"${ONE[3]}"$'\t'"$HOME/Desktop")
else
  LAUNCHERS=("${(@f)$(/usr/bin/python3 -I "$TOOLS/gamecfg.py" launchers)}")
fi
LAUNCHERS=(${LAUNCHERS:#})
if (( $#LAUNCHERS )); then
  swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macos14.0 \
    "$SRC/PlayLauncher.swift" "$SRC/FocusHandoff.swift" "$SRC/Config.swift" -o "$OUT/PlayLauncher"
  for l in $LAUNCHERS; do
    f=("${(@ps:\t:)l}")
    build_launcher "${f[1]}" "${f[2]}" "${f[4]}" "${f[3]}" "${f[5]}"
  done
else
  echo "no Desktop launchers in the config (\"launchers\"); none built"
fi
