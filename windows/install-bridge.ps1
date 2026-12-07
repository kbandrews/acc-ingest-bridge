# Install the local ingest bridge on Windows (the Windows counterpart of laptop/install-bridge.sh).
# Dot-sourced by accb.ps1:   .\windows\accb.cmd install [instance] [--domains "a.com b.com"] [--no-parser] [--system-proxy]
# UNTESTED on Windows: see windows/README.md.
#
# What it changes (all reversed by: .\windows\accb.cmd uninstall):
#   1. C:\ProgramData\sn-ingest-bridge\  bridge.py, its config, certificates and your ServiceNow login.
#      The folder ACL is SYSTEM + Administrators only, set before anything secret is written.
#   2. A local CA "SN Ingest Bridge Local CA" in LocalMachine\Root, name-constrained to the gateway
#      hostname; its private key is overwritten and deleted right after signing one certificate.
#   3. One hosts-file line pointing the gateway hostname at 127.0.0.1 (tagged "# sn-ingest-bridge").
#   4. Scheduled task "SN Ingest Bridge": runs bridge.py as SYSTEM on 127.0.0.1:443, at startup and
#      re-checked every 5 minutes (a second copy is never started).
#   5. Agent: GODEBUG=http2client=0 in the AgentClientCollector service environment, and the AI proxy
#      config files (ai_parser.json, ai-monitored-domains.json) normally delivered through Hermes.
#   6. Only with --system-proxy: the agent's system-proxy mechanism.

function Test-BridgePrereqs {
    # Everything that must be true before install changes anything. reinstall runs this first, so a
    # failing reinstall stops before it uninstalls the working bridge.
    param([string]$InstanceUrl, [switch]$Reinstall)
    $problems = New-Object System.Collections.Generic.List[string]
    if (-not $DefaultDomains) { $problems.Add("Could not read DEFAULT_DOMAINS from laptop\lib.sh (is the repo complete?)") }
    if (-not (Find-Python)) { $problems.Add("Python 3.8+ not found. Install it from python.org (tick 'Add python.exe to PATH'; 'for all users' recommended), then open a new PowerShell window.") }
    if (-not (Find-OpenSsl)) { $problems.Add("openssl.exe not found. Install Git for Windows (it includes openssl), or put openssl.exe on PATH.") }
    if (-not (Get-AccExe) -or -not (Get-Service -Name $AccService -ErrorAction SilentlyContinue)) {
        $problems.Add("Agent Client Collector is not installed. Run: .\windows\accb.cmd install-acc $InstanceUrl --msi <path to the ACC .msi>")
    } else {
        if (-not (Wait-Agent 30)) { $problems.Add("The agent service ($AccService) is not running. Check: .\windows\accb.cmd logs agent") }
        if (-not (Get-GatewayHost)) { $problems.Add("No cnc.gateway-url.txt under $AccData. The agent must be installed in cloud mode (CONNECT_WITHOUT_MID). See windows\README.md.") }
        if (-not (Get-ClientCert) -or -not (Get-ClientKey)) { $problems.Add("Agent client certificate (cnc_chain.crt + priv_key.pem) not found under $AccData. Has the agent registered?") }
    }
    if (-not $Reinstall) {
        if (Test-Path -LiteralPath $BridgeDir) { $problems.Add("$BridgeDir already exists. Run: .\windows\accb.cmd uninstall   then try again.") }
        if ((Test-Path -LiteralPath $HostsFile) -and ([IO.File]::ReadAllText($HostsFile)).Contains($Tag)) { $problems.Add("An old '$Tag' line is in the hosts file. Run: .\windows\accb.cmd uninstall") }
        if (Get-ScheduledTask -TaskName $BridgeTask -ErrorAction SilentlyContinue) { $problems.Add("Scheduled task '$BridgeTask' already exists. Run: .\windows\accb.cmd uninstall") }
        if (Test-Listening 443) { $problems.Add("Something already listens on port 443 (IIS, a VM tool, another proxy?). The bridge needs 127.0.0.1:443.") }
    }
    return $problems
}

function Install-Bridge {
    param([string]$InstanceUrl, [string[]]$Argv = @())
    Assert-Admin
    $domains = $DefaultDomains; $parserFlag = @(); $systemProxy = $false
    for ($i = 0; $i -lt $Argv.Count; $i++) {
        switch (Get-Opt $Argv[$i]) {
            'domains'      { $i++; if ($i -ge $Argv.Count) { Write-Host '--domains needs a value'; exit 1 }; $domains = $Argv[$i] }
            'no-parser'    { $parserFlag = @('--no-parser') }
            'system-proxy' { $systemProxy = $true }
            default        { Write-Host "Unknown option $($Argv[$i])"; exit 1 }
        }
    }

    Write-Host '== 0/8 Pre-flight checks'
    $problems = @(Test-BridgePrereqs -InstanceUrl $InstanceUrl)
    if ($problems.Count) { $problems | ForEach-Object { Write-Host "  $_" }; exit 1 }
    $py = Find-Python; $openssl = Find-OpenSsl; $gw = Get-GatewayHost
    $clientCert = Get-ClientCert; $clientKey = Get-ClientKey
    Write-Host "instance: $InstanceUrl"
    Write-Host "gateway:  $gw"
    Write-Host "python:   $py"
    Write-Host "openssl:  $openssl"

    Write-Host ''; Write-Host '== 1/8 Resolving the real gateway (before the hosts file changes)'
    $ips = @(Resolve-GatewayDns $gw)
    if (-not $ips.Count) { Write-Host "Could not resolve $gw"; exit 1 }
    $ips | ForEach-Object { Write-Host $_ }

    Write-Host ''; Write-Host '== 2/8 ServiceNow login the bridge uses to call the instance'
    Write-Host 'Any internal user with access to the endpoint works (admin on a demo instance is fine).'
    Write-Host "It is stored in $BridgeDir (SYSTEM and Administrators only) and deleted by 'accb uninstall'."
    $snUser = Read-Host 'ServiceNow username'
    $snPassSecure = Read-Host 'ServiceNow password (hidden)' -AsSecureString
    if (-not $snUser -or $snPassSecure.Length -eq 0) { Write-Host 'Username and password are required.'; exit 1 }

    New-Item -ItemType Directory -Path $BridgeDir | Out-Null
    Set-PrivateAcl $BridgeDir                                   # before anything secret is written
    New-Item -ItemType Directory -Path (Join-Path $BridgeDir 'backup'), (Join-Path $BridgeDir 'certs'), (Join-Path $BridgeDir 'work') | Out-Null
    $state = [ordered]@{ installed_at = (Get-Date).ToString('s'); python = $py }
    Save-State $state
    Copy-Item -LiteralPath (Join-Path $RepoRoot 'laptop\bridge.py') -Destination (Join-Path $BridgeDir 'bridge.py')
    $cred = Join-Path $BridgeDir 'cred.json'
    $env:SN_USER = $snUser; $env:SN_PASS = ConvertTo-PlainText $snPassSecure
    try { $rc = Invoke-Exe $py @($Helpers, 'write-cred', $cred) } finally { Remove-Item Env:\SN_PASS, Env:\SN_USER -ErrorAction SilentlyContinue }
    if ($rc -ne 0) { Write-Host 'Could not write the login file. Run: .\windows\accb.cmd uninstall'; exit 1 }

    # The bridge log lives outside the private folder so 'accb logs bridge' works without admin.
    if ((Test-Path -LiteralPath $BridgeLog) -and -not (Test-TrustedOwner $BridgeLog)) { Remove-Item -LiteralPath $BridgeLog -Force }
    if (-not (Test-Path -LiteralPath $BridgeLog)) { New-Item -ItemType File -Path $BridgeLog | Out-Null }

    $certs = Join-Path $BridgeDir 'certs'
    $config = [ordered]@{
        listen_host  = '127.0.0.1'
        listen_port  = 443
        instance_url = $InstanceUrl
        bridge_path  = $BridgePath
        cred_file    = $cred
        gateway_host = $gw
        gateway_ips  = @($ips)
        server_cert  = (Join-Path $certs 'gateway-leaf.pem')
        server_key   = (Join-Path $certs 'gateway-leaf.key')
        client_cert  = $clientCert
        client_key   = $clientKey
        log_file     = $BridgeLog
    }
    $configPath = Join-Path $BridgeDir 'config.json'
    Write-Utf8 $configPath ($config | ConvertTo-Json -Depth 5)
    $bridgePy = Join-Path $BridgeDir 'bridge.py'

    Write-Host 'Checking the login against the instance endpoint (empty batch, creates nothing)...'
    if ((Invoke-Exe $py @($bridgePy, $configPath, '--selftest')) -ne 0) {
        Write-Host 'The instance endpoint rejected the call. Check the username/password, and that instance/setup-instance.js'
        Write-Host 'created the endpoint (README step 2). Then run: .\windows\accb.cmd uninstall   and retry.'
        exit 1
    }
    # Staged now, so a login that can't read the config files fails before Windows is changed.
    Write-Host 'Downloading the AI proxy config files from the instance (staged; placed in step 6)...'
    $staged = Join-Path $BridgeDir 'config-files.staged'
    if ((Invoke-Exe $py (@($bridgePy, $configPath, '--fetch-config', $staged, '--domains', $domains) + $parserFlag)) -ne 0) {
        Write-Host 'Could not read the config files with this login (it needs read access to sn_agent_configuration_file'
        Write-Host 'and its attachments; admin works). Run: .\windows\accb.cmd uninstall   and retry.'
        exit 1
    }

    Write-Host ''; Write-Host "== 3/8 Minting a local CA (name-constrained to $gw) and a gateway certificate"
    $w = Join-Path $BridgeDir 'work'
    Write-Utf8 (Join-Path $w 'ca.cnf') @"
[req]
distinguished_name = dn
[dn]
[v3_ca]
basicConstraints = critical, CA:TRUE, pathlen:0
keyUsage = critical, keyCertSign, cRLSign
nameConstraints = critical, permitted;DNS:$gw
subjectKeyIdentifier = hash
"@
    Write-Utf8 (Join-Path $w 'leaf.cnf') @"
[v3_leaf]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = serverAuth
subjectAltName = DNS:$gw
authorityKeyIdentifier = keyid
"@
    # Git's MSYS openssl would rewrite "/O=.../CN=..." as a file path without these.
    $env:MSYS_NO_PATHCONV = '1'; $env:MSYS2_ARG_CONV_EXCL = '*'
    $caKey = Join-Path $w 'ca.key'; $caPem = Join-Path $certs 'local-ca.cer'
    $leafKey = Join-Path $certs 'gateway-leaf.key'; $leafPem = Join-Path $certs 'gateway-leaf.pem'; $csr = Join-Path $w 'leaf.csr'
    $serial = '0x' + ((Get-ExeOutput $openssl @('rand', '-hex', '12')) -join '').Trim()
    $steps = @(
        @('ecparam', '-name', 'prime256v1', '-genkey', '-noout', '-out', $caKey),
        @('req', '-new', '-x509', '-sha256', '-key', $caKey, '-days', '365', '-config', (Join-Path $w 'ca.cnf'), '-extensions', 'v3_ca',
          '-subj', "/O=Local demo/CN=$LocalCaCN", '-out', $caPem),
        @('ecparam', '-name', 'prime256v1', '-genkey', '-noout', '-out', $leafKey),
        @('req', '-new', '-sha256', '-key', $leafKey, '-subj', "/CN=$gw", '-config', (Join-Path $w 'ca.cnf'), '-out', $csr),
        @('x509', '-req', '-sha256', '-in', $csr, '-CA', $caPem, '-CAkey', $caKey, '-set_serial', $serial, '-days', '365',
          '-extfile', (Join-Path $w 'leaf.cnf'), '-extensions', 'v3_leaf', '-out', $leafPem)
    )
    foreach ($s in $steps) {
        if ((Invoke-Exe $openssl $s) -ne 0) {
            Remove-FileSecurely $caKey
            Write-Host "openssl failed ($($s[0])). Run: .\windows\accb.cmd uninstall"; exit 1
        }
    }
    Remove-FileSecurely $caKey   # CA key destroyed: nothing else can ever be signed by this CA
    Remove-Item -LiteralPath (Join-Path $w '*') -Force -ErrorAction SilentlyContinue
    Write-Host 'Adding the local CA to the LocalMachine Root store...'
    $imported = Import-Certificate -FilePath $caPem -CertStoreLocation Cert:\LocalMachine\Root
    Write-Utf8 (Join-Path $certs 'local-ca.thumbprint') $imported.Thumbprint
    $leaf = New-Object Security.Cryptography.X509Certificates.X509Certificate2($leafPem)
    $chain = New-Object Security.Cryptography.X509Certificates.X509Chain($true)   # machine context
    $chain.ChainPolicy.RevocationMode = [Security.Cryptography.X509Certificates.X509RevocationMode]::NoCheck
    if ($chain.Build($leaf)) {
        Write-Host "Windows trusts the bridge certificate for $gw"
    } else {
        $chain.ChainStatus | ForEach-Object { Write-Host "  $($_.Status): $($_.StatusInformation)" }
        Write-Host 'Windows does not trust the bridge certificate. Run: .\windows\accb.cmd uninstall'; exit 1
    }

    Write-Host ''; Write-Host '== 4/8 Starting the bridge (scheduled task, SYSTEM)'
    $action = New-ScheduledTaskAction -Execute $py -Argument ('"{0}" "{1}"' -f $bridgePy, $configPath) -WorkingDirectory $BridgeDir
    $triggers = @(
        (New-ScheduledTaskTrigger -AtStartup),
        # Keep-alive: every 5 minutes; with -MultipleInstances IgnoreNew it only starts a stopped bridge.
        (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 5))
    )
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
        -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $BridgeTask -Action $action -Trigger $triggers -Principal $principal -Settings $settings `
        -Description 'ACC ingest bridge (demo workaround). Remove with accb uninstall.' | Out-Null
    Start-ScheduledTask -TaskName $BridgeTask
    for ($t = 0; $t -lt 20 -and -not (Test-Listening 443); $t++) { Start-Sleep -Seconds 1 }   # it resolves DNS first
    Get-Content -LiteralPath $BridgeLog -Tail 2 -ErrorAction SilentlyContinue
    if (-not (Test-Listening 443)) { Write-Host "Bridge is not listening on 127.0.0.1:443; see $BridgeLog. Run: .\windows\accb.cmd uninstall"; exit 1 }

    Write-Host ''; Write-Host "== 5/8 Pointing $gw at the bridge in the hosts file"
    Copy-Item -LiteralPath $HostsFile -Destination (Join-Path $BridgeDir 'backup\hosts')
    $text = [IO.File]::ReadAllText($HostsFile)
    $sep = if ($text.Length -gt 0 -and -not $text.EndsWith("`n")) { "`r`n" } else { '' }
    [IO.File]::AppendAllText($HostsFile, "$sep`r`n127.0.0.1 $gw $Tag`r`n", [Text.Encoding]::ASCII)
    Clear-DnsCache

    Write-Host ''; Write-Host '== 6/8 AI proxy config files (normally delivered over Hermes)'
    if (Test-Path -LiteralPath $ConfigFilesDir) {
        Copy-Item -LiteralPath $ConfigFilesDir -Destination (Join-Path $BridgeDir 'backup\config-files') -Recurse
        $state.CONFIG_FILES_EXISTED = 1
    } else { $state.CONFIG_FILES_EXISTED = 0 }
    $cacheDir = Join-Path $AccData 'cache'
    if (-not (Test-Path -LiteralPath $cacheDir)) { New-Item -ItemType Directory -Path $cacheDir | Out-Null; $state.CACHE_DIR_CREATED = 1 }
    Save-State $state
    if (-not (Test-Path -LiteralPath $ConfigFilesDir)) { New-Item -ItemType Directory -Path $ConfigFilesDir | Out-Null }
    Copy-Item -Path (Join-Path $staged '*.json') -Destination $ConfigFilesDir -Force
    Remove-Item -LiteralPath $staged -Recurse -Force
    Get-ChildItem -LiteralPath $ConfigFilesDir | ForEach-Object { Write-Host $_.Name }

    Write-Host ''; Write-Host '== 7/8 Agent: keep /ingest on HTTP/1.1, then restart'
    $prior = Get-ServiceEnv
    $state.ENV_EXISTED = [int]($null -ne $prior)
    $state.ENV_PRIOR = @($prior | Where-Object { $_ })
    Save-State $state
    $newEnv = @(@($prior | Where-Object { $_ -and $_ -notlike 'GODEBUG=*' }) + 'GODEBUG=http2client=0')
    Set-ServiceEnv $newEnv
    Restart-Agent
    Write-Host 'Waiting for the agent...'
    if (-not (Wait-Agent 30)) { Write-Host 'WARNING: the agent is not running yet; check: .\windows\accb.cmd logs agent' }
    Start-Sleep -Seconds 15
    if ($systemProxy) {
        [void](Invoke-Exe (Get-AccExe) @('ai-proxy', 'mechanism', 'system-proxy', 'set'))
        $state.SYSTEM_PROXY = 1; Save-State $state
    }

    Write-Host ''; Write-Host '== 8/8 Checks'
    Write-Host "agent: $(Get-AgentState)"
    Write-Host '-- domains the proxy will intercept (from its PAC file):'
    Get-PacDomains | ForEach-Object { Write-Host "  $_" }
    Write-Host '-- bridge log:'; Get-Content -LiteralPath $BridgeLog -Tail 5 -ErrorAction SilentlyContinue
    Write-Host ''
    Write-Host "Installed. Look for 'POST /ingest ... ai-proxy-enabled-status -> instance HTTP 200' in the bridge log above"
    Write-Host '(it can take a minute; check with: .\windows\accb.cmd status). Then, from a NORMAL (not administrator) PowerShell:'
    Write-Host '  .\windows\accb.cmd chrome     # opens a separate Chrome that goes through the AI proxy'
}
