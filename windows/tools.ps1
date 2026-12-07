# Daily-use commands on Windows: chrome, status, test, logs, debug, domains. Windows counterparts of
# laptop/demo-chrome.sh, status.sh, logs.sh, debug.sh and add-domain.sh. Dot-sourced by accb.ps1.
# UNTESTED on Windows: see windows/README.md.

# ------------------------------------------------------------------ demo Chrome (never elevated)
$ChromeProfile = if ($env:ACCB_CHROME_PROFILE) { $env:ACCB_CHROME_PROFILE } else { Join-Path $env:USERPROFILE 'chrome-aict-demo' }

function Find-Chrome {
    if ($env:ACCB_CHROME_EXE -and (Test-Path -LiteralPath $env:ACCB_CHROME_EXE)) { return $env:ACCB_CHROME_EXE }
    foreach ($base in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA)) {
        if (-not $base) { continue }
        $p = Join-Path $base 'Google\Chrome\Application\chrome.exe'
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return $null
}
function Get-DemoChromeProcesses {
    $needle = "--user-data-dir=$ChromeProfile"
    return @(Get-CimInstance Win32_Process -Filter "Name = 'chrome.exe'" -ErrorAction SilentlyContinue |
             Where-Object { $_.CommandLine -and $_.CommandLine.Contains($needle) })
}
function Get-DemoChromeMain {
    # The browser process is the one without a --type= switch (renderers, GPU etc. have one).
    return (Get-DemoChromeProcesses | Where-Object { $_.CommandLine -notmatch '--type=' } | Select-Object -First 1)
}
function Stop-DemoChrome {
    $procs = @(Get-DemoChromeProcesses)
    if (-not $procs.Count) { Write-Host 'Demo Chrome is not running.'; return }
    $main = Get-DemoChromeMain
    if ($main) { [void](Get-ExeOutput 'taskkill.exe' @('/PID', "$($main.ProcessId)", '/T')) }   # polite close first
    for ($i = 0; $i -lt 10 -and @(Get-DemoChromeProcesses).Count; $i++) { Start-Sleep -Seconds 1 }
    Get-DemoChromeProcesses | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Write-Host 'Demo Chrome closed.'
}
function Get-ProxyConnectionCount {
    return @(Get-NetTCPConnection -RemoteAddress 127.0.0.1 -RemotePort $ProxyPort -State Established -ErrorAction SilentlyContinue).Count
}
function Invoke-DemoChrome {
    param([string[]]$Argv = @())
    Assert-NotAdmin
    $action = 'start'; $url = ''
    if ($Argv.Count -ge 1) { $action = $Argv[0] }
    if ($Argv.Count -ge 2) { $url = $Argv[1] }
    if ($action -match '^https?://') { $url = $action; $action = 'start' }
    switch ($action) {
        { $_ -in @('start', 'open') } {
            if (-not $url) { $url = 'https://chatgpt.com/' }
            $chrome = Find-Chrome
            if (-not $chrome) { Write-Host 'Google Chrome not found. Set ACCB_CHROME_EXE to chrome.exe.'; exit 1 }
            if (-not (Get-LocalHttp "http://127.0.0.1:$ProxyPort/proxy.pac")) {
                Write-Host "WARNING: nothing answers on 127.0.0.1:$ProxyPort; is the agent running? (.\windows\accb.cmd status)"
            }
            # Chrome hands a relaunch to an already-running copy and ignores new flags, so close it first.
            if (@(Get-DemoChromeProcesses).Count) { Stop-DemoChrome }
            Start-Process -FilePath $chrome -ArgumentList @("--user-data-dir=`"$ChromeProfile`"", "--proxy-server=http://127.0.0.1:$ProxyPort",
                '--no-first-run', '--no-default-browser-check', $url)
            Start-Sleep -Seconds 3
            $main = Get-DemoChromeMain
            if ($main -and $main.CommandLine.Contains('--proxy-server=')) {
                Write-Host "Demo Chrome is running (pid $($main.ProcessId)) with all traffic through the AI proxy."
                Write-Host "Profile: $ChromeProfile. Sign in to ChatGPT there (a free account works); logged-out ChatGPT is not captured."
            } else {
                Write-Host 'Demo Chrome did not start with the proxy flag. Try: .\windows\accb.cmd chrome stop   then .\windows\accb.cmd chrome'
            }
        }
        { $_ -in @('stop', 'close') } { Stop-DemoChrome }
        'status' { Show-DemoChromeStatus }
        default { Write-Host 'Usage: .\windows\accb.cmd chrome [start [URL]|stop|status]'; exit 1 }
    }
}
function Show-DemoChromeStatus {
    $main = Get-DemoChromeMain
    if ($main) {
        Write-Host "Demo Chrome running: pid $($main.ProcessId)"
        $flag = [regex]::Match($main.CommandLine, '--proxy-(server|pac-url)=\S+').Value
        if ($flag) { Write-Host "  $flag" } else { Write-Host '  WARNING: started without a proxy flag' }
    } else {
        Write-Host 'Demo Chrome is not running. Start it with: .\windows\accb.cmd chrome'
    }
    Write-Host "Connections to the AI proxy: $(Get-ProxyConnectionCount)"
}

# ------------------------------------------------------------------ status (works without admin)
function Show-Status {
    function ok([string]$m)   { Write-Host "  [ OK ] $m" }
    function bad([string]$m)  { Write-Host "  [FAIL] $m" }
    function info([string]$m) { Write-Host "  [info] $m" }

    Write-Host 'Agent Client Collector'
    $acc = Get-AccExe
    if ($acc) { ok "installed: $((Get-ExeOutput $acc @('version')) | Select-Object -First 1)" } else { bad 'not installed (.\windows\accb.cmd install-acc <instance> --msi <file>)' }
    $s = Get-AgentState
    if ($s -eq 'Running') { ok "service $AccService running" } else { bad "service $AccService state: $(if ($s) { $s } else { 'not installed' })" }
    $gw = Get-GatewayHost
    if ($gw) { ok "cloud gateway: $gw" } else { bad "no cnc.gateway-url.txt under $AccData (agent not in cloud mode?)" }
    if (@(Get-ServiceEnv) -contains 'GODEBUG=http2client=0') { ok 'agent keeps /ingest on HTTP/1.1' } else { info 'GODEBUG not set on the agent service (bridge not installed?)' }

    Write-Host ''; Write-Host 'AI proxy'
    $pac = Get-LocalHttp "http://127.0.0.1:$ProxyPort/proxy.pac"
    if (-not $pac) { bad "nothing answers on 127.0.0.1:$ProxyPort" }
    elseif ($pac -match 'no domains configured') { bad 'proxy has no domain list (config files missing; reinstall the bridge)' }
    else { ok "listening on 127.0.0.1:$ProxyPort, intercept list: $((Get-PacDomains) -join ' ')" }
    $issuer = Get-ProxiedIssuer 'chatgpt.com'
    if (-not $issuer) { bad 'could not fetch chatgpt.com through the proxy' }
    elseif ($issuer -match 'AI Proxy CA') { ok "decrypting chatgpt.com (issuer: $issuer)" }
    else { info "chatgpt.com through the proxy is NOT decrypted (issuer: $issuer)" }

    Write-Host ''; Write-Host 'Ingest bridge'
    $task = Get-ScheduledTask -TaskName $BridgeTask -ErrorAction SilentlyContinue
    if ($task) {
        ok "scheduled task '$BridgeTask' installed"
        if ("$($task.State)" -eq 'Running') { ok 'bridge task running' } else { bad "bridge task state: $($task.State)" }
    } elseif (Test-Admin) { bad 'bridge not installed (.\windows\accb.cmd install <instance>)' }
    else { info "scheduled task not visible without admin; run status from an administrator PowerShell to check it" }
    if (Test-Listening 443) { ok 'listening on 127.0.0.1:443' } else { bad 'nothing listening on 127.0.0.1:443' }
    $hostsOk = $gw -and (@([IO.File]::ReadAllLines($HostsFile) | Where-Object { $_ -match ('^127\.0\.0\.1\s+' + [regex]::Escape($gw) + '(\s|$)') }).Count -gt 0)
    if ($hostsOk) { ok "hosts file sends $gw to the bridge" } else { bad 'no hosts-file entry for the gateway' }
    if (Get-ChildItem Cert:\LocalMachine\Root | Where-Object { $_.Subject -like "*CN=$LocalCaCN*" }) { ok 'local CA in LocalMachine\Root' } else { bad 'local CA missing from LocalMachine\Root' }
    if (Test-Path -LiteralPath $BridgeLog) {
        $posts = @(Select-String -LiteralPath $BridgeLog -Pattern 'POST /ingest' -SimpleMatch | ForEach-Object { $_.Line })
        $lastStatus = $posts | Where-Object { $_ -match 'ai-proxy-enabled-status' } | Select-Object -Last 1
        $lastConv = $posts | Where-Object { $_ -notmatch 'ai-proxy-enabled-status' } | Select-Object -Last 1
        if ($lastStatus) { ok "last proxy status report delivered: $($lastStatus.Substring(0, [Math]::Min(19, $lastStatus.Length)))" } else { info 'no proxy status report yet' }
        if ($lastConv) { ok "last AI traffic delivered: $($lastConv.Substring(0, [Math]::Min(19, $lastConv.Length))) -> $([regex]::Match($lastConv, 'instance HTTP \d+').Value)" } else { info 'no AI traffic delivered yet' }
        $err = $posts | Where-Object { $_ -notmatch 'instance HTTP 200' } | Select-Object -Last 1
        if ($err) { info "last failed post: $($err.Substring(0, [Math]::Min(200, $err.Length)))" }
    }

    Write-Host ''; Write-Host 'Browser'
    Show-DemoChromeStatus
    $ie = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
    $autoUrl = if ($ie -and ($ie.PSObject.Properties.Name -contains 'AutoConfigURL')) { $ie.AutoConfigURL } else { '' }
    info "Windows auto-proxy (PAC) for this user: $(if ($autoUrl) { $autoUrl } else { 'none' }) (the demo Chrome does not need it)"
}

function Invoke-ProxyTest {
    $issuer = Get-ProxiedIssuer 'chatgpt.com'
    Write-Host "chatgpt.com through the AI proxy is issued by: $(if ($issuer) { $issuer } else { '<no answer>' })"
    if ($issuer -match 'AI Proxy CA') { Write-Host 'OK: the proxy is decrypting it.' } else { Write-Host 'Not decrypted; see .\windows\accb.cmd status'; exit 1 }
}

# ------------------------------------------------------------------ logs
function Show-Logs {
    param([string[]]$Argv = @())
    $which = if ($Argv.Count -ge 1) { $Argv[0] } else { 'bridge' }
    $follow = ($Argv.Count -ge 2 -and $Argv[1] -eq '-f')
    switch ($which) {
        'bridge' { $file = $BridgeLog }
        'proxy'  { Assert-Admin; $file = Join-Path (Get-AccLogDir) 'ai_proxy.log' }
        'agent'  { Assert-Admin; $file = Join-Path (Get-AccLogDir) 'acc.log' }
        default  { Write-Host 'Usage: .\windows\accb.cmd logs bridge|proxy|agent [-f]'; exit 1 }
    }
    if (-not (Test-Path -LiteralPath $file)) { Write-Host "No log at $file"; exit 1 }
    if ($follow) { Get-Content -LiteralPath $file -Tail 40 -Wait | Protect-Text } else { Get-Content -LiteralPath $file -Tail 60 | Protect-Text }
}

# ------------------------------------------------------------------ debug logging
function Invoke-Debug {
    param([string[]]$Argv = @())
    Assert-Admin
    $yml = Get-AccYml
    if (-not $yml) { Write-Host "acc.yml not found under $AccData"; exit 1 }
    $sub = if ($Argv.Count -ge 1) { $Argv[0] } else { 'status' }
    switch ($sub) {
        'on' {
            $text = [IO.File]::ReadAllText($yml)
            if ($text.Contains($DebugTag)) { Write-Host 'Debug logging is already on.'; return }
            $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
            $sep = if ($text.Length -gt 0 -and -not $text.EndsWith("`n")) { $nl } else { '' }
            Write-Utf8 $yml ($text + $sep + "ai-proxy-log-level: debug $DebugTag" + $nl)
            Restart-Agent; [void](Wait-Agent 30); Start-Sleep -Seconds 5
            Write-Host "Debug logging on; agent: $(Get-AgentState)."
            Write-Host "Restarting the agent drops the demo Chrome's connections: reload the page before testing."
        }
        'off' {
            if (Remove-TaggedYmlLines $DebugTag) {
                Restart-Agent; [void](Wait-Agent 30)
                Write-Host "Debug logging off; agent: $(Get-AgentState). Reload the page in the demo Chrome."
            } else { Write-Host 'Debug logging was not on.' }
        }
        'collect' {
            $logs = Join-Path $RepoRoot 'logs'
            if (-not (Test-Path -LiteralPath $logs)) { New-Item -ItemType Directory -Path $logs | Out-Null }
            $out = Join-Path $logs ("acc-proxy-debug-{0}.txt" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
            $logDir = Get-AccLogDir
            $lines = New-Object System.Collections.Generic.List[string]
            $lines.Add('=== ai_proxy.log (last 600 lines)')
            Get-Content -LiteralPath (Join-Path $logDir 'ai_proxy.log') -Tail 600 -ErrorAction SilentlyContinue | ForEach-Object { $lines.Add($_) }
            $lines.Add(''); $lines.Add('=== acc.log AI proxy / ingest lines (last 80)')
            @(Select-String -LiteralPath (Join-Path $logDir 'acc.log') -Pattern 'ai-proxy|ai proxy|ingest|user_sys_id|sender|gateway' -ErrorAction SilentlyContinue) |
                Select-Object -Last 80 | ForEach-Object { $lines.Add($_.Line) }
            $lines.Add(''); $lines.Add('=== bridge log (last 40)')
            Get-Content -LiteralPath $BridgeLog -Tail 40 -ErrorAction SilentlyContinue | ForEach-Object { $lines.Add($_) }
            $scrubbed = @($lines | Protect-Text)
            Write-Utf8 $out (($scrubbed -join "`r`n") + "`r`n")
            Write-Host "Wrote $out ($($scrubbed.Count) lines). It may contain prompt text; it stays on this PC."
            Write-Host 'Quick summary of what the proxy did per site:'
            $scrubbed | ForEach-Object { [regex]::Matches($_, 'host=\S+ action=(mitm|tunnel)') | ForEach-Object { $_.Value } } |
                Group-Object | Sort-Object Count -Descending | Select-Object -First 15 | ForEach-Object { '{0,7} {1}' -f $_.Count, $_.Name }
            $scrubbed | ForEach-Object { [regex]::Matches($_, '\[detection_no_match\] \[[^\]]+\] \[(GET|POST)\] \[[^\]?]+') | ForEach-Object { $_.Value } } |
                Group-Object | Sort-Object Count -Descending | Select-Object -First 10 | ForEach-Object { '{0,7} {1}' -f $_.Count, $_.Name }
        }
        'status' { if ([IO.File]::ReadAllText($yml).Contains($DebugTag)) { Write-Host 'Debug logging is ON.' } else { Write-Host 'Debug logging is off.' } }
        default { Write-Host 'Usage: .\windows\accb.cmd debug on|off|collect|status'; exit 1 }
    }
}

# ------------------------------------------------------------------ AI sites
function Invoke-Domains {
    param([string]$Action, [string[]]$Domains = @())
    Assert-Admin
    $f = Join-Path $ConfigFilesDir 'ai-monitored-domains.json'
    if (-not (Test-Path -LiteralPath $f)) { Write-Host "$f not found. Is the bridge installed? (.\windows\accb.cmd install ...)"; exit 1 }
    $py = Find-Python
    if (-not $py) { Write-Host 'Python 3 not found.'; exit 1 }
    if ($Action -eq 'list') { [void](Invoke-Exe $py @($Helpers, 'domains', $f, 'list')); return }
    if (-not $Domains.Count) { Write-Host 'Usage: .\windows\accb.cmd add-domain|remove-domain <exact.host.name> [...]'; exit 1 }
    if ((Invoke-Exe $py (@($Helpers, 'domains', $f, $Action) + $Domains)) -ne 0) { exit 1 }
    Restart-Agent
    Write-Host 'Agent restarted; waiting...'; [void](Wait-Agent 30); Start-Sleep -Seconds 15
    Select-String -LiteralPath (Join-Path (Get-AccLogDir) 'ai_proxy.log') -Pattern 'interception domains synced|monitored domains reloaded' -ErrorAction SilentlyContinue |
        Select-Object -Last 2 | ForEach-Object { $_.Line }
    Write-Host 'Done. Reload the page in the demo Chrome before testing.'
}
