<#
.SYNOPSIS
    CMCC-EDU 系统级极速静默保活服务 (开机无需登录即连，支持秒级唤醒重连)
#>

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$targetDir = "$env:LOCALAPPDATA\CMCCConnect"
$switchFile = Join-Path $targetDir "service.enabled"

# 单实例互斥保护
$myPid = $PID
$existing = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
    $_.Name -match "^(powershell|pwsh)\.exe$" -and
    $_.CommandLine -like "*CMCC-Daemon.ps1*" -and
    $_.ProcessId -ne $myPid
}

if ($existing) {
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

function Test-IsOnline {
    $res = Send-DirectGet "http://connectivitycheck.gstatic.com/generate_204" -TimeoutSec 2 -FollowRedirect $false
    return ($res.Success -and $res.StatusCode -eq 204)
}

function Invoke-SilentAuth {
    $currentSsid = (netsh wlan show interfaces | Select-String '^\s*(SSID|ssid)\s*:\s*(.+)$') | ForEach-Object { $_.Matches.Groups[2].Value.Trim() }

    if ($currentSsid -ne "CMCC-EDU") {
        $connectOutput = netsh wlan connect name="CMCC-EDU" 2>&1
        if ($LASTEXITCODE -ne 0 -or ($connectOutput -match "没有名为|There is no profile")) {
            netsh wlan connect ssid="CMCC-EDU" name="CMCC-EDU" | Out-Null
        }
        Start-Sleep -Seconds 2
    }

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

    if ($portalUrl -and ($portalUrl -match "wlanuserip=")) {
        $authRes = Send-DirectGet $portalUrl -TimeoutSec 6 -FollowRedirect $true
        if ($authRes.Success -and ($authRes.Body -match "已经登[录陆]成功|下线|下\s*线")) {
            return $true
        }
    }
    return $false
}

# ----------------- 自适应保活主循环 -----------------
$isFastMode = $true
$fastRetryCount = 0
$maxFastRetries = 20
$lastLoopTime = [System.DateTime]::UtcNow

while ($true) {
    try {
        if (-not (Test-Path -LiteralPath $switchFile)) {
            Start-Sleep -Seconds 5
            continue
        }

        $now = [System.DateTime]::UtcNow
        $timeGap = ($now - $lastLoopTime).TotalSeconds

        if ($timeGap -gt 6) {
            $isFastMode = $true
            $fastRetryCount = 0
        }
        $lastLoopTime = $now

        if (Test-IsOnline) {
            $isFastMode = $false
            $fastRetryCount = 0
            for ($i = 0; $i -lt 30; $i++) {
                Start-Sleep -Milliseconds 2000
                if (-not (Test-Path -LiteralPath $switchFile)) { break }
                $tickGap = ([System.DateTime]::UtcNow - $lastLoopTime).TotalSeconds
                if ($tickGap -gt 6) {
                    $isFastMode = $true
                    $fastRetryCount = 0
                    break
                }
                $lastLoopTime = [System.DateTime]::UtcNow
            }
        } else {
            $authSuccess = Invoke-SilentAuth
            if ($authSuccess) {
                $isFastMode = $false
                $fastRetryCount = 0
                Start-Sleep -Seconds 2
            } else {
                if ($isFastMode -and $fastRetryCount -lt $maxFastRetries) {
                    $fastRetryCount++
                    Start-Sleep -Seconds 3
                } else {
                    $isFastMode = $false
                    Start-Sleep -Seconds 30
                }
            }
        }
    } catch {
        Start-Sleep -Seconds 4
    }
}
