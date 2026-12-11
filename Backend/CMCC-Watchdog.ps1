param([switch]$OnEnable, [switch]$AtLogon)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Cmcc-Network.ps1')
. (Join-Path $PSScriptRoot 'Cmcc-DesktopBackend.ps1')
$config = (Read-CmccConfig $PSScriptRoot).Value
if (-not $config.BackgroundAtLogon -and -not $OnEnable) { return }

$runtime = Join-Path $PSScriptRoot 'runtime'
$null = [IO.Directory]::CreateDirectory($runtime)
$guard = $null
try {
    try { $guard = [IO.File]::Open((Join-Path $runtime 'watchdog.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
    catch [IO.IOException] { return }

    $now = [datetime]::UtcNow
    $statePath = Join-Path $runtime 'watchdog.json'
    $state = Read-CmccRuntime $statePath
    if (-not $state) { $state = [pscustomobject]@{ Attempts = 0; RetryUtc = ''; StalePid = 0; StaleUtc = ''; MissingPid = 0 } }
    if (-not $state.PSObject.Properties['MissingPid']) { $state | Add-Member -NotePropertyName MissingPid -NotePropertyValue 0 }
    $heartbeat = Read-CmccRuntime (Join-Path $runtime 'heartbeat.json')
    $worker = $null
    $heartbeatPid = $heartbeat.Pid -as [int]
    $heartbeatStart = $heartbeat.StartUtcTicks -as [long]
    $heartbeatAt = $heartbeat.AtUtc -as [datetime]
    if ($heartbeatPid -gt 0 -and $heartbeatStart -and $heartbeatAt -and -not $heartbeat.ObserveOnly) {
        $worker = Get-Process -Id $heartbeatPid -ErrorAction SilentlyContinue
        if ($worker -and $worker.StartTime.ToUniversalTime().Ticks -ne $heartbeatStart) { $worker = $null }
    }
    Write-CmccRuntime (Join-Path $runtime 'watchdog-status.json') @{ AtUtc=$now.ToString('o'); Worker=$heartbeatPid; State='Checked'; Threshold=$config.HeartbeatSec }
    $daemon = Join-Path $PSScriptRoot 'CMCC-Daemon.ps1'
    if ($worker) {
        if (($now - $heartbeatAt.ToUniversalTime()).TotalSeconds -le $config.HeartbeatSec) {
            if ($state.StalePid -or ($state.Attempts -and ($now - $worker.StartTime.ToUniversalTime()).TotalSeconds -ge 120)) {
                $state.StalePid = 0
                $state.StaleUtc = ''
                if (($now - $worker.StartTime.ToUniversalTime()).TotalSeconds -ge 120) { $state.Attempts = 0; $state.RetryUtc = '' }
                Write-CmccRuntime $statePath $state
            }
            return
        }
        if ($state.StalePid -ne $worker.Id -or -not $state.StaleUtc) {
            $state.StalePid = $worker.Id
            $state.StaleUtc = $now.ToString('o')
            Write-CmccRuntime $statePath $state
            Write-CmccLog $runtime 'watchdog' 'HeartbeatLate' @{ WorkerPid = $worker.Id }
            return
        }
        if (($now - ([datetime]$state.StaleUtc).ToUniversalTime()).TotalSeconds -lt 20) { return }

        $identity = Get-CimInstance Win32_Process -Filter ('ProcessId = {0}' -f $worker.Id) -OperationTimeoutSec 4
        $expected = '(?i)(?:^|\s)-File\s+(?:"{0}"|{0})(?:\s|$)' -f [regex]::Escape($daemon)
        $latest = Read-CmccRuntime (Join-Path $runtime 'heartbeat.json')
        if (-not $identity -or $identity.Name -ne 'powershell.exe' -or $identity.CommandLine -notmatch $expected -or
            $latest.Pid -ne $worker.Id -or $latest.StartUtcTicks -ne $heartbeat.StartUtcTicks -or
            $latest.AtUtc -ne $heartbeat.AtUtc) { return }
        $worker.Kill()
        if (-not $worker.WaitForExit(2500)) { throw [TimeoutException]::new('Worker stop timeout') }
        Write-CmccLog $runtime 'watchdog' 'StoppedUnresponsiveWorker' @{ WorkerPid = $worker.Id }
        $state.RetryUtc = ''
    } elseif ($heartbeatPid -and $heartbeatAt -and $heartbeatPid -ne $state.MissingPid -and
        ($now - $heartbeatAt.ToUniversalTime()).TotalSeconds -le (2 * $config.WatchdogSec + $config.HeartbeatSec)) {
        $state.MissingPid = $heartbeatPid
        Write-CmccRuntime $statePath $state
        $planned = Read-CmccRuntime (Join-Path $runtime 'maintenance-stop.json')
        $plannedAt = $planned.AtUtc -as [datetime]
        if ($planned.Pid -eq $heartbeatPid -and $plannedAt -and [math]::Abs(($now-$plannedAt.ToUniversalTime()).TotalSeconds) -lt 300 -and
            $planned.Kind -in @('Upgrade','Rollback','Acceptance')) {
            Write-CmccLog $runtime 'watchdog' 'WorkerPlannedExit' @{ WorkerPid=$heartbeatPid; Reason=$planned.Kind }
        } else {
            $lastBoot = $null
            try { $lastBoot = (Get-CimInstance -ClassName Win32_OperatingSystem -OperationTimeoutSec 4).LastBootUpTime }
            catch { }
            if ($lastBoot -and $heartbeatAt.ToUniversalTime() -lt $lastBoot.ToUniversalTime()) {
                Write-CmccLog $runtime 'watchdog' 'WorkerAfterBoot' @{ WorkerPid=$heartbeatPid }
            } else {
            Write-CmccLog $runtime 'watchdog' 'WorkerExited' @{ WorkerPid=$heartbeatPid }
            }
        }
    }
    if ($state.RetryUtc -and $now -lt ([datetime]$state.RetryUtc).ToUniversalTime() -and -not $OnEnable) { return }
    $state.StalePid = 0
    $state.StaleUtc = ''
    $delays = @(20, 60, 120, 300)
    $index = [Math]::Min([int]$state.Attempts, $delays.Count - 1)
    $state.Attempts = $index + 1
    $state.RetryUtc = $now.AddSeconds($delays[$index]).ToString('o')
    Write-CmccRuntime $statePath $state

    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File "{0}"' -f $daemon
    $child = Start-Process -FilePath $psExe -ArgumentList $arguments -WindowStyle Hidden -PassThru
    Write-CmccLog $runtime 'watchdog' 'WorkerLaunch' @{ WorkerPid = $child.Id; Attempt = $state.Attempts }
} catch {
    if ($guard) { Write-CmccLog $runtime 'watchdog' 'WatchdogFailed' @{ ErrorType = $_.Exception.GetType().Name } }
    exit 1
} finally {
    if ($guard) { $guard.Dispose() }
}
