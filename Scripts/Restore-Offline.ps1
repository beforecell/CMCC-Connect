param([switch]$Preview)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Deployment.ps1')
$manifest=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'desktop-backup.json') -Raw -Encoding UTF8|ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'CMCCConnect'
$expected=Join-Path $root 'Rollback\previous'
if($manifest.Root -ne $root -or $PSScriptRoot -ne $expected){throw 'Offline backup does not match this installation.'}
$startup=Join-Path ([Environment]::GetFolderPath('Startup')) 'Start-CMCCDaemon.vbs'
if($Preview){[pscustomobject]@{Root=$root;Backup=$expected;RestoreFiles=$manifest.Had;Task=$manifest.HadTask};return}
$runtime=Join-Path $root 'runtime'
$lock=[IO.File]::Open((Join-Path $runtime 'desktop-deploy.lock'),'OpenOrCreate','ReadWrite','None')
try{
    $recovery=[IO.File]::Open((Join-Path $runtime 'recovery.lock'),'OpenOrCreate','ReadWrite','None')
    try{Restore-CmccDeployment $root $PSScriptRoot $startup -NoStart}finally{$recovery.Dispose()}
}finally{$lock.Dispose()}
if($manifest.WasRunning){Start-CmccWorkerTask $root}
$exe=if($manifest.Package -match '^\d+\.\d+\.\d+-[a-f0-9]{12}$'){Join-Path $root ('Packages\'+$manifest.Package+'\App\CMCC Connect.exe')}
    else{Join-Path $root 'App\1.0.0\CMCC Connect.exe'}
if(Test-Path -LiteralPath $exe){
    $folder=Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'CMCC Connect'
    $null=[IO.Directory]::CreateDirectory($folder)
    $shell=New-Object -ComObject WScript.Shell
    $link=$shell.CreateShortcut((Join-Path $folder 'CMCC Connect.lnk'))
    $link.TargetPath=$exe;$link.WorkingDirectory=Split-Path $exe -Parent;$link.IconLocation=$exe+',0';$link.Save()
}
'Previous CMCC Connect restored from the verified offline backup.'
