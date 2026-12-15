<#
.SYNOPSIS
    Monitor the configured CMCC-EDU interface in the signed-in Windows session.
#>
param([switch]$ObserveOnly, [switch]$Fixture, [string]$DataRoot = $PSScriptRoot)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Cmcc-Network.ps1')
. (Join-Path $PSScriptRoot 'Cmcc-DesktopBackend.ps1')
. (Join-Path $PSScriptRoot 'Cmcc-Power.ps1')
Initialize-CmccInterface $DataRoot
$runtimeName = if ($ObserveOnly) { 'observe' } else { 'runtime' }
$runtime = Join-Path $DataRoot $runtimeName
$null = [IO.Directory]::CreateDirectory($runtime)
$heartbeatPath = Join-Path $runtime 'heartbeat.json'
$snapshotPath = Join-Path $runtime 'current.json'
$requestPath = Join-Path $runtime 'check-request.json'
$portalPath = Join-Path $runtime 'portal-state.json'
$dataset = if ($ObserveOnly) { 'Observe' } elseif ($Fixture) { 'Fixture' } else { 'Production' }
$script:cmccDataset = $dataset

function Watch-CmccEvent {
    param([string]$Log, [string]$Filter, [string]$Id)
    $query = [Diagnostics.Eventing.Reader.EventLogQuery]::new($Log, [Diagnostics.Eventing.Reader.PathType]::LogName, $Filter)
    $watcher = [Diagnostics.Eventing.Reader.EventLogWatcher]::new($query)
    try {
        Register-ObjectEvent -InputObject $watcher -EventName EventRecordWritten -SourceIdentifier $Id | Out-Null
        $watcher.Enabled = $true
        $watcher
    } catch {
        Unregister-Event -SourceIdentifier $Id -ErrorAction SilentlyContinue
        $watcher.Dispose()
        throw
    }
}

function Read-CmccEvents {
    foreach ($queued in @(Get-Event | Where-Object SourceIdentifier -in @('CmccWlan', 'CmccWake', 'CmccNcsi'))) {
        $eventRecord = $queued.SourceEventArgs.EventRecord
        try {
            if (-not $eventRecord) { continue }
            if ($queued.SourceIdentifier -eq 'CmccWake') {
                [pscustomobject]@{
                    Source = if ($eventRecord.Id -eq 42) {'Sleep'} else {'Wake'}
                    Id = $eventRecord.Id; Record = $eventRecord.RecordId; Time = $eventRecord.TimeCreated.ToUniversalTime()
                }
                continue
            }
            $values = @{}
            $eventXml = [xml]$eventRecord.ToXml()
            foreach ($value in $eventXml.Event.EventData.Data) {
                if ($value.Name) { $values[$value.Name] = $value.'#text' }
            }
            if (($values['InterfaceGuid'] -as [guid]) -ne $script:cmccAdapterGuid) { continue }
            $ssid = if ($values['SSID'] -eq $script:cmccSsid) { 'Campus' } elseif ($values['SSID']) { 'Other' }
            [pscustomobject]@{
                Source = $queued.SourceIdentifier
                Id = $eventRecord.Id
                Record = $eventRecord.RecordId
                Time = $eventRecord.TimeCreated.ToUniversalTime()
                Ssid = $ssid
                Reason = $values['ReasonCode'] -as [int]
            }
        } finally {
            if ($eventRecord) { $eventRecord.Dispose() }
            Remove-Event -EventIdentifier $queued.EventIdentifier -ErrorAction SilentlyContinue
        }
    }
}

function Update-CmccProxyBypass {
    $proxyKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    $proxy = Get-ItemProperty -LiteralPath $proxyKey
    if ($proxy.ProxyEnable -ne 1 -or $proxy.ProxyServer -ne '127.0.0.1:7890' -or
        -not (Get-Process -Name Jisuwangluo -ErrorAction SilentlyContinue)) { return }

    $entries = @($proxy.ProxyOverride -split ';' | Where-Object { $_ })
    $required = @($script:cmccBrowserPortal, 'jsyd139.com', '*.jsyd139.com', 'msftconnecttest.com',
        '*.msftconnecttest.com', 'msftncsi.com', '*.msftncsi.com', '<local>',
        'quark.cn', '*.quark.cn', 'uc.cn', '*.uc.cn', 'ucweb.com', '*.ucweb.com',
        'alikunlun.com', '*.alikunlun.com', 'aliyuncs.com', '*.aliyuncs.com')
    $missing = @($required | Where-Object { $_ -notin $entries })
    if (-not $missing.Count -or -not (Test-CmccAutoRecover (Read-CmccConfig $DataRoot).Value)) { return }

    Set-ItemProperty -LiteralPath $proxyKey -Name ProxyOverride -Value (($entries + $missing) -join ';')
    if (-not ('CmccProxyRefresh' -as [type])) {
        Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class CmccProxyRefresh { [DllImport("wininet.dll", SetLastError=true)] public static extern bool InternetSetOption(IntPtr handle, int option, IntPtr buffer, int length); }'
    }
    [void][CmccProxyRefresh]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0)
    [void][CmccProxyRefresh]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0)
    Write-CmccLog $runtime 'monitor' 'ProxyBypassRestored' @{ Count = $missing.Count }
}

function Invoke-CmccRecovery {
    param([string]$Action, $Link, $Observation, $Config, $Portal)
    $recoveryLock = Enter-CmccRecovery $runtime
    if (-not $recoveryLock) { return }
    try {
        $fresh = Get-CmccLink
        if ($fresh.Alternate -or -not (Test-CmccAutoRecover $Config)) { return }
        switch ($Action) {
            'Wifi' {
                if ($fresh.State -ne 'WifiDisconnected') { return }
                Write-CmccLog $runtime 'monitor' 'ReconnectAttempt' @{ Action = $Action }
                $result = Invoke-CmccWifiConnect $fresh.Name
                $data = @{ ExitCode = $result.ExitCode; Ms = $result.Ms }
            }
            'Dhcp' {
                if ($fresh.State -ne 'NoIPv4' -or -not $fresh.Dhcp) { return }
                Write-CmccLog $runtime 'monitor' 'ReconnectAttempt' @{ Action = $Action }
                $result = Invoke-CmccNative 'ipconfig.exe' ('/renew "{0}"' -f $fresh.Name) 12
                $data = @{ ExitCode = $result.ExitCode; Ms = $result.Ms }
            }
            'PortalBrowser' {
                if ($fresh.State -ne 'Associated' -or -not $fresh.Source.Equals($Link.Source) -or
                    $Observation.State -ne 'Portal' -or -not (Get-CmccPortalUri $Observation.Portal.AbsoluteUri -Initial -Source $fresh.Source)) { return }
                $browserOnly = Test-CmccBrowserPortal $Observation.Portal $fresh.Source
                $result = Request-CmccBrowser $portalPath $Portal ([datetime]::UtcNow) -Simulation:$Fixture -BrowserOnly:$browserOnly
                if (-not $result) { return }
                $data = @{ Result=$result; Attempt=$Portal.BrowserAttempts; VerifyPending=$true; Mode=$Portal.Mode }
            }
            'Portal' {
                if ($fresh.State -ne 'Associated' -or -not $fresh.Source.Equals($Link.Source)) { return }
                if (-not (Start-CmccPortalAttempt $portalPath $Portal ([datetime]::UtcNow))) { return }
                Write-CmccLog $runtime 'monitor' 'ReconnectAttempt' @{ Action=$Action; Attempt=$Portal.Attempts; NextUtc=$Portal.NextUtc }
                $result = Invoke-CmccPortal $Observation.Portal $fresh.Source
                if ($result -eq 'InteractiveForm') { $Portal.Mode = 'Interactive' }
                $Portal.Last = $result
                Write-CmccRuntime $portalPath $Portal
                $data = @{ Result=$result; VerifyPending=$true; Mode=$Portal.Mode }
            }
        }
        $data.Action = $Action
        Write-CmccLog $runtime 'monitor' 'ReconnectResult' $data
        $true
    } finally { $recoveryLock.Dispose() }
}

$mutex = $null
$ownsMutex = $false
$lock = $null
$watchers = @()
$powerRequest = $null
$powerRetry = [datetime]::MinValue
try {
    $installed = Join-Path $env:LOCALAPPDATA 'CMCCConnect'
    if ($Fixture -and $DataRoot -eq $installed) { throw [InvalidOperationException]::new('Fixture mode requires an isolated project directory.') }
    if (-not $ObserveOnly -and $DataRoot -eq $installed) {
        # Honor the existing launcher's mutex during an upgrade and during rollback.
        $mutex = [Threading.Mutex]::new($false, 'Local\CMCCConnectDaemon')
        try { $ownsMutex = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $ownsMutex = $true }
        if (-not $ownsMutex) { return }
    }
    try {
        $lock = [IO.File]::Open((Join-Path $runtime 'monitor.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    } catch [IO.IOException] { return }

    $process = Get-Process -Id $PID
    $heartbeat = @{
        Pid = $PID; StartUtcTicks = $process.StartTime.ToUniversalTime().Ticks
        Session = $process.SessionId; State = 'Starting'; Enabled = $false; ObserveOnly = [bool]$ObserveOnly
        Version = '1.0.6'; ConfigRevision=''; Mode='Pending'; Monitoring=$false; PowerRequest='Off'
    }
    $heartbeat.AtUtc = [datetime]::UtcNow.ToString('o')
    Write-CmccRuntime $heartbeatPath $heartbeat
    Write-CmccLog $runtime 'monitor' 'Started' @{ Session = $heartbeat.Session; ObserveOnly = [bool]$ObserveOnly }

    $channels = @(
        @{ Id = 'CmccWlan'; Log = 'Microsoft-Windows-WLAN-AutoConfig/Operational'; Filter = '*[System[EventID=8001 or EventID=8003]]' }
        @{ Id = 'CmccNcsi'; Log = 'Microsoft-Windows-NCSI/Operational'; Filter = '*[System[EventID=4042]]' }
        @{ Id = 'CmccWake'; Log = 'System'; Filter = "*[System[(Provider[@Name='Microsoft-Windows-Kernel-Power'] and (EventID=107 or EventID=42)) or (Provider[@Name='Microsoft-Windows-Power-Troubleshooter'] and EventID=1)]]" }
    )
    foreach ($channel in $channels) {
        try {
            $watchers += Watch-CmccEvent $channel.Log $channel.Filter $channel.Id
        } catch {
            Write-CmccLog $runtime 'monitor' 'EventSubscriptionFailed' @{ Source = $channel.Id; ErrorType = $_.Exception.GetType().Name }
        }
    }

    $lastPoll = $nextCheck = $nextHeartbeat = $nextSummary = $nextProxy = $nextRemote = $nextMaintenance = $nextConfig = [datetime]::MinValue
    $manualUntil = [datetime]::MinValue
    $oldState = ''
    $lastRemote = ''
    $previousMode = ''
    $lastRequest = ''
    $configStamp = ''
    $config = [pscustomobject](New-CmccConfig)
    $previousSample = $null
    $remoteStopped = 0
    $remote = $null
    $rayObservedAt = $proxyObservedAt = ''
    $proxyState = 'Unknown'
    $portal = Get-CmccPortalLedger $portalPath
    $policy = New-CmccRecoveryState
    $waitStarted = [datetime]::UtcNow

    while ($true) {
        if ($script:cmccPortable -and (-not [IO.File]::Exists((Join-Path $DataRoot 'portable.instance')) -or
            [IO.File]::Exists((Join-Path $runtime 'portable.stop')))) { break }
        $now = [datetime]::UtcNow
        if ($now -ge $nextConfig) {
            $nextConfig = $now.AddSeconds(4)
            $configFile = Get-Item -LiteralPath (Join-Path $DataRoot 'config.json') -ErrorAction SilentlyContinue
            $stamp = if ($configFile) { '{0}/{1}' -f $configFile.LastWriteTimeUtc.Ticks, $configFile.Length } else { 'Missing' }
            if ($stamp -ne $configStamp) {
                $loaded = Read-CmccConfig $DataRoot -Repair:(-not $ObserveOnly)
                if ($loaded.Accepted -or $ObserveOnly) {
                    $configStamp = $stamp
                    $config = $loaded.Value
                    $nextCheck = $lastPoll.AddSeconds(5)
                    $nextSummary = $nextMaintenance = $nextHeartbeat = $now
                    $heartbeat.ConfigRevision = $config.Revision
                    $heartbeat.ConfigAppliedAtUtc = $now.ToString('o')
                    $heartbeat.ConfigState = $loaded.State
                    Write-CmccLog $runtime 'monitor' 'ConfigLoaded' @{ State=$loaded.State; Version=$config.Version; NormalSec=$config.NormalSec; AutoRecover=$config.AutoRecover }
                }
            }
        }
        $mode = Get-CmccOperatingMode $config $now
        $enabled = $mode -eq 'Automatic'
        if ($mode -ne $previousMode) {
            $nextCheck = $nextHeartbeat = $nextProxy = $now
            $heartbeat.Enabled = $enabled
            $heartbeat.Mode = $mode
            $heartbeat.Monitoring = $config.Monitoring
            if ($mode -eq 'Stopped') {
                $heartbeat.State='MonitoringStopped';$heartbeat.InvalidatedAtUtc=$now.ToString('o')
                $oldState='';$previousSample=$null
            }
            elseif ($previousMode -eq 'Stopped') { $heartbeat.State = 'Checking' }
            Write-CmccLog $runtime 'monitor' 'Switch' @{ Enabled=$enabled; Mode=$mode }
        }
        $previousMode = $mode
        $keepAwake = $config.Monitoring -and $config.Unattended -and -not ($ObserveOnly -or $Fixture)
        if (-not $keepAwake -and ($powerRequest -or $heartbeat.PowerRequest -ne 'Off')) {
            if ($powerRequest) { $powerRequest.Dispose(); $powerRequest = $null }
            $heartbeat.PowerRequest = 'Off'
            $nextHeartbeat = $now
        } elseif ($keepAwake -and -not $powerRequest -and $now -ge $powerRetry) {
            try { $powerRequest = New-CmccPowerRequest; $heartbeat.PowerRequest = 'Active' }
            catch { $heartbeat.PowerRequest = 'Failed'; $powerRetry = $now.AddMinutes(5) }
            $nextHeartbeat = $now
            Write-CmccLog $runtime 'monitor' 'PowerRequest' @{ State=$heartbeat.PowerRequest }
        }
        $request = Read-CmccRuntime $requestPath
        $requestedAt = $request.AtUtc -as [datetime]
        if ($request.Id -match '^[a-f0-9]{32}$' -and $lastRequest -ne $request.Id -and $requestedAt -and
            [math]::Abs(($now-$requestedAt.ToUniversalTime()).TotalSeconds) -lt 120) {
            $lastRequest = $request.Id
            $nextCheck = $lastPoll.AddSeconds(5)
            Write-CmccLog $runtime 'monitor' 'CheckRequested' @{}
        }

        if ($now -ge $nextHeartbeat) {
            $heartbeat.AtUtc = $now.ToString('o')
            Write-CmccRuntime $heartbeatPath $heartbeat
            $nextHeartbeat = $now.AddSeconds(12)
        }

        $events = @()
        try { $events = @(Read-CmccEvents) }
        catch { Write-CmccLog $runtime 'monitor' 'EventReadFailed' @{ ErrorType = $_.Exception.GetType().Name } }
        $resumed = ($now - $waitStarted).TotalSeconds -gt 8 -or [bool]($events | Where-Object Source -eq 'Wake')
        if ($events.Count -or $resumed) {
                foreach ($notice in $events | Sort-Object Time) {
                    Write-CmccLog $runtime 'monitor' 'NetworkEvent' @{
                        Source = $notice.Source; Id = $notice.Id; Record = $notice.Record; ObservedAt = $notice.Time.ToString('o')
                        Ssid = $notice.Ssid; Reason = $notice.Reason
                    }
                    if ($notice.Source -eq 'CmccWlan' -and $notice.Id -eq 8003 -and
                        ($notice.Reason -in @(2, 3) -or ($notice.Reason -eq 11 -and -not $resumed))) {
                        $manualUntil = $notice.Time.AddSeconds(30)
                    }
                    if ($notice.Source -eq 'CmccWlan' -and $notice.Id -eq 8001) { $manualUntil = [datetime]::MinValue }
                }
                if ($config.EventTrigger) { $nextCheck = $lastPoll.AddSeconds(5) }
                if ($resumed) {
                    $previousSample = $null
                    if($config.Monitoring){$heartbeat.State='Checking'}
                    $heartbeat.InvalidatedAtUtc=$now.ToString('o')
                    $nextHeartbeat=$nextRemote=$nextProxy=$now
                    if($powerRequest){
                        $powerRequest.Dispose();$powerRequest=$null;$powerRetry=$now
                        $heartbeat.PowerRequest='Reacquiring'
                        $nextHeartbeat=$now
                    }
                }
                if ($resumed) { Write-CmccLog $runtime 'monitor' 'ResumeObserved' @{} }
        }
        if (-not $config.Monitoring) {
            $waitStarted = [datetime]::UtcNow
            Wait-Event -Timeout 2 | Out-Null
            continue
        }

        if ($now -ge $nextProxy) {
                $nextProxy = $now.AddSeconds(10)
                $currentProxy = Read-CmccProxyState
                $proxyObservedAt = $now.ToString('o')
                if ($currentProxy -ne $proxyState) {
                    $proxyState = $currentProxy
                    Write-CmccLog $runtime 'monitor' 'ProxyState' @{ State = $proxyState }
                }
                try { if ($enabled -and $config.MaintainBypass -and -not ($ObserveOnly -or $Fixture)) { Update-CmccProxyBypass } }
                catch { Write-CmccLog $runtime 'monitor' 'ProxyBypassFailed' @{ ErrorType = $_.Exception.GetType().Name } }
        }

        if ($now -ge $nextRemote) {
                $nextRemote = $now.AddSeconds(60)
                $remote = Get-CmccRayState
                $rayObservedAt = $now.ToString('o')
                $remoteKey = $remote | ConvertTo-Json -Compress
                if ($remoteKey -ne $lastRemote) {
                    Write-CmccLog $runtime 'monitor' 'RemoteService' @{ RayLink=$remote.State; ServicePid=$remote.ServicePid; WatchProcess=$remote.Watch; Client=$remote.Client; StartMode=$remote.StartMode }
                    $lastRemote = $remoteKey
                }
                if ($remote.State -eq 'Stopped') { $remoteStopped++ } else { $remoteStopped = 0 }
                if ($config.RayRecover -and -not ($ObserveOnly -or $Fixture) -and $remoteStopped -ge 2 -and $oldState -eq 'Online' -and
                    $remote.StartMode -in @('Auto','Manual') -and ($now-$lastPoll).TotalSeconds -le 65) {
                    $rayRetryPath = Join-Path $runtime 'raylink-retry.json'
                    $rayRetry = (Read-CmccRuntime $rayRetryPath).AfterUtc -as [datetime]
                    if ((-not $rayRetry -or $now -ge $rayRetry.ToUniversalTime()) -and (Get-Service -Name RayLinkService -ErrorAction SilentlyContinue).Status -eq 'Stopped') {
                        Write-CmccRuntime $rayRetryPath @{ AfterUtc=$now.AddMinutes(15).ToString('o') }
                        $rayStart = Invoke-CmccNative 'sc.exe' 'start RayLinkService' 5
                        Write-CmccLog $runtime 'monitor' 'RayLinkStart' @{ ExitCode=$rayStart.ExitCode; Ms=$rayStart.Ms }
                    }
                }
        }
        if ($now -ge $nextMaintenance) {
            $nextMaintenance = $now.AddHours(6)
            try { Clear-CmccHistory $runtime $config.HistoryDays }
            catch { Write-CmccLog $runtime 'monitor' 'HistoryCleanupFailed' @{ ErrorType = $_.Exception.GetType().Name } }
        }

        if ($now -ge $nextCheck) {
                $lastPoll = $now
                $nextCheck = $now.AddSeconds($config.NormalSec)
                try {
                    if ($script:cmccPortable) { Initialize-CmccInterface $DataRoot }
                    $link = Get-CmccLink
                    $verifyPortal = $oldState -eq 'Portal' -or $portal.Attempts -gt 0 -or $portal.BrowserAttempts -gt 0
                    $observation = if ($link.State -eq 'Associated' -or ($script:cmccPortable -and $link.Source)) { Get-CmccInternet $link.Source $config.TimeoutSec -VerifyAll:$verifyPortal }
                        else { [pscustomobject]@{ State = $link.State; Portal = $null; Probes = @() } }
                    if ($script:cmccPortable -and $link.State -ne 'Associated' -and $observation.State -eq 'Portal') {
                        $observation.State = 'UnsupportedPortal'
                    }
                    $now = [datetime]::UtcNow
                    $heartbeat.State = $observation.State
                    if ($observation.State -eq 'Online' -and ($portal.Attempts -gt 0 -or $portal.BrowserAttempts -gt 0)) {
                        Write-CmccLog $runtime 'monitor' 'PortalVerified' @{ Attempts=$portal.Attempts; Last=$portal.Last; BrowserAttempts=[int]$portal.BrowserAttempts }
                        [IO.File]::Delete($portalPath)
                        $portal = Get-CmccPortalLedger $portalPath
                    }
                    $browserOnly = $observation.State -eq 'Portal' -and (Test-CmccBrowserPortal $observation.Portal $link.Source)
                    $portalDeferred = $browserOnly -or ($observation.State -eq 'Portal' -and -not (Test-CmccPortalDue $portal $now))
                    $defer = $link.Alternate -or $now -lt $manualUntil -or -not $enabled
                    $browserDue = $observation.State -eq 'Portal' -and (Test-CmccBrowserDue $portal $now -BrowserOnly:$browserOnly)
                    $action = Get-CmccRecoveryAction $policy $observation.State $now $link.Dhcp ($defer -or $portalDeferred -or $browserDue) $config.ConfirmCount
                    if ($browserDue -and -not $defer -and $policy.Count -ge $config.ConfirmCount -and
                        ($now - $policy.Since).TotalSeconds -ge 4) {
                        $action = 'PortalBrowser'
                    }
                    $auth = switch ($observation.State) {
                        'Portal' { if ($portal.Mode -eq 'Interactive') { 'InteractiveRequired' } elseif ($portal.Mode -eq 'Exhausted') { 'PortalExhausted' } else { 'PortalDetected' } }
                        'Online' { 'NoPortalObserved' }
                        'UnsupportedPortal' { 'UnsupportedPortal' }
                        default { 'Unknown' }
                    }
                    if ($observation.State -ne $oldState -or $now -ge $nextSummary -or $observation.State -notin @('Online', 'OtherWifi')) {
                        Write-CmccLog $runtime 'monitor' 'Probe' @{
                            Link = $link.State; Internet = $observation.State; Alternate = $link.Alternate
                            Authentication = $auth
                            Probes = $observation.Probes
                        }
                        $nextSummary = $now.AddSeconds($config.SummarySec)
                    }
                    if ($oldState -and $oldState -ne 'Online' -and $observation.State -eq 'Online') {
                        Write-CmccLog $runtime 'monitor' 'InternetRecovered' @{ Previous = $oldState }
                    }
                    $oldState = $observation.State
                    $interval = if ($oldState -in @('Online','OtherWifi','LinkUnknown','LinkOffline','UnsupportedPortal') -or -not $config.Adaptive) { $config.NormalSec }
                        elseif ($policy.Count -le [math]::Max(2,$config.ConfirmCount)) { $config.FaultSec }
                        elseif ($policy.Count -le 8) { [math]::Max(15,$config.FaultSec) }
                        else { [math]::Max($config.NormalSec,$config.FaultSec) }
                    $nextCheck = $now.AddSeconds($interval)
                    $snapshot = $null
                    try {
                        $process.Refresh()
                        $sample = Get-CmccSample $link $observation $previousSample $now $interval $dataset $process
                        $previousSample = $sample
                        Add-CmccSample $runtime $sample
                        $snapshot = @{ Sample=$sample; Wifi=(Get-CmccLinkDetail $link); Ray=$remote; RayAtUtc=$rayObservedAt; Proxy=$proxyState; ProxyAtUtc=$proxyObservedAt
                            Auth=$auth; Enabled=$enabled; Stage='Observed'; PortalAttempts=$portal.Attempts; PortalRetryUtc=$portal.NextUtc }
                        Write-CmccRuntime $snapshotPath $snapshot
                    } catch { Write-CmccLog $runtime 'monitor' 'SampleWriteFailed' @{ ErrorType=$_.Exception.GetType().Name } }

                    if ($action -and -not $ObserveOnly -and $enabled) {
                        $latest = (Read-CmccConfig $DataRoot).Value
                        if ($snapshot) {
                            $snapshot.Stage = 'Recovering'
                            try { Write-CmccRuntime $snapshotPath $snapshot } catch [IO.IOException] {}
                        }
                        if (Invoke-CmccRecovery $action $link $observation $latest $portal) {
                            $nextCheck = [datetime]::UtcNow.AddSeconds(5)
                        }
                        if ($snapshot) {
                            $snapshot.Stage = 'Verifying'
                            if ($portal.Mode -in @('Interactive','Exhausted')) {
                                $snapshot.Auth = if ($portal.Mode -eq 'Interactive') { 'InteractiveRequired' } else { 'PortalExhausted' }
                                $snapshot.Stage = 'Observed'
                            }
                            try { Write-CmccRuntime $snapshotPath $snapshot } catch [IO.IOException] {}
                        }
                    }
                } catch {
                    $heartbeat.State = 'ProbeError'
                    $nextHeartbeat = $now
                    $nextCheck = [datetime]::UtcNow.AddSeconds(15)
                    Write-CmccLog $runtime 'monitor' 'ProbeError' @{ ErrorType = $_.Exception.GetType().Name }
                }
        }
        $waitStarted = [datetime]::UtcNow
        Wait-Event -Timeout 2 | Out-Null
    }
} catch {
    if ($lock) {
        Write-CmccLog $runtime 'monitor' 'MonitorFailed' @{ ErrorType = $_.Exception.GetType().Name }
    }
    exit 1
} finally {
    if ($powerRequest) { $powerRequest.Dispose() }
    foreach ($watcher in $watchers) { $watcher.Dispose() }
    foreach ($id in @('CmccWlan', 'CmccNcsi', 'CmccWake')) { Unregister-Event -SourceIdentifier $id -ErrorAction SilentlyContinue }
    if ($lock) { $lock.Dispose() }
    if ($ownsMutex) { $mutex.ReleaseMutex() }
    if ($mutex) { $mutex.Dispose() }
}
