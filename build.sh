#!/bin/bash
# Builds build/Baruch.app. A stable signature keeps macOS permissions between builds.
# SIGN_IDENTITY chooses the certificate; VERSION and BUILD set the version. release.sh makes the one to publish.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release --product Baruch
app=build/Baruch.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Licenses"
cp .build/release/Baruch "$app/Contents/MacOS/"
cp App/Info.plist "$app/Contents/"
cp App/AppIcon.icns "$app/Contents/Resources/"
cp LICENSE "$app/Contents/Resources/Licenses/Baruch.txt"
fluid=.build/checkouts/FluidAudio
cp "$fluid/LICENSE" "$app/Contents/Resources/Licenses/FluidAudio.txt"
cp -R "$fluid/ThirdPartyLicenses" "$app/Contents/Resources/Licenses/FluidAudio-ThirdParty"
chmod -R u+w "$app"
[ -z "${VERSION:-}" ] || plutil -replace CFBundleShortVersionString -string "$VERSION" "$app/Contents/Info.plist"
[ -z "${BUILD:-}" ] || plutil -replace CFBundleVersion -string "$BUILD" "$app/Contents/Info.plist"
identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
# Hardened as in a release, so what it forbids shows up here first. Only a release needs Apple's timestamp.
timestamp=--timestamp=none
[ -z "${RELEASE:-}" ] || timestamp=--timestamp
codesign --force --options runtime "$timestamp" --entitlements App/Baruch.entitlements --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
echo "Built $PWD/$app"
