#!/bin/bash
# Builds build/FakeMeeting.app, the stand-in meeting app used by the tests.
set -euo pipefail
cd "$(dirname "$0")/.."
fake=build/FakeMeeting.app
swift build -c release --product FakeMeeting >/dev/null
rm -rf "$fake"; mkdir -p "$fake/Contents/MacOS"
cp .build/release/FakeMeeting "$fake/Contents/MacOS/"
sed -e 's/com.elashvili.baruch/local.baruch.fakemeeting/' -e 's/>Baruch</>FakeMeeting</g' App/Info.plist > "$fake/Contents/Info.plist"
codesign --force --sign - "$fake" 2>/dev/null
