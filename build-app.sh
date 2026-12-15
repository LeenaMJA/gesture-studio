#!/bin/zsh
set -euo pipefail

root=${0:A:h}
build="$root/build"
# Stage outside the workspace so File Provider metadata cannot interfere with signing.
stage=$(/usr/bin/mktemp -d /private/tmp/gesture-studio-build.XXXXXX)
trap 'rm -rf -- "$stage"' EXIT
bundle="$stage/Gesture Studio.app"
contents="$bundle/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" "$build/swift-cache"

xcrun swiftc \
  -swift-version 5 \
  -target arm64-apple-macos15.0 \
  -module-name GestureStudio \
  -module-cache-path "$build/swift-cache" \
  -import-objc-header "$root/Sources/AudioAtomics.h" \
  -O -whole-module-optimization \
  "$root"/Sources/*.swift \
  -o "$contents/MacOS/GestureStudio"

cp "$root/Resources/Info.plist" "$contents/Info.plist"
cp "$root/Resources/GestureStudio.icns" "$contents/Resources/"
cp "$root/Resources/Demo Song.wav" "$root/Resources/Demo Lead.wav" \
   "$root/Resources/Demo Backing.wav" "$root/Resources/Demo Credits.txt" "$contents/Resources/"

/usr/bin/codesign --force --sign - --options runtime \
  --entitlements "$root/Resources/Entitlements.plist" "$bundle"
/usr/bin/codesign --verify --strict --verbose=2 "$bundle"
/usr/bin/ditto -c -k --norsrc --keepParent "$bundle" "$stage/Gesture Studio.zip"
/usr/bin/unzip -tq "$stage/Gesture Studio.zip"

rm -rf -- "$build/Gesture Studio.app"
/usr/bin/ditto --norsrc "$bundle" "$build/Gesture Studio.app"
mv -f "$stage/Gesture Studio.zip" "$build/Gesture Studio.zip"
