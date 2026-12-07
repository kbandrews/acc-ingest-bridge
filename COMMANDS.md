# Command cheat sheet

Run from the repo folder. `accb` asks for your Mac password when a command needs it, and never
runs the browser as root.

`[instance]` is your instance name (`myinstance`) or URL (`https://myinstance.service-now.com`).
The first command that needs it asks, then remembers it in `.accb-instance`. Pass it again only to
switch instances.

## Install and remove

| What | Command |
|---|---|
| Install or reinstall the agent (cloud mode, AI proxy) | `./accb install-acc [instance]` |
| … with a non-amer gateway or another version | `./accb install-acc [instance] --gateway <host>:443 --version 7.1.3` |
| Install the bridge | `./accb install [instance]` |
| … with your own site list | `./accb install [instance] --domains "chatgpt.com gemini.google.com"` |
| Remove the bridge (agent stays) | `./accb uninstall` |
| Remove and install again | `./accb reinstall [instance]` |

## Demo browser (no sudo)

| What | Command |
|---|---|
| Open the demo Chrome through the AI proxy | `./accb chrome` |
| … at a specific page | `./accb chrome https://chatgpt.com/` |
| Is it running with the proxy? | `./accb chrome status` |
| Close only the demo Chrome | `./accb chrome stop` |

Sign in to ChatGPT in the demo Chrome (a free account works); logged-out ChatGPT isn't captured.
After any agent restart, reload the page in the demo Chrome.

## Health and logs

| What | Command |
|---|---|
| Full health check | `./accb status` |
| Is chatgpt.com being decrypted? | `./accb test` |
| What the bridge delivered | `./accb logs bridge` (add `-f` to follow) |
| AI proxy log | `./accb logs proxy [-f]` |
| Agent log | `./accb logs agent [-f]` |
| Restart the agent | `./accb restart-agent` |
| Restart the bridge | `./accb restart-bridge` |

## Debug logging

| What | Command |
|---|---|
| Turn on AI proxy debug logging (restarts the agent) | `./accb debug on` |
| Turn it off | `./accb debug off` |
| Is it on? | `./accb debug status` |
| Save recent logs to `logs/` and summarize per site | `./accb debug collect` |

In the debug log, `action=mitm` means the site was decrypted, `action=tunnel` means it was passed
through, and `detection_no_match` means it was decrypted but no parser rule matched the request.

## AI sites

| What | Command |
|---|---|
| List the sites the proxy may decrypt | `./accb domains` |
| Add sites (exact host name) | `./accb add-domain chat.example.ai` |
| Remove sites | `./accb remove-domain grok.com` |

A site is decrypted only if it's in this list **and** in a parser rule. It shows in AI Control
Tower only if it's also in the Shadow AI Detection domain registry.

## Instance (System Definition → Scripts - Background, scope global)

| What | Script |
|---|---|
| Read-only health check | `instance/check-pipeline.js` |
| Set up (dry run first, then `DRY_RUN = false`) | `instance/setup-instance.js` |
| Load captured traffic into AI Control Tower now | `instance/run-loader-now.js` |
| Remove the endpoint | `instance/remove-instance.js` (`DRY_RUN = false`) |

Useful lists: `sn_acc_shadow_ai_conversation_list.do` (captured), `sn_shadow_ai_observation_list.do`
and `sn_shadow_ai_prompt_event_list.do` (AI Control Tower data), `sys_kafka_stream_list.do`,
`hermes_cluster_config_list.do`.

## Windows (untested)

Same commands through `.\windows\accb.cmd` (PowerShell). Use **Run as administrator** where macOS
asks for your Mac password, and a normal window for `chrome`. See [windows/README.md](windows/README.md).

| What | Command |
|---|---|
| Install the agent from the ACC MSI | `.\windows\accb.cmd install-acc [instance] --msi <file.msi> [--gateway <host>:443]` |
| Install the bridge | `.\windows\accb.cmd install [instance] [--domains "chatgpt.com gemini.google.com"] [--no-parser]` |
| Remove / reinstall | `.\windows\accb.cmd uninstall [--keep-config-files]` · `.\windows\accb.cmd reinstall [instance]` |
| Demo Chrome (normal window) | `.\windows\accb.cmd chrome [URL]` · `chrome stop` · `chrome status` |
| Health, decryption test | `.\windows\accb.cmd status` · `.\windows\accb.cmd test` |
| Restart | `.\windows\accb.cmd restart-agent` · `.\windows\accb.cmd restart-bridge` |
| Logs | `.\windows\accb.cmd logs bridge\|proxy\|agent [-f]` |
| Debug logging | `.\windows\accb.cmd debug on\|off\|status\|collect` |
| AI sites | `.\windows\accb.cmd domains` · `add-domain <host>` · `remove-domain <host>` |
| Help | `.\windows\accb.cmd help` |

Windows paths: agent data `C:\ProgramData\ServiceNow\agent-client-collector`, bridge
`C:\ProgramData\sn-ingest-bridge` (admin only), bridge log `C:\ProgramData\sn-ingest-bridge.log`,
scheduled task "SN Ingest Bridge", agent service `AgentClientCollector`.
