#!/bin/bash
# Opens a practice call with an AI companion in your browser. Stop it with Ctrl-C.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product transcribe-file
exec python3 practice/server.py "$PWD" --open "$@"
