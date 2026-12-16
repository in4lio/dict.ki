#!/bin/zsh
# Keeps trying to install the already-built app until the iPhone is unlocked and reachable.
# Usage: scripts/install-when-unlocked.sh [hours, default 10]
cd "$(dirname "$0")/.."
HOURS="${1:-10}"
END=$(( $(date +%s) + HOURS * 3600 ))
while (( $(date +%s) < END )); do
  if OUT=$(scripts/install-on-iphone.sh --no-build 2>&1); then
    echo "INSTALLED at $(date '+%H:%M')"
    exit 0
  fi
  REASON=$(echo "$OUT" | grep -m1 -E "locked|not connected|unavailable|No paired|error" || echo "$OUT" | tail -1)
  echo "$(date '+%H:%M') not yet: $REASON" | cut -c1-160
  sleep 120
done
echo "GAVE UP after $HOURS h"
exit 1
