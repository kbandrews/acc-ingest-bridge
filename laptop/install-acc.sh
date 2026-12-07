#!/bin/bash
# Install (or reinstall) the Agent Client Collector with the AI proxy on this Mac, connected to
# your instance through ITOM Cloud Services (no MID server).
#
#   sudo ./accb install-acc https://<instance>.service-now.com [--gateway HOST:443] [--version 7.1.3]
#
# Before running: create a registration key on the instance (README step 3) and have its value
# ready. You paste it at a hidden prompt; it is never written to disk and is redacted from output.
# Any existing ACC install is MOVED (not deleted) into a backup folder printed below.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"
need_root

INSTANCE_URL="${1:-}"; shift || true
GATEWAY="itomcnc-prod-gateway-amer.sncapps.service-now.com:443"
TARGET_VERSION="7.1.3"
while [ $# -gt 0 ]; do
  case "$1" in
    --gateway) GATEWAY="$2"; shift 2 ;;
    --version) TARGET_VERSION="$2"; shift 2 ;;
    *) echo "Unknown option $1"; exit 1 ;;
  esac
done
case "$INSTANCE_URL" in https://*.service-now.com|https://*.service-now.com/) ;; *)
  echo "Usage: sudo ./accb install-acc https://<instance>.service-now.com [--gateway HOST:443] [--version X.Y.Z]"; exit 1 ;; esac
INSTANCE_URL="${INSTANCE_URL%/}"
case "$GATEWAY" in *:*) ;; *) GATEWAY="$GATEWAY:443" ;; esac

WORK="/var/root/acc-install-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$WORK"; chmod 700 "$WORK"; cd "$WORK"
echo "Working folder (root-only): $WORK"
redact() { perl -pe 'BEGIN{$k=$ENV{REGISTRATION_KEY}//""} s/\Q$k\E/<redacted>/g if length $k'; }

echo; echo "== 1/5 Fetching the AI-proxy install script from the instance"
curl -fsSL "$INSTANCE_URL/api/sn_acc_shadow_ai/agents/install_agent" -o install_ai_proxy.sh
grep -q '^ACC_VERSION=' install_ai_proxy.sh || { echo "Unexpected install script content, stopping."; exit 1; }
if grep -q 'PLACEHOLDER\$\$' install_ai_proxy.sh; then echo "Instance left placeholders unfilled, stopping."; exit 1; fi
sed -i '' -E "s/^ACC_VERSION=.*/ACC_VERSION=$TARGET_VERSION/" install_ai_proxy.sh
grep -E '^(ACC_VERSION|ACC_BASE_URL)=' install_ai_proxy.sh

echo; echo "== 2/5 Registration key"
read -rsp "Paste the registration key from sn_agent_registration_key (input hidden): " REGISTRATION_KEY; echo
[ -n "$REGISTRATION_KEY" ] || { echo "No key entered, stopping."; exit 1; }
export REGISTRATION_KEY

echo; echo "== 3/5 Moving any existing ACC install aside (backup: $WORK/old)"
launchctl bootout "system/$ACC_LABEL" 2>/dev/null || true
mkdir -p "$WORK/old"
if [ -d "$ACC_ROOT" ]; then mv "$ACC_ROOT" "$WORK/old/opt-agent-client-collector"; fi
if [ -d "$ACC_CFG" ]; then mv "$ACC_CFG" "$WORK/old/appsupport-agent-client-collector"; fi
rm -f "$ACC_PLIST"
pkgutil --forget com.servicenow.agent-client-collector >/dev/null 2>&1 || true

echo; echo "== 4/5 Installing ACC $TARGET_VERSION (AI proxy on, cloud-connected via $GATEWAY)"
export CONNECT_WITHOUT_MID=true ACC_CNC="$GATEWAY" INSTANCE_URL="$INSTANCE_URL" \
       AI_PROXY_ENABLED=true ACC_FORCE=yes
bash install_ai_proxy.sh 2>&1 | redact | tee install.log

echo; echo "== 5/5 Checks"
# Known installer bug: it appends ai-proxy-enabled with no newline guard, which can corrupt
# acc.yml and crash-loop the agent. Make sure the line stands on its own.
if [ -f "$ACC_YML" ] && ! grep -qx 'ai-proxy-enabled: true' "$ACC_YML"; then
  echo "Repairing the ai-proxy-enabled line in acc.yml"
  cp "$ACC_YML" "$WORK/acc.yml.before-repair"
  perl -0pi -e 's/[ \t]*ai-proxy-enabled:[ \t]*true[ \t\r\n]*\z//' "$ACC_YML"
  printf '\nai-proxy-enabled: true\n' >> "$ACC_YML"
  restart_agent || true
fi
echo "Waiting 30s for the agent to start..."
sleep 30
"$ACC_BIN" version || true
echo "agent state: $(agent_state || echo 'not loaded')"
echo "gateway file: $(cat "$GATEWAY_FILE" 2>/dev/null || echo missing)"
tail -n 25 "$ACC_LOGDIR/acc.log" 2>/dev/null | redact | scrub || echo "No acc.log yet"
unset REGISTRATION_KEY
echo
echo "Done. Install log: $WORK/install.log"
echo "Look for 'registration' success and 'successfully connected' to the gateway above, then run:"
echo "  sudo ./accb install $INSTANCE_URL"
