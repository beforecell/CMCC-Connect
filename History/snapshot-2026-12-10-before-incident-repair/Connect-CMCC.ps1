<#
.SYNOPSIS
    CMCC-EDU 校园网一键连接与自动认证脚本
.DESCRIPTION
    1. 自动连接 CMCC-EDU 无线网络并等待 IP 分配
    2. 基于原生 HttpWebRequest 直连探测，完全规避本地代理
    3. 若网络已畅通则直接提示并秒级退出，不产生多余弹窗
    4. 若未认证，捕获携带完整 wlanuserip/wlanacname 的网关入口并静默登录
    5. 若需短信/密码验证，自动通过标准系统入口呼出浏览器
#>

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$Host.UI.RawUI.WindowTitle = "CMCC-EDU 校园网一键连接与认证"

function Write-Step {
    param([string]$Message, [string]$Status = "INFO")
    switch ($Status) {
        "SUCCESS" { Write-Host "[+] $Message" -ForegroundColor Green }
        "WARN"    { Write-Host "[!] $Message" -ForegroundColor Yellow }
        "ERROR"   { Write-Host "[-] $Message" -ForegroundColor Red }
        Default   { Write-Host "[*] $Message" -ForegroundColor Cyan }
    }
}

function Send-DirectGet {
    param(
        [string]$Url,
        [int]$TimeoutSec = 4,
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

Write-Host "========================================" -ForegroundColor DarkCyan
Write-Host "       CMCC-EDU 校园网一键连接程序      " -ForegroundColor White
Write-Host "========================================" -ForegroundColor DarkCyan
Write-Host ""

# 1. 检查或连接 Wi-Fi
Write-Step "正在检查无线网卡与 Wi-Fi 状态..."
$currentSsid = (netsh wlan show interfaces | Select-String '^\s*(SSID|ssid)\s*:\s*(.+)$') | ForEach-Object { $_.Matches.Groups[2].Value.Trim() }

if ($currentSsid -eq "CMCC-EDU") {
    Write-Step "当前已处于 CMCC-EDU 连接状态。" "SUCCESS"
} else {
    Write-Step "正在连接 Wi-Fi: CMCC-EDU ..."
    $connectOutput = netsh wlan connect name="CMCC-EDU" 2>&1
    if ($LASTEXITCODE -ne 0 -or ($connectOutput -match "没有名为|There is no profile")) {
        netsh wlan connect ssid="CMCC-EDU" name="CMCC-EDU" | Out-Null
    }
}

# 2. 等待获取有效内网 IP
Write-Step "正在等待获取内网 IP 地址..."
$connected = $false
$assignedIp = $null
$timeoutSeconds = 12
$startTime = [System.DateTime]::Now

while (([System.DateTime]::Now - $startTime).TotalSeconds -lt $timeoutSeconds) {
    Start-Sleep -Milliseconds 600

    $wlanIps = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
        $_.InterfaceAlias -match "WLAN|Wi-Fi|无线" -and
        $_.IPAddress -notlike "169.254*" -and
        $_.IPAddress -ne "127.0.0.1"
    }

    if ($wlanIps) {
        $assignedIp = ($wlanIps | Select-Object -First 1).IPAddress
        $connected = $true
        break
    }
}

if (-not $connected) {
    Write-Step "未能在超时时间内获取到有效 IP 地址，请确认是否处于 CMCC-EDU 信号范围内。" "ERROR"
    Write-Host ""
    Read-Host "按回车键退出..."
    exit 1
}

Write-Step "已获取到内网 IP: $assignedIp" "SUCCESS"

# 3. 检查当前网络连通状态（测试是否已经处于认证通过状态）
Write-Step "正在检测网络认证状态（直连模式）..."

$check204 = Send-DirectGet "http://connectivitycheck.gstatic.com/generate_204" -TimeoutSec 3 -FollowRedirect $false

if ($check204.Success -and $check204.StatusCode -eq 204) {
    Write-Host ""
    Write-Step "当前网络已处于连通状态，互联网畅通，无需重复认证！" "SUCCESS"
    Start-Sleep -Seconds 2
    exit 0
}

# 4. 捕获校园网认证重定向地址
$portalUrl = $null

if ($check204.Location -and $check204.Location -match "wlanuserip=") {
    $portalUrl = $check204.Location
} elseif ($check204.Body -match "(https?://wlan\.jsyd139\.com[^\s""'<>\]+)") {
    $portalUrl = $Matches[1]
}

if (-not $portalUrl) {
    # 尝试访问 1.1.1.1 触发网关 HTTP 80 端口拦截
    $probe1 = Send-DirectGet "http://1.1.1.1" -TimeoutSec 3 -FollowRedirect $false
    if ($probe1.Location -and $probe1.Location -match "wlanuserip=") {
        $portalUrl = $probe1.Location
    } elseif ($probe1.Body -match "(https?://wlan\.jsyd139\.com[^\s""'<>\]+)") {
        $portalUrl = $Matches[1]
    }
}

if (-not $portalUrl) {
    # 尝试访问微软标准探测地址触发拦截
    $probeMs = Send-DirectGet "http://msftconnecttest.com/redirect" -TimeoutSec 3 -FollowRedirect $false
    if ($probeMs.Location -and $probeMs.Location -match "wlanuserip=") {
        $portalUrl = $probeMs.Location
    } elseif ($probeMs.Body -match "(https?://wlan\.jsyd139\.com[^\s""'<>\]+)") {
        $portalUrl = $Matches[1]
    }
}

# 5. 执行自动登录或唤起登录页面
$loginSuccess = $false

if ($portalUrl -and ($portalUrl -match "wlanuserip=")) {
    Write-Step "已捕获网关专属认证地址，正在自动登录..."
    Write-Host "   认证网关: $portalUrl" -ForegroundColor DarkGray

    $authResult = Send-DirectGet $portalUrl -TimeoutSec 8 -FollowRedirect $true
    if ($authResult.Success -and ($authResult.Body -match "已经登[录陆]成功|下线|下\s*线")) {
        $loginSuccess = $true
    }
}

if ($loginSuccess) {
    Write-Host ""
    Write-Step "恭喜！CMCC-EDU 校园网认证成功！" "SUCCESS"
    Write-Step "网络已接通，各类应用与代理节点可正常联网。" "SUCCESS"
    Start-Sleep -Seconds 2
    exit 0
} else {
    Write-Host ""
    Write-Step "当前处于未登录状态（可能为本月首次验证或需要短信验证码）。" "WARN"
    Write-Step "正在启动浏览器打开标准认证入口..."

    # 若抓到了完整的参数链则直跳该参数链；否则调用微软标准探测让系统网关自然跳转
    if ($portalUrl -and ($portalUrl -match "wlanuserip=")) {
        Start-Process $portalUrl
    } else {
        Start-Process "http://msftconnecttest.com/redirect"
    }
    Start-Sleep -Seconds 3
    exit 0
}
