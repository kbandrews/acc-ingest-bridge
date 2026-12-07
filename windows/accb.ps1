# accb for Windows: one command for everything on the laptop side, like ./accb on macOS.
# Run it through accb.cmd (which starts Windows PowerShell 5.1 for this script):
#   .\windows\accb.cmd help
# UNTESTED on Windows: see windows/README.md for what a tester should check.
$all = [string[]]@($args)   # before dot-sourcing, which could reset $args in this scope
. (Join-Path $PSScriptRoot 'lib.ps1')
. (Join-Path $PSScriptRoot 'install-bridge.ps1')
. (Join-Path $PSScriptRoot 'uninstall-bridge.ps1')
. (Join-Path $PSScriptRoot 'install-acc.ps1')
. (Join-Path $PSScriptRoot 'tools.ps1')

trap {
    Write-Host "ERROR: $_"
    Write-Host 'If this happened during install, clean up with: .\windows\accb.cmd uninstall   (from an administrator PowerShell)'
    exit 1
}

# Instance URL: taken from the first argument (a full URL or just the instance name), else from
# $env:ACCB_INSTANCE, else from the last one used (saved in .accb-instance, git-ignored), else asked.
# There is no default instance.
function ConvertTo-InstanceUrl([string]$Value) {
    $v = "$Value".Trim()
    if ($v -match '^https://[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.service-now\.com/?$') { return $v.TrimEnd('/') }
    if ($v -match '^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.service-now\.com/?$') { return 'https://' + $v.TrimEnd('/') }
    if ($v -match '^[A-Za-z0-9-]+$') { return "https://$v.service-now.com" }
    return $null
}
function Select-Instance([string[]]$Argv) {
    # Returns @(instanceUrl, remainingArgs)
    $rest = $Argv
    $url = $null
    if ($Argv.Count -ge 1 -and $Argv[0] -and -not $Argv[0].StartsWith('-')) {
        $url = ConvertTo-InstanceUrl $Argv[0]
        if (-not $url) { Write-Host "Not a ServiceNow instance name or URL: $($Argv[0])"; exit 1 }
        $rest = if ($Argv.Count -gt 1) { [string[]]$Argv[1..($Argv.Count - 1)] } else { [string[]]@() }
    } else {
        $saved = if ($env:ACCB_INSTANCE) { $env:ACCB_INSTANCE } elseif (Test-Path -LiteralPath $InstanceFile) { ([IO.File]::ReadAllText($InstanceFile)).Trim() } else { '' }
        if ($saved) {
            $url = ConvertTo-InstanceUrl $saved
            if (-not $url) { Write-Host "Saved instance is not valid: $saved"; exit 1 }
            Write-Host "Instance: $url  (pass a different one as the first argument to change it)"
        } else {
            $ans = Read-Host "Your ServiceNow instance (name like 'myinstance', or full URL)"
            $url = ConvertTo-InstanceUrl $ans
            if (-not $url) { Write-Host "Not a ServiceNow instance name or URL: $ans"; exit 1 }
        }
    }
    try { Write-Utf8 $InstanceFile $url } catch { }
    return @($url, $rest)
}

function Show-Usage {
    @'
accb (Windows) - Agent Client Collector ingest bridge (demo workaround for missing Hermes)
UNTESTED on Windows: see windows\README.md.

Setup / removal (run from an administrator PowerShell)
  [instance] is your instance name ("myinstance") or URL. Asked the first time, then remembered.
  .\windows\accb.cmd install-acc [instance] --msi <file.msi> [--gateway HOST:443]
                                    install or reinstall the agent with the AI proxy, cloud mode
  .\windows\accb.cmd install [instance] [--domains "a.com b.com"] [--no-parser] [--system-proxy]
                                    install the bridge (asks for a ServiceNow login)
  .\windows\accb.cmd uninstall [--keep-config-files]
                                    remove the bridge, put the agent back as it was
  .\windows\accb.cmd reinstall [instance]
                                    check everything, then uninstall and install

Daily use
  .\windows\accb.cmd chrome [URL]   open the demo Chrome through the AI proxy (normal PowerShell)
  .\windows\accb.cmd chrome stop | status
  .\windows\accb.cmd status         health check of agent, proxy, bridge, browser
  .\windows\accb.cmd test           is chatgpt.com being decrypted by the proxy?
  .\windows\accb.cmd restart-agent  restart the agent (reload the demo Chrome page afterwards)
  .\windows\accb.cmd restart-bridge

Logs and troubleshooting
  .\windows\accb.cmd logs bridge [-f]   what the bridge delivered to the instance
  .\windows\accb.cmd logs proxy [-f]    AI proxy log (administrator)
  .\windows\accb.cmd logs agent [-f]    agent log (administrator)
  .\windows\accb.cmd debug on | off | status    AI proxy debug logging (restarts the agent)
  .\windows\accb.cmd debug collect      save recent proxy/agent/bridge logs to logs\

AI sites
  .\windows\accb.cmd domains            list the sites the proxy may decrypt
  .\windows\accb.cmd add-domain <domain>...     add sites (exact host, e.g. chat.example.ai)
  .\windows\accb.cmd remove-domain <domain>...
'@ | Write-Host
}

$cmd = if ($all.Count -ge 1) { $all[0] } else { 'help' }
$rest = if ($all.Count -gt 1) { [string[]]$all[1..($all.Count - 1)] } else { [string[]]@() }

switch ($cmd) {
    'install-acc' { $sel = Select-Instance $rest; Install-Acc -InstanceUrl $sel[0] -Argv $sel[1] }
    'install'     { $sel = Select-Instance $rest; Install-Bridge -InstanceUrl $sel[0] -Argv $sel[1] }
    'reinstall' {
        $sel = Select-Instance $rest
        Assert-Admin
        foreach ($t in $sel[1]) {
            $o = Get-Opt $t
            if ($o -and $o -notin @('domains', 'no-parser', 'system-proxy')) { Write-Host "Unknown option $t"; exit 1 }
        }
        Write-Host '== Checking prerequisites before removing the current bridge'
        $problems = @(Test-BridgePrereqs -InstanceUrl $sel[0] -Reinstall)
        if ($problems.Count) { $problems | ForEach-Object { Write-Host "  $_" }; Write-Host 'Nothing was changed.'; exit 1 }
        Uninstall-Bridge
        Install-Bridge -InstanceUrl $sel[0] -Argv $sel[1]
    }
    'uninstall'      { Uninstall-Bridge -Argv $rest }
    'chrome'         { Invoke-DemoChrome -Argv $rest }
    'status'         { Show-Status }
    'test'           { Invoke-ProxyTest }
    'restart-agent'  { Assert-Admin; Restart-Agent; Write-Host 'Agent restarted. Reload the demo Chrome page.' }
    'restart-bridge' {
        Assert-Admin
        Stop-ScheduledTask -TaskName $BridgeTask -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        Start-ScheduledTask -TaskName $BridgeTask
        Write-Host 'Bridge restarted.'
    }
    'logs'          { Show-Logs -Argv $rest }
    'debug'         { Invoke-Debug -Argv $rest }
    'domains'       { Invoke-Domains -Action 'list' }
    'add-domain'    { Invoke-Domains -Action 'add' -Domains $rest }
    'remove-domain' { Invoke-Domains -Action 'remove' -Domains $rest }
    { $_ -in @('help', '-h', '--help', '/?') } { Show-Usage }
    default { Write-Host "Unknown command: $cmd"; Write-Host ''; Show-Usage; exit 1 }
}
