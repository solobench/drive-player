#!/bin/zsh
# Builds Drive Player.app into ./build. Usage: ./build.sh
set -e
cd "$(dirname "$0")"; A="build/Drive Player.app"; rm -rf "$A"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
swiftc -O -swift-version 5 -parse-as-library -module-name DrivePlayer -target arm64-apple-macosx26.0 -o "$A/Contents/MacOS/DrivePlayer" Sources/*.swift
cp Info.plist "$A/Contents/"; cp tree.pl "$A/Contents/Resources/"; [ -f AppIcon.icns ] && cp AppIcon.icns "$A/Contents/Resources/"
codesign --force -s - "$A" 2>/dev/null; codesign -v "$A" && echo "built $A"
