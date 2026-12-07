#!/usr/bin/env python3
"""Small helpers for the Windows scripts (kept in Python so the JSON handling matches macOS).

  helpers.py write-cred PATH                    write {"user","password"} from SN_USER / SN_PASS env
  helpers.py domains FILE list                  list ai-monitored-domains.json entries
  helpers.py domains FILE add|remove DOMAIN...  edit it (exact match), like laptop/add-domain.sh

PATH must be inside the bridge folder, whose ACL already limits it to SYSTEM and Administrators
(Windows ignores the POSIX file mode).
"""
import json
import os
import shutil
import sys


def write_cred(path):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump({"user": os.environ["SN_USER"], "password": os.environ["SN_PASS"]}, f)


def domains(path, action, doms):
    with open(path, encoding="utf-8-sig") as f:
        d = json.load(f)
    if action == "list":
        for x in d["monitored_domains"]:
            print("  %-30s %s" % (x["domain_pattern"], x.get("match_type", "")))
        return
    shutil.copy2(path, path + ".bak")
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
    with open(path, "w", encoding="utf-8") as f:
        json.dump(d, f, indent=2)
    print("now %d domains" % len(d["monitored_domains"]))


if __name__ == "__main__":
    a = sys.argv[1:]
    if len(a) == 2 and a[0] == "write-cred":
        write_cred(a[1])
    elif len(a) >= 3 and a[0] == "domains" and a[2] in ("list", "add", "remove"):
        domains(a[1], a[2], a[3:])
    else:
        sys.exit(__doc__)
