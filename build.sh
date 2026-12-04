#!/bin/bash
# Builds CarDeck.ipa. Needs macOS with Xcode (or the included GitHub Actions workflow).
set -euo pipefail
cd "$(dirname "$0")"
APP=build/Payload/CarDeck.app
rm -rf build CarDeck.ipa
mkdir -p "$APP"
xcrun -sdk iphoneos clang -arch arm64 -miphoneos-version-min=15.0 -fobjc-arc -fmodules -O2 \
  -framework UIKit -framework WebKit -framework AVFoundation -framework CoreMedia \
  -framework MediaPlayer -framework Security -framework Foundation \
  src/main.m -o "$APP/CarDeck"
cp Info.plist "$APP/"
cp www/index.html "$APP/"
codesign --force --sign - --entitlements entitlements.plist "$APP"
(cd build && zip -qry ../CarDeck.ipa Payload)
echo "Built CarDeck.ipa"
