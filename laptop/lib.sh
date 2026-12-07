# Shared settings for the laptop scripts. Sourced by the other scripts, not run directly.
# shellcheck shell=bash

ACC_ROOT=/opt/servicenow/agent-client-collector
ACC_BIN="$ACC_ROOT/bin/acc"
ACC_CFG="/Library/Application Support/servicenow/agent-client-collector"
ACC_YML="$ACC_CFG/acc.yml"
ACC_LOGDIR="$ACC_CFG/log"
ACC_PLIST=/Library/LaunchDaemons/com.sn.acc.plist
ACC_LABEL=com.sn.acc
CONFIG_FILES_DIR="$ACC_CFG/cache/config-files"
GATEWAY_FILE="$ACC_CFG/cnc.gateway-url.txt"
CLIENT_CERT="$ACC_CFG/cert/cnc/cnc_chain.crt"
CLIENT_KEY="$ACC_CFG/cert/cnc/priv_key.pem"

BRIDGE_DIR=/opt/sn-ingest-bridge
BRIDGE_LABEL=com.sn.ingest-bridge
BRIDGE_PLIST=/Library/LaunchDaemons/com.sn.ingest-bridge.plist
BRIDGE_LOG=/Library/Logs/sn-ingest-bridge.log
BRIDGE_PATH=/api/sn_acc_shadow_ai/aict_ingest_bridge/ingest
LOCAL_CA_CN="SN Ingest Bridge Local CA"

PY=/Library/Developer/CommandLineTools/usr/bin/python3
TAG="# sn-ingest-bridge"
DEBUG_TAG="# sn-ingest-bridge debug"
PROXY_PORT=19280

# AI sites the proxy decrypts by default. Deliberately excludes api.anthropic.com and claude.ai
# so Claude Code and other Anthropic tools on the laptop keep working.
DEFAULT_DOMAINS="chatgpt.com chat.openai.com gemini.google.com perplexity.ai www.perplexity.ai copilot.microsoft.com chat.deepseek.com chat.mistral.ai grok.com"

need_root() {
  [ "$(id -u)" -eq 0 ] || { echo "This step needs administrator rights. Run it with sudo."; exit 1; }
}

need_not_root() {
  [ "$(id -u)" -ne 0 ] || { echo "Run this step WITHOUT sudo (it opens apps as you)."; exit 1; }
}

agent_state() {
  launchctl print "system/$ACC_LABEL" 2>/dev/null | awk -F' = ' '/^[[:space:]]*state = /{print $2; exit}'
}

restart_agent() {
  launchctl kickstart -k "system/$ACC_LABEL"
}

# Unload and reload the agent's LaunchDaemon (needed after editing its plist). Waits for the old
# job to be gone before bootstrapping, retries, and falls back to the backup plist only if asked.
reload_agent() {
  local i
  launchctl bootout "system/$ACC_LABEL" 2>/dev/null || true
  for i in $(seq 1 20); do
    launchctl print "system/$ACC_LABEL" >/dev/null 2>&1 || break
    sleep 1
  done
  for i in 1 2 3; do
    launchctl bootstrap system "$ACC_PLIST" 2>/dev/null && return 0
    sleep 2
  done
  # Already loaded (bootstrap raced with launchd)? Then just restart it.
  launchctl print "system/$ACC_LABEL" >/dev/null 2>&1 && { restart_agent; return 0; }
  echo "ERROR: could not load $ACC_PLIST. Try: sudo launchctl bootstrap system $ACC_PLIST"
  return 1
}

valid_instance_url() {
  case "$1" in https://*.service-now.com|https://*.service-now.com/) return 0 ;; *) return 1 ;; esac
}

wait_for_agent() {
  local i
  for i in $(seq 1 "${1:-30}"); do
    [ "$(agent_state)" = "running" ] && return 0
    sleep 1
  done
  return 1
}

# True if something listens on ADDR.PORT, e.g. listening 127.0.0.1.443
# (awk reads all input, so this is safe under pipefail, unlike grep -q).
listening() {
  netstat -an -p tcp 2>/dev/null | awk -v a="$1" '$4==a && $6=="LISTEN"{f=1} END{exit !f}'
}

gateway_host() {
  cut -d: -f1 "$GATEWAY_FILE" 2>/dev/null | tr -d '[:space:]'
}

# Hide JWTs, cookies, authorization headers and secret-looking values in anything printed.
scrub() {
  perl -pe 's/eyJ[\w-]+\.[\w-]+\.[\w-]+/<jwt>/g;
            s/((?:authorization|cookie|set-cookie)\s*[:=]\s*)\S.*/$1<hidden>/ig;
            s/^(\s*[\w.-]*(?:key|secret|token|passw|credential)[\w.-]*\s*[:=]\s*).+/$1<hidden>/i'
}

# Remove lines carrying a tag from acc.yml in place (keeps ownership and permissions).
remove_tagged_yml_lines() {
  local tag="$1"
  if grep -qF "$tag" "$ACC_YML" 2>/dev/null; then
    grep -vF "$tag" "$ACC_YML" > "$ACC_YML.sn-tmp" && cat "$ACC_YML.sn-tmp" > "$ACC_YML"
    rm -f "$ACC_YML.sn-tmp"
    return 0
  fi
  return 1
}
