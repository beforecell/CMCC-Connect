param(
    [Parameter(Mandatory)][string]$Zip,
    [Parameter(Mandatory)][string]$WorkDirectory,
    [Parameter(Mandatory)][string]$ResultPath,
    [switch]$SkipCapture
)
$ErrorActionPreference = 'Stop'
$case = Join-Path $WorkDirectory ('CMCC 中文 空格 ' + [guid]::NewGuid().ToString('N').Substring(0,8))
$null = [IO.Directory]::CreateDirectory($case)
$location = Join-Path $case 'fresh'
Expand-Archive -LiteralPath $Zip -DestinationPath $location
$run = $worker = $null
$timer = [Diagnostics.Stopwatch]::StartNew()
$exe = Join-Path $location 'CMCC Connect.exe'
$checks = [ordered]@{}
function Read-State([string]$Directory,[string]$Name) {
    try { Get-Content -LiteralPath (Join-Path $Directory ('Data\runtime\'+$Name+'.json')) -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json }
    catch [System.Management.Automation.ItemNotFoundException] { $null }
}
function Wait-Until([scriptblock]$Observe, [int]$Seconds) {
    $deadline = [datetime]::UtcNow.AddSeconds($Seconds)
    do {
        $value = & $Observe
        if ($value) { return $value }
        Start-Sleep -Milliseconds 250
    } while ([datetime]::UtcNow -lt $deadline)
    throw 'Expected portable state did not arrive before the deadline.'
}
function Stop-OwnedPortable([string]$File) {
    $end = Start-Process -FilePath $File -ArgumentList '--portable-stop' -PassThru -Wait
    if ($end.ExitCode -ne 0) { throw 'Portable stop request failed.' }
}
try {
    $checks.PackageStartsWithoutData = -not (Test-Path -LiteralPath (Join-Path $location 'Data'))
    $checks.LicensePresent = Test-Path -LiteralPath (Join-Path $location 'LICENSE')
    $run = Start-Process -FilePath $exe -WorkingDirectory $env:SystemRoot -PassThru
    $snapshot = Wait-Until {
        if ($run.HasExited) { throw 'Portable GUI exited unexpectedly.' }
        $sample = Read-State $location 'current'
        if ($sample.Sample.State) { $sample }
    } 55
    $firstSample = [math]::Round($timer.Elapsed.TotalSeconds,2)
    $first = Read-State $location 'heartbeat'
    $worker = Get-Process -Id $first.Pid
    $worker.Refresh(); $run.Refresh()
    $checks.WorkerIsActualProcess = $worker.StartTime.ToUniversalTime().Ticks -eq [long]$first.StartUtcTicks
    $checks.SampleFromWorker = $snapshot.Sample.Pid -eq $worker.Id
    $checks.InitialPublicState = $snapshot.Sample.State
    $checks.InitialLinkState = $snapshot.Sample.Link
    $checks.RayLinkObservation = $snapshot.Ray.State
    $checks.OperatingSystemBuild = (Get-CimInstance Win32_OperatingSystem).BuildNumber
    $checks.UiCulture = (Get-UICulture).Name
    $config = Get-Content -LiteralPath (Join-Path $location 'Data\config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $checks.SafeOfflineDefaults = $config.Monitoring -and -not ($config.AutoRecover -or $config.Unattended -or $config.MaintainBypass -or $config.BackgroundAtLogon -or $config.GuiAtLogon)
    $identity = Get-Content -LiteralPath (Join-Path $location 'Data\portable.instance') -Raw
    $checks.NoTaskByDefault = -not (Get-ScheduledTask -TaskName ("CMCC Connect Portable "+$identity) -ErrorAction SilentlyContinue)
    $checks.NoRunEntryByDefault = -not (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name ("CMCCConnectPortable-"+$identity) -ErrorAction SilentlyContinue)
    $checks.StartupLogWritten = Test-Path -LiteralPath (Join-Path $location 'Data\startup.log')
    $checks.OsVisibleWindow = $run.MainWindowHandle -ne 0
    $checks.PrivateMiB = [math]::Round($run.PrivateMemorySize64/1MB,1)
    $checks.WorkingSetMiB = [math]::Round($run.WorkingSet64/1MB,1)
    $checks.FirstSampleSeconds = $firstSample
    if (-not $SkipCapture) {
        $visual = Join-Path $case 'visual-verification'
        $snap = Start-Process -FilePath $exe -ArgumentList ('--capture "{0}"' -f $visual) -PassThru -Wait
        $checks.PagesAndThemesRendered = $snap.ExitCode -eq 0 -and @(Get-ChildItem -LiteralPath $visual -Filter '*.png').Count -ge 9
    }
    $verify = Join-Path $case 'client-verify.json'
    $cli = Start-Process -FilePath $exe -ArgumentList ('--verify "{0}"' -f $verify) -PassThru -Wait
    $verifyResult = Get-Content -LiteralPath $verify -Raw -Encoding UTF8 | ConvertFrom-Json
    $checks.ExportAndHistoryTest = $cli.ExitCode -eq 0 -and @($verifyResult.Cases.PSObject.Properties | Where-Object {$_.Value -ne $true}).Count -eq 0
    if ($run.MainWindowHandle) {
        $null=$run.CloseMainWindow()
        $null=Wait-Until { $run.Refresh(); -not $run.HasExited -and $run.MainWindowHandle -eq 0 } 8
        $checks.CloseToTrayWithWorkerAlive = -not $worker.HasExited
        $open = Start-Process -FilePath $exe -WorkingDirectory $env:SystemRoot -PassThru
        $null=Wait-Until { $run.Refresh(); $open.HasExited -and -not $run.HasExited -and $run.MainWindowHandle -ne 0 } 8
        $checks.SingleGuiInstance = $open.ExitCode -eq 0
    }
    Stop-Process -InputObject $run
    if(-not $run.WaitForExit(5000)){throw 'GUI exit did not complete'}
    $checks.BackgroundIndependent = -not $worker.HasExited
    $config.Theme = 2
    $config.Revision = [guid]::NewGuid().ToString('N')
    $configPath = Join-Path $location 'Data\config.json'
    $config | ConvertTo-Json | Set-Content -LiteralPath $configPath -Encoding UTF8
    $null=Wait-Until { (Read-State $location 'heartbeat').ConfigRevision -eq $config.Revision } 18
    $checks.ConfigHotReload = $true
    Stop-OwnedPortable $exe
    $checks.WorkerStopped = $worker.WaitForExit(20000)
    if (-not $checks.WorkerStopped) {throw 'Portable worker did not stop'}
    $moved=Join-Path $case 'moved'
    Move-Item -LiteralPath $location -Destination $moved
    $location=$moved
    $exe=Join-Path $location 'CMCC Connect.exe'
    $run=Start-Process -FilePath $exe -WorkingDirectory $env:SystemRoot -PassThru
    $movedHeart=Wait-Until { $next=Read-State $location 'heartbeat'; if($next.Pid -and $next.Pid -ne $first.Pid -and $next.State -ne 'Starting'){$next} } 45
    $checks.MovePreservedIdentity = (Get-Content -LiteralPath (Join-Path $location 'Data\portable.instance') -Raw) -eq $identity
    $checks.RestartKeptConfig = (Get-Content -LiteralPath (Join-Path $location 'Data\config.json') -Raw | ConvertFrom-Json).Theme -eq 2
    $worker=Get-Process -Id $movedHeart.Pid
    if(@($checks.GetEnumerator() | Where-Object {$_.Value -is [bool] -and -not $_.Value -and $_.Key -ne 'OsVisibleWindow'}).Count){throw 'Portable checks failed'}
} finally {
    if (Test-Path -LiteralPath $exe) { Stop-OwnedPortable $exe }
    if ($worker -and -not $worker.HasExited) { [void]$worker.WaitForExit(20000) }
    if ($run -and -not $run.HasExited) { Stop-Process -InputObject $run -ErrorAction SilentlyContinue }
    $checks | ConvertTo-Json | Tee-Object -FilePath $ResultPath
}
