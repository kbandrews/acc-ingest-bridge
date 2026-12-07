#!/bin/bash
# AI proxy debug logging. Debug shows, per request, whether the proxy decrypted a site and whether
# a parser rule matched ("detection_no_match" means it did not).
#
#   sudo ./accb debug on          add ai-proxy-log-level: debug to acc.yml and restart the agent
#   sudo ./accb debug off         remove it and restart the agent
#   sudo ./accb debug collect     copy recent proxy/agent log lines to logs/ in this repo
#   sudo ./accb debug status
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"
need_root
REPO="$(cd "$HERE/.." && pwd)"

case "${1:-status}" in
  on)
    if grep -qF "$DEBUG_TAG" "$ACC_YML"; then echo "Debug logging is already on."; exit 0; fi
    { [ -n "$(tail -c1 "$ACC_YML")" ] && echo; echo "ai-proxy-log-level: debug $DEBUG_TAG"; } >> "$ACC_YML"
    restart_agent; wait_for_agent 30 || true; sleep 5
    echo "Debug logging on; agent: $(agent_state)."
    echo "Restarting the agent drops the demo Chrome's connections: reload the page before testing."
    ;;
  off)
    if remove_tagged_yml_lines "$DEBUG_TAG"; then
      restart_agent; wait_for_agent 30 || true
      echo "Debug logging off; agent: $(agent_state). Reload the page in the demo Chrome."
    else
      echo "Debug logging was not on."
    fi
    ;;
  collect)
    mkdir -p "$REPO/logs"
    OUT="$REPO/logs/acc-proxy-debug-$(date +%Y%m%d-%H%M%S).txt"
    {
      echo "=== ai_proxy.log (last 600 lines)"
      tail -n 600 "$ACC_LOGDIR/ai_proxy.log" 2>/dev/null || true
      echo; echo "=== acc.log AI proxy / ingest lines (last 80)"
      { grep -hiE "ai-proxy|ai proxy|ingest|user_sys_id|sender|gateway" "$ACC_LOGDIR/acc.log" 2>/dev/null || true; } | tail -n 80
      echo; echo "=== bridge log (last 40)"
      tail -n 40 "$BRIDGE_LOG" 2>/dev/null || true
    } | scrub > "$OUT"
    chmod 644 "$OUT"; [ -n "${SUDO_USER:-}" ] && chown "$SUDO_USER" "$OUT"
    echo "Wrote $OUT ($(wc -l < "$OUT" | tr -d ' ') lines). It may contain prompt text; it stays on this Mac."
    echo "Quick summary of what the proxy did per site:"
    grep -oE "host=[^ ]+ action=(mitm|tunnel)" "$OUT" | sort | uniq -c | sort -rn | head -15 || true
    grep -oE "\[detection_no_match\] \[[^]]+\] \[(GET|POST)\] \[[^]?]+" "$OUT" | sort | uniq -c | sort -rn | head -10 || true
    ;;
  status)
    if grep -qF "$DEBUG_TAG" "$ACC_YML"; then echo "Debug logging is ON."; else echo "Debug logging is off."; fi
    ;;
  *) echo "Usage: sudo ./accb debug on|off|collect|status"; exit 1 ;;
esac
