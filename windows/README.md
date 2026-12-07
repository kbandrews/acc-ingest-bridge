# ACC Ingest Bridge on Windows (UNTESTED)

> **Status: untested.** These scripts were written on a Mac from ServiceNow's ACC documentation and
> the macOS version. They have never run on Windows, and no PowerShell parser was available to check
> them. Treat the first run as a test. Use a demo laptop or VM you can rebuild, and work through the
> [tester checklist](#tester-checklist). Please report what you find, so this note can change.

The Windows version does the same job as the macOS one. The instance side (README steps 1–3) and
`laptop/bridge.py` are shared. Only the laptop scripts differ. Read the main [README](../README.md)
first; this page covers only what's different.

## Requirements

- Windows 10 or 11 (x64), an administrator account, and the built-in **Windows PowerShell 5.1**.
- **Python 3.8+** from python.org. Tick "Add python.exe to PATH"; "Install for all users" is
  recommended. The Microsoft Store `python.exe` alias isn't used, because the bridge runs as SYSTEM.
- **openssl.exe**. Git for Windows includes one (`C:\Program Files\Git\mingw64\bin\openssl.exe` or
  `...\usr\bin\openssl.exe`), and the scripts find it there. Anything on `PATH` also works.
- Google Chrome.
- The **ACC Windows MSI** for ACC 7.1.x. The instance's `install_agent` endpoint serves only the
  Linux/macOS script, so get the signed MSI from your usual ServiceNow source and pass it with
  `--msi`. The script refuses an MSI that isn't validly signed by ServiceNow.
- The same instance setup as macOS: README steps 1–3 (`check-pipeline.js`, `setup-instance.js`,
  a registration key).

## Running it

Open PowerShell in the repo folder. Use **Run as administrator** for install, uninstall, restarts,
logs proxy/agent, debug and the domain commands. Use a **normal** window for `chrome`; `status`,
`test` and `logs bridge` work in either.

```powershell
.\windows\accb.cmd help
```

`accb.cmd` starts `windows\accb.ps1` with `-ExecutionPolicy Bypass` for that one process; no machine
or user setting changes. If Group Policy enforces an execution policy that still blocks it, stop and
ask your IT team rather than working around it.

The instance works like on macOS. It comes from the first argument, else `$env:ACCB_INSTANCE`, else
`.accb-instance` in the repo (git-ignored), else a prompt. There is no default instance.

### Step 4: install the agent (cloud mode, AI proxy on)

```powershell
.\windows\accb.cmd install-acc myinstance --msi C:\Users\me\Downloads\agent-client-collector-7.1.3.msi
```

- It asks for the registration key at a hidden prompt.
- It copies any existing `C:\ProgramData\ServiceNow\agent-client-collector` into
  `C:\ProgramData\sn-acc-install-<time>\old`, then uninstalls the old agent with `msiexec /x`.
  Program Files is reinstalled from the MSI.
- It installs with the documented MID-less AI proxy parameters: `CONNECT_WITHOUT_MID="true"`,
  `ACC_CNC`, `REGISTRATION_KEY`, `INSTANCE_URL`, `AI_PROXY_ENABLED="true"` and
  `LOCALUSERNAME="LocalSystem"`.
- Use `--gateway <host>:443` for a non-`amer` gateway. `--version` doesn't apply; the MSI sets the
  version.
- While msiexec runs, the key is visible on its command line to administrators on that PC. It is
  removed from the verbose MSI log afterwards.

### Step 5: install the bridge

```powershell
.\windows\accb.cmd install                     # same options as macOS: --domains "...", --no-parser, --system-proxy
```

### Steps 6–7: verify and demo

```powershell
.\windows\accb.cmd status
.\windows\accb.cmd chrome                      # normal PowerShell; sign in to ChatGPT (a free account works)
.\windows\accb.cmd logs bridge -f
```

Remove it with `.\windows\accb.cmd uninstall`, then `.\windows\accb.cmd chrome stop`.

## How Windows differs from macOS

| Piece | macOS | Windows |
|---|---|---|
| Agent service | LaunchDaemon `com.sn.acc` | service `AgentClientCollector` |
| Agent files | `/opt/servicenow/agent-client-collector`, `/Library/Application Support/servicenow/agent-client-collector` | `C:\Program Files\ServiceNow\agent-client-collector`; `C:\ProgramData\ServiceNow\agent-client-collector` (cache, config, log) |
| `acc.yml`, `cnc.gateway-url.txt`, `cert\cnc\cnc_chain.crt` + `priv_key.pem` | fixed paths | **found by searching** under the ProgramData folder (the docs name the folders, not these files) |
| GODEBUG=http2client=0 | `EnvironmentVariables` in the agent plist | `Environment` (REG_MULTI_SZ) under `HKLM\SYSTEM\CurrentControlSet\Services\AgentClientCollector`; the prior value is recorded and restored |
| Hosts file | `/etc/hosts` | `C:\Windows\System32\drivers\etc\hosts` (+ `ipconfig /flushdns`) |
| Local CA trust | System keychain | `Cert:\LocalMachine\Root`, removed by thumbprint and by name on uninstall |
| Bridge process | LaunchDaemon; binds as root, then runs as `_servicenow` | scheduled task "SN Ingest Bridge" as **SYSTEM** (Windows has no switch-user-after-bind; the agent itself runs as LocalSystem). Starts at boot; a 5-minute trigger restarts it if it stopped |
| Bridge files | `/opt/sn-ingest-bridge` (root-only, cred mode 600) | `C:\ProgramData\sn-ingest-bridge` (ACL: SYSTEM + Administrators only, owner Administrators, set before any secret is written) |
| Bridge log | `/Library/Logs/sn-ingest-bridge.log` | `C:\ProgramData\sn-ingest-bridge.log` (`log_file` in the bridge config; kept on uninstall) |
| Real-gateway DNS lookup | `dig` (ignores `/etc/hosts`) | `Resolve-DnsName -DnsOnly -NoHostsFile` |
| CA key destruction | `rm -P` | overwritten with random bytes, then deleted |
| Demo Chrome profile | `~/chrome-aict-demo` | `%USERPROFILE%\chrome-aict-demo` (override: `ACCB_CHROME_PROFILE`, `ACCB_CHROME_EXE`) |
| Decryption test | `curl -v` issuer line | a CONNECT through the proxy, then read the presented certificate's issuer |

Safety properties are the same as on macOS:
- reinstall checks every prerequisite before it uninstalls anything;
- the config files are fetched (staged) before any system change;
- `state.json` records what existed before, for a clean restore;
- credentials sit in an ACL-restricted folder;
- passwords and keys are read at hidden prompts;
- secrets are scrubbed from log output.

## Tester checklist

Note the actual value or behaviour for each item, especially where it differs.

1. **Launch:** `.\windows\accb.cmd help` runs. Options like `--domains "a b"` and `logs bridge -f`
   reach the script intact through `accb.cmd` / `-File`.
2. **Agent layout after `install-acc`:** the real paths of `acc.exe`, `acc.yml`,
   `cnc.gateway-url.txt`, `cnc_chain.crt`, `priv_key.pem`, `acc.log`, `ai_proxy.log` and
   `cache\config-files`, and whether the client key is a PEM file at all.
3. **install-acc:**
   - the signature check passes on a genuine MSI;
   - msiexec accepts the AI proxy properties;
   - an existing agent is backed up and uninstalled (or a maintenance token blocks it);
   - the agent registers and reaches the gateway;
   - `install.log` doesn't contain the key.
4. **Prerequisites:** Python is found (not the WindowsApps alias) and runs as SYSTEM. openssl is
   found, and Git's MSYS build doesn't mangle `-subj "/O=Local demo/CN=..."`.
5. **Certificates:**
   - the CA lands in `LocalMachine\Root`;
   - `X509Chain` builds;
   - the agent (Go) accepts the name-constrained leaf, with no `x509:` errors in `acc.log`;
   - no `ca.key` is left anywhere.
6. **Bridge task:**
   - it runs as SYSTEM, listens on 127.0.0.1:443 and writes `C:\ProgramData\sn-ingest-bridge.log`;
   - it comes back within 5 minutes after you kill `python.exe`, and after a reboot;
   - Windows Firewall shows no prompt.
7. **Gateway DNS:** after the hosts change, `Resolve-DnsName -DnsOnly -NoHostsFile <gateway>` still
   returns the real addresses (also from `powershell.exe` started by SYSTEM). The bridge log shows
   `alpn=h2 -> relay to gateway` without `cannot reach real gateway`.
8. **Hosts file:** Defender, CrowdStrike or Zscaler don't revert or block the hosts line.
9. **GODEBUG:** after the service restart, `/ingest` arrives as HTTP/1.1. The bridge log shows
   `POST /ingest ... ai-proxy-enabled-status -> instance HTTP 200`.
10. **AI proxy:** it listens on 127.0.0.1:19280 and serves `/proxy.pac`. `.\windows\accb.cmd test`
    shows an issuer containing `AI Proxy CA` (note the real issuer name if it differs).
11. **Demo Chrome:** `chrome`, `chrome status` and `chrome stop` work from a normal window and
    refuse in an elevated one. Status shows the `--proxy-server` flag and live connections.
12. **End to end:** a prompt in signed-in ChatGPT, then `acc_shadow_ai -> instance HTTP 200` in the
    bridge log, then `instance/run-loader-now.js`, then the prompt in `sn_shadow_ai_prompt_event`.
13. **Other commands:**
    - `domains`, `add-domain` and `remove-domain` (the agent restarts and the PAC list changes);
    - `debug on/off/status/collect` (the `acc.yml` tag line, and the `logs\` file is scrubbed);
    - `restart-agent` and `restart-bridge`.
14. **Uninstall:**
    - the task, the hosts line and the CA are gone;
    - the service `Environment` is back to its prior value (test once with and once without a
      pre-existing value);
    - the config files are restored or removed per `state.json`;
    - the agent is running and `C:\ProgramData\sn-ingest-bridge` is gone.
15. **Reinstall safety:** with Python temporarily off `PATH`, `reinstall` stops at the prerequisite
    check and leaves the working bridge alone.
16. **Without admin:** `status`, `test` and `logs bridge` work; the admin-only commands print the
    "Run as administrator" message.
