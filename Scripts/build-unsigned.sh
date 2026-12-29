#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
command -v xcodebuild >/dev/null || { echo "macOS/Xcode required" >&2; exit 1; }
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version
python3 Scripts/generate_project.py
mkdir -p dist .build/pack
xcodebuild -project FramePilot.xcodeproj -scheme FramePilot -configuration Release -destination 'generic/platform=iOS' -derivedDataPath .build/xcode CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
app=.build/xcode/Build/Products/Release-iphoneos/FramePilot.app
test -f "$app/FramePilot"
# Ensure an Intel host did not accidentally package a simulator binary.
xcrun lipo -verify_arch arm64 "$app/FramePilot"
xcrun vtool -arch arm64 -show-build "$app/FramePilot" | tee .build/pack/build-platform.txt
pack=$(mktemp -d .build/pack/ipa.XXXXXX)
mkdir -p "$pack/Payload"
ditto "$app" "$pack/Payload/FramePilot.app"
( cd "$pack"; zip -q -r FramePilot-unsigned.ipa Payload )
python3 Scripts/verify-ipa.py "$pack/FramePilot-unsigned.ipa"
mv "$pack/FramePilot-unsigned.ipa" dist/FramePilot-unsigned.ipa
echo "Unsigned IPA produced. Sign using your own authorized Apple developer account before installing."
