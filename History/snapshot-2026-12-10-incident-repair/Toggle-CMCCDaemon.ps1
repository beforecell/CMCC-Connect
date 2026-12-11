$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Cmcc-Network.ps1')
$switchFile = Join-Path $PSScriptRoot 'service.enabled'
$runtime = Join-Path $PSScriptRoot 'runtime'
$null = [IO.Directory]::CreateDirectory($runtime)
$guard = $null
try {
    try { $guard = [IO.File]::Open((Join-Path $runtime 'switch.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
    catch [IO.IOException] {
        Write-Host '保活开关正在切换。' -ForegroundColor Yellow
        return
    }
    if (Test-Path -LiteralPath $switchFile) {
        [IO.File]::Delete($switchFile)
        Write-CmccLog $runtime 'switch' 'Disabled' @{}
        Write-Host '自动保活已关闭。再次双击可开启。' -ForegroundColor Yellow
        return
    }

    $watchdog = Join-Path $PSScriptRoot 'CMCC-Watchdog.ps1'
    if (-not (Test-Path -LiteralPath $watchdog -PathType Leaf)) { throw [IO.FileNotFoundException]::new() }
    [IO.File]::WriteAllText($switchFile, "Enabled`r`n", [Text.Encoding]::ASCII)
    Write-CmccLog $runtime 'switch' 'Enabled' @{}
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File "{0}" -OnEnable' -f $watchdog
    Start-Process -FilePath $psExe -ArgumentList $arguments -WindowStyle Hidden
    Write-Host '自动保活已开启，后台将检查连接。' -ForegroundColor Green
} catch {
    Write-CmccLog $runtime 'switch' 'ToggleFailed' @{ ErrorType = $_.Exception.GetType().Name }
    Write-Host ('切换时发生错误（{0}）。' -f $_.Exception.GetType().Name) -ForegroundColor Yellow
    exit 1
} finally {
    if ($guard) { $guard.Dispose() }
    Start-Sleep -Seconds 3
}
