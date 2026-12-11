[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$Host.UI.RawUI.WindowTitle = 'CMCC-EDU 校园网后台保活开关'

$switchFile = Join-Path $PSScriptRoot 'service.enabled'
$daemonScript = Join-Path $PSScriptRoot 'CMCC-Daemon.ps1'
$launcher = Join-Path $PSScriptRoot 'Start-CMCCDaemon.vbs'

function Get-CMCCDaemonProcess {
    Get-CimInstance -ClassName Win32_Process -Filter "Name = 'powershell.exe' OR Name = 'pwsh.exe'" -OperationTimeoutSec 3 -ErrorAction Stop |
        Where-Object {
            $_.CommandLine -and
                $_.CommandLine.IndexOf($daemonScript, [StringComparison]::OrdinalIgnoreCase) -ge 0
        }
}

Write-Host 'CMCC-EDU 校园网自动保活开关' -ForegroundColor Cyan
Write-Host ''

try {
    if (Test-Path -LiteralPath $switchFile) {
        Remove-Item -LiteralPath $switchFile -Force -ErrorAction Stop
        Write-Host '自动保活已关闭。再次双击可开启。' -ForegroundColor Yellow
    } else {
        Set-Content -LiteralPath $switchFile -Value 'Enabled' -Encoding Ascii -Force -ErrorAction Stop

        try {
            $daemon = Get-CMCCDaemonProcess
            if (-not $daemon) {
                if (-not (Test-Path -LiteralPath $daemonScript -PathType Leaf) -or
                    -not (Test-Path -LiteralPath $launcher -PathType Leaf)) {
                    throw '找不到后台脚本或启动器。'
                }

                Write-Host '正在启动后台保活进程…' -ForegroundColor Cyan
                $wscript = Join-Path $env:SystemRoot 'System32\wscript.exe'
                $launcherArgument = '"{0}"' -f $launcher
                Start-Process -FilePath $wscript -ArgumentList $launcherArgument -WindowStyle Hidden -ErrorAction Stop

                for ($attempt = 0; $attempt -lt 10 -and -not $daemon; $attempt++) {
                    Start-Sleep -Milliseconds 500
                    $daemon = Get-CMCCDaemonProcess
                }
            }

            if (-not $daemon) {
                throw '等待后台进程启动超时。'
            }
            Write-Host '自动保活已开启，后台进程正在运行。' -ForegroundColor Green
        } catch {
            Write-Host "开关已开启，暂时无法确认后台进程。$($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
} catch {
    Write-Host "无法切换自动保活。$($_.Exception.Message)" -ForegroundColor Red
}

if (-not [Console]::IsInputRedirected) {
    Write-Host ''
    Write-Host '窗口将在 3 秒后关闭，也可按任意键关闭。' -ForegroundColor DarkGray
    try {
        for ($tick = 0; $tick -lt 30; $tick++) {
            if ([Console]::KeyAvailable) {
                [void][Console]::ReadKey($true)
                break
            }
            Start-Sleep -Milliseconds 100
        }
    } catch [InvalidOperationException] {}
}
