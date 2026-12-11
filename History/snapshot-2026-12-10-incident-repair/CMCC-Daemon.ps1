<#
.SYNOPSIS
    Monitor the configured CMCC-EDU interface in the signed-in Windows session.
#>
param([switch]$ObserveOnly)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Cmcc-Network.ps1')
$switchFile = Join-Path $PSScriptRoot 'service.enabled'
$runtimeName = if ($ObserveOnly) { 'observe' } else { 'runtime' }
$runtime = Join-Path $PSScriptRoot $runtimeName
$null = [IO.Directory]::CreateDirectory($runtime)
$heartbeatPath = Join-Path $runtime 'heartbeat.json'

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
                [pscustomobject]@{ Source = 'Wake'; Id = $eventRecord.Id; Time = $eventRecord.TimeCreated.ToUniversalTime() }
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
    $required = @('jsyd139.com', '*.jsyd139.com', 'msftconnecttest.com',
        '*.msftconnecttest.com', 'msftncsi.com', '*.msftncsi.com', '<local>',
        'quark.cn', '*.quark.cn', 'uc.cn', '*.uc.cn', 'ucweb.com', '*.ucweb.com',
        'alikunlun.com', '*.alikunlun.com', 'aliyuncs.com', '*.aliyuncs.com')
    $missing = @($required | Where-Object { $_ -notin $entries })
    if (-not $missing.Count -or -not (Test-Path -LiteralPath $switchFile)) { return }

    Set-ItemProperty -LiteralPath $proxyKey -Name ProxyOverride -Value (($entries + $missing) -join ';')
    if (-not ('CmccProxyRefresh' -as [type])) {
        Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class CmccProxyRefresh { [DllImport("wininet.dll", SetLastError=true)] public static extern bool InternetSetOption(IntPtr handle, int option, IntPtr buffer, int length); }'
    }
    [void][CmccProxyRefresh]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0)
    [void][CmccProxyRefresh]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0)
    Write-CmccLog $runtime 'monitor' 'ProxyBypassRestored' @{ Count = $missing.Count }
}

function Invoke-CmccRecovery {
    param([string]$Action, $Link, $Observation, $Policy)
    $recoveryLock = Enter-CmccRecovery $runtime
    if (-not $recoveryLock) { return }
    try {
        $fresh = Get-CmccLink
        if ($fresh.Alternate -or -not (Test-Path -LiteralPath $switchFile)) { return }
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
            'Portal' {
                if ($fresh.State -ne 'Associated' -or -not $fresh.Source.Equals($Link.Source)) { return }
                Write-CmccLog $runtime 'monitor' 'ReconnectAttempt' @{ Action = $Action }
                $result = Invoke-CmccPortal $Observation.Portal $fresh.Source
                if ($result -eq 'InteractiveForm') { $Policy.InteractiveRequired = $true }
                $data = @{ Result = $result; VerifyPending = $true }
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
try {
    $installed = Join-Path $env:LOCALAPPDATA 'CMCCConnect'
    if (-not $ObserveOnly -and $PSScriptRoot -eq $installed) {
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
    }
    $heartbeat.AtUtc = [datetime]::UtcNow.ToString('o')
    Write-CmccRuntime $heartbeatPath $heartbeat
    Write-CmccLog $runtime 'monitor' 'Started' @{ Session = $heartbeat.Session; ObserveOnly = [bool]$ObserveOnly }

    $channels = @(
        @{ Id = 'CmccWlan'; Log = 'Microsoft-Windows-WLAN-AutoConfig/Operational'; Filter = '*[System[EventID=8001 or EventID=8003]]' }
        @{ Id = 'CmccNcsi'; Log = 'Microsoft-Windows-NCSI/Operational'; Filter = '*[System[EventID=4042]]' }
        @{ Id = 'CmccWake'; Log = 'System'; Filter = "*[System[(Provider[@Name='Microsoft-Windows-Kernel-Power'] and EventID=107) or (Provider[@Name='Microsoft-Windows-Power-Troubleshooter'] and EventID=1)]]" }
    )
    foreach ($channel in $channels) {
        try {
            $watchers += Watch-CmccEvent $channel.Log $channel.Filter $channel.Id
        } catch {
            Write-CmccLog $runtime 'monitor' 'EventSubscriptionFailed' @{ Source = $channel.Id; ErrorType = $_.Exception.GetType().Name }
        }
    }

    $lastPoll = $nextCheck = $nextHeartbeat = $nextSummary = $nextProxy = $nextRemote = [datetime]::MinValue
    $manualUntil = [datetime]::MinValue
    $oldState = ''
    $lastRemote = ''
    $wasEnabled = $null
    $lastSwitchWrite = $null
    $policy = New-CmccRecoveryState
    $waitStarted = [datetime]::UtcNow

    while ($true) {
        $now = [datetime]::UtcNow
        $marker = Get-Item -LiteralPath $switchFile -ErrorAction SilentlyContinue
        $enabled = [bool]($marker -and -not $marker.PSIsContainer)
        if ($enabled -ne $wasEnabled -or ($enabled -and $marker.LastWriteTimeUtc -ne $lastSwitchWrite)) {
            $policy = New-CmccRecoveryState
            $manualUntil = [datetime]::MinValue
            $nextCheck = $nextHeartbeat = $nextProxy = $now
            $heartbeat.State = if ($enabled) { 'Checking' } else { 'Disabled' }
            $heartbeat.Enabled = $enabled
            Write-CmccLog $runtime 'monitor' 'Switch' @{ Enabled = $enabled }
        }
        $wasEnabled = $enabled
        $lastSwitchWrite = $marker.LastWriteTimeUtc

        if ($now -ge $nextHeartbeat) {
            $heartbeat.AtUtc = $now.ToString('o')
            Write-CmccRuntime $heartbeatPath $heartbeat
            $nextHeartbeat = $now.AddSeconds(12)
        }

        $events = @()
        try { $events = @(Read-CmccEvents) }
        catch { Write-CmccLog $runtime 'monitor' 'EventReadFailed' @{ ErrorType = $_.Exception.GetType().Name } }
        $resumed = ($now - $waitStarted).TotalSeconds -gt 8 -or [bool]($events | Where-Object Source -eq 'Wake')
        if ($enabled) {
            if ($events.Count -or $resumed) {
                foreach ($notice in $events | Sort-Object Time) {
                    Write-CmccLog $runtime 'monitor' 'NetworkEvent' @{ Source = $notice.Source; Id = $notice.Id; Ssid = $notice.Ssid; Reason = $notice.Reason }
                    if ($notice.Source -eq 'CmccWlan' -and $notice.Id -eq 8003 -and
                        ($notice.Reason -in @(2, 3) -or ($notice.Reason -eq 11 -and -not $resumed))) {
                        $manualUntil = $notice.Time.AddSeconds(30)
                    }
                    if ($notice.Source -eq 'CmccWlan' -and $notice.Id -eq 8001) { $manualUntil = [datetime]::MinValue }
                }
                $nextCheck = $lastPoll.AddSeconds(4)
                if ($resumed) { Write-CmccLog $runtime 'monitor' 'ResumeObserved' @{} }
            }

            if (-not $ObserveOnly -and $now -ge $nextProxy) {
                $nextProxy = $now.AddSeconds(10)
                try { Update-CmccProxyBypass }
                catch { Write-CmccLog $runtime 'monitor' 'ProxyBypassFailed' @{ ErrorType = $_.Exception.GetType().Name } }
            }

            if ($now -ge $nextRemote) {
                $nextRemote = $now.AddSeconds(60)
                $svc = Get-Service -Name RayLinkService -ErrorAction SilentlyContinue
                if ($svc) {
                    $hasWatch = [bool](Get-Process -Name RayLinkWatch -ErrorAction SilentlyContinue)
                    $remote = '{0}/{1}' -f $svc.Status, $hasWatch
                    if ($remote -ne $lastRemote) {
                        Write-CmccLog $runtime 'monitor' 'RemoteService' @{ RayLink = [string]$svc.Status; WatchProcess = $hasWatch }
                        $lastRemote = $remote
                    }
                }
            }

            if ($now -ge $nextCheck) {
                $lastPoll = $now
                $nextCheck = $now.AddSeconds(30)
                try {
                    $link = Get-CmccLink
                    $observation = if ($link.State -eq 'Associated') { Get-CmccInternet $link.Source }
                        else { [pscustomobject]@{ State = $link.State; Portal = $null; Probes = @() } }
                    $now = [datetime]::UtcNow
                    $heartbeat.State = $observation.State
                    $action = Get-CmccRecoveryAction $policy $observation.State $now $link.Dhcp ($link.Alternate -or $now -lt $manualUntil)
                    if ($observation.State -ne $oldState -or $now -ge $nextSummary -or $observation.State -notin @('Online', 'OtherWifi')) {
                        $auth = switch ($observation.State) {
                            'Portal' { if ($policy.InteractiveRequired) { 'InteractiveRequired' } else { 'PortalDetected' } }
                            'Online' { 'NoPortalObserved' }
                            default { 'Unknown' }
                        }
                        Write-CmccLog $runtime 'monitor' 'Probe' @{
                            Link = $link.State; Internet = $observation.State; Alternate = $link.Alternate
                            Authentication = $auth
                            Probes = $observation.Probes
                        }
                        $nextSummary = $now.AddSeconds(120)
                    }
                    if ($oldState -and $oldState -ne 'Online' -and $observation.State -eq 'Online') {
                        Write-CmccLog $runtime 'monitor' 'InternetRecovered' @{ Previous = $oldState }
                    }
                    $oldState = $observation.State
                    $interval = if ($oldState -in @('Online','OtherWifi','LinkUnknown')) { 30 }
                        elseif ($policy.Count -le 2) { 6 }
                        elseif ($policy.Count -le 6) { 15 }
                        else { 30 }
                    $nextCheck = $now.AddSeconds($interval)

                    if ($action -and -not $ObserveOnly -and (Test-Path -LiteralPath $switchFile) -and
                        (Invoke-CmccRecovery $action $link $observation $policy)) {
                        $nextCheck = [datetime]::UtcNow.AddSeconds(5)
                    }
                } catch {
                    $heartbeat.State = 'ProbeError'
                    $nextCheck = [datetime]::UtcNow.AddSeconds(15)
                    Write-CmccLog $runtime 'monitor' 'ProbeError' @{ ErrorType = $_.Exception.GetType().Name }
                }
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
    foreach ($watcher in $watchers) { $watcher.Dispose() }
    foreach ($id in @('CmccWlan', 'CmccNcsi', 'CmccWake')) { Unregister-Event -SourceIdentifier $id -ErrorAction SilentlyContinue }
    if ($lock) { $lock.Dispose() }
    if ($ownsMutex) { $mutex.ReleaseMutex() }
    if ($mutex) { $mutex.Dispose() }
}
