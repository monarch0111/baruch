#!/bin/bash
# Checks, with the real agy, that Baruch's lock keeps it from reading, writing and searching. Uses a little of your plan.
# Run it after agy updates: agy 1.6.1 silently ignored an earlier form of the rules.
set -euo pipefail
cd "$(dirname "$0")/.."
BARUCH_AGY_LOCK=1 swift test --filter "AgyLockTests\."
