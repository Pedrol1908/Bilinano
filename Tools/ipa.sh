#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
sdk=$(xcrun --sdk iphoneos --show-sdk-version)
test "${sdk%%.*}" -ge 27 || { echo "Requires iOS 27+ SDK"; exit 1; }
mkdir -p build
xcrun swiftc -swift-version 5 -O -whole-module-optimization iOS/TimedDanmakuPolicy.swift Tests/TimedDanmakuBench.swift -o build/test-danmaku
build/test-danmaku
xcrun swiftc -swift-version 5 -O -whole-module-optimization iOS/Generated.swift iOS/SurfaceOutputPolicy.swift Tests/SurfaceBench.swift -o build/test-surface
build/test-surface
xcodebuild -project BiliPai.xcodeproj -scheme BiliPai -configuration Release \
  -destination 'generic/platform=iOS' -sdk iphoneos -derivedDataPath build/device \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
work=$(mktemp -d "$PWD/build/export.XXXXXX")
mkdir -p "$work/Payload"
app="$work/Payload/BiliPai.app"
ditto build/device/Build/Products/Release-iphoneos/BiliPai.app "$app"
lipo "$app/BiliPai" -verify_arch arm64
vtool -show-build "$app/BiliPai"
plist="$app/Info.plist"
test "$(plutil -extract DTSDKName raw "$plist")" = "iphoneos$sdk"
test "$(plutil -extract DTPlatformName raw "$plist")" = "iphoneos"
test -s "$app/LICENSE" && test -s "$app/NOTICE.md"
test -s "$app/Assets.car"
plutil -p "$plist"
(cd "$work" && zip -qr BiliPai-unsigned.ipa Payload)
cp "$work/BiliPai-unsigned.ipa" build/
(cd build && unzip -tq BiliPai-unsigned.ipa && shasum -a 256 BiliPai-unsigned.ipa > SHA256SUMS)
cat build/SHA256SUMS
