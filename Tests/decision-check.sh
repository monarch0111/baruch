#!/bin/bash
# Checks with the real program how a small model chooses where to look things up during a call: in the files, the accounts, on
# the web or not at all. The calls and files are made up, in Tests/BaruchNotesTests/DecisionCases.swift. One request each.
# Run it after changing the words of that choice, or to try another small model. Tune on "tune", then judge on "held".
# usage: Tests/decision-check.sh all|tune|held|<case>,<case>... [model, default haiku] [provider, default claude]
#        Only Claude Code takes the model; the others use theirs.
set -euo pipefail
cd "$(dirname "$0")/.."
export BARUCH_DECISIONS=${1:?all, tune, held or the names of cases}
if [ -n "${2:-}" ]; then export BARUCH_DECISIONS_MODEL=$2; fi
if [ -n "${3:-}" ]; then export BARUCH_DECISIONS_PROVIDER=$3; fi
swift test --filter "DecisionCheck\." 2>&1 | grep -E "^DECISION|error:|✘|Test run with"
