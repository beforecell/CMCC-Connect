<#
.SYNOPSIS
    CMCC-EDU 登录后后台保活，按 WLAN 和电源事件调度重连
#>

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$targetDir = $PSScriptRoot
$switchFile = Join-Path $targetDir "service.enabled"

$mutex = [Threading.Mutex]::new($false, 'Local\CMCCConnectDaemon')
try { $ownsMutex = $mutex.WaitOne(0) }
catch [Threading.AbandonedMutexException] { $ownsMutex = $true }
if (-not $ownsMutex) {
    $mutex.Dispose()
    exit 0
}
function Send-DirectGet {
    param(
        [string]$Url,
        [int]$TimeoutSec = 3,
        [bool]$FollowRedirect = $false
    )
    try {
        $req = [System.Net.HttpWebRequest]::Create($Url)
        $req.Proxy = $null
        $req.AllowAutoRedirect = $FollowRedirect
        $req.Timeout = $TimeoutSec * 1000
        $req.ReadWriteTimeout = $TimeoutSec * 1000
        $req.UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

        $resp = $req.GetResponse()
        $stream = $resp.GetResponseStream()
        $reader = [System.IO.StreamReader]::new($stream, [System.Text.Encoding]::UTF8)
        $body = $reader.ReadToEnd()
        $reader.Close()
        $stream.Close()

        $location = $resp.Headers["Location"]
        $statusCode = [int]$resp.StatusCode
        $resp.Close()

        return [PSCustomObject]@{
            StatusCode = $statusCode
            Location   = $location
            Body       = $body
            Success    = $true
        }
    } catch [System.Net.WebException] {
        $we = $_.Exception
        if ($we.Response) {
            $httpResp = [System.Net.HttpWebResponse]$we.Response
            $location = $httpResp.Headers["Location"]
            $statusCode = [int]$httpResp.StatusCode
            $body = ""
            try {
                $stream = $httpResp.GetResponseStream()
                $reader = [System.IO.StreamReader]::new($stream, [System.Text.Encoding]::UTF8)
                $body = $reader.ReadToEnd()
                $reader.Close()
                $stream.Close()
            } catch {}
            $httpResp.Close()

            return [PSCustomObject]@{
                StatusCode = $statusCode
                Location   = $location
                Body       = $body
                Success    = $true
            }
        }
        return [PSCustomObject]@{
            StatusCode = 0
            Location   = $null
            Body       = $null
            Success    = $false
            Error      = $we.Message
        }
    } catch {
        return [PSCustomObject]@{
            StatusCode = 0
            Location   = $null
            Body       = $null
            Success    = $false
            Error      = $_.Exception.Message
        }
    }
}

function Update-CmccProxyBypass {
    $proxyKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    $proxy = Get-ItemProperty -LiteralPath $proxyKey -ErrorAction Stop
    if ($proxy.ProxyEnable -ne 1 -or $proxy.ProxyServer -ne '127.0.0.1:7890' -or
        -not (Get-Process -Name Jisuwangluo -ErrorAction SilentlyContinue)) { return }

    $entries = @($proxy.ProxyOverride -split ';' | Where-Object { $_ })
    $required = @('jsyd139.com', '*.jsyd139.com', 'msftconnecttest.com',
        '*.msftconnecttest.com', 'msftncsi.com', '*.msftncsi.com', '<local>',
        'quark.cn', '*.quark.cn', 'uc.cn', '*.uc.cn', 'ucweb.com', '*.ucweb.com',
        'alikunlun.com', '*.alikunlun.com', 'aliyuncs.com', '*.aliyuncs.com',
        'steamcontent.com', '*.steamcontent.com', 'steamusercontent.com', '*.steamusercontent.com',
        'steampipe.akamaized.net', 'steamusercontent-a.akamaihd.net', 'ext*.steamserver.net',
        'content*.steampowered.com', 'cdn*.valve.net', 'client-download.steampowered.com',
        'client-update.steamstatic.com', 'client-update.akamai.steamstatic.com',
        'client-update.fastly.steamstatic.com', 'cdn.cloudflare.steamstatic.com',
        'client-update.queniuqe.com', 'media.st.dl.eccdnx.com')
    $missing = @($required | Where-Object { $_ -notin $entries })
    if (-not $missing.Count) { return }

    Set-ItemProperty -LiteralPath $proxyKey -Name ProxyOverride -Value (($entries + $missing) -join ';') -ErrorAction Stop
    if (-not ('CmccProxyRefresh' -as [type])) {
        Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class CmccProxyRefresh { [DllImport("wininet.dll", SetLastError=true)] public static extern bool InternetSetOption(IntPtr handle, int option, IntPtr buffer, int length); }'
    }
    [void][CmccProxyRefresh]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0)
    [void][CmccProxyRefresh]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0)
}

function Test-IsOnline {
    $res = Send-DirectGet "http://connectivitycheck.gstatic.com/generate_204" -TimeoutSec 2 -FollowRedirect $false
    return ($res.Success -and $res.StatusCode -eq 204)
}

function Invoke-SilentAuth {
    $wlanIps = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
        $_.InterfaceAlias -match "WLAN|Wi-Fi|无线" -and
        $_.IPAddress -notlike "169.254*" -and
        $_.IPAddress -ne "127.0.0.1"
    }

    if (-not $wlanIps) {
        return $false
    }

    $portalUrl = $null
    $probes = @(
        "http://connectivitycheck.gstatic.com/generate_204",
        "http://1.1.1.1",
        "http://msftconnecttest.com/redirect"
    )

    foreach ($target in $probes) {
        $r = Send-DirectGet $target -TimeoutSec 3 -FollowRedirect $false
        if ($r.Location -and $r.Location -match "wlanuserip=") {
            $portalUrl = $r.Location
            break
        } elseif ($r.Body -match "(https?://wlan\.jsyd139\.com[^\s""'<>\\]+)") {
            $portalUrl = $Matches[1]
            break
        }
    }

    if ($portalUrl -and ($portalUrl -match "wlanuserip=") -and
        (Test-Path -LiteralPath $switchFile) -and (@(Get-WifiSsids) -contains 'CMCC-EDU')) {
        $authRes = Send-DirectGet $portalUrl -TimeoutSec 6 -FollowRedirect $true
        if ($authRes.Success -and ($authRes.Body -match "已经登[录陆]成功|下线|下\s*线")) {
            return $true
        }
    }
    return $false
}

function Get-WifiSsids {
    netsh wlan show interfaces | ForEach-Object {
        if ($_ -match '^\s*SSID\s*:\s*(.+)$') { $Matches[1].Trim() }
    }
}

function Test-OtherNetwork {
    param([string[]]$Ssids)

    if ($Ssids | Where-Object { $_ -ne 'CMCC-EDU' }) { return $true }

    # Only an Internet-connected physical adapter counts here. The PS5's direct LAN does not.
    $physical = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Select-Object -ExpandProperty ifIndex)
    return [bool](Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object {
        $_.InterfaceIndex -in $physical -and $_.Name -ne 'CMCC-EDU' -and
            ($_.IPv4Connectivity -eq 'Internet' -or $_.IPv6Connectivity -eq 'Internet')
    })
}

function Test-CampusIPv4 {
    param($State, [datetime]$Now)

    $address = Get-NetIPAddress -InterfaceIndex $campusAdapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.AddressState -eq 'Preferred' -and $_.IPAddress -notlike '169.254.*' }
    $gateway = Get-NetRoute -InterfaceIndex $campusAdapter.ifIndex -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
        Where-Object { $_.NextHop -ne '0.0.0.0' }
    if ($address -and $gateway) {
        $State.MissingIPv4Since = $null
        return $true
    }

    if (-not $State.MissingIPv4Since) { $State.MissingIPv4Since = $Now }
    if ($Now -ge $State.MissingIPv4Since.AddSeconds(12) -and $Now -ge $State.NextLeaseRequest) {
        if ($State.LeaseProcess -and -not $State.LeaseProcess.HasExited) { return $false }
        $interface = Get-NetIPInterface -InterfaceIndex $campusAdapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
        $currentSsids = @(Get-WifiSsids)
        if ($interface.Dhcp -eq 'Enabled' -and (Test-Path -LiteralPath $switchFile) -and
            $currentSsids -contains 'CMCC-EDU' -and -not (Test-OtherNetwork $currentSsids)) {
            $State.NextLeaseRequest = $Now.AddSeconds(60)
            if ($State.LeaseProcess) { $State.LeaseProcess.Dispose() }
            $ipconfig = Join-Path $env:WINDIR 'System32\ipconfig.exe'
            $State.LeaseProcess = Start-Process -FilePath $ipconfig -ArgumentList ('/renew "{0}"' -f $campusAdapter.Name) -WindowStyle Hidden -PassThru -ErrorAction Stop
        }
    }
    return $false
}

function Watch-NetworkEvent {
    param([string]$Log, [string]$Query, [string]$Id)

    $selection = [System.Diagnostics.Eventing.Reader.EventLogQuery]::new(
        $Log, [System.Diagnostics.Eventing.Reader.PathType]::LogName, $Query)
    $watcher = [System.Diagnostics.Eventing.Reader.EventLogWatcher]::new($selection)
    try {
        Register-ObjectEvent -InputObject $watcher -EventName EventRecordWritten -SourceIdentifier $Id -ErrorAction Stop | Out-Null
        $watcher.Enabled = $true
        return $watcher
    } catch {
        Unregister-Event -SourceIdentifier $Id -ErrorAction SilentlyContinue
        $watcher.Dispose()
        throw
    }
}

function Read-NetworkEvents {
    foreach ($event in @(Get-Event | Where-Object SourceIdentifier -in @('CmccWlan', 'CmccWake'))) {
        $record = $event.SourceEventArgs.EventRecord
        try {
            if ($null -eq $record) { continue }
            $values = @{}
            if ($event.SourceIdentifier -eq 'CmccWlan') {
                $xml = [xml]$record.ToXml()
                foreach ($value in $xml.Event.EventData.Data) { $values[$value.Name] = $value.'#text' }
            }
            [pscustomobject]@{
                Source = $event.SourceIdentifier
                Id = $record.Id
                Time = $record.TimeCreated.ToUniversalTime()
                Ssid = $values['SSID']
                Reason = $values['ReasonCode']
            }
        } finally {
            if ($null -ne $record) { $record.Dispose() }
            Remove-Event -EventIdentifier $event.EventIdentifier -ErrorAction SilentlyContinue
        }
    }
}

function Update-ReconnectSchedule {
    param($State, $Events, [datetime]$Now, [bool]$Resumed)

    $wakeRequested = $Resumed -or [bool]($Events | Where-Object Source -eq 'CmccWake')
    if ($wakeRequested) {
        if ($State.ManualReason -eq '11' -and $State.ManualUntil -and ($State.ManualUntil - $Now).TotalSeconds -ge 24) {
            $State.ManualUntil = $null
        }
        $State.NextCheck = $Now
        $State.FastRetries = 0
    }

    foreach ($notice in $Events | Sort-Object Time) {
        if ($notice.Source -eq 'CmccWake') {
            $State.NextCheck = $Now
            $State.FastRetries = 0
        } elseif ($notice.Id -eq 8001) {
            $State.FastRetries = 0
            if ($notice.Ssid -eq 'CMCC-EDU') {
                $State.ManualUntil = $null
                $State.NextCheck = $Now
            } elseif ($notice.Ssid) {
                # Cancel the pending attempt. A new disconnect will be evaluated separately.
                $State.ManualUntil = $null
                $State.NextCheck = $Now.AddSeconds(30)
            }
        } elseif ($notice.Id -eq 8003 -and $notice.Ssid) {
            $State.FastRetries = 0
            if ($notice.Reason -in @('2', '3') -or ($notice.Reason -eq '11' -and -not $wakeRequested)) {
                # 2 is user disconnect, 3 is a network switch, and 11 can be a radio/interface action.
                $State.ManualUntil = $notice.Time.AddSeconds(30)
                $State.ManualReason = $notice.Reason
            }
            $State.NextCheck = $Now
        }
    }

    if ($State.ManualUntil -and $State.ManualUntil -gt $State.NextCheck) {
        $State.NextCheck = $State.ManualUntil
    }
}

$watchers = @()
try {
    $watchers += Watch-NetworkEvent 'Microsoft-Windows-WLAN-AutoConfig/Operational' '*[System[EventID=8001 or EventID=8003]]' 'CmccWlan'
    $watchers += Watch-NetworkEvent 'System' "*[System[(Provider[@Name='Microsoft-Windows-Kernel-Power'] and EventID=107) or (Provider[@Name='Microsoft-Windows-Power-Troubleshooter'] and EventID=1)]]" 'CmccWake'
} catch {
    Write-Warning "无法订阅部分网络事件，将使用定时检查。$($_.Exception.Message)"
}

$campusAdapter = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object {
    [guid]$_.InterfaceGuid -eq [guid]'00000000-0000-0000-0000-000000000000'
}
$state = @{
    NextCheck = [datetime]::UtcNow
    ManualUntil = $null
    FastRetries = 0
    MissingIPv4Since = $null
    NextLeaseRequest = [datetime]::MinValue
    LeaseProcess = $null
}
$wasEnabled = $false
$waitStarted = [datetime]::UtcNow
try {
    while ($true) {
        $now = [datetime]::UtcNow
        $resumed = ($now - $waitStarted).TotalSeconds -gt 6
        $enabled = Test-Path -LiteralPath $switchFile
        $events = @(Read-NetworkEvents)
        if ($enabled) {
            try {
                Update-CmccProxyBypass
                if (-not $wasEnabled) {
                    $state.NextCheck = $now
                    $state.ManualUntil = $null
                    $state.FastRetries = 0
                    $state.MissingIPv4Since = $null
                }
                Update-ReconnectSchedule $state $events $now $resumed

                if ($now -ge $state.NextCheck) {
                    $state.NextCheck = $now.AddSeconds(30)
                    $ssids = @(Get-WifiSsids)
                    if (Test-OtherNetwork $ssids) {
                        $state.ManualUntil = $null
                        $state.FastRetries = 0
                        $state.MissingIPv4Since = $null
                    } else {
                        $online = $false
                        if ($ssids -contains 'CMCC-EDU') {
                            if (-not $campusAdapter -or (Test-CampusIPv4 $state $now)) {
                                $online = (Test-IsOnline) -or (Invoke-SilentAuth)
                            }
                        } elseif (Test-Path -LiteralPath $switchFile) {
                            $state.MissingIPv4Since = $null
                            # The network may have changed during the adapter check.
                            $late = @(Read-NetworkEvents)
                            Update-ReconnectSchedule $state $late ([datetime]::UtcNow) $false
                            $current = @(Get-WifiSsids)
                            $switched = $late | Where-Object { $_.Id -eq 8001 -and $_.Ssid -and $_.Ssid -ne 'CMCC-EDU' }
                            if (-not $current.Count -and -not $switched -and
                                (-not $state.ManualUntil -or [datetime]::UtcNow -ge $state.ManualUntil)) {
                                $state.ManualUntil = $null
                                netsh wlan connect name='CMCC-EDU' 2>$null | Out-Null
                            }
                        }
                        if ($online) {
                            $state.ManualUntil = $null
                            $state.FastRetries = 0
                        } elseif ($state.FastRetries -lt 20) {
                            $state.FastRetries++
                            $retryAt = [datetime]::UtcNow.AddSeconds(3)
                            if ($state.ManualUntil -and $state.ManualUntil -gt $retryAt) { $retryAt = $state.ManualUntil }
                            $state.NextCheck = $retryAt
                        }
                    }
                }
            } catch {
                $state.NextCheck = [datetime]::UtcNow.AddSeconds(4)
            }
        }
        $wasEnabled = $enabled
        $waitStarted = [datetime]::UtcNow
        Wait-Event -Timeout 1 | Out-Null
    }
} finally {
    foreach ($watcher in $watchers) { $watcher.Dispose() }
    foreach ($id in @('CmccWlan', 'CmccWake')) {
        Unregister-Event -SourceIdentifier $id -ErrorAction SilentlyContinue
    }
    if ($state.LeaseProcess) { $state.LeaseProcess.Dispose() }
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}
