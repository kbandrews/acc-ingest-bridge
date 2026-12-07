# Troubleshooting

Start with `./accb status` and `instance/check-pipeline.js`. Then follow the data from the browser
to AI Control Tower. Each stage below says how to confirm it, and what to do when it fails.

## 1. Is the demo Chrome using the proxy?

`./accb chrome status` should show `--proxy-server=http://127.0.0.1:19280` and a non-zero number of
connections while a page is open.

- **0 connections, or no proxy flag:** run `./accb chrome`. It closes and reopens the demo Chrome.
  Chrome hands a relaunch to a copy that is already running and ignores new flags, which is why
  closing it first matters.
- **Pages don't load at all:** the proxy is down. Check `./accb status`, then `./accb restart-agent`.
- After **any** agent restart (`debug on/off`, `add-domain`, `restart-agent`), reload the page.

## 2. Is the site being decrypted?

`./accb test` checks chatgpt.com. For other sites, run `./accb debug on`, use the site, then run
`./accb debug collect` and look at the per-site summary:

- `host=<site> action=mitm`: decrypted. Go to 3.
- `host=<site> action=tunnel`: passed through. The site must be in the monitored list
  (`./accb domains`, then `./accb add-domain <exact host>`) **and** in a parser rule. Use the exact
  host the browser shows: matching is exact, and some parser rules name only the `www.` host (or
  only the bare domain), so the other form isn't decrypted.

## 3. Did a parser rule match?

In the debug collect output:

- `detection_no_match ... no_provider_rule_matched` on the chat request: the site's web app uses a
  path the rules don't know. Logged-out ChatGPT (`/unauth-mweb/...`) is the known case: sign in
  (a free ChatGPT account works).
- No `detection_no_match` lines and nothing posted: the prompt may not have finished. Wait for the
  reply to complete. Conversations are sent when the reply ends.

## 4. Did the bridge deliver it?

`./accb logs bridge`:

| Line | Meaning |
|---|---|
| `POST /ingest 1 msg(s): acc_shadow_ai -> instance HTTP 200 ... SUCCESS` | a conversation was delivered |
| `... acc_shadow_ai/ai-proxy-enabled-status -> instance HTTP 200` | the proxy's status report (on every agent start) |
| `-> instance HTTP 401` | wrong ServiceNow login: `./accb reinstall` |
| `-> instance HTTP 400/404` | endpoint missing: run `instance/setup-instance.js` |
| `alpn=h2 -> relay to gateway` / `relay closed` about once a minute | normal: the agent's control channel reconnecting, because the gateway times it out without Hermes |
| nothing at all after the agent starts | the agent isn't reaching the bridge; see 5 |

## 5. Is the agent talking to the bridge?

`./accb logs agent`:

- `AI proxy status: reported to ingest`: good.
- `x509: ... certificate is using a broken signature algorithm`: the bridge certificate is SHA-1.
  Reinstall with this repo's version, which uses SHA-256.
- `x509: certificate signed by unknown authority`: the local CA is missing from the System keychain
  (`./accb status`); reinstall.
- `ingest returned HTTP 500: Failed to ingest message`: the agent is talking to the **real** gateway.
  The hosts entry is missing, or the bridge was uninstalled.

## 6. Did it reach the instance tables?

`check-pipeline.js` → "Captured AI traffic". New `sn_acc_shadow_ai_conversation` rows with your
agent mean the bridge and the endpoint work.

## 7. Why isn't it in AI Control Tower?

`check-pipeline.js` → "Shadow AI Detection":

- **The loader hasn't run:** your traffic is newer than the `loader watermark`. Run
  `run-loader-now.js` and wait about 30 seconds.
- **`AccDataLoader: run complete — 0 request(s) matched`:** the site isn't in the domain registry
  (the "Domain registry check" lines). `chatgpt.com` is there out of the box. For another site, add
  its exact host in `sn_shadow_ai_registry_domain` with the application picker set to **Shadow AI
  Detection** (the table blocks inserts from other scopes). The loader has already moved past older
  traffic, so only new traffic after the fix loads.
- **No prompt text:** `prompt collection: false`. Enable it with `setup-instance.js`. It only
  affects traffic loaded after the change.

## Getting back to a clean state

```bash
./accb reinstall      # uninstall + install, using the remembered instance
./accb chrome
```

If the agent itself is broken (it won't start, or `acc.yml` is corrupt), reinstall it with
`./accb install-acc`. That moves the old install aside, so run `./accb install` again after it.
