#!/bin/bash
# Meeting replay benchmark: plays real transcripts through the live notes and scores the answers' timing and use.
# usage: Tests/bench/run_replay.sh [transcript.txt ...]   (default: every transcript in Tests/bench/data/ami and interviews)
# A transcript may come with NAME-background.txt, and name the user in a "# Me: Name, role" header line.
# Env: JOBS (calls at once, default 4), SPEED (default 4), ARRIVAL (end), NOTES_ARGS (extra notes-demo options, e.g. --name "Sam Reyes").
# Writes Tests/bench/data/results/NAME.events.jsonl, NAME.log, NAME.score.txt and NAME.score.json. Uses your Claude plan.
set -euo pipefail
cd "$(dirname "$0")/../.."
SPEED=${SPEED:-4}
ARRIVAL=${ARRIVAL:-end}
RESULTS=Tests/bench/data/results
mkdir -p "$RESULTS"
swift build --product notes-demo >/dev/null
if [ $# -eq 0 ]; then
    set -- $(ls Tests/bench/data/ami/*.txt Tests/bench/data/interviews/*.txt 2>/dev/null | grep -v -- '-background.txt$')
fi
# Calls run side by side (JOBS at a time, default 4): each keeps its own real-time clock, so timing is unchanged.
replay() {
    transcript=$1
    name=$(basename "$transcript" .txt)
    extra=()
    # What the user wrote before the call: NAME-background.txt or NAME.background.txt next to the transcript.
    for background in "${transcript%.txt}-background.txt" "${transcript%.txt}.background.txt"; do
        if [ -f "$background" ]; then extra+=(--background "$background"); fi
    done
    # The user's name, from a "# Me: Name, ..." header line.
    me=$(sed -n 's/^# Me: \([^,(]*\).*/\1/p' "$transcript" | head -1 | sed 's/ *$//')
    if [ -n "$me" ]; then extra+=(--name "$me"); fi
    case "$name" in he-*|*-he-*) extra+=(--language hebrew) ;; esac
    # shellcheck disable=SC2086
    .build/debug/notes-demo "$transcript" --speed "$SPEED" --interval 60 --arrival "$ARRIVAL" --summary no \
        --events "$RESULTS/$name.events.jsonl" ${extra[@]+"${extra[@]}"} ${NOTES_ARGS:-} > "$RESULTS/$name.log" 2>&1
    python3 -I Tests/bench/score_replay.py "$transcript" "$RESULTS/$name.events.jsonl" --out "$RESULTS" | head -1
}
export -f replay
export SPEED ARRIVAL RESULTS NOTES_ARGS="${NOTES_ARGS:-}"
printf '%s\n' "$@" | xargs -P "${JOBS:-4}" -I{} bash -c 'replay "$1"' _ {}
