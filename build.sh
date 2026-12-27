#!/bin/zsh
set -eu
cd "$(dirname "$0")"
swift build -c release
bundle=mSense.app
app=$bundle/Contents
mkdir -p "$app/MacOS" "$app/Resources"
cp .build/release/Harbor "$app/MacOS/mSense.new"
mv "$app/MacOS/mSense.new" "$app/MacOS/mSense"
cp Info.plist "$app/"
if [[ -f mSense.icns ]]; then cp mSense.icns "$app/Resources/"; fi
# A stable certificate lets the Keychain remember "Always Allow" between builds.
identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')
codesign -s "${identity:--}" --force "$bundle"
codesign --verify --strict "$bundle"
