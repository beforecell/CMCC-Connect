param([switch]$Preview)
$ErrorActionPreference = 'Stop'
$base = Join-Path $env:LOCALAPPDATA 'CMCCConnect'
$archive = Join-Path $base 'Archive\20261210-incident'
$original = Join-Path $archive 'original'
$taskName = 'CMCCConnect Watchdog'
$files = @('CMCC-Daemon.ps1','Connect-CMCC.ps1','Toggle-CMCCDaemon.ps1')
$watchdog = Join-Path $base 'CMCC-Watchdog.ps1'
$daemon = Join-Path $base 'CMCC-Daemon.ps1'

foreach ($name in $files) {
    if (-not (Test-Path -LiteralPath (Join-Path $original $name) -PathType Leaf)) {
        throw [IO.FileNotFoundException]::new(('Backup missing: {0}' -f $name))
    }
}
$task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if ($task -and ($task.Actions.Count -ne 1 -or $task.Actions.Arguments -notlike ('*"{0}"' -f $watchdog))) {
    throw [InvalidOperationException]::new('Task identity differs from the installed CMCC watchdog')
}
if ($Preview) {
    [pscustomobject]@{ Project = $base; Backup = $original; Task = $taskName; Restore = $files; Preview = $true }
    return
}

if ($task) {
    Disable-ScheduledTask -TaskName $taskName | Out-Null
    Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
}
$pattern = '(?i)(?:^|\s)-File\s+(?:"{0}"|{0})(?:\s|$)' -f [regex]::Escape($daemon)
$workers = Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" -OperationTimeoutSec 5 |
    Where-Object { $_.CommandLine -match $pattern }
foreach ($worker in $workers) {
    $process = Get-Process -Id $worker.ProcessId -ErrorAction SilentlyContinue
    if ($process) {
        $process.Kill()
        if (-not $process.WaitForExit(3000)) { throw [TimeoutException]::new('CMCC worker stop timeout') }
    }
}
foreach ($name in $files) {
    Copy-Item -LiteralPath (Join-Path $original $name) -Destination (Join-Path $base $name) -Force
}
$starter = Join-Path $base 'Start-CMCCDaemon.vbs'
Start-Process -FilePath (Join-Path $env:WINDIR 'System32\wscript.exe') -ArgumentList ('"{0}"' -f $starter) -WindowStyle Hidden
'Original CMCC scripts restored; log and switch files retained.'
