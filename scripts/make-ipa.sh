#!/bin/bash
# 在本机 macOS + Xcode 上打 TrollStore 用的未签名 IPA。
# 前置：brew install xcodegen
set -euo pipefail
cd "$(dirname "$0")/.."

xcodegen generate

xcodebuild build \
  -project HiDeckHandset.xcodeproj \
  -scheme HiDeckHandset \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  ONLY_ACTIVE_ARCH=NO

APP=$(find build/Build/Products/Release-iphoneos -maxdepth 1 -name '*.app' | head -n 1)
test -n "$APP"
rm -rf Payload && mkdir Payload
cp -R "$APP" Payload/
zip -qry HiDeckHandset-unsigned.ipa Payload
rm -rf Payload

echo
echo "完成：HiDeckHandset-unsigned.ipa —— 传到 iPhone 后用 TrollStore 打开安装"
