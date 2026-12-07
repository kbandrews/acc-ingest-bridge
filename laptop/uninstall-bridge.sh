#!/bin/bash
# Remove the local ingest bridge and put the agent back the way install-bridge.sh found it.
# The Agent Client Collector itself stays installed.
#
#   sudo ./accb uninstall [--keep-config-files]
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"
need_root
KEEP_CONFIG=0
[ "${1:-}" = "--keep-config-files" ] && KEEP_CONFIG=1

CONFIG_FILES_EXISTED=""
CACHE_DIR_CREATED=""
[ -f "$BRIDGE_DIR/state.env" ] && . "$BRIDGE_DIR/state.env"

echo "Stopping the bridge"
launchctl bootout "system/$BRIDGE_LABEL" 2>/dev/null || true
rm -f "$BRIDGE_PLIST"

echo "Removing the /etc/hosts line"
if grep -qE "# sn-ingest-bridge|# sn-ingest-shim" /etc/hosts; then
  cp /etc/hosts /etc/hosts.sn-ingest-bridge.bak
  grep -vE "# sn-ingest-bridge|# sn-ingest-shim" /etc/hosts.sn-ingest-bridge.bak > /etc/hosts
fi
dscacheutil -flushcache; killall -HUP mDNSResponder 2>/dev/null || true

echo "Removing the local CA from the System keychain"
if [ -f "$BRIDGE_DIR/certs/local-ca.pem" ]; then
  security remove-trusted-cert -d "$BRIDGE_DIR/certs/local-ca.pem" 2>/dev/null || true
fi
if [ -f "$BRIDGE_DIR/certs/local-ca.sha1" ]; then
  security delete-certificate -Z "$(cat "$BRIDGE_DIR/certs/local-ca.sha1")" /Library/Keychains/System.keychain >/dev/null 2>&1 || true
fi
# Catch any other copies (older installs, interrupted installs) by name.
n=0
while security find-certificate -c "$LOCAL_CA_CN" /Library/Keychains/System.keychain >/dev/null 2>&1 && [ $n -lt 10 ]; do
  security delete-certificate -c "$LOCAL_CA_CN" /Library/Keychains/System.keychain >/dev/null 2>&1 || break
  n=$((n + 1))
done
security find-certificate -c "$LOCAL_CA_CN" /Library/Keychains/System.keychain >/dev/null 2>&1 \
  && echo "  WARNING: '$LOCAL_CA_CN' is still in the System keychain; remove it in Keychain Access" \
  || echo "  removed"

echo "Restoring the agent's launchd plist"
if [ -f "$BRIDGE_DIR/backup/com.sn.acc.plist" ]; then
  cp "$BRIDGE_DIR/backup/com.sn.acc.plist" "$ACC_PLIST"
else
  /usr/libexec/PlistBuddy -c "Delete :EnvironmentVariables:GODEBUG" "$ACC_PLIST" 2>/dev/null || true
fi

echo "Removing tagged acc.yml lines (debug logging, old domain lists)"
remove_tagged_yml_lines "$DEBUG_TAG" && echo "  debug logging off"
remove_tagged_yml_lines "$TAG" && echo "  removed other bridge lines"

if [ "$KEEP_CONFIG" = "1" ]; then
  echo "Keeping the AI proxy config files in $CONFIG_FILES_DIR (--keep-config-files)"
elif [ "$CONFIG_FILES_EXISTED" = "1" ] && [ -d "$BRIDGE_DIR/backup/config-files" ]; then
  echo "Restoring the AI proxy config files that existed before install"
  rm -rf "$CONFIG_FILES_DIR"; cp -Rp "$BRIDGE_DIR/backup/config-files" "$CONFIG_FILES_DIR"
elif [ "$CONFIG_FILES_EXISTED" = "0" ]; then
  echo "Removing the AI proxy config files the bridge placed"
  rm -f "$CONFIG_FILES_DIR/ai_parser.json" "$CONFIG_FILES_DIR/ai-monitored-domains.json" "$CONFIG_FILES_DIR"/*.bak
  rmdir "$CONFIG_FILES_DIR" 2>/dev/null || true
  [ "$CACHE_DIR_CREATED" = "1" ] && rmdir "$ACC_CFG/cache" 2>/dev/null || true
else
  echo "No install record for the AI proxy config files; leaving $CONFIG_FILES_DIR as is."
fi

echo "Turning off any macOS auto-proxy pointing at the AI proxy"
"$ACC_BIN" ai-proxy mechanism system-proxy restore >/dev/null 2>&1 || true
networksetup -listallnetworkservices 2>/dev/null | tail -n +2 | sed 's/^\*//' | while read -r s; do
  if networksetup -getautoproxyurl "$s" 2>/dev/null | grep -q "127.0.0.1:$PROXY_PORT"; then
    networksetup -setautoproxystate "$s" off && echo "  auto-proxy off for $s"
  fi
done

echo "Restarting the agent"
if reload_agent && wait_for_agent 30; then echo "  agent running"; else echo "  WARNING: the agent is not running; check: sudo ./accb logs agent"; fi

echo "Deleting $BRIDGE_DIR (includes the stored ServiceNow login)"
rm -rf "$BRIDGE_DIR"
echo
echo "Done. The bridge log is kept at $BRIDGE_LOG."
echo "The agent is back on the real gateway (it will show HTTP 500 on ingest until Hermes is provisioned)."
echo "Close the demo Chrome with: ./accb chrome stop"
