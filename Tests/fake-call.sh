#!/bin/bash
# End-to-end test: Baruch records a fake meeting app. No real call or microphone needed.
# Usage: Tests/fake-call.sh [english|hebrew|hindi]
#    or: Tests/fake-call.sh <english|hebrew|hindi> <them audio> <me audio> <seconds>
set -euo pipefail
cd "$(dirname "$0")/.."
language=${1:-english}; script=""
if [ $# -ge 4 ]; then them=$(realpath "$2"); me=$(realpath "$3"); seconds=$4
else
  script=Tests/scripts/$language.txt
  seconds=$(Tests/make-call-audio.sh "$script" "$language" "$PWD/build/audio")
  them=$PWD/build/audio/them.wav; me=$PWD/build/audio/me.wav
fi
fake=build/FakeMeeting.app
Tests/build-fake-meeting.sh
out="$PWD/build/fake-call.txt"; rm -f "$out"
start="$PWD/build/fake-call-start.txt"; rm -f "$start"
open -g -n "$fake" --args "$them" "$start"
until pid=$(pgrep -f "MacOS/FakeMeeting $them $start"); do sleep 0.1; done
trap 'kill "$pid" 2>/dev/null' EXIT
sleep 2
open -g -n -W build/Baruch.app --args -test-app local.baruch.fakemeeting -test-language "$language" \
  -test-mic "$me" -test-start-file "$start" -test-seconds "$((seconds + 2))" -test-output "$out"
cat "$out"
[ -z "$script" ] || Tests/check-transcript.sh "$script" "$out"
