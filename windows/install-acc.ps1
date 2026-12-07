# Install (or reinstall) the Agent Client Collector with the AI proxy on Windows, connected to your
# instance through ITOM Cloud Services (no MID server). Windows counterpart of laptop/install-acc.sh.
#   .\windows\accb.cmd install-acc [instance] --msi C:\path\agent-client-collector-<version>.msi [--gateway HOST:443]
# UNTESTED on Windows: see windows/README.md.
#
# The instance's install_agent endpoint only serves the Linux/macOS script, so you supply the
# Windows MSI yourself (same ACC version as the macOS default, 7.1.x). The script checks it is signed
# by ServiceNow, asks for the registration key at a hidden prompt, copies any existing agent data
# folder into a backup, uninstalls the old agent, and installs with the documented MID-less
# AI proxy parameters (ServiceNow docs, "Set up an AI proxy"):
#   msiexec /i <msi> /quiet /qn /norestart CONNECT_WITHOUT_MID="true" ACC_CNC="<gateway>"
#           REGISTRATION_KEY="<key>" INSTANCE_URL="https://<instance>" AI_PROXY_ENABLED="true" LOCALUSERNAME="LocalSystem"

function Get-MsiProperty([string]$Msi, [string]$Name) {
    try {
        $wi = New-Object -ComObject WindowsInstaller.Installer
        $db = $wi.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $wi, @($Msi, 0))
        $view = $db.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $db, @("SELECT Value FROM Property WHERE Property='$Name'"))
        [void]$view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null)
        $rec = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
        if ($null -eq $rec) { return '' }
        return $rec.GetType().InvokeMember('StringData', 'GetProperty', $null, $rec, 1)
    } catch { return '' }
}

function Get-InstalledAccProducts {
    $keys = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
              'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
    return @(Get-ItemProperty -Path $keys -ErrorAction SilentlyContinue |
             Where-Object { ($_.PSObject.Properties.Name -contains 'DisplayName') -and $_.DisplayName -like '*Agent Client Collector*' -and $_.PSChildName -match '^\{[0-9A-Fa-f-]+\}$' })
}

function Install-Acc {
    param([string]$InstanceUrl, [string[]]$Argv = @())
    Assert-Admin
    $msi = ''; $gateway = 'itomcnc-prod-gateway-amer.sncapps.service-now.com:443'
    for ($i = 0; $i -lt $Argv.Count; $i++) {
        switch (Get-Opt $Argv[$i]) {
            'msi'     { $i++; if ($i -lt $Argv.Count) { $msi = $Argv[$i] } }
            'gateway' { $i++; if ($i -lt $Argv.Count) { $gateway = $Argv[$i] } }
            'version' { Write-Host '--version does not apply on Windows: the version is the MSI you pass with --msi.'; exit 1 }
            default   { Write-Host "Unknown option $($Argv[$i])"; exit 1 }
        }
    }
    if ($gateway -notmatch ':') { $gateway = "${gateway}:443" }
    if (-not $msi) {
        Write-Host 'Usage: .\windows\accb.cmd install-acc [instance] --msi C:\path\agent-client-collector-<version>.msi [--gateway HOST:443]'
        Write-Host 'Download the Windows MSI for ACC 7.1.x yourself (see windows\README.md, step 4).'
        exit 1
    }
    if (Test-Path -LiteralPath $BridgeDir) {
        Write-Host "The bridge is installed ($BridgeDir). Remove it first: .\windows\accb.cmd uninstall"
        Write-Host '(Reinstalling the agent would drop the bridge settings on the agent service.)'
        exit 1
    }

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $work = Join-Path $env:ProgramData "sn-acc-install-$stamp"
    New-Item -ItemType Directory -Path $work | Out-Null
    Set-PrivateAcl $work
    Write-Host "Working folder (SYSTEM and Administrators only): $work"

    Write-Host ''; Write-Host '== 1/5 Checking the MSI'
    $msi = (Resolve-Path -LiteralPath $msi -ErrorAction Stop).Path
    if ($msi -notlike '*.msi') { Write-Host "Not an .msi file: $msi"; exit 1 }
    $sig = Get-AuthenticodeSignature -LiteralPath $msi
    $signer = if ($sig.SignerCertificate) { $sig.SignerCertificate.Subject } else { '(none)' }
    if ($sig.Status -ne 'Valid' -or $signer -notmatch 'ServiceNow') {
        Write-Host "The MSI is not validly signed by ServiceNow (status: $($sig.Status); signer: $signer). Stopping."
        exit 1
    }
    $ver = Get-MsiProperty $msi 'ProductVersion'
    Write-Host "MSI: $msi"
    Write-Host "signed by: $signer"
    Write-Host "version: $(if ($ver) { $ver } else { 'unknown' })"
    if ($ver -and $ver -notmatch '^7\.(1|[2-9])\.') { Write-Host 'WARNING: this repo was built with ACC 7.1.x; older agents have known AI proxy problems (docs/known-issues.md #4).' }

    Write-Host ''; Write-Host '== 2/5 Registration key'
    $keySecure = Read-Host 'Paste the registration key from sn_agent_registration_key (input hidden)' -AsSecureString
    $key = ConvertTo-PlainText $keySecure
    if (-not $key) { Write-Host 'No key entered, stopping.'; exit 1 }
    if ($key.Contains('"')) { Write-Host 'The key contains a double quote, which msiexec cannot take on its command line. Use another key.'; exit 1 }

    Write-Host ''; Write-Host "== 3/5 Backing up and removing any existing ACC install (backup: $work\old)"
    $products = Get-InstalledAccProducts
    if (Test-Path -LiteralPath $AccData) {
        Stop-Service -Name $AccService -Force -ErrorAction SilentlyContinue
        Copy-Item -LiteralPath $AccData -Destination (Join-Path $work 'old\programdata-agent-client-collector') -Recurse -Force
        Write-Host "  copied $AccData"
    }
    foreach ($p in $products) {
        Write-Host "  uninstalling $($p.DisplayName) $($p.DisplayVersion) $($p.PSChildName)"
        $u = Start-Process -FilePath 'msiexec.exe' -ArgumentList "/x $($p.PSChildName) /quiet /qn /norestart" -Wait -PassThru
        if ($u.ExitCode -notin @(0, 1605, 3010)) {
            Write-Host "  msiexec /x failed with exit code $($u.ExitCode). If your agent requires a maintenance token to"
            Write-Host '  uninstall, remove it by the ServiceNow-documented procedure first. Stopping; the backup is above.'
            exit 1
        }
    }

    Write-Host ''; Write-Host "== 4/5 Installing (AI proxy on, cloud-connected via $gateway)"
    $msiLog = Join-Path $work 'install.log'
    $argLine = ('/i "{0}" /quiet /qn /norestart /l*v "{1}" CONNECT_WITHOUT_MID="true" ACC_CNC="{2}" REGISTRATION_KEY="{3}" ' +
                'INSTANCE_URL="{4}" AI_PROXY_ENABLED="true" LOCALUSERNAME="LocalSystem"') -f $msi, $msiLog, $gateway, $key, $InstanceUrl
    $r = Start-Process -FilePath 'msiexec.exe' -ArgumentList $argLine -Wait -PassThru
    $argLine = $null
    # The verbose MSI log can echo property values; take the key out of it.
    if (Test-Path -LiteralPath $msiLog) {
        $logText = [IO.File]::ReadAllText($msiLog)
        if ($logText.Contains($key)) { Write-Utf8 $msiLog ($logText.Replace($key, '<redacted>')) }
        $logText = $null
    }
    $key = $null
    if ($r.ExitCode -notin @(0, 3010)) { Write-Host "msiexec failed with exit code $($r.ExitCode). Log: $msiLog"; exit 1 }

    Write-Host ''; Write-Host '== 5/5 Checks'
    Write-Host 'Waiting 30s for the agent to start...'
    Start-Sleep -Seconds 30
    $acc = Get-AccExe
    if ($acc) { [void](Invoke-Exe $acc @('version')) } else { Write-Host "acc.exe not found under $AccProgram" }
    Write-Host "agent service: $(Get-AgentState)"
    $gwf = Get-GatewayFile
    if ($gwf) { Write-Host ("gateway file: {0} -> {1}" -f $gwf, ([IO.File]::ReadAllText($gwf)).Trim()) } else { Write-Host 'gateway file: missing' }
    $yml = Get-AccYml
    if ($yml -and -not ([IO.File]::ReadAllLines($yml) -contains 'ai-proxy-enabled: true')) {
        Write-Host "WARNING: acc.yml ($yml) has no standalone 'ai-proxy-enabled: true' line; the AI proxy may be off (docs/known-issues.md #10 is the macOS form of this)."
    }
    $accLog = Join-Path (Get-AccLogDir) 'acc.log'
    if (Test-Path -LiteralPath $accLog) { Get-Content -LiteralPath $accLog -Tail 25 | Protect-Text } else { Write-Host 'No acc.log yet' }
    Write-Host ''
    Write-Host "Done. Install log: $msiLog"
    Write-Host "Look for 'registration' success and 'successfully connected' to the gateway above, then run:"
    Write-Host "  .\windows\accb.cmd install $InstanceUrl"
}
