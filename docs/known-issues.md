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
| 8 | The instance's `ai_parser.json` is **older than the agent's built-in rules** and replaces them. It has no `google_web` provider or `gemini_web` parser: for `gemini.google.com` it has only the API rule (`gemini_generate`). With the file removed, the agent loads its built-in rules, which include both. That doesn't make Gemini web work, though (#20). | `ai_proxy.log`, ACC 7.1.3: with the instance file, `parsers=[... gemini_generate, glm_web ...] AI detection engine reloaded`; without it, `providers=[... google, google_web ...] parsers=[... gemini_generate, gemini_web ...] AI detection engine loaded` | `install --no-parser` doesn't help on its own. It only skips writing the file, and an uninstall/reinstall puts back the file that was there before. To use the built-in rules, move `cache/config-files/ai_parser.json` aside and restart the agent. The agent didn't download it again while we watched (about 20 minutes). ChatGPT still captured. |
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

## AI proxy detection rules (ACC 7.1.3)

The agent only captures a prompt when a provider rule matches both the host and the request path, and that rule's parser can read the request. Being on the monitored-domain list only means the site gets decrypted. The built-in rules are JSON embedded in the `acc` binary (27 providers, 13 parsers). These were checked on Dec 8, 2026 with the demo Chrome and proxy debug on.

| # | Issue | Evidence | Workaround here |
|---|---|---|---|
| 20 | **Gemini web isn't captured.** `gemini.google.com` is decrypted, but its only web rule (`google_web` → `gemini_web`) matches `BardFrontendService/StreamGenerate`, which the site no longer sends. The site now sends prompts over `/_/BardChatUi/data/batchexecute` and `/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery`. The `gemini_generate` rule only matches the API paths `:generateContent` and `:streamGenerateContent`. This happens with the built-in rules and with the instance's file. | Proxy debug: `detection_no_match [gemini.google.com] [POST] [/_/BardChatUi/data/batchexecute] [no_provider_rule_matched]`, and the same for `.../GEMINI_WEB_GRAPHQL/executeQuery`; no `StreamGenerate` request seen | None; use ChatGPT |
| 21 | **Copilot isn't captured.** The `microsoft` rule (`copilot_chat`) covers only `copilot.microsoft.com` and `github.copilot.com`. Opening `copilot.microsoft.com` gets one page load detected (`GET /`), then the page moves on. Consumer Copilot is now served from `copilot.com`, and a work-account sign-in goes to Microsoft 365 Copilot (`copilot.cloud.microsoft`, `m365.cloud.microsoft`, `chat.svc.m365.cloud.microsoft`). No rule covers any of those hosts, and none of them are on the monitored-domain list, so they're tunnelled. | Proxy debug: `ai_traffic_detected [copilot.microsoft.com] [GET] [copilot_chat] [/]`, then `request_count=1`; afterwards `host=copilot.com action=tunnel`, `host=copilot.cloud.microsoft action=tunnel` | None. Adding the hosts with `add-domain` would decrypt them, but no rule would read the prompts. |
| 22 | **No web-chat rule for DeepSeek or Mistral.** `chat.deepseek.com` has no rule at all, and Mistral has only an API rule (`api.mistral.ai`). Both are on this repo's default domain list, so they're decrypted but never captured. | Built-in provider list | None (left in the default list in case a later agent adds rules) |
| 23 | **Grok has a rule with no parser.** The `xai` rule for `grok.com` matches `/rest/app-chat/conversations` but names no parser, so we'd expect detection without the prompt text. We haven't tested it. | Built-in provider list | None |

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
