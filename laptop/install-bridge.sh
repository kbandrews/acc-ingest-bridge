#!/bin/bash
# Install the local ingest bridge (demo workaround for instances whose hermes-internal Hermes
# service has no cluster, so the cloud gateway cannot deliver agent data).
#
#   sudo ./accb install https://<instance>.service-now.com [--domains "a.com b.com"] [--no-parser]
#                                                          [--system-proxy]
#
# What it changes on this Mac (all reversed by: sudo ./accb uninstall):
#   1. /opt/sn-ingest-bridge/   bridge.py, its config, certificates, your ServiceNow login (root-only)
#   2. A local CA "SN Ingest Bridge Local CA" trusted in the System keychain. It is limited by a
#      name constraint to the gateway hostname only, and its private key is deleted right after use.
#   3. One /etc/hosts line pointing the gateway hostname at 127.0.0.1   (tagged "# sn-ingest-bridge")
#   4. LaunchDaemon com.sn.ingest-bridge: binds 127.0.0.1:443, then runs as _servicenow
#   5. Agent: GODEBUG=http2client=0 in com.sn.acc.plist (keeps /ingest on HTTP/1.1 so the bridge
#      can read it), and the AI proxy config files (ai_parser.json, ai-monitored-domains.json)
#      that the instance would normally deliver through Hermes.
#   6. Only with --system-proxy: the macOS auto-proxy setting (often reset by Zscaler; see README).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"
need_root

INSTANCE_URL="${1:-}"; shift || true
DOMAINS="$DEFAULT_DOMAINS"
PARSER_FLAG=""
SYSTEM_PROXY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --domains) DOMAINS="$2"; shift 2 ;;
    --no-parser) PARSER_FLAG="--no-parser"; shift ;;
    --system-proxy) SYSTEM_PROXY=1; shift ;;
    *) echo "Unknown option $1"; exit 1 ;;
  esac
done
valid_instance_url "$INSTANCE_URL" || {
  echo "Usage: sudo ./accb install https://<instance>.service-now.com [--domains \"a.com b.com\"] [--no-parser] [--system-proxy]"; exit 1; }
INSTANCE_URL="${INSTANCE_URL%/}"

echo "== 0/8 Pre-flight checks"
[ -x "$PY" ] || { echo "Python 3 from Xcode Command Line Tools not found at $PY. Install with: xcode-select --install"; exit 1; }
[ -x "$ACC_BIN" ] || { echo "Agent Client Collector is not installed. Run: sudo ./accb install-acc $INSTANCE_URL"; exit 1; }
wait_for_agent 30 || { echo "The agent (com.sn.acc) is not running. Check: sudo ./accb logs agent"; exit 1; }
GW=$(gateway_host)
[ -n "$GW" ] || { echo "No gateway in $GATEWAY_FILE. The agent must be installed in cloud mode (CONNECT_WITHOUT_MID). See README step 4."; exit 1; }
[ -f "$CLIENT_CERT" ] && [ -f "$CLIENT_KEY" ] || { echo "Agent client certificate not found under $ACC_CFG/cert/cnc. Has the agent registered?"; exit 1; }
if [ -d "$BRIDGE_DIR" ]; then echo "$BRIDGE_DIR already exists. Run: sudo ./accb uninstall   then try again."; exit 1; fi
if grep -q "sn-ingest-shim" /etc/hosts; then echo "An old sn-ingest-shim line is in /etc/hosts. Remove it first."; exit 1; fi
if grep -qF "$TAG" /etc/hosts; then echo "An old '$TAG' line is in /etc/hosts. Run: sudo ./accb uninstall"; exit 1; fi
echo "instance: $INSTANCE_URL"
echo "gateway:  $GW"

echo; echo "== 1/8 Resolving the real gateway (before /etc/hosts changes)"
IPS=$(dig +short "$GW" | grep -E '^[0-9.]+$' || true)
[ -n "$IPS" ] || { echo "Could not resolve $GW"; exit 1; }
echo "$IPS"

echo; echo "== 2/8 ServiceNow login the bridge uses to call the instance"
echo "Any internal user with access to the endpoint works (admin on a demo instance is fine)."
echo "It is stored root-only in $BRIDGE_DIR and deleted by 'accb uninstall'."
read -rp  "ServiceNow username: " SN_USER
read -rsp "ServiceNow password (hidden): " SN_PASS; echo
[ -n "$SN_USER" ] && [ -n "$SN_PASS" ] || { echo "Username and password are required."; exit 1; }

mkdir -p "$BRIDGE_DIR/backup" "$BRIDGE_DIR/certs"; chmod 755 "$BRIDGE_DIR"; chmod 700 "$BRIDGE_DIR/backup"
cp "$HERE/bridge.py" "$BRIDGE_DIR/bridge.py"; chmod 644 "$BRIDGE_DIR/bridge.py"
# Created with mode 600 from the start (never briefly world-readable).
SN_USER="$SN_USER" SN_PASS="$SN_PASS" "$PY" -c 'import json,os,sys
fd = os.open(sys.argv[1], os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w") as f: json.dump({"user": os.environ["SN_USER"], "password": os.environ["SN_PASS"]}, f)' "$BRIDGE_DIR/cred.json"
unset SN_PASS
IPS_JSON=$(printf '%s\n' $IPS | "$PY" -c 'import json,sys; print(json.dumps([l.strip() for l in sys.stdin if l.strip()]))')
cat > "$BRIDGE_DIR/config.json" <<EOF
{
  "listen_host": "127.0.0.1",
  "listen_port": 443,
  "run_as": "_servicenow",
  "instance_url": "$INSTANCE_URL",
  "bridge_path": "$BRIDGE_PATH",
  "cred_file": "$BRIDGE_DIR/cred.json",
  "gateway_host": "$GW",
  "gateway_ips": $IPS_JSON,
  "server_cert": "$BRIDGE_DIR/certs/gateway-leaf.pem",
  "server_key": "$BRIDGE_DIR/certs/gateway-leaf.key",
  "client_cert": "$CLIENT_CERT",
  "client_key": "$CLIENT_KEY"
}
EOF
chmod 644 "$BRIDGE_DIR/config.json"
: > "$BRIDGE_DIR/state.env"; chmod 600 "$BRIDGE_DIR/state.env"

echo "Checking the login against the instance endpoint (empty batch, creates nothing)..."
if ! "$PY" "$BRIDGE_DIR/bridge.py" "$BRIDGE_DIR/config.json" --selftest; then
  echo "The instance endpoint rejected the call. Check the username/password, and that instance/setup-instance.js"
  echo "created the endpoint (README step 2). Then run: sudo ./accb uninstall   and retry."
  exit 1
fi
# Download the AI proxy config files now (staged), so a login without read access to them fails
# here, before anything on the Mac is changed.
echo "Downloading the AI proxy config files from the instance (staged; placed in step 6)..."
if ! "$PY" "$BRIDGE_DIR/bridge.py" "$BRIDGE_DIR/config.json" --fetch-config "$BRIDGE_DIR/config-files.staged" --domains "$DOMAINS" $PARSER_FLAG; then
  echo "Could not read the config files with this login (it needs read access to sn_agent_configuration_file"
  echo "and its attachments; admin works). Run: sudo ./accb uninstall   and retry."
  exit 1
fi

echo; echo "== 3/8 Minting a local CA (name-constrained to $GW) and a gateway certificate"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
cat > "$W/ca.cnf" <<EOF
[req]
distinguished_name = dn
[dn]
[v3_ca]
basicConstraints = critical, CA:TRUE, pathlen:0
keyUsage = critical, keyCertSign, cRLSign
nameConstraints = critical, permitted;DNS:$GW
subjectKeyIdentifier = hash
EOF
cat > "$W/leaf.cnf" <<EOF
[v3_leaf]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = serverAuth
subjectAltName = DNS:$GW
authorityKeyIdentifier = keyid
EOF
# -sha256 everywhere: macOS's LibreSSL defaults to SHA-1, which the agent rejects.
openssl ecparam -name prime256v1 -genkey -noout -out "$W/ca.key" 2>/dev/null
openssl req -new -x509 -sha256 -key "$W/ca.key" -days 365 -config "$W/ca.cnf" -extensions v3_ca \
  -subj "/O=Local demo/CN=$LOCAL_CA_CN" -out "$BRIDGE_DIR/certs/local-ca.pem"
openssl ecparam -name prime256v1 -genkey -noout -out "$BRIDGE_DIR/certs/gateway-leaf.key" 2>/dev/null
openssl req -new -sha256 -key "$BRIDGE_DIR/certs/gateway-leaf.key" -subj "/CN=$GW" -out "$W/leaf.csr"
openssl x509 -req -sha256 -in "$W/leaf.csr" -CA "$BRIDGE_DIR/certs/local-ca.pem" -CAkey "$W/ca.key" \
  -set_serial "0x$(openssl rand -hex 12)" -days 365 -extfile "$W/leaf.cnf" -extensions v3_leaf \
  -out "$BRIDGE_DIR/certs/gateway-leaf.pem" 2>/dev/null
rm -P "$W/ca.key"   # CA key destroyed: nothing else can ever be signed by this CA
chmod 600 "$BRIDGE_DIR/certs/gateway-leaf.key"; chmod 644 "$BRIDGE_DIR/certs/"*.pem
openssl x509 -in "$BRIDGE_DIR/certs/local-ca.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g' > "$BRIDGE_DIR/certs/local-ca.sha1"
echo "Adding the local CA to the System keychain (macOS may show an approval dialog)..."
security add-trusted-cert -d -r trustRoot -p ssl -k /Library/Keychains/System.keychain "$BRIDGE_DIR/certs/local-ca.pem"
if security verify-cert -c "$BRIDGE_DIR/certs/gateway-leaf.pem" -p ssl -s "$GW" >/dev/null 2>&1; then
  echo "macOS trusts the bridge certificate for $GW"
else
  security verify-cert -c "$BRIDGE_DIR/certs/gateway-leaf.pem" -p ssl -s "$GW" || true
  echo "macOS does not trust the bridge certificate. Run: sudo ./accb uninstall"; exit 1
fi

echo; echo "== 4/8 Starting the bridge daemon"
cat > "$BRIDGE_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$BRIDGE_LABEL</string>
  <key>ProgramArguments</key><array>
    <string>$PY</string><string>$BRIDGE_DIR/bridge.py</string><string>$BRIDGE_DIR/config.json</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$BRIDGE_LOG</string>
  <key>StandardErrorPath</key><string>$BRIDGE_LOG</string>
</dict></plist>
EOF
chmod 644 "$BRIDGE_PLIST"
touch "$BRIDGE_LOG"; chmod 644 "$BRIDGE_LOG"
launchctl bootstrap system "$BRIDGE_PLIST"
sleep 3
tail -n 2 "$BRIDGE_LOG"
listening 127.0.0.1.443 || { echo "Bridge is not listening on 127.0.0.1:443; see $BRIDGE_LOG. Run: sudo ./accb uninstall"; exit 1; }

echo; echo "== 5/8 Pointing $GW at the bridge in /etc/hosts"
cp /etc/hosts "$BRIDGE_DIR/backup/hosts"
printf '\n127.0.0.1 %s %s\n' "$GW" "$TAG" >> /etc/hosts
dscacheutil -flushcache; killall -HUP mDNSResponder 2>/dev/null || true

echo; echo "== 6/8 AI proxy config files (normally delivered over Hermes)"
if [ -d "$CONFIG_FILES_DIR" ]; then
  cp -Rp "$CONFIG_FILES_DIR" "$BRIDGE_DIR/backup/config-files"
  echo "CONFIG_FILES_EXISTED=1" >> "$BRIDGE_DIR/state.env"
else
  echo "CONFIG_FILES_EXISTED=0" >> "$BRIDGE_DIR/state.env"
fi
if [ ! -d "$ACC_CFG/cache" ]; then
  mkdir -p "$ACC_CFG/cache"; chown _servicenow:_servicenow "$ACC_CFG/cache"
  echo "CACHE_DIR_CREATED=1" >> "$BRIDGE_DIR/state.env"
fi
mkdir -p "$CONFIG_FILES_DIR"
cp "$BRIDGE_DIR/config-files.staged/"*.json "$CONFIG_FILES_DIR/"
rm -rf "$BRIDGE_DIR/config-files.staged"
ls "$CONFIG_FILES_DIR"
chown -R _servicenow:_servicenow "$CONFIG_FILES_DIR"; chmod 755 "$CONFIG_FILES_DIR"; chmod 644 "$CONFIG_FILES_DIR"/*.json

echo; echo "== 7/8 Agent: keep /ingest on HTTP/1.1, then restart"
cp "$ACC_PLIST" "$BRIDGE_DIR/backup/com.sn.acc.plist"
/usr/libexec/PlistBuddy -c "Delete :EnvironmentVariables:GODEBUG" "$ACC_PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :EnvironmentVariables:GODEBUG string http2client=0" "$ACC_PLIST"
reload_agent || true
echo "Waiting for the agent..."
wait_for_agent 30 || echo "WARNING: the agent is not running yet; check: sudo ./accb logs agent"
sleep 15
if [ "$SYSTEM_PROXY" = "1" ]; then
  "$ACC_BIN" ai-proxy mechanism system-proxy set || true
  echo "SYSTEM_PROXY=1" >> "$BRIDGE_DIR/state.env"
fi

echo; echo "== 8/8 Checks"
echo "agent: $(agent_state)"
echo "-- domains the proxy will intercept (from its PAC file):"
curl -s --max-time 3 "http://127.0.0.1:$PROXY_PORT/proxy.pac" | grep -oE 'dnsDomainIs\(host, "[^"]+"' | sed 's/.*"\(.*\)"/  \1/' || true
echo "-- bridge log:"; tail -n 5 "$BRIDGE_LOG" || true
echo
echo "Installed. Look for 'POST /ingest ... ai-proxy-enabled-status -> instance HTTP 200' in the bridge log above"
echo "(it can take a minute; check with: ./accb status). Then, WITHOUT sudo:"
echo "  ./accb chrome          # opens a separate Chrome that goes through the AI proxy"
