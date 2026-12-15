param([switch]$InspectOnly, [string]$DataRoot = $PSScriptRoot)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Cmcc-Network.ps1')
. (Join-Path $PSScriptRoot 'Cmcc-DesktopBackend.ps1')
Initialize-CmccInterface $DataRoot
$runtime = Join-Path $DataRoot 'runtime'
$recoveryLock = $null
try {
    $link = Get-CmccLink
    if ($InspectOnly) {
        $check = if ($link.State -eq 'Associated') { Get-CmccInternet $link.Source }
        [pscustomobject]@{ Link = $link.State; Internet = $check.State; Probes = $check.Probes } | ConvertTo-Json -Depth 5
        return
    }

    $null = [IO.Directory]::CreateDirectory($runtime)
    Write-Host 'CMCC-EDU 校园网连接与认证' -ForegroundColor Cyan
    $deadline = [datetime]::UtcNow.AddSeconds(12)
    while (-not $recoveryLock -and [datetime]::UtcNow -lt $deadline) {
        $recoveryLock = Enter-CmccRecovery $runtime
        if (-not $recoveryLock) { Start-Sleep -Milliseconds 400 }
    }
    if (-not $recoveryLock) {
        Write-Host '后台正在恢复连接，请稍后再试。' -ForegroundColor Yellow
        exit 1
    }

    $link = Get-CmccLink
    if ($link.State -in @('WifiDisconnected', 'OtherWifi')) {
        Write-Host '正在连接 CMCC-EDU。'
        $connect = Invoke-CmccWifiConnect $link.Name
        Write-CmccLog $runtime 'manual' 'WifiRequest' @{ ExitCode = $connect.ExitCode; Ms = $connect.Ms }
    }
    $deadline = [datetime]::UtcNow.AddSeconds(15)
    while ($link.State -in @('WifiDisconnected', 'OtherWifi', 'NoIPv4') -and [datetime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 850
        $link = Get-CmccLink
    }
    if ($link.State -ne 'Associated') {
        Write-Host ('当前没有可用的 CMCC-EDU IPv4 连接（{0}）。' -f $link.State) -ForegroundColor Yellow
        Write-CmccLog $runtime 'manual' 'LinkUnavailable' @{ State = $link.State }
        exit 1
    }

    $check = Get-CmccInternet $link.Source
    Write-CmccLog $runtime 'manual' 'Probe' @{ State = $check.State; Probes = $check.Probes }
    if ($check.State -eq 'UnsupportedPortal' -or (Test-CmccBrowserPortal $check.Portal $link.Source)) {
        Open-CmccBrowser
        Write-CmccLog $runtime 'manual' 'PortalOpened' @{}
        return
    }
    if ($check.State -eq 'Portal') {
        $uri = $check.Portal
        $result = Invoke-CmccPortal $uri $link.Source
        Write-CmccLog $runtime 'manual' 'PortalResult' @{ Result = $result }
        Start-Sleep -Seconds 2
        $check = Get-CmccInternet $link.Source
        Write-CmccLog $runtime 'manual' 'Verification' @{ State = $check.State; Probes = $check.Probes }
        if ($check.State -ne 'Online') {
            Write-Host '准备打开校园网认证页面，请使用本人账号完成运营商要求的验证。' -ForegroundColor Yellow
            Open-CmccBrowser
            Write-CmccLog $runtime 'manual' 'PortalOpened' @{}
            return
        }
    }
    if ($check.State -eq 'Online') {
        Write-Host 'CMCC-EDU 已联网，外部探测通过。' -ForegroundColor Green
    } else {
        Write-Host ('CMCC-EDU 已连接，当前外网检测状态为 {0}。' -f $check.State) -ForegroundColor Yellow
        exit 2
    }
} catch {
    if (-not $InspectOnly) {
        Write-CmccLog $runtime 'manual' 'Failed' @{ ErrorType = $_.Exception.GetType().Name }
    }
    Write-Host ('连接检查出错（{0}）。' -f $_.Exception.GetType().Name) -ForegroundColor Yellow
    exit 1
} finally {
    if ($recoveryLock) { $recoveryLock.Dispose() }
    if (-not $InspectOnly) { Start-Sleep -Seconds 3 }
}
