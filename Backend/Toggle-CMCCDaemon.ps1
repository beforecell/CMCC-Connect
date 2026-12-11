param([string]$DataRoot = $PSScriptRoot, [switch]$NoWait)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Cmcc-Network.ps1')
. (Join-Path $PSScriptRoot 'Cmcc-DesktopBackend.ps1')
$runtime = Join-Path $DataRoot 'runtime'
$null = [IO.Directory]::CreateDirectory($runtime)
try {
    $change = Set-CmccRecoveryEnabled $DataRoot
    Write-CmccLog $runtime 'switch' 'RecoveryConfigured' @{ Enabled=$change.AutoRecover }
    if ($change.AutoRecover -and $change.Monitoring) {
        $launcher = Join-Path $DataRoot 'CMCC-Watchdog.ps1'
        $hostPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        Start-Process -FilePath $hostPath -ArgumentList ('-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "{0}" -OnEnable' -f $launcher) -WindowStyle Hidden
    }
    $deadline = [datetime]::UtcNow.AddSeconds(8)
    do {
        $heartbeat = Read-CmccRuntime (Join-Path $runtime 'heartbeat.json')
        if ($heartbeat.ConfigRevision -eq $change.Revision -or $NoWait) { break }
        Start-Sleep -Milliseconds 250
    } while ([datetime]::UtcNow -lt $deadline)
    $confirmed = $heartbeat.ConfigRevision -eq $change.Revision
    $message = switch (Get-CmccOperatingMode $change) {
        'Automatic' {'自动恢复开启'}
        'MonitorOnly' {'仅监测，自动恢复关闭'}
        'Paused' {'自动恢复暂时暂停'}
        'Stopped' {'网络监测已停止'}
    }
    Write-Host ($message + $(if ($confirmed) {'，后台已应用。'} else {'，已保存，等待后台确认。'}))
} catch [IO.IOException] {
    Write-Host '配置正在更新，稍后再试。'
    exit 2
} catch {
    Write-Host ('无法更新自动恢复设置（{0}）。' -f $_.Exception.GetType().Name)
    exit 1
} finally { if (-not $NoWait) { Start-Sleep -Seconds 2 } }
