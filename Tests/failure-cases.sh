#!/bin/bash
# End-to-end checks for calls that don't go to plan. Usage: Tests/failure-cases.sh
set -uo pipefail
cd "$(dirname "$0")/.."
Tests/build-fake-meeting.sh 2>/dev/null
script=Tests/scripts/english.txt
seconds=$(Tests/make-call-audio.sh "$script" english "$PWD/build/audio")
out=$PWD/build/failure-case.txt; app_id=local.baruch.fakemeeting; failed=0
start=$PWD/build/failure-start.txt
baruch() { perl -e 'alarm 120; exec @ARGV' open -g -n -W build/Baruch.app --args -test-app "$app_id" -test-mic "$PWD/build/audio/me.wav" -test-start-file "$start" -test-output "$out" "$@"; }
meeting() {
  rm -f "$out" "$start"; open -g -n build/FakeMeeting.app --args "$PWD/build/audio/them.wav" "$start"
  until meeting=$(pgrep -f "MacOS/FakeMeeting $PWD/build/audio/them.wav $start"); do sleep 0.2; done; sleep 2
}
trap 'kill "${meeting:-}" 2>/dev/null' EXIT
verdict() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2"; failed=1; fi; }

echo "== the meeting app is not running"
rm -f "$out"; app_id=local.baruch.missing baruch -test-seconds 5; cat "$out"
grep -q "ERROR: The meeting app is no longer running" "$out"; verdict $? "says the app is not running"

echo "== screen and system audio recording is not allowed"
# Simulated: the sandbox hides the permission service, so macOS reports "not allowed" without asking you.
rm -f "$out"
perl -e 'alarm 30; exec @ARGV' sandbox-exec -p '(version 1)(allow default)(deny mach-lookup (global-name "com.apple.tccd.system") (global-name "com.apple.tccd"))' \
  build/Baruch.app/Contents/MacOS/Baruch -test-app com.apple.finder -test-mic "$PWD/build/audio/me.wav" -test-output "$out" -test-seconds 5 2>/dev/null
cat "$out"; grep -q "ERROR: Baruch needs Screen & System Audio Recording" "$out"; verdict $? "says which permission is missing"

echo "== the meeting app quits mid-call"
meeting
(until [ -e "$start" ]; do sleep 0.2; done; sleep 13; kill "$meeting") &
baruch -test-seconds 60; took=$(($(date +%s) - $(cut -d. -f1 "$start"))); cat "$out"
grep -q "Them: Good morning" "$out" && grep -q "ERROR: The meeting app quit" "$out" && [ $took -lt 50 ]
verdict $? "keeps the transcript and stops by itself"

echo "== stop, then start again"
meeting
baruch -test-restart YES -test-seconds "$((seconds + 2))"; cat "$out"
Tests/check-transcript.sh "$script" "$out"; verdict $? "the second call works"
kill "$meeting" 2>/dev/null

echo "== Baruch quits while Whisper is running"
if [ -f "$HOME/Library/Application Support/Baruch/ggml-ivrit-turbo.bin" ] && command -v whisper-server >/dev/null; then
  for signal in normal TERM KILL; do
    meeting
    baruch -test-language hebrew -test-seconds "$([ $signal = normal ] && echo 3 || echo 60)" &
    until pid=$(pgrep -f "MacOS/Baruch -test-app.*-test-start-file $start"); do sleep 0.2; done
    server=""; for _ in $(seq 100); do
      shell=$(pgrep -P "$pid" sh); [ -z "$shell" ] || server=$(pgrep -P "$shell" whisper-server); [ -z "$server" ] || break; sleep 0.2
    done
    [ $signal = normal ] || { until [ -e "$start" ] || ! kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
      [ -e "$start" ] || { echo "FAIL: Baruch ended before it was listening: $(cat "$out")"; failed=1; }; sleep 3; kill -$signal "$pid" 2>/dev/null; }
    wait $!; sleep 3
    [ -n "$server" ] && ! kill -0 "$server" 2>/dev/null; verdict $? "no whisper-server left after quit ($signal), server was ${server:-never seen}"
    kill "$meeting" 2>/dev/null
  done
else echo "SKIP: the Hebrew model is not installed"; fi
exit $failed
