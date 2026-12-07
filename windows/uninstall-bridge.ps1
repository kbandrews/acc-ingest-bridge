# Remove the local ingest bridge and put the agent back the way install-bridge.ps1 found it (the
# Windows counterpart of laptop/uninstall-bridge.sh). The Agent Client Collector stays installed.
#   .\windows\accb.cmd uninstall [--keep-config-files]
# UNTESTED on Windows: see windows/README.md. Every step tolerates a partial install.

function Uninstall-Bridge {
    param([string[]]$Argv = @())
    Assert-Admin
    $ErrorActionPreference = 'Continue'   # keep going: a half-installed bridge must still come out
    $keepConfig = $false
    foreach ($a in $Argv) { if ((Get-Opt $a) -eq 'keep-config-files') { $keepConfig = $true } else { Write-Host "Unknown option $a"; exit 1 } }
    $state = Read-State

    Write-Host 'Stopping the bridge'
    if (Get-ScheduledTask -TaskName $BridgeTask -ErrorAction SilentlyContinue) {
        Stop-ScheduledTask -TaskName $BridgeTask -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $BridgeTask -Confirm:$false -ErrorAction SilentlyContinue
    }
    # A bridge.py still running from the bridge folder (task stop interrupted, or started by hand).
    Get-CimInstance Win32_Process -Filter "Name LIKE 'python%'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains((Join-Path $BridgeDir 'bridge.py')) } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; Write-Host "  stopped pid $($_.ProcessId)" }

    Write-Host 'Removing the hosts-file line'
    $text = [IO.File]::ReadAllText($HostsFile)
    if ($text -match '# sn-ingest-bridge|# sn-ingest-shim') {
        Copy-Item -LiteralPath $HostsFile -Destination "$HostsFile.sn-ingest-bridge.bak" -Force
        $kept = @([IO.File]::ReadAllLines($HostsFile) | Where-Object { $_ -notmatch '# sn-ingest-bridge|# sn-ingest-shim' })
        [IO.File]::WriteAllLines($HostsFile, [string[]]$kept, [Text.Encoding]::ASCII)
    }
    Clear-DnsCache

    Write-Host 'Removing the local CA from the LocalMachine Root store'
    $tpFile = Join-Path $BridgeDir 'certs\local-ca.thumbprint'
    if (Test-Path -LiteralPath $tpFile) {
        $tp = ([IO.File]::ReadAllText($tpFile)).Trim()
        if ($tp) { Remove-Item -LiteralPath "Cert:\LocalMachine\Root\$tp" -ErrorAction SilentlyContinue }
    }
    # Catch any other copies (older or interrupted installs) by name.
    Get-ChildItem Cert:\LocalMachine\Root | Where-Object { $_.Subject -like "*CN=$LocalCaCN*" } | Remove-Item -ErrorAction SilentlyContinue
    if (Get-ChildItem Cert:\LocalMachine\Root | Where-Object { $_.Subject -like "*CN=$LocalCaCN*" }) {
        Write-Host "  WARNING: '$LocalCaCN' is still in LocalMachine\Root; remove it in certlm.msc"
    } else { Write-Host '  removed' }

    Write-Host "Restoring the agent service environment"
    if ((Get-StateValue $state 'ENV_EXISTED') -eq 1) {
        Set-ServiceEnv ([string[]]@(Get-StateValue $state 'ENV_PRIOR'))
    } elseif ((Get-StateValue $state 'ENV_EXISTED') -eq 0) {
        Set-ServiceEnv @()
    } else {
        # No install record: remove only our GODEBUG entry.
        $cur = Get-ServiceEnv
        if ($null -ne $cur) { Set-ServiceEnv ([string[]]@($cur | Where-Object { $_ -and $_ -ne 'GODEBUG=http2client=0' })) }
    }

    Write-Host 'Removing tagged acc.yml lines (debug logging, old domain lists)'
    if (Remove-TaggedYmlLines $DebugTag) { Write-Host '  debug logging off' }
    if (Remove-TaggedYmlLines $Tag) { Write-Host '  removed other bridge lines' }

    $existed = Get-StateValue $state 'CONFIG_FILES_EXISTED'
    $backup = Join-Path $BridgeDir 'backup\config-files'
    if ($keepConfig) {
        Write-Host "Keeping the AI proxy config files in $ConfigFilesDir (--keep-config-files)"
    } elseif ($existed -eq 1 -and (Test-Path -LiteralPath $backup)) {
        Write-Host 'Restoring the AI proxy config files that existed before install'
        Remove-Item -LiteralPath $ConfigFilesDir -Recurse -Force -ErrorAction SilentlyContinue
        Copy-Item -LiteralPath $backup -Destination $ConfigFilesDir -Recurse
    } elseif ($existed -eq 0) {
        Write-Host 'Removing the AI proxy config files the bridge placed'
        foreach ($f in @('ai_parser.json', 'ai-monitored-domains.json', 'ai-monitored-domains.json.bak')) {
            Remove-Item -LiteralPath (Join-Path $ConfigFilesDir $f) -Force -ErrorAction SilentlyContinue
        }
        if ((Test-Path -LiteralPath $ConfigFilesDir) -and -not (Get-ChildItem -LiteralPath $ConfigFilesDir -Force)) { Remove-Item -LiteralPath $ConfigFilesDir }
        $cache = Join-Path $AccData 'cache'
        if ((Get-StateValue $state 'CACHE_DIR_CREATED') -eq 1 -and (Test-Path -LiteralPath $cache) -and -not (Get-ChildItem -LiteralPath $cache -Force)) { Remove-Item -LiteralPath $cache }
    } else {
        Write-Host "No install record for the AI proxy config files; leaving $ConfigFilesDir as is."
    }

    if ((Get-StateValue $state 'SYSTEM_PROXY') -eq 1 -and (Get-AccExe)) {
        Write-Host 'Restoring the system proxy setting the agent changed (--system-proxy)'
        [void](Invoke-Exe (Get-AccExe) @('ai-proxy', 'mechanism', 'system-proxy', 'restore'))
    }

    Write-Host 'Restarting the agent'
    if (Get-Service -Name $AccService -ErrorAction SilentlyContinue) {
        Restart-Service -Name $AccService -Force -ErrorAction SilentlyContinue
        if (Wait-Agent 30) { Write-Host '  agent running' } else { Write-Host '  WARNING: the agent is not running; check: .\windows\accb.cmd logs agent' }
    }

    Write-Host "Deleting $BridgeDir (includes the stored ServiceNow login)"
    $credFile = Join-Path $BridgeDir 'cred.json'
    if (Test-Path -LiteralPath $credFile) { Remove-FileSecurely $credFile }
    Remove-Item -LiteralPath $BridgeDir -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $BridgeDir) { Write-Host "  WARNING: could not delete all of $BridgeDir; delete it by hand" }
    Write-Host ''
    Write-Host "Done. The bridge log is kept at $BridgeLog."
    Write-Host 'The agent is back on the real gateway (it will show HTTP 500 on ingest until Hermes is provisioned).'
    Write-Host 'Close the demo Chrome with: .\windows\accb.cmd chrome stop'
}
