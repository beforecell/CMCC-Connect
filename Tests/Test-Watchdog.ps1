param([Parameter(Mandatory)][string]$ResultPath)
$ErrorActionPreference='Stop'
$source=Join-Path (Split-Path $PSScriptRoot -Parent) 'Backend'
. (Join-Path $source 'Cmcc-Network.ps1')
$fixture=Join-Path (Split-Path $ResultPath -Parent) ('watchdog-fixture-' + [guid]::NewGuid().ToString('N'))
$runtime=Join-Path $fixture 'runtime'
$null=[IO.Directory]::CreateDirectory($runtime)
foreach($name in 'Cmcc-Network.ps1','Cmcc-DesktopBackend.ps1','CMCC-Watchdog.ps1','settings.schema.json'){
    Copy-Item -LiteralPath (Join-Path $source $name) -Destination $fixture
}
$daemon=Join-Path $fixture 'CMCC-Daemon.ps1'
$child=@'
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Cmcc-Network.ps1')
$runtime=Join-Path $PSScriptRoot 'runtime'
$heart=Join-Path $runtime 'heartbeat.json'
$process=Get-Process -Id $PID
$lock=[IO.File]::Open((Join-Path $runtime 'monitor.lock'),'OpenOrCreate','ReadWrite','None')
try {
    $gate=Join-Path $PSScriptRoot 'hang-once.test'
    if ([IO.File]::Exists($gate)) {
        [IO.File]::Delete($gate)
        Write-CmccRuntime $heart @{ Pid=$PID;StartUtcTicks=$process.StartTime.ToUniversalTime().Ticks;AtUtc=[datetime]::UtcNow.AddMinutes(-6).ToString('o');State='TestHung';ObserveOnly=$false }
        while ($true) { Start-Sleep -Seconds 2 }
    }
    while ($true) {
        Write-CmccRuntime $heart @{ Pid=$PID;StartUtcTicks=$process.StartTime.ToUniversalTime().Ticks;AtUtc=[datetime]::UtcNow.ToString('o');State='TestHealthy';ObserveOnly=$false }
        Start-Sleep -Seconds 2
    }
} finally { $lock.Dispose() }
'@
[IO.File]::WriteAllText($daemon,$child,[Text.UTF8Encoding]::new($true))
$legacy=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$watchdog=Join-Path $fixture 'CMCC-Watchdog.ps1'
$heart=Join-Path $runtime 'heartbeat.json'
$process=$null
try {
    [IO.File]::WriteAllText((Join-Path $fixture 'hang-once.test'),'test')
    $process=Start-Process -FilePath $legacy -ArgumentList ('-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File "{0}"' -f $daemon) -WindowStyle Hidden -PassThru
    $deadline=[datetime]::UtcNow.AddSeconds(9)
    do { Start-Sleep -Milliseconds 350; $startBeat=Read-CmccRuntime $heart }
    until ($startBeat.State -eq 'TestHung' -or [datetime]::UtcNow -ge $deadline)
    if ($startBeat.State -ne 'TestHung') { throw 'Fixture did not enter the hung state.' }
    $startAt=[datetimeoffset]::Now
    & $legacy -NoProfile -NonInteractive -File $watchdog -OnEnable
    if ($LASTEXITCODE -ne 0 -or $process.HasExited) { throw 'First late-heartbeat check did not defer.' }
    $guard=Read-CmccRuntime (Join-Path $runtime 'watchdog.json')
    if ($guard.StalePid -ne $startBeat.Pid) { throw 'First late-heartbeat check was not recorded.' }
    Start-Sleep -Seconds 21
    & $legacy -NoProfile -NonInteractive -File $watchdog -OnEnable
    if ($LASTEXITCODE -ne 0) { throw 'Second watchdog check failed.' }
    $deadline=[datetime]::UtcNow.AddSeconds(10)
    do { Start-Sleep -Milliseconds 350; $replacement=Read-CmccRuntime $heart }
    until ($replacement.State -eq 'TestHealthy' -or [datetime]::UtcNow -ge $deadline)
    $events=Get-Content -LiteralPath (Join-Path $runtime ('watchdog-{0:yyyyMMdd}.jsonl' -f (Get-Date))) |
        ForEach-Object { $_ | ConvertFrom-Json }
    $pass=$process.HasExited -and $replacement.State -eq 'TestHealthy' -and $replacement.Pid -ne $startBeat.Pid -and
        $events.Event -contains 'StoppedUnresponsiveWorker'
    $result=[ordered]@{Passed=$pass;InitialPid=$startBeat.Pid;NewPid=$replacement.Pid;Mode='Isolated process, stale heartbeat injected';
        ObservedSeconds=[math]::Round((([datetimeoffset]::Now)-$startAt).TotalSeconds,2);Events=@($events.Event)}
    Write-CmccRuntime $ResultPath $result
    $result | ConvertTo-Json
    if (-not $pass) { exit 1 }
} finally {
    if ($process -and -not $process.HasExited) { Stop-Process -InputObject $process -ErrorAction SilentlyContinue }
    $daemonPattern='(?i)(?:^|\s)-File\s+(?:"{0}"|{0})(?:\s|$)' -f [regex]::Escape($daemon)
    $fixtureWorkers=Get-CimInstance -ClassName Win32_Process -Filter "Name='powershell.exe'" -OperationTimeoutSec 4 |
        Where-Object { $_.CommandLine -match $daemonPattern }
    foreach ($entry in $fixtureWorkers) { Stop-Process -Id $entry.ProcessId -ErrorAction SilentlyContinue }
}
