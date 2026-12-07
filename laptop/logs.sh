#!/bin/bash
# Show logs (secrets scrubbed).
#   ./accb logs bridge [-f]        the bridge: every /ingest post and its instance answer (no sudo needed)
#   sudo ./accb logs proxy [-f]    the AI proxy (ai_proxy.log): interception, detection, debug lines
#   sudo ./accb logs agent [-f]    the agent (acc.log): registration, gateway connection, ingest sender
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

WHICH="${1:-bridge}"; FOLLOW="${2:-}"
case "$WHICH" in
  bridge) FILE="$BRIDGE_LOG" ;;
  proxy)  need_root; FILE="$ACC_LOGDIR/ai_proxy.log" ;;
  agent)  need_root; FILE="$ACC_LOGDIR/acc.log" ;;
  *) echo "Usage: ./accb logs bridge|proxy|agent [-f]"; exit 1 ;;
esac
[ -f "$FILE" ] || { echo "No log at $FILE"; exit 1; }
if [ "$FOLLOW" = "-f" ]; then
  tail -n 40 -f "$FILE" | scrub
else
  tail -n 60 "$FILE" | scrub
fi
