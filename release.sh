#!/bin/bash
# Makes build/Baruch-<version>.dmg, signed and notarized for other Macs: ./release.sh 0.2
# Publishes nothing. Needs, once:
# - a "Developer ID Application" certificate: Xcode > Settings > Accounts > Manage Certificates
# - xcrun notarytool store-credentials baruch --apple-id <you> --team-id <team>   (asks for an app-specific password)
set -euo pipefail
cd "$(dirname "$0")"
version="${1:-}"
[[ "$version" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || { echo "usage: ./release.sh <version>, such as 0.2" >&2; exit 2; }
[ -z "$(git status --porcelain)" ] || { echo "Commit or stash your changes first, so the release matches a commit." >&2; exit 1; }
identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')}"
[ -n "$identity" ] || { echo "No Developer ID Application certificate in the keychain. See the top of this file." >&2; exit 1; }
profile="${NOTARY_PROFILE:-baruch}"
xcrun notarytool history --keychain-profile "$profile" >/dev/null || { echo "The notarization login \"$profile\" doesn't work. See the top of this file." >&2; exit 1; }

RELEASE=1 SIGN_IDENTITY="$identity" VERSION="$version" BUILD="$(git rev-list --count HEAD)" ./build.sh

dmg="build/Baruch-$version.dmg"
folder="$(mktemp -d)"
trap 'rm -rf "$folder"' EXIT
ditto build/Baruch.app "$folder/Baruch.app"
ln -s /Applications "$folder/Applications"
rm -f "$dmg"
hdiutil create -quiet -volname Baruch -srcfolder "$folder" -format UDZO "$dmg"
codesign --sign "$identity" --timestamp "$dmg"
# "submit --wait" can succeed for a refused app; stapling then fails, and "notarytool log <id>" says why.
xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature -v "$dmg"
spctl --assess --type execute -v build/Baruch.app
echo "Ready: $PWD/$dmg"
