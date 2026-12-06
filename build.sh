#!/bin/bash
# 在 macOS runner（自带 Xcode）上编译 iOS arm64 dylib
set -e
echo "== Xcode =="
xcodebuild -version
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
echo "SDK: $SDK"

echo "== 编译 =="
xcrun --sdk iphoneos clang \
  -arch arm64 \
  -miphoneos-version-min=15.0 \
  -isysroot "$SDK" \
  -dynamiclib -fobjc-arc -O2 \
  -fvisibility=hidden \
  -o StandChillowF1.dylib \
  src/main.m \
  -framework Foundation -framework UIKit

echo "== ad-hoc 签名 =="
codesign -f -s - --timestamp=none StandChillowF1.dylib || true
codesign -dv StandChillowF1.dylib 2>&1 | head -5

echo "== 产物 =="
ls -la StandChillowF1.dylib
file StandChillowF1.dylib
