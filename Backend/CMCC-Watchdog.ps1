param([switch]$OnEnable,[switch]$AtLogon,[string]$DataRoot=$PSScriptRoot)

$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Cmcc-Network.ps1')
. (Join-Path $PSScriptRoot 'Cmcc-DesktopBackend.ps1')
$runtime=Join-Path $DataRoot 'runtime'
$null=[IO.Directory]::CreateDirectory($runtime)
$guard=$null
$status=@{ AtUtc=[datetime]::UtcNow.ToString('o'); State='Starting'; Worker=0; Version='1.0.5' }
$statePath=Join-Path $runtime 'watchdog.json'
$heartPath=Join-Path $runtime 'heartbeat.json'
$daemon=Join-Path $PSScriptRoot 'CMCC-Daemon.ps1'
$expected='(?i)(?:^|\s)-File\s+(?:"{0}"|{0})(?:\s|$)' -f [regex]::Escape($daemon)

function Get-CmccWorkerIdentity {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -OperationTimeoutSec 4 |
        Where-Object { $_.CommandLine -match $expected -and $_.CommandLine -notmatch '(?i)(?:^|\s)-(?:ObserveOnly|Fixture)(?:\s|$)' }
}

function Get-CmccHeartbeatAge {
    param($Heartbeat,[datetime]$Now)
    $at=$Heartbeat.AtUtc -as [datetime]
    if ($at) { ($Now-$at.ToUniversalTime()).TotalSeconds } else { [double]::PositiveInfinity }
}

try {
    try { $guard=[IO.File]::Open((Join-Path $runtime 'watchdog.lock'),'OpenOrCreate','ReadWrite','None') }
    catch [IO.IOException] { return }
    $now=[datetime]::UtcNow
    if ([IO.File]::Exists((Join-Path $runtime 'portable.stop'))) { $status.State='Disabled'; return }
    $config=(Read-CmccConfig $DataRoot).Value
    $status.Threshold=$config.HeartbeatSec
    if (-not $config.BackgroundAtLogon -and -not $OnEnable) { $status.State='Disabled'; return }
    $state=Read-CmccRuntime $statePath
    if (-not $state -or -not $state.PSObject.Properties['SuspectTicks'] -or ($state.Attempts -as [int]) -notin 0..4) {
        $state=[pscustomobject]@{ Attempts=0; RetryUtc=''; SuspectTicks=0L; SuspectUtc=''; MissingTicks=0L }
    }
    $heartbeat=Read-CmccRuntime $heartPath
    $pidValue=$heartbeat.Pid -as [int]
    $ticks=$heartbeat.StartUtcTicks -as [long]
    $age=Get-CmccHeartbeatAge $heartbeat $now
    $process=if ($pidValue -gt 0) { Get-Process -Id $pidValue -ErrorAction SilentlyContinue }
    if ($process -and $ticks -eq $process.StartTime.ToUniversalTime().Ticks -and -not $heartbeat.ObserveOnly -and
        $age -ge -3 -and $age -le $config.HeartbeatSec) {
        $status.State='Healthy'; $status.Worker=$pidValue
        if ($state.SuspectTicks -or ($state.Attempts -and ($now-$process.StartTime.ToUniversalTime()).TotalSeconds -ge 120)) {
            $state.SuspectTicks=0L; $state.SuspectUtc=''
            if (($now-$process.StartTime.ToUniversalTime()).TotalSeconds -ge 120) {$state.Attempts=0; $state.RetryUtc=''}
            Write-CmccRuntime $statePath $state
        }
        return
    }

    # Discover the exact command line when the heartbeat is missing, corrupt or belongs to a reused PID.
    $candidates=@(Get-CmccWorkerIdentity)
    if ($candidates.Count -gt 1) { $status.State='Ambiguous'; return }
    if ($candidates.Count -eq 1) {
        $candidate=$candidates[0]
        $worker=Get-Process -Id $candidate.ProcessId -ErrorAction SilentlyContinue
        if (-not $worker -or [math]::Abs(($worker.StartTime-$candidate.CreationDate).TotalMilliseconds) -ge 1) { $status.State='IdentityChanged'; return }
        $workerStart=$worker.StartTime.ToUniversalTime()
        $status.Worker=$worker.Id
        $recentWake=Get-WinEvent -FilterHashtable @{LogName='System';ProviderName='Microsoft-Windows-Power-Troubleshooter';Id=1;StartTime=(Get-Date).AddSeconds(-75)} -MaxEvents 1 -ErrorAction SilentlyContinue
        if ($recentWake -or ($now-$workerStart).TotalSeconds -lt 30 -or $age -lt -3) {
            $status.State='Grace'
            if ($state.SuspectTicks) {$state.SuspectTicks=0L; $state.SuspectUtc=''; Write-CmccRuntime $statePath $state}
            return
        }
        $status.State='Late'
        $suspectAt=$state.SuspectUtc -as [datetime]
        if ($workerStart.Ticks -ne $state.SuspectTicks -or -not $suspectAt) {
            $state.SuspectTicks=$workerStart.Ticks; $state.SuspectUtc=$now.ToString('o')
            Write-CmccRuntime $statePath $state
            Write-CmccLog $runtime 'watchdog' 'HeartbeatLate' @{ WorkerPid=$worker.Id; HeartbeatValid=($null -ne $ticks) }
            return
        }
        if (($now-$suspectAt.ToUniversalTime()).TotalSeconds -lt 20) { return }
        $latest=Read-CmccRuntime $heartPath
        $latestAge=Get-CmccHeartbeatAge $latest ([datetime]::UtcNow)
        if ($latest.Pid -eq $worker.Id -and $latest.StartUtcTicks -eq $workerStart.Ticks -and $latestAge -ge -3 -and $latestAge -le $config.HeartbeatSec) { $status.State='Healthy'; return }
        $verified=Get-CimInstance Win32_Process -Filter ('ProcessId={0}' -f $worker.Id) -OperationTimeoutSec 4
        if (-not $verified -or $verified.CommandLine -notmatch $expected -or
            [math]::Abs(($verified.CreationDate-$worker.StartTime).TotalMilliseconds) -ge 1) { return }
        Stop-Process -InputObject $worker -ErrorAction Stop
        if (-not $worker.WaitForExit(3000)) { throw [TimeoutException]::new('Worker stop timeout') }
        Write-CmccLog $runtime 'watchdog' 'StoppedUnresponsiveWorker' @{ WorkerPid=$worker.Id }
        $state.RetryUtc=''
    } elseif ($ticks -and $ticks -ne $state.MissingTicks) {
        $state.MissingTicks=$ticks
        $planned=Read-CmccRuntime (Join-Path $runtime 'maintenance-stop.json')
        $at=$planned.AtUtc -as [datetime]
        $boot=(Get-CimInstance Win32_OperatingSystem -OperationTimeoutSec 4 -ErrorAction SilentlyContinue).LastBootUpTime
        $event=if ($planned.Pid -eq $pidValue -and $at -and [math]::Abs(($now-$at.ToUniversalTime()).TotalSeconds) -lt 300) {'WorkerPlannedExit'}
            elseif ($boot -and $ticks -lt $boot.ToUniversalTime().Ticks) {'WorkerAfterBoot'} else {'WorkerExited'}
        Write-CmccLog $runtime 'watchdog' $event @{ WorkerPid=$pidValue }
        Write-CmccRuntime $statePath $state
    }

    $retry=$state.RetryUtc -as [datetime]
    if ($retry -and $now -lt $retry.ToUniversalTime() -and ($retry.ToUniversalTime()-$now).TotalSeconds -le 300) {
        $status.State='Backoff'; return
    }
    $state.SuspectTicks=0L; $state.SuspectUtc=''
    $delays=@(20,60,120,300)
    $index=[math]::Min($state.Attempts,$delays.Count-1)
    $state.Attempts=$index+1
    $state.RetryUtc=$now.AddSeconds($delays[$index]).ToString('o')
    Write-CmccRuntime $statePath $state
    $legacy=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments='-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File "{0}" -DataRoot "{1}"' -f $daemon,$DataRoot
    $child=Start-Process -FilePath $legacy -ArgumentList $arguments -WindowStyle Hidden -PassThru
    $status.State='Launching'; $status.Worker=$child.Id
    Write-CmccLog $runtime 'watchdog' 'WorkerLaunch' @{ WorkerPid=$child.Id; Attempt=$state.Attempts }
} catch {
    $status.State='Failed'
    if ($guard) {Write-CmccLog $runtime 'watchdog' 'WatchdogFailed' @{ ErrorType=$_.Exception.GetType().Name }}
    exit 1
} finally {
    if ($guard) {
        try { Write-CmccRuntime (Join-Path $runtime 'watchdog-status.json') $status } finally { $guard.Dispose() }
    }
}
