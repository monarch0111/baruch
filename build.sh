#!/bin/bash
# Builds build/Baruch.app. A stable signature keeps macOS permissions between builds.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release --product Baruch
app=build/Baruch.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp .build/release/Baruch "$app/Contents/MacOS/"
cp App/Info.plist "$app/Contents/"
mkdir -p "$app/Contents/Resources"
cp App/AppIcon.icns "$app/Contents/Resources/"
identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
codesign --force --sign "${identity:--}" "$app"
echo "Built $PWD/$app"
