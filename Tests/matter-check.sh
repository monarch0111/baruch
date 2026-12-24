#!/bin/bash
# Checks with the real program how Sonnet, or the model in BARUCH_MATTERS_MODEL, tells whether a call has a history in the user's accounts worth looking up
# without being asked. The calls are made up, in Tests/BaruchNotesTests/MatterCases.swift. One short request each, and nothing
# is looked up. A line with "---" in a case starts another check, which gets only the summary of the one before. Run it after changing the words of that choice. Tune on "tune", then judge on "held".
# With BARUCH_MATTERS_FILE=cases.json it takes the cases from there instead.
# usage: Tests/matter-check.sh all|tune|held|<case>,<case>...
set -euo pipefail
cd "$(dirname "$0")/.."
export BARUCH_MATTERS=${1:?all, tune, held or the names of cases}
swift test --filter "MatterCheck\." 2>&1 | grep -E "^MATTER|error:|✘|Test run with"
