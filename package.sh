#!/bin/zsh
# Makes "build/Drive Player.dmg", the file people download. Usage: ./package.sh
# RCLONE=<path>      the rclone to put inside (default: the one installed on this Mac)
# GOOGLE_KEY=<path>  a Google "Desktop app" key file, so users only have to press Sign In
# SIGN_AS=<name>     a Developer ID certificate; without it the app is not signed by a known developer
set -e
cd "$(dirname "$0")"; ./build.sh
A="build/Drive Player.app"; R=${RCLONE:-$(command -v rclone)}; R=${R:A}
[ -x "$R" ] || { echo "rclone was not found"; exit 1; }
mkdir -p "$A/Contents/Helpers"; cp "$R" "$A/Contents/Helpers/rclone"; chmod 755 "$A/Contents/Helpers/rclone"
cp licenses/rclone.txt "$A/Contents/Resources/rclone-license.txt"
[ -n "$GOOGLE_KEY" ] && cp "$GOOGLE_KEY" "$A/Contents/Resources/google.json"
# The app needs at least the macOS that its rclone needs.
need=$(otool -l "$R" | awk '/LC_BUILD_VERSION/{f=1} f&&/minos/{print $2;exit}'); have=$(plutil -extract LSMinimumSystemVersion raw Info.plist)
top=$(printf '%s\n%s\n' "${need:-0}" "$have" | sort -V | tail -1); plutil -replace LSMinimumSystemVersion -string "$top" "$A/Contents/Info.plist"
O=(); [ -n "$SIGN_AS" ] && O=(--options runtime --timestamp)
codesign --force $O -s "${SIGN_AS:--}" "$A/Contents/Helpers/rclone"
codesign --force $O -s "${SIGN_AS:--}" "$A"; codesign --verify --deep --strict "$A"
T=$(mktemp -d); ditto "$A" "$T/Drive Player.app"; ln -s /Applications "$T/Applications"
# The size is given, because hdiutil's own guess can be too small. Empty space is not part of the finished file.
size=$(( $(find "$T" -type f -print0 | xargs -0 stat -f %z | awk '{s+=$1} END {print int(s/1048576)}') * 3 / 2 + 40 ))
hdiutil create -quiet -ov -size ${size}m -volname "Drive Player" -srcfolder "$T" -format UDZO "build/Drive Player.dmg" || { echo "the disk image could not be made"; exit 1; }
echo "made build/Drive Player.dmg for macOS $top or later"
