#!/bin/bash
# One-screen health check of the whole laptop side. Works without sudo.
#   ./accb status
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

ok()   { printf '  [ OK ] %s\n' "$*"; }
bad()  { printf '  [FAIL] %s\n' "$*"; }
info() { printf '  [info] %s\n' "$*"; }

echo "Agent Client Collector"
if [ -x "$ACC_BIN" ]; then ok "installed: $("$ACC_BIN" version 2>/dev/null | head -1)"; else bad "not installed (sudo ./accb install-acc <instance-url>)"; fi
S=$(agent_state); [ "$S" = "running" ] && ok "service com.sn.acc running" || bad "service com.sn.acc state: ${S:-not loaded}"
GW=$(gateway_host); [ -n "$GW" ] && ok "cloud gateway: $GW" || bad "no gateway in $GATEWAY_FILE (agent not in cloud mode?)"
if /usr/libexec/PlistBuddy -c "Print :EnvironmentVariables:GODEBUG" "$ACC_PLIST" 2>/dev/null | grep -q http2client=0; then ok "agent keeps /ingest on HTTP/1.1"; else info "GODEBUG not set on the agent (bridge not installed?)"; fi

echo; echo "AI proxy"
PAC=$(curl -s --max-time 3 "http://127.0.0.1:$PROXY_PORT/proxy.pac" || true)
if [ -z "$PAC" ]; then bad "nothing answers on 127.0.0.1:$PROXY_PORT"
elif echo "$PAC" | grep -q "no domains configured"; then bad "proxy has no domain list (config files missing; reinstall the bridge)"
else ok "listening on 127.0.0.1:$PROXY_PORT, intercept list: $(echo "$PAC" | grep -oE 'dnsDomainIs\(host, "[^"]+"' | sed 's/.*"\(.*\)"/\1/' | tr '\n' ' ')"; fi
ISSUER=$(curl -s -o /dev/null -x "http://127.0.0.1:$PROXY_PORT" --max-time 15 -v https://chatgpt.com/ 2>&1 | sed -n 's/^\*  issuer: //p' | head -1)
case "$ISSUER" in
  *"AI Proxy CA"*) ok "decrypting chatgpt.com (issuer: $ISSUER)" ;;
  "") bad "could not fetch chatgpt.com through the proxy" ;;
  *) info "chatgpt.com through the proxy is NOT decrypted (issuer: $ISSUER)" ;;
esac

echo; echo "Ingest bridge"
if [ -f "$BRIDGE_PLIST" ]; then ok "LaunchDaemon $BRIDGE_LABEL installed"; else bad "bridge not installed (sudo ./accb install <instance-url>)"; fi
BS=$(launchctl print "system/$BRIDGE_LABEL" 2>/dev/null | awk -F' = ' '/^[[:space:]]*state = /{print $2; exit}')
[ "$BS" = "running" ] && ok "bridge daemon running" || bad "bridge daemon state: ${BS:-not loaded}"
listening 127.0.0.1.443 && ok "listening on 127.0.0.1:443" || bad "nothing listening on 127.0.0.1:443"
[ -n "$GW" ] && grep -qE "^127\.0\.0\.1[[:space:]]+$GW" /etc/hosts && ok "/etc/hosts sends $GW to the bridge" || bad "no /etc/hosts entry for the gateway"
security find-certificate -c "$LOCAL_CA_CN" /Library/Keychains/System.keychain >/dev/null 2>&1 && ok "local CA in System keychain" || bad "local CA missing from System keychain"
if [ -f "$BRIDGE_LOG" ]; then
  LAST_STATUS=$(grep "POST /ingest" "$BRIDGE_LOG" | grep "ai-proxy-enabled-status" | tail -1 | cut -c1-19)
  LAST_CONV=$(grep "POST /ingest" "$BRIDGE_LOG" | grep -v "ai-proxy-enabled-status" | tail -1)
  [ -n "$LAST_STATUS" ] && ok "last proxy status report delivered: $LAST_STATUS" || info "no proxy status report yet"
  if [ -n "$LAST_CONV" ]; then ok "last AI traffic delivered: $(echo "$LAST_CONV" | cut -c1-19) -> $(echo "$LAST_CONV" | grep -oE 'instance HTTP [0-9]+')"; else info "no AI traffic delivered yet"; fi
  ERR=$(grep "POST /ingest" "$BRIDGE_LOG" | grep -v "instance HTTP 200" | tail -1)
  [ -n "$ERR" ] && info "last failed post: $(echo "$ERR" | cut -c1-200)"
fi

echo; echo "Browser"
"$HERE/demo-chrome.sh" status 2>/dev/null | sed 's/^/  /' || true
SP=$(scutil --proxy 2>/dev/null | awk '/ProxyAutoConfigEnable/{print $3}')
info "macOS system auto-proxy: ${SP:-0} (normally 0 on Zscaler laptops; the demo Chrome does not need it)"
