#!/bin/bash
# Checks that macOS stops recording when Baruch ends, whatever Baruch was doing. Usage: Tests/clean-exit.sh
# A recording left behind keeps running inside macOS (replayd) after its app is gone, and logs an error for every
# sample it can't deliver. Those are counted before and after. A failed check leaves one behind for good, so don't
# loop this on a broken build. It opens Baruch about 30 times in 4 minutes, and macOS uses noticeable CPU after each
# launch (Shortcuts and Spotlight look for changed apps), so run it when nobody is using the Mac. Recordings by other apps that end badly meanwhile are counted too.
set -uo pipefail
cd "$(dirname "$0")/.."
Tests/build-fake-meeting.sh
Tests/make-call-audio.sh Tests/scripts/english.txt english "$PWD/build/audio" >/dev/null
tmp=$(mktemp -d); start=$tmp/start; failed=0; meeting=""; pids=()
trap 'kill $meeting ${pids[@]+"${pids[@]}"} 2>/dev/null; rm -rf "$tmp"' EXIT

abandoned() {
  /usr/bin/log show --last 4s --style compact --predicate 'process == "replayd" AND eventMessage CONTAINS "Client terminated the queue"' 2>/dev/null |
    grep -o 'remoteQueue=0x[0-9a-f]*' | sort -u
}
meeting() {
  rm -f "$start"; open -g -n build/FakeMeeting.app --args "$PWD/build/audio/them.wav" "$start"
  until meeting=$(pgrep -f "MacOS/FakeMeeting $PWD/build/audio/them.wav $start"); do sleep 0.1; done; sleep 2
}
baruch() {  # Starts Baruch and adds it to `pids`. Its output file is unique, so it can be found by it.
  local out=$tmp/out-${#pids[@]}-$RANDOM pid
  open -g -n build/Baruch.app --args -test-app local.baruch.fakemeeting -test-mic "$PWD/build/audio/me.wav" \
    -test-start-file "$start" -test-seconds 5 -test-output "$out" "$@"
  for _ in $(seq 100); do pid=$(pgrep -f "MacOS/Baruch .*$out") && break; sleep 0.05; done
  pids+=("$pid")
}
finish() {  # Waits for every Baruch to end, then compares. Usage: finish <what was tested>
  local alive=0 new
  for pid in "${pids[@]}"; do
    for _ in $(seq 120); do kill -0 "$pid" 2>/dev/null || continue 2; sleep 0.5; done; alive=1
  done
  sleep 5; abandoned > "$tmp/after"; new=$(comm -13 "$tmp/before" "$tmp/after" | wc -l | tr -d ' ')
  if [ "$new" = 0 ] && [ $alive = 0 ]; then echo "PASS: $1"; else echo "FAIL: $1: $new left behind, still running: $alive"; failed=1; fi
  cp "$tmp/after" "$tmp/before"; pids=()
}

meeting; abandoned > "$tmp/before"; echo "left behind before this test: $(wc -l < "$tmp/before" | tr -d ' ')"
for way in quit term; do for delay in 0 50 100 150; do
  baruch -test-exit $way -test-exit-delay $delay; finish "$way $delay ms into starting"
done; done
for wait in 0.2 0.5 0.8; do baruch; sleep $wait; kill "${pids[0]}"; finish "SIGTERM $wait s after launch"; done
for wait in 4.2 4.6 5; do baruch -test-restart YES; sleep $wait; kill "${pids[0]}"; finish "SIGTERM around stop and start again, $wait s"; done
for wait in 0.5 1 2; do baruch -test-language hebrew; sleep $wait; kill "${pids[0]}"; finish "SIGTERM $wait s into a Hebrew launch"; done
baruch; baruch; finish "two copies at once, both end normally"
baruch; baruch; sleep 3; kill "${pids[@]}"; finish "two copies at once, both get SIGTERM"
baruch; sleep 3; kill -KILL "${pids[0]}"; finish "SIGKILL while listening"
for wait in 0.8 1.1 4; do
  baruch; sleep $wait; kill "$meeting"; finish "the meeting app quits $wait s after Baruch's launch"; meeting
done
exit $failed
