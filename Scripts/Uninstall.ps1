param([switch]$Full, [switch]$Preview)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Deployment.ps1')
$root = Join-Path $env:LOCALAPPDATA 'CMCCConnect'
$installFile = Join-Path $root 'desktop-install.json'
$install = Get-Content -LiteralPath $installFile -Raw -Encoding UTF8 | ConvertFrom-Json
$startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'Start-CMCCDaemon.vbs'
$entry = Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'CMCC Connect\CMCC Connect.lnk'
$exe = Join-Path $root 'App\1.0.0\CMCC Connect.exe'
if ([IO.Path]::GetFullPath([string]$install.Executable) -ne $exe) { throw 'Installed executable path does not match the manifest.' }
if ($Preview) {
    [pscustomobject]@{ Executable=$exe; Shortcut=$entry; Full=$Full.IsPresent; Records=(Join-Path $root 'Archive') }
    return
}
$gui = @(Get-Process -Name 'CMCC Connect' -ErrorAction SilentlyContinue | Where-Object Path -eq $exe)
foreach ($process in $gui) {
    # The tray may intercept CloseMainWindow. The worker is independent of this process.
    $process.Kill()
    [void]$process.WaitForExit(3000)
}
if ($Full) {
    $task = Get-CmccExistingTask $root
    if ($task) {
        Disable-ScheduledTask -TaskName $script:CmccTask | Out-Null
        if ($task.State -eq 'Running') { Stop-ScheduledTask -TaskName $script:CmccTask }
        Unregister-ScheduledTask -TaskName $script:CmccTask -Confirm:$false
    }
    Stop-CmccWorker $root
    [IO.File]::Delete($startup)
    $registry = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    Remove-ItemProperty -LiteralPath $registry -Name CMCCConnectDesktop -ErrorAction SilentlyContinue
    foreach ($name in $script:CmccProjectFiles + $script:CmccConfigFiles + @('service.enabled')) { [IO.File]::Delete((Join-Path $root $name)) }
} else { & (Join-Path $PSScriptRoot 'Rollback.ps1') }
foreach ($path in @($exe,"$exe.config",$entry,$installFile)) { [IO.File]::Delete($path) }
'CMCC Connect was removed. Local historical evidence, backups and the desktop source folder were retained.'
