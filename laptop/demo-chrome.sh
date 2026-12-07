#!/bin/bash
# A separate Chrome (own profile) whose traffic all goes through the AI proxy on 127.0.0.1:19280.
# Your normal Chrome is not touched. The proxy only decrypts the monitored AI sites; everything
# else passes through it untouched.
#
#   ./accb chrome [start] [URL]   (re)open the demo Chrome, optionally at URL
#   ./accb chrome stop            close only the demo Chrome
#   ./accb chrome status          show whether it is running with the proxy, and its connections
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"
need_not_root

PROFILE="${ACCB_CHROME_PROFILE:-$HOME/chrome-aict-demo}"
CHROME_APP="${ACCB_CHROME_APP:-Google Chrome}"

pids() { pgrep -f -- "--user-data-dir=$PROFILE" 2>/dev/null; }
main_pid() { ps -axo pid=,command= | grep -F -- "--user-data-dir=$PROFILE" | grep -v -E "Helper|crashpad|grep" | awk '{print $1; exit}'; }

stop_chrome() {
  if [ -n "$(pids)" ]; then
    pkill -TERM -f -- "--user-data-dir=$PROFILE"
    for _ in $(seq 1 10); do [ -z "$(pids)" ] && break; sleep 1; done
    [ -n "$(pids)" ] && pkill -KILL -f -- "--user-data-dir=$PROFILE"
    echo "Demo Chrome closed."
  else
    echo "Demo Chrome is not running."
  fi
}

ACTION="${1:-start}"; URL_ARG="${2:-}"
case "$ACTION" in http://*|https://*) URL_ARG="$ACTION"; ACTION=start ;; esac

case "$ACTION" in
  start|open)
    URL="${URL_ARG:-https://chatgpt.com/}"
    curl -s --max-time 3 "http://127.0.0.1:$PROXY_PORT/proxy.pac" >/dev/null \
      || echo "WARNING: nothing answers on 127.0.0.1:$PROXY_PORT; is the agent running? (./accb status)"
    # Chrome hands a relaunch to an already-running copy and ignores new flags, so close it first.
    [ -n "$(pids)" ] && stop_chrome
    open -na "$CHROME_APP" --args --user-data-dir="$PROFILE" --proxy-server="http://127.0.0.1:$PROXY_PORT" \
      --no-first-run --no-default-browser-check "$URL"
    sleep 3
    if ps -axo command= | grep -F -- "--user-data-dir=$PROFILE" | grep -F -- "--proxy-server=" >/dev/null; then
      echo "Demo Chrome is running (pid $(main_pid)) with all traffic through the AI proxy."
      echo "Profile: $PROFILE. Sign in to ChatGPT there; logged-out ChatGPT is not captured (see README)."
    else
      echo "Demo Chrome did not start with the proxy flag. Try: ./accb chrome stop   then ./accb chrome"
    fi
    ;;
  stop|close) stop_chrome ;;
  status)
    P=$(main_pid)
    if [ -n "$P" ]; then
      echo "Demo Chrome running: pid $P"
      ps -o command= -p "$P" | grep -oE -- "--proxy-server=[^ ]+|--proxy-pac-url=[^ ]+" || echo "  WARNING: started without a proxy flag"
    else
      echo "Demo Chrome is not running. Start it with: ./accb chrome"
    fi
    echo "Connections to the AI proxy: $(netstat -an -p tcp 2>/dev/null | grep -c "127.0.0.1.$PROXY_PORT .*ESTABLISHED")"
    ;;
  *) echo "Usage: ./accb chrome [start [URL]|stop|status]"; exit 1 ;;
esac
