#!/bin/bash
# Add or remove exact-match domains in the agent's local ai-monitored-domains.json, then restart
# the agent. A site is decrypted only if it is in this list AND in a parser rule (ai_parser.json).
#
#   sudo ./accb add-domain chat.example.ai [more.domains ...]   (exact host names)
#   sudo ./accb remove-domain example.ai [...]
#   sudo ./accb domains                       list the current domains
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"
need_root
F="$CONFIG_FILES_DIR/ai-monitored-domains.json"
[ -f "$F" ] || { echo "$F not found. Is the bridge installed? (sudo ./accb install ...)"; exit 1; }
ACTION="$1"; shift

if [ "$ACTION" = "list" ]; then
  "$PY" -c 'import json,sys; [print("  %-30s %s" % (d["domain_pattern"], d.get("match_type",""))) for d in json.load(open(sys.argv[1]))["monitored_domains"]]' "$F"
  exit 0
fi
[ $# -ge 1 ] || { echo "Usage: sudo ./accb add-domain|remove-domain <domain> [domain ...]"; exit 1; }
cp -p "$F" "$F.bak"
"$PY" - "$F" "$ACTION" "$@" <<'PYEOF'
import json, sys
path, action, doms = sys.argv[1], sys.argv[2], sys.argv[3:]
d = json.load(open(path))
have = {x.get("domain_pattern") for x in d["monitored_domains"]}
for dom in doms:
    if action == "add":
        if dom in have:
            print("already present", dom)
        else:
            d["monitored_domains"].append({"domain_pattern": dom, "match_type": "exact", "source": "ServiceNow"})
            print("added", dom)
    else:
        before = len(d["monitored_domains"])
        d["monitored_domains"] = [x for x in d["monitored_domains"] if x.get("domain_pattern") != dom]
        print("removed" if len(d["monitored_domains"]) < before else "not present", dom)
json.dump(d, open(path, "w"), indent=2)
print("now %d domains" % len(d["monitored_domains"]))
PYEOF
chown _servicenow:_servicenow "$F"; chmod 644 "$F"
restart_agent
echo "Agent restarted; waiting..."; wait_for_agent 30 || true; sleep 15
grep -E "interception domains synced|monitored domains reloaded" "$ACC_LOGDIR/ai_proxy.log" | tail -n 2 || true
echo "Done. Reload the page in the demo Chrome before testing."
