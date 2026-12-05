#!/bin/bash -e
# Build this fork with the local signing identity and replace /Applications/LinearMouse.app.
# Keeps the release bundle ID so settings and the config file carry over.

cd "$(dirname "$0")/.."

rm -f Signing.xcconfig Version.xcconfig Release.xcconfig
./Scripts/configure-code-signing
./Scripts/configure-release
upstream=$(git describe --tags --abbrev=0 origin/main 2>/dev/null | sed 's/^v//')
echo "CURRENT_PROJECT_VERSION = ${upstream:-0.0.0}+fork.$(git rev-parse --short HEAD)" > Version.xcconfig

xcodebuild build -project LinearMouse.xcodeproj -scheme LinearMouse -configuration Release \
    -derivedDataPath build/DerivedData -quiet

app=build/DerivedData/Build/Products/Release/LinearMouse.app
codesign --verify --deep --strict "$app"

# Upstream updates are signed by another team and would replace this build.
defaults write com.lujjjh.LinearMouse SUEnableAutomaticChecks -bool false

pkill -x LinearMouse || true
rm -rf /Applications/LinearMouse.app
cp -R "$app" /Applications/
open -g -a /Applications/LinearMouse.app
echo "Installed $(defaults read /Applications/LinearMouse.app/Contents/Info.plist CFBundleShortVersionString)"
