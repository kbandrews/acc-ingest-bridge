# Shared settings and helpers for the Windows scripts. Dot-sourced by accb.ps1, not run directly.
# Written for Windows PowerShell 5.1 (built into Windows 10/11). UNTESTED: see windows/README.md.
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

$WinDir   = $PSScriptRoot
$RepoRoot = Split-Path -Parent $WinDir

# Agent Client Collector (ServiceNow docs: "Install the Agent Client Collector on a Windows machine")
$AccService     = 'AgentClientCollector'
$AccServiceKey  = 'HKLM:\SYSTEM\CurrentControlSet\Services\AgentClientCollector'
$AccProgram     = Join-Path $env:ProgramFiles 'ServiceNow\agent-client-collector'   # application files
$AccData        = Join-Path $env:ProgramData 'ServiceNow\agent-client-collector'    # cache, config, log
$ConfigFilesDir = Join-Path $AccData 'cache\config-files'

# Bridge
$BridgeDir   = Join-Path $env:ProgramData 'sn-ingest-bridge'      # private: SYSTEM + Administrators only
$BridgeLog   = Join-Path $env:ProgramData 'sn-ingest-bridge.log'  # readable by users, kept on uninstall
$BridgeTask  = 'SN Ingest Bridge'
$BridgePath  = '/api/sn_acc_shadow_ai/aict_ingest_bridge/ingest'
$LocalCaCN   = 'SN Ingest Bridge Local CA'
$HostsFile   = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$Tag         = '# sn-ingest-bridge'
$DebugTag    = '# sn-ingest-bridge debug'
$ProxyPort   = 19280
$Helpers     = Join-Path $WinDir 'helpers.py'
$InstanceFile = Join-Path $RepoRoot '.accb-instance'

# One list for both platforms: read DEFAULT_DOMAINS from laptop/lib.sh.
$DefaultDomains = $null
$m = Select-String -LiteralPath (Join-Path $RepoRoot 'laptop\lib.sh') -Pattern '^DEFAULT_DOMAINS="([^"]*)"' | Select-Object -First 1
if ($m) { $DefaultDomains = $m.Matches[0].Groups[1].Value }

# ------------------------------------------------------------------ elevation
function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Assert-Admin {
    if (-not (Test-Admin)) {
        Write-Host "This command changes Windows settings. Open PowerShell with 'Run as administrator', cd to the repo and run it again."
        exit 1
    }
}
function Assert-NotAdmin {
    if (Test-Admin) {
        Write-Host "Run this command from a normal (not 'Run as administrator') PowerShell window: it opens apps as you."
        exit 1
    }
}

# ------------------------------------------------------------------ native commands
# Windows PowerShell 5.1 turns native stderr into terminating errors when $ErrorActionPreference is
# Stop, so native tools always run through these two helpers.
function Invoke-Exe {
    # Runs an exe, shows its output, returns its exit code.
    param([string]$Exe, [string[]]$ArgList = @())
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { & $Exe @ArgList | Out-Host; return $LASTEXITCODE } finally { $ErrorActionPreference = $old }
}
function Get-ExeOutput {
    # Runs an exe, returns its stdout lines (stderr dropped). Exit code in $script:ExeExit.
    param([string]$Exe, [string[]]$ArgList = @())
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $o = & $Exe @ArgList 2>$null; $script:ExeExit = $LASTEXITCODE; return @($o) } finally { $ErrorActionPreference = $old }
}

# ------------------------------------------------------------------ prerequisites
function Find-Python {
    # Python 3.8+ that SYSTEM can run (not the Microsoft Store alias under WindowsApps).
    $cands = New-Object System.Collections.Generic.List[string]
    $py = Get-Command py.exe -ErrorAction SilentlyContinue
    if ($py) { foreach ($l in (Get-ExeOutput $py.Source @('-3', '-c', 'import sys; print(sys.executable)'))) { if ($l) { $cands.Add("$l".Trim()) } } }
    foreach ($c in @(Get-Command python.exe -All -ErrorAction SilentlyContinue)) { $cands.Add($c.Source) }
    foreach ($p in $cands) {
        if (-not $p -or $p -like '*\WindowsApps\*' -or -not (Test-Path -LiteralPath $p)) { continue }
        $ok = Get-ExeOutput $p @('-c', 'import sys; print(sys.version_info >= (3, 8))')
        if ($ok -contains 'True') { return $p }
    }
    return $null
}
function Find-OpenSsl {
    $c = Get-Command openssl.exe -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    foreach ($p in @((Join-Path $env:ProgramFiles 'Git\mingw64\bin\openssl.exe'),
                     (Join-Path $env:ProgramFiles 'Git\usr\bin\openssl.exe'))) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return $null
}

# ------------------------------------------------------------------ agent
function Find-AccFile([string]$Name) {
    # The docs name the folders (cache, config, log under ProgramData) but not every file, so look.
    if (-not (Test-Path -LiteralPath $AccData)) { return $null }
    $f = Get-ChildItem -LiteralPath $AccData -Recurse -File -Filter $Name -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($f) { return $f.FullName } else { return $null }
}
function Get-AccExe {
    foreach ($p in @((Join-Path $AccProgram 'bin\acc.exe'), (Join-Path $AccProgram 'acc.exe'))) { if (Test-Path -LiteralPath $p) { return $p } }
    if (Test-Path -LiteralPath $AccProgram) {
        $f = Get-ChildItem -LiteralPath $AccProgram -Recurse -File -Filter 'acc.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($f) { return $f.FullName }
    }
    return $null
}
function Get-AccYml       { Find-AccFile 'acc.yml' }
function Get-GatewayFile  { Find-AccFile 'cnc.gateway-url.txt' }
function Get-ClientCert   { Find-AccFile 'cnc_chain.crt' }
function Get-ClientKey    { $c = Get-ClientCert; if (-not $c) { return $null }; $k = Join-Path (Split-Path -Parent $c) 'priv_key.pem'; if (Test-Path -LiteralPath $k) { return $k } else { return $null } }
function Get-AccLogDir    { $l = Join-Path $AccData 'log'; if (Test-Path -LiteralPath $l) { return $l }; $f = Find-AccFile 'acc.log'; if ($f) { return (Split-Path -Parent $f) }; return $l }

function Get-GatewayHost {
    $f = Get-GatewayFile
    if (-not $f) { return '' }
    $t = ([IO.File]::ReadAllText($f)).Trim()
    $t = $t -replace '^[a-z]+://', ''
    return ($t.Split(':')[0]).Trim()
}
function Get-AgentState {
    $s = Get-Service -Name $AccService -ErrorAction SilentlyContinue
    if ($s) { return "$($s.Status)" } else { return '' }
}
function Wait-Agent([int]$Seconds = 30) {
    for ($i = 0; $i -lt $Seconds; $i++) { if ((Get-AgentState) -eq 'Running') { return $true }; Start-Sleep -Seconds 1 }
    return $false
}
function Restart-Agent { Restart-Service -Name $AccService -Force }

# The agent service's environment (REG_MULTI_SZ "Environment" under its service key). The service
# reads it at start, so a change needs a service restart.
function Get-ServiceEnv {
    $p = Get-ItemProperty -LiteralPath $AccServiceKey -Name Environment -ErrorAction SilentlyContinue
    if ($null -eq $p) { return $null }
    return @($p.Environment)
}
function Set-ServiceEnv([string[]]$Values) {
    if (-not $Values -or $Values.Count -eq 0) {
        Remove-ItemProperty -LiteralPath $AccServiceKey -Name Environment -ErrorAction SilentlyContinue
    } else {
        New-ItemProperty -LiteralPath $AccServiceKey -Name Environment -PropertyType MultiString -Value $Values -Force | Out-Null
    }
}

# ------------------------------------------------------------------ network
function Test-Listening([int]$Port) {
    $c = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue |
         Where-Object { $_.LocalAddress -in @('127.0.0.1', '0.0.0.0', '::', '::1') }
    return [bool]$c
}
function Get-LocalHttp([string]$Url, [int]$TimeoutMs = 3000) {
    try {
        $r = [Net.HttpWebRequest]::Create($Url); $r.Proxy = $null; $r.Timeout = $TimeoutMs
        $resp = $r.GetResponse()
        try { return (New-Object IO.StreamReader($resp.GetResponseStream())).ReadToEnd() } finally { $resp.Close() }
    } catch { return '' }
}
function Get-PacDomains {
    $pac = Get-LocalHttp "http://127.0.0.1:$ProxyPort/proxy.pac"
    return @([regex]::Matches($pac, 'dnsDomainIs\(host, "([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
}
function Get-ProxiedIssuer([string]$TargetHost) {
    # CONNECT through the AI proxy and read the certificate it presents (any certificate accepted:
    # we only want to know who issued it). Returns $null if there is no answer.
    $tcp = New-Object Net.Sockets.TcpClient
    try {
        $iar = $tcp.BeginConnect('127.0.0.1', $ProxyPort, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne(3000)) { return $null }
        $tcp.EndConnect($iar)
        $tcp.ReceiveTimeout = 15000; $tcp.SendTimeout = 15000
        $ns = $tcp.GetStream()
        $req = [Text.Encoding]::ASCII.GetBytes("CONNECT ${TargetHost}:443 HTTP/1.1`r`nHost: ${TargetHost}:443`r`n`r`n")
        $ns.Write($req, 0, $req.Length)
        $hdr = New-Object Text.StringBuilder
        $b = New-Object byte[] 1
        while (-not $hdr.ToString().EndsWith("`r`n`r`n")) {
            if ($ns.Read($b, 0, 1) -le 0 -or $hdr.Length -gt 8192) { return $null }
            [void]$hdr.Append([char]$b[0])
        }
        if ($hdr.ToString() -notmatch '^HTTP/1\.[01] 200') { return $null }
        $accept = [Net.Security.RemoteCertificateValidationCallback] { param($s, $c, $ch, $e) $true }
        $ssl = New-Object Net.Security.SslStream($ns, $false, $accept)
        $ssl.AuthenticateAsClient($TargetHost, $null, [Security.Authentication.SslProtocols]::Tls12, $false)
        return (New-Object Security.Cryptography.X509Certificates.X509Certificate2($ssl.RemoteCertificate)).Issuer
    } catch { return $null } finally { $tcp.Close() }
}
function Resolve-GatewayDns([string]$Name) {
    # DNS only, skipping the hosts file (which may already point the name at the bridge).
    try {
        return @(Resolve-DnsName -Name $Name -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop |
                 Where-Object { $_.Type -eq 'A' } | ForEach-Object { $_.IPAddress })
    } catch { return @() }
}
function Clear-DnsCache { [void](Get-ExeOutput 'ipconfig.exe' @('/flushdns')) }

# ------------------------------------------------------------------ files and ACLs
$Utf8NoBom = New-Object Text.UTF8Encoding($false)
function Write-Utf8([string]$Path, [string]$Text) { [IO.File]::WriteAllText($Path, $Text, $Utf8NoBom) }

function Set-PrivateAcl([string]$Dir) {
    # SYSTEM and Administrators only, no inheritance from ProgramData (where Users can read and create).
    $r1 = Invoke-Exe 'icacls.exe' @($Dir, '/inheritance:r', '/grant:r', '*S-1-5-18:(OI)(CI)F', '*S-1-5-32-544:(OI)(CI)F', '/Q')
    $r2 = Invoke-Exe 'icacls.exe' @($Dir, '/setowner', '*S-1-5-32-544', '/Q')
    if ($r1 -ne 0 -or $r2 -ne 0) { throw "Could not restrict the permissions on $Dir" }
}
function Test-TrustedOwner([string]$Path) {
    $o = (Get-Acl -LiteralPath $Path).Owner
    return ($o -match '^(NT AUTHORITY\\SYSTEM|BUILTIN\\Administrators)$')
}
function Remove-FileSecurely([string]$Path) {
    # Overwrite with random bytes, then delete (like rm -P on macOS; SSDs may keep old blocks).
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $len = (Get-Item -LiteralPath $Path).Length
    $rnd = New-Object byte[] ([Math]::Max($len, 1))
    (New-Object Security.Cryptography.RNGCryptoServiceProvider).GetBytes($rnd)
    [IO.File]::WriteAllBytes($Path, $rnd)
    Remove-Item -LiteralPath $Path -Force
}

# Install record (the macOS state.env): what existed before, so uninstall can put it back.
function Read-State {
    $f = Join-Path $BridgeDir 'state.json'
    if (Test-Path -LiteralPath $f) { return ([IO.File]::ReadAllText($f) | ConvertFrom-Json) }
    return $null
}
function Save-State($State) { Write-Utf8 (Join-Path $BridgeDir 'state.json') ($State | ConvertTo-Json -Depth 5) }
function Get-StateValue($State, [string]$Name) {
    if ($null -ne $State -and ($State.PSObject.Properties.Name -contains $Name)) { return $State.$Name }
    return $null
}

# acc.yml: remove lines carrying a tag, in place.
function Remove-TaggedYmlLines([string]$TagText) {
    $yml = Get-AccYml
    if (-not $yml) { return $false }
    $text = [IO.File]::ReadAllText($yml)
    if (-not $text.Contains($TagText)) { return $false }
    $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $kept = @($text -split "`r?`n" | Where-Object { -not $_.Contains($TagText) })
    Write-Utf8 $yml (($kept -join $nl).TrimEnd() + $nl)
    return $true
}

# ------------------------------------------------------------------ output
function Protect-Text {
    # Hide JWTs, cookies, authorization headers and secret-looking values (same rules as macOS scrub).
    process {
        $l = "$_" -replace 'eyJ[\w-]+\.[\w-]+\.[\w-]+', '<jwt>'
        $l = $l -replace '(?i)((?:authorization|cookie|set-cookie)\s*[:=]\s*)\S.*', '$1<hidden>'
        $l = $l -replace '(?i)^(\s*[\w.-]*(?:key|secret|token|passw|credential)[\w.-]*\s*[:=]\s*).+', '$1<hidden>'
        $l
    }
}
function ConvertTo-PlainText([Security.SecureString]$Secure) {
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}

# Options like the macOS scripts: --domains "a b", --no-parser. One leading dash also works.
function Get-Opt([string]$Token) { if ($Token -match '^--?([A-Za-z][\w-]*)$') { return $Matches[1].ToLower() }; return $null }
