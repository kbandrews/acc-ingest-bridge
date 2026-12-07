# Known issues (product defects found while building this)

Collected on three SC demo instances (Australia and Brazil builds) between Sep and Dec 2026, with
ACC 7.0.4 to 7.1.3, `sn_acc_shadow_ai` 1.0.9 to 1.1.0 and `sn_shadow_ai` 2.0.1 to 2.1.2. Each item says whether this repo works around it.
Use this list for support cases.

## Platform / instance

| # | Issue | Evidence | Workaround here |
|---|---|---|---|
| 1 | **`hermes-internal` has no Hermes cluster** on the demo instances, so the CnC topics (`acc_shadow_ai_in`, `itom_cnc_inbound`, `itom_cnc_asset_sync`) stay inactive. | `hermes_cluster_config` has rows only for `mosaic-log-sync-service` and `hermes-ai-observability`. `hermes_system_status`: `Unable to create topic ... HermesIllegalStateException`. Activating "ACC Shadow AI Inbound Stream": `STREAM_CONNECT: Cannot activate the subscription`. Agent upload: gateway `HTTP 500 Failed to ingest message`. | The whole repo. **Real fix: ServiceNow must provision `hermes-internal`.** |
| 2 | **Application Access** create/update is off on `sn_agent_policy`, `sn_agent_check`, `sn_agent_policy_param` and `sn_agent_check_def`, so `AIProxyConfigSyncPolicyManager` can't create its policy. | `Failed to insert draft sn_agent_policy` | `setup-instance.js` |
| 3 | **`GlideDigest.getSHA256Base64String` doesn't exist** on Brazil builds, but `AIProxyMonitoredDomainsSerializer._syncParserConfig` calls it, so the domain sync fails every 5 minutes. | `TypeError: Cannot find function getSHA256Base64String` | `setup-instance.js` (one-word change; an upgrade overwrites it) |
| 4 | The install endpoint serves an **old agent version**: the `sn_acc_shadow_ai.agent_version` property is 7.0.28 while 7.1.x is current. | Installer `ACC_VERSION=7.0.28` | `install-acc.sh --version` (default 7.1.3) |
| 5 | The **monitored-domain list and the parser rules disagree on Perplexity**. The list has `perplexity.ai` (exact); the parser rule names `www.perplexity.ai`. So Perplexity web is never decrypted. | Proxy debug: `www.perplexity.ai ... action=tunnel`; interception domains 3 instead of 4 | None. Perplexity isn't a demo path in this repo; use ChatGPT |
| 6 | The **Shadow AI Detection registry** has only `perplexity.ai` (Exact), so captured `www.perplexity.ai` conversations never reach AI Control Tower. The registry table blocks cross-scope inserts. | `AccDataLoader ... 0 request(s) matched` for the Perplexity conversation | None. A registry entry for `www.perplexity.ai`, created in the Shadow AI Detection scope, would fix it |
| 7 | **Logged-out ChatGPT isn't recognized.** The anonymous web app uses `/unauth-mweb/conversation/*`; the `chatgpt_web` rule only matches `/backend-api/(f/)conversation` and `/backend-anon/(f/)conversation`. | Proxy debug: `detection_no_match [chatgpt.com] [POST] [/unauth-mweb/conversation/prepare] no_provider_rule_matched` | None; sign in to ChatGPT |
| 8 | The instance's `ai_parser.json` looks **older than the agent's built-in rules**. Before loading it, the agent lists provider `google_web` and parser `gemini_web`; after loading the instance file, both are gone. Gemini web may not be captured. | `ai_proxy.log` "AI detection engine loaded" vs "reloaded" provider lists | `install --no-parser` keeps the built-in rules (**untested**) |
| 9 | The **user lookup database never arrives** without Hermes, so the host and user stay blank on captured conversations. | `AI proxy: failed to fetch user_sys_id from localdb: database AIProxy does not exist` hourly | None |

## Agent Client Collector (macOS)

| # | Issue | Evidence | Workaround here |
|---|---|---|---|
| 10 | The installer appends `ai-proxy-enabled: true` to `acc.yml` **with no newline guard**, which can glue it to the previous line and crash-loop the agent after its own successful upgrade. | Corrupt last line of `acc.yml` | `install-acc.sh` repairs it |
| 11 | The postinstall logs `install drift detected` as non-fatal, then prints "Thank you for installing" while the AI proxy is inert. There is no supported way to re-run `setup` afterwards (`RootCertPath is required`). | Install log; `ai-proxy-degraded.marker` | Reinstall |
| 12 | Upgrading **deletes `cnc.gateway-url.txt`** without restoring it. | `Couldn't retrieve Gateway URL from file` at every start | Fresh install (`install-acc.sh` moves the old install aside) |
| 13 | **System proxy handling.** The agent restores (clears) the macOS system proxy when it stops and doesn't set it again on start. `acc ai-proxy mechanism system-proxy set` reports `PASS` without changing anything when its saved state says it's already set. | `scutil --proxy` shows `ProxyAutoConfigEnable : 0` after a restart; `networksetup` shows Enabled: No | Demo Chrome with `--proxy-server` |
| 14 | **Zscaler Client Connector** resets the macOS auto-proxy setting within seconds, so the system-proxy capture model can't work on Zscaler-managed laptops. | Setting changes to 1, then back to 0 within 5 s | Demo Chrome. Real deployments need a Zscaler forwarding-profile decision. |
| 15 | The PAC file returns `PROXY 127.0.0.1:19280; DIRECT`, so when the proxy restarts, Chrome silently falls back to DIRECT for several minutes and captures stop with no visible error. | 0 connections to 19280 after an agent restart | Demo Chrome uses `--proxy-server` (no fallback) |

## MID server path (for reference; not used here)

| # | Issue |
|---|---|
| 16 | The ai-proxy sender builds its upload URL by prefixing `https://` onto the `wss://` backend URL (`https://wss://host:port/ws/events/ingest`). Captures are discarded with `cannot reach ingest endpoint`. |
| 17 | Even with the URL fixed, the sender sends **no Authorization header**, and the MID answers 401; with `Key <mid api key>` injected it answers **405 for every `/ws/` POST**. The MID has no ingest handler at all. |
| 18 | The `AI Proxy Trusted Root CA` table has no automatic populator, so the CA sync chain is inert until an admin creates a record by hand. `last_installed_hash` is never populated. |

## Shadow AI Detection 2.1.x

| # | Issue | Evidence | Workaround here |
|---|---|---|---|
| 19 | **2.1.2 adds a "push" ACC ingestion mode** (Hermes stream, consumer "Shadow AI - ACC Hermes Consumer") and a one-time fix script, "Shadow AI - Migrate ACC source connection…", that replaces the *pull* ACC source connection (hourly scheduled import) with a *push* one. The property `sn_shadow_ai.acc.ingestion_mode` (default `push`) gates the script. Without Hermes the script skips the migration and pull stays active, which is what the bridge needs. If it ever succeeds (Hermes provisioned, then the script rerun), the pull connection and its import job are deactivated. Bridged traffic only lands in `sn_acc_shadow_ai_*`, so it would no longer load. (We infer this from the script and consumer design; we haven't observed it.) A connection's `ingestion_mode` can't be changed after it's created. | Upgrade log: `AccPushMigration: sys_kafka_topic … is inactive; pull connection … left active; nothing migrated. Once that is fixed, run this fix script again.` | `check-pipeline.js`, `setup-instance.js` and `run-loader-now.js` report the mode and warn on push. On a bridged instance, don't rerun the migration script, or set `sn_shadow_ai.acc.ingestion_mode = pull` first. Once Hermes works you don't need the bridge, and push is the right mode. |
