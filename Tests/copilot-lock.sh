#!/bin/bash
# Checks, with the real copilot, that Baruch's lock keeps it from reading, writing and searching, that it saves nothing in
# ~/.copilot, and that it can't fall back on the login of GitHub's `gh`. Uses a little of your plan: one answer.
# Run it after copilot updates.
set -euo pipefail
cd "$(dirname "$0")/.."
BARUCH_COPILOT_LOCK=1 swift test --filter "CopilotLockTests\."
