#!/bin/bash
# End-to-end test: Baruch records a local WebRTC call in a browser window. No real call or microphone needed.
# Other sound from the same browser ends up in the transcript, so keep other tabs quiet.
# Usage: Tests/browser-call.sh <chrome|safari|webview>
#   chrome   a separate Chrome with a temporary profile that allows autoplay
#   safari   a new window in your Safari; click "Join call" if Safari blocks autoplay
#   webview  the page in the fake meeting app, which uses the same web engine as Safari
set -euo pipefail
cd "$(dirname "$0")/.."
browser=${1:-chrome}; language=english; script=Tests/scripts/$language.txt
[ "$browser" != webview ] || Tests/build-fake-meeting.sh
seconds=$(Tests/make-call-audio.sh "$script" "$language" "$PWD/build/audio")
tmp=$(mktemp -d); pids=()
finish() { for p in ${pids[@]+"${pids[@]}"}; do kill "$p" 2>/dev/null && wait "$p" 2>/dev/null || true; done; sleep 1; rm -rf "$tmp" 2>/dev/null || true; }
trap finish EXIT

/usr/bin/python3 -u Tests/web-call-server.py "$PWD" "$tmp" &
pids+=($!)
until [ -s "$tmp/port" ]; do sleep 0.1; done
url="http://127.0.0.1:$(cat "$tmp/port")/"

case $browser in
  chrome) id=com.google.Chrome
    # Started with "open": macOS credits the sound of an app started from a shell to the terminal.
    open -g -n -a "Google Chrome" --args --user-data-dir="$tmp/profile" --no-first-run --no-default-browser-check \
      --autoplay-policy=no-user-gesture-required --disable-features=WebRtcHideLocalIpsWithMdns \
      --allow-loopback-in-peer-connection --new-window "$url"
    until pid=$(pgrep -f "MacOS/Google Chrome --user-data-dir=$tmp/profile"); do sleep 0.1; done
    pids+=($pid) ;;
  safari) id=com.apple.Safari; open -g -a Safari "$url" ;;
  webview) id=local.baruch.fakemeeting
    open -g -n build/FakeMeeting.app --args "$url"
    until pid=$(pgrep -f "MacOS/FakeMeeting $url"); do sleep 0.1; done
    pids+=($pid) ;;
esac
for _ in $(seq 600); do [ ! -e "$tmp/ready" ] || break; sleep 0.1; done
[ -e "$tmp/ready" ] || { echo "FAIL: the page did not start its call"; exit 1; }
out="$PWD/build/browser-call-$browser.txt"; rm -f "$out"
open -g -n -W build/Baruch.app --args -test-app "$id" -test-language "$language" \
  -test-mic "$PWD/build/audio/me.wav" -test-start-file "$tmp/start" -test-seconds "$((seconds + 2))" -test-output "$out"
cat "$out"
Tests/check-transcript.sh "$script" "$out"
