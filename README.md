# ACC Ingest Bridge

Get Shadow AI traffic captured by the **Agent Client Collector (ACC) AI proxy** on a Mac into
**AI Control Tower** on demo instances where the cloud path is broken. A Windows version is in
[`windows/`](windows/README.md); it is **untested**.

> **Demo workaround, not a ServiceNow product.** It modifies the demo laptop (a trusted local
> certificate, an `/etc/hosts` entry, a background service) and adds a REST endpoint to the instance.
> Use it on demo instances and SC laptops only, and remove it when the platform issue is fixed.

---

## Contents

1. [Why this exists](#why-this-exists)
2. [How it works](#how-it-works)
3. [Do I need this?](#do-i-need-this)
4. [Requirements](#requirements)
5. [Install](#install), steps 1–7
6. [Demo it](#demo-it)
7. [Remove it](#remove-it)
8. [FAQ](#faq)
9. [What it changes and security notes](#what-it-changes-and-security-notes)

Other docs: [COMMANDS.md](COMMANDS.md) (cheat sheet) · [windows/README.md](windows/README.md) (Windows, untested) · [docs/troubleshooting.md](docs/troubleshooting.md) ·
[docs/known-issues.md](docs/known-issues.md) (product defects found along the way, for support cases)

---

## Why this exists

The ACC AI proxy uploads its captures to the **ITOM Cloud Services gateway**
(`itomcnc-prod-gateway-<region>.sncapps.service-now.com`). The gateway hands the data to the instance
over **Hermes**, the instance's Kafka layer, using the `hermes-internal` service. This is the agent's
cloud mode, and it's the only upload path that works for AI proxy captures.

On the SC demo instances we checked, `hermes-internal` has **no messaging cluster**, so:

- every AI capture the agent uploads fails at the gateway with `HTTP 500 Failed to ingest message`;
- the instance's "ACC Shadow AI Inbound Stream" can't be activated (`Cannot activate the subscription`);
- the agent stays **Registered** and never reaches **Up**;
- the AI monitored-domain list never reaches the agent, so the proxy intercepts nothing.

Only ServiceNow can assign the cluster. This repo works around the missing Hermes path for demos.

## How it works

```
 Demo Chrome ──proxy──▶ ACC AI proxy (127.0.0.1:19280)        ← decrypts only the monitored AI sites
                              │  POST https://<gateway>/ingest
                              ▼
 /etc/hosts: <gateway> → 127.0.0.1
                              │
                    Local bridge (127.0.0.1:443)
                     │                      │
       /ingest ──────┘                      └────── everything else (gRPC control channel)
          │                                            relayed unchanged to the real gateway
          ▼                                            with the agent's own client certificate
 Instance REST endpoint  /api/sn_acc_shadow_ai/aict_ingest_bridge/ingest
          │   calls the same handler the Hermes stream would: AIGDiscoveryDispatcher
          ▼
 sn_acc_shadow_ai_conversation / _request / _response    (captured AI traffic)
          │   hourly "Shadow AI - ACC Ingestion" loader (or instance/run-loader-now.js)
          ▼
 Shadow AI Detection observations, usage, prompt events  → AI Control Tower
```

The bridge also places the two AI proxy config files the instance would normally deliver over
Hermes: `ai_parser.json` (how to read each AI site's traffic) and `ai-monitored-domains.json`
(which sites to intercept).

## Do I need this?

Run [`instance/check-pipeline.js`](instance/check-pipeline.js) in **Scripts - Background**. If it
prints `hermes-internal: NO cluster`, you need the bridge. If `hermes-internal` has clusters, try the
normal cloud path first: activate the "ACC Shadow AI Inbound Stream" and "CnC Inbound Stream" in
`sys_kafka_stream` and see whether the agent reaches **Up**.

**Does a MID server help?** No. Having a MID server, or adding one, doesn't change this. Pointed at a
MID, the AI proxy builds a broken upload URL, and the MID has no endpoint that accepts AI proxy
captures ([known issues](docs/known-issues.md) 16–17). The problem is on the instance: `hermes-internal`
has no cluster. So you need the bridge whether or not you have a MID server, and an existing MID
server (for example one collecting observability traces) keeps doing its current job.

## Requirements

**Instance**
- AI Control Tower, plus **Agent Client Collector for AI Control Tower** (`sn_acc_shadow_ai`),
  **Shadow AI Detection** (`sn_shadow_ai`), Agent Client Collector Framework (`sn_agent`) and
  ITOM Cloud Services Core (`sn_itom_cloud_svc`).
- Shadow AI Detection has an **Agent Client Collector** source connection; the check script tells you.
- An admin login. The bridge calls the instance with a username and password (basic auth).
  On demo instances `admin` is fine; if `admin` has multi-factor login enforced, use another internal user.

**Laptop**
- macOS with administrator rights (`sudo`). For Windows, see [windows/README.md](windows/README.md)
  (untested; it lists what a tester should check).
- Xcode Command Line Tools for Python 3: `xcode-select --install`.
- Google Chrome.
- Outbound HTTPS to the instance and to the ITOM Cloud Services gateway. This works through Zscaler.

Tested with: Brazil (patch 2) instance, `sn_acc_shadow_ai` 1.1.0, `sn_shadow_ai` 2.0.1 (end to end)
and 2.1.2 (instance checks only; see below), ACC 7.1.3,
macOS 26.5, Chrome 157, Zscaler Client Connector and CrowdStrike Falcon present.

**Shadow AI Detection 2.1.x.** Upgrading `sn_shadow_ai` from 2.0.1 to 2.1.2 doesn't break the
bridge, and you don't need to rerun anything. The endpoint, `AIGDiscoveryDispatcher`, `AccDataLoader`,
its hourly import, prompt collection, Application Access, the GlideDigest fix and the AI proxy config
files are all in other apps or left unchanged. 2.1.2 does add a *push* (Hermes stream) ingestion mode
for ACC, and an upgrade fix script that tries to switch the ACC source connection to it. Without
Hermes the script skips, and the connection stays on *pull* (the hourly import), which is what the
bridge needs. `check-pipeline.js` shows the mode and warns if it's push
([known issues](docs/known-issues.md) #19).

**Demo site: ChatGPT.** Sign in with any ChatGPT account; a free account works. Logged-out ChatGPT
isn't captured ([FAQ](#faq)).

---

## Install

Clone or copy this repo to the laptop and open Terminal in the repo folder. The first `accb`
command that needs your instance asks for it. Type just the name (`myinstance`) or the full URL; it's
remembered for later commands, in `.accb-instance`, which git ignores. To use a different instance,
pass it as the first argument, for example `./accb install otherinstance`. Commands that change the
Mac ask for your Mac password.

### Shortcut: steps 1–2 with Claude and a ServiceNow MCP server

If Claude (Desktop or Code) is connected to your instance through a ServiceNow MCP server with a
`run_background_script` tool, Claude can do the instance side for you. One example is the SC
[`servicenow-claude-mcp`](https://github.com/kbandrews/servicenow-claude-mcp) server. It needs a
`claude_actions` scripted REST endpoint on the instance, usually `/api/snc/claude_actions/execute`;
on some instances the path differs (for example `claude_actions_global`), and setup finds the actual
one. Setup also installs the endpoint and configures Claude Desktop and Claude Code:

```bash
git clone https://github.com/kbandrews/servicenow-claude-mcp.git && cd servicenow-claude-mcp && npm install && npm run setup
```

Both repos are private, so you need access to both.

Open Claude in this repo folder, or attach the `instance/` scripts, and paste:

```text
Use the ServiceNow MCP server connected to my demo instance to do the instance side of the ACC
Ingest Bridge setup from this repo (README steps 1-2). Run each script in instance/ with
run_background_script, unchanged except: if the tool only captures print() output, replace gs.print(
with print(.

1. Run instance/check-pipeline.js (read-only). Show me the hermes-internal line, the ACC source
   connection line and the gateway URL. If hermes-internal has clusters, or there is no ACC source
   connection, stop and explain.
2. Run instance/setup-instance.js as is (DRY_RUN = true). Show me what it would change, then wait
   for my OK.
3. After I OK it, run it with DRY_RUN = false and show me the report.
4. List what's left for me: README step 3 (registration key) and the laptop steps 4-7.

Don't create the agent registration key and don't handle any passwords; I'll do those myself.
```

The registration key and the laptop steps stay manual on purpose. They need secrets and `sudo`, and
those shouldn't pass through a chat. After step 7, you can also ask Claude to run
`instance/run-loader-now.js` and check `sn_shadow_ai_prompt_event` for your prompt.

### Step 1: Check the instance (read-only)

**System Definition → Scripts - Background**, scope `global`, then paste and run
[`instance/check-pipeline.js`](instance/check-pipeline.js). Note:
- `hermes-internal: NO cluster` (see [Do I need this?](#do-i-need-this));
- the `ACC source connection` line (it must exist);
- the gateway URL printed by the setup script in step 2. It's the instance property
  `sn_itom_cloud_svc.itomgateway_url`, usually `itomcnc-prod-gateway-amer.sncapps.service-now.com`.

### Step 2: Set up the instance

Paste [`instance/setup-instance.js`](instance/setup-instance.js) into Scripts - Background. Run it
once as is: `DRY_RUN = true` shows what it would change. Then set `DRY_RUN = false` and run it again.
It is safe to re-run. It:

1. checks the required apps and reports the Hermes state;
2. creates the REST endpoint `POST /api/sn_acc_shadow_ai/aict_ingest_bridge/ingest` in the
   `sn_acc_shadow_ai` scope. It requires a login and hands each message to `AIGDiscoveryDispatcher`;
3. turns on **Application Access** (create/update) on `sn_agent_policy`, `sn_agent_check`,
   `sn_agent_policy_param` and `sn_agent_check_def`. Without it the ACC app can't create its AI
   proxy policy (`Failed to insert draft sn_agent_policy`);
4. sets `sn_shadow_ai.prompt_collection.enabled = true`, so AI Control Tower can show prompt and
   response text. Set `enablePromptCollection: false` in the script if you don't want that;
5. fixes a Brazil-build bug, `getSHA256Base64String` missing from `GlideDigest`, which makes the
   monitored-domain sync fail every 5 minutes. It changes nothing if the bug isn't present.

### Step 3: Create an agent registration key

Open `https://<instance>.service-now.com/sn_agent_registration_key_list.do` and click **New**.
Give it a name, make the key a long random value (for example the output of `openssl rand -hex 24`),
set it **active**, and save. Keep the value for step 4.

### Step 4: Install the Agent Client Collector (cloud mode, AI proxy on)

```bash
./accb install-acc
```

This installs ACC **7.1.3**. The instance's own installer offers an older version (its
`sn_acc_shadow_ai.agent_version` property), so the script overrides it.
- It connects through the ITOM Cloud Services gateway. Use `--gateway <host>:443` if step 1 showed
  a non-`amer` gateway.
- It asks for the registration key at a hidden prompt.
- It **moves** any existing ACC install into a backup folder; nothing is deleted.

Success looks like `registration` succeeding and `successfully connected to the url:
"itomcnc-prod-gateway-…:443"` in the printed log. The agent appears on the instance as
**Registered**. That's expected; it won't reach **Up** without Hermes.

Already have ACC 7.1.x installed in cloud mode? Skip this step.

### Step 5: Install the bridge

```bash
./accb install
```

It asks for a ServiceNow username and password and tests them against the endpoint from step 2.
Then it:
- installs a local certificate authority (macOS may show an approval dialog);
- starts the bridge;
- points the gateway hostname at it;
- downloads the AI proxy config files from your instance;
- restarts the agent.

Options:
- `--domains "chatgpt.com gemini.google.com ..."` replaces the default list of sites to decrypt.
  Use exact host names. The default is ChatGPT, Gemini, Copilot, DeepSeek, Mistral and Grok. It deliberately
  excludes `claude.ai` and `api.anthropic.com` so Claude Code keeps working. Decrypting a site
  doesn't mean it's captured: on ACC 7.1.3 only ChatGPT is ([known issues](docs/known-issues.md) #20–23).
- `--no-parser` skips writing the instance's `ai_parser.json`. It doesn't remove a file that's
  already there, so on its own it doesn't switch the agent to its built-in rules
  ([known issues](docs/known-issues.md) #8).
- `--system-proxy` also turns on the macOS system proxy, which Zscaler usually resets within
  seconds. The demo Chrome below doesn't need it.

### Step 6: Verify the laptop

```bash
./accb status
```

Every line should be `[ OK ]`. Within a minute of install the bridge log shows the proxy's status
report reaching the instance:

```
POST /ingest 1 msg(s): acc_shadow_ai/ai-proxy-enabled-status -> instance HTTP 200 {"result":{"status":"SUCCESS",...
```

### Step 7: Capture traffic and see it in AI Control Tower

```bash
./accb chrome          # no sudo: opens a separate Chrome whose traffic goes through the AI proxy
```

1. In that window, **sign in to ChatGPT** (a free account works) and send a prompt. Logged-out ChatGPT isn't captured;
   see the [FAQ](#faq).
2. `./accb logs bridge` should show `POST /ingest 1 msg(s): acc_shadow_ai -> instance HTTP 200`.
3. Run [`instance/run-loader-now.js`](instance/run-loader-now.js) in Scripts - Background, or
   wait for the hourly loader at :37 past the hour.
4. After about 30 seconds, refresh AI Control Tower's Shadow AI view. You can also check the lists
   directly: `sn_shadow_ai_observation_list.do` (the ChatGPT observation's *last detected* updates)
   and `sn_shadow_ai_prompt_event_list.do` (your prompt and the reply).

## Demo it

| Before the demo | Command |
|---|---|
| Check everything | `./accb status` |
| Open the demo browser | `./accb chrome` |
| Confirm decryption | `./accb test` |
| Watch deliveries live | `./accb logs bridge -f` |

During the demo, use ChatGPT, signed in (a free account is enough). Then run
`run-loader-now.js` so the activity shows up in AI Control Tower right away.

## Remove it

```bash
./accb uninstall           # laptop: removes the bridge, CA, hosts line and config files; restores the agent
./accb chrome stop
```

On the instance, run [`instance/remove-instance.js`](instance/remove-instance.js) with
`DRY_RUN = false` to delete the endpoint. The ACC agent itself stays installed; remove it with the
ACC uninstaller if needed.

When ServiceNow provisions `hermes-internal`:
1. remove the bridge on every laptop;
2. remove the endpoint;
3. activate the "ACC Shadow AI Inbound Stream" and "CnC Inbound Stream" in `sys_kafka_stream`.

## FAQ

**Why do I have to be signed in to ChatGPT?**
Any ChatGPT account works, including a free one. Signed in, ChatGPT sends each chat to `/backend-api/f/conversation`, which matches the ChatGPT
rule in the instance's parser file, so the proxy extracts the prompt and reply. Signed out, ChatGPT
runs a newer anonymous web app that uses `/unauth-mweb/conversation/prepare` and
`/unauth-mweb/conversation/updates`. No rule matches those, so the proxy decrypts the traffic but
logs `detection skipped: no provider rule matched` and sends nothing. It needs a ServiceNow parser
update ([known issues](docs/known-issues.md)).

**Why a separate Chrome instead of the normal browser?**
The ACC normally sets the macOS system proxy. On laptops with **Zscaler Client Connector**, Zscaler
resets that setting within seconds, and we don't override a corporate security control. The demo
Chrome is told to use the proxy directly (`--proxy-server`), so nothing system-wide changes and
Zscaler still inspects the traffic on its way out. It uses its own profile (`~/chrome-aict-demo`),
so your normal Chrome isn't affected.

**Why does the agent still show "Registered"?**
Its check-ins travel over the gRPC control channel, gateway, then Hermes, the same broken path.
The bridge relays that channel unchanged; only `/ingest` is redirected. Captured traffic still
works. The conversation's host and user fields stay blank for the same reason.

**Why didn't my prompt show up in AI Control Tower?**
Work through [docs/troubleshooting.md](docs/troubleshooting.md). The usual causes:
- the hourly loader hasn't run yet;
- the site isn't in the Shadow AI Detection domain registry (`chatgpt.com` is there out of the box);
- the demo Chrome lost its proxy after an agent restart (reload the page);
- ChatGPT was signed out.

## What it changes and security notes

| Where | Change | Removed by |
|---|---|---|
| Instance | REST endpoint `aict_ingest_bridge` in `sn_acc_shadow_ai` (login required) | `remove-instance.js` |
| Instance | Application Access on 4 ACC framework tables | stays (a product defect fix) |
| Instance | `sn_shadow_ai.prompt_collection.enabled = true` | set it back to `false` |
| Instance | GlideDigest one-word fix in `AIProxyMonitoredDomainsSerializer` (only if the bug is present) | an upgrade of `sn_acc_shadow_ai` overwrites it (a Shadow AI Detection upgrade doesn't) |
| Laptop | `/opt/sn-ingest-bridge/`: bridge, config, certificates, **your ServiceNow login** (root-only, mode 600) | `accb uninstall` |
| Laptop | System keychain: "SN Ingest Bridge Local CA", **name-constrained to the gateway hostname**; its private key is destroyed after signing one certificate | `accb uninstall` |
| Laptop | `/etc/hosts`: gateway hostname → 127.0.0.1 (tagged `# sn-ingest-bridge`) | `accb uninstall` |
| Laptop | LaunchDaemon `com.sn.ingest-bridge` on 127.0.0.1:443; it binds as root, then runs as `_servicenow` | `accb uninstall` |
| Laptop | `GODEBUG=http2client=0` in the agent's launchd plist; AI proxy config files in the agent cache | `accb uninstall` |

- The bridge never logs prompt text. It logs only message types, sizes and the instance's answer.
  `accb debug collect` output **can** contain prompt text; it stays in `logs/`, which git ignores.
- The bridge passes the agent's gRPC traffic through unchanged, using the agent's own certificate.
- It does not disable, bypass or reconfigure Zscaler, CrowdStrike or any other managed security tool.
