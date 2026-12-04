#!/bin/bash
# Builds CarDeck.ipa. Needs macOS with Xcode (or the included GitHub Actions workflow).
set -euxo pipefail
cd "$(dirname "$0")"
APP=build/Payload/CarDeck.app
rm -rf build CarDeck.ipa
mkdir -p "$APP"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)
echo "SDK: $SDK"

# Compile with no module cache (slow on a fresh runner) and no codesign step that can wait on the keychain.
xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=15.0 -isysroot "$SDK" \
  -fobjc-arc -fno-modules -O1 \
  -framework UIKit -framework WebKit -framework AVFoundation -framework CoreMedia \
  -framework MediaPlayer -framework Security -framework Foundation \
  src/main.m -o "$APP/CarDeck"

cp Info.plist "$APP/"
cp www/index.html "$APP/"

# TrollStore and AppSync re-sign the app, so a pseudo-signature with entitlements is enough.
if command -v ldid >/dev/null 2>&1; then
  ldid -Sentitlements.plist "$APP/CarDeck"
else
  codesign --force --sign - --entitlements entitlements.plist "$APP/CarDeck"
fi

(cd build && zip -qry ../CarDeck.ipa Payload)
ls -l CarDeck.ipa
echo "Built CarDeck.ipa"

