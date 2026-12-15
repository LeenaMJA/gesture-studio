#!/bin/zsh
set -euo pipefail

root=${0:A:h}
build="$root/build/tests"
resources="$root/Resources"
mkdir -p "$build/cache"

if (( $# > 1 )) || { (( $# == 1 )) && [[ "$1" != --audio-smoke ]]; }; then
    print -u2 'Usage: ./test.sh [--audio-smoke]'
    exit 2
fi

xcrun swiftc \
    -swift-version 5 -target arm64-apple-macos15.0 \
    -module-name GestureStudio -module-cache-path "$build/cache" \
    -D GESTURE_STUDIO_TESTS -import-objc-header "$root/Sources/AudioAtomics.h" \
    -O -whole-module-optimization \
    "$root"/Sources/*.swift "$root"/Tests/*.swift \
    -o "$build/GestureStudioTests"

if (( $# == 0 )); then
    exec "$build/GestureStudioTests" --resources "$resources"
fi

# The running executable needs its own bundle to resolve the same demo assets as the app.
stage=$(/usr/bin/mktemp -d /private/tmp/gesture-studio-tests.XXXXXX)
trap 'rm -rf -- "$stage"' EXIT
bundle="$stage/Gesture Studio Tests.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources"
cp "$build/GestureStudioTests" "$bundle/MacOS/GestureStudio"
cp "$resources/Info.plist" "$bundle/Info.plist"
cp "$resources"/Demo\ *.wav "$bundle/Resources/"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier studio.gesture.vocal.tests' "$bundle/Info.plist"
/usr/bin/codesign --sign - "$stage/Gesture Studio Tests.app"
"$bundle/MacOS/GestureStudio" --resources "$resources" --audio-smoke
