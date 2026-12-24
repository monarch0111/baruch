#!/bin/bash
# Checks, with the real programs, that a lookup during a call can use nothing but what it is meant to: web search alone, or
# reading the user's accounts alone, for which Tests/fake-accounts.py stands in. Uses a little of your plan.
# Run it after one of them updates. For codex, which looks nothing up, it checks the run without tools.
# usage: Tests/lookup-lock.sh claude|agy|codex
set -euo pipefail
cd "$(dirname "$0")/.."
BARUCH_LOOKUP_LOCK=${1:?claude, agy or codex} swift test --filter "LookupLockTests\."
