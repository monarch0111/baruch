#!/bin/bash
# Opens a practice call with an AI companion in your browser. Stop it with Ctrl-C.
# Usage: practice/start.sh [port]
set -euo pipefail
cd "$(dirname "$0")/.."
port=${1:-8765}
swift build -c release --product transcribe-file
(sleep 1; open -a "Google Chrome" "http://127.0.0.1:$port/" || open "http://127.0.0.1:$port/") &
exec python3 practice/server.py "$PWD" "$port"
