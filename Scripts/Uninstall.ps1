param(
    [switch]$Preview,[switch]$Full,
    [string]$DataRoot=(Join-Path $env:LOCALAPPDATA 'CMCCConnect'),
    [switch]$Fixture
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Deployment.ps1')
$root=[IO.Path]::GetFullPath($DataRoot).TrimEnd('\')
$production=Join-Path $env:LOCALAPPDATA 'CMCCConnect'
if(($Fixture -and $root -eq $production) -or (-not $Fixture -and $root -ne $production)){throw 'Installation scope mismatch.'}
if($Fixture){$script:CmccTask='CMCCConnect QA '+[IO.Path]::GetFileName($root)}
$manifest=Join-Path $root 'active-package.json'
$active=Get-Content -LiteralPath $manifest -Raw -Encoding UTF8|ConvertFrom-Json
if($active.Package -notmatch '^\d+\.\d+\.\d+-[a-f0-9]{12}$'){throw 'Installed package pointer is invalid.'}
$package=[IO.Path]::GetFullPath((Join-Path $root ('Packages\'+$active.Package)))
$prefix=[IO.Path]::GetFullPath((Join-Path $root 'Packages')).TrimEnd('\')+'\'
if(-not $package.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)){throw 'Installed package scope mismatch.'}
$task=Get-CmccExistingTask $root
$exe=Join-Path $package 'App\CMCC Connect.exe'
if($Preview){[pscustomobject]@{Installer=$package;Task=$script:CmccTask;RemovesProgram=$true;PreservesLocalHistory=$true};return}
$runtime=Join-Path $root 'runtime'
$guard=Enter-CmccDeploymentLock (Join-Path $runtime 'desktop-deploy.lock')
try{
    if($task){Disable-ScheduledTask -TaskName $script:CmccTask|Out-Null}
    Stop-CmccWorker $root
    if($task){Unregister-ScheduledTask -TaskName $script:CmccTask -Confirm:$false}
    foreach($p in Get-Process -Name 'CMCC Connect' -ErrorAction SilentlyContinue | Where-Object Path -eq $exe){
        Stop-Process -InputObject $p
        if(-not $p.WaitForExit(3000)){throw 'Could not close CMCC Connect.'}
    }
    if(-not $Fixture){
        [IO.File]::Delete((Join-Path ([Environment]::GetFolderPath('Startup')) 'Start-CMCCDaemon.vbs'))
        $desktop=[Environment]::GetFolderPath('DesktopDirectory')
        $shell=New-Object -ComObject WScript.Shell
        foreach($name in 'CMCC Connect.lnk','CMCC Connect\CMCC Connect.lnk'){
            $link=Join-Path $desktop $name
            if([IO.File]::Exists($link) -and $shell.CreateShortcut($link).TargetPath -eq $exe){[IO.File]::Delete($link)}
        }
        Remove-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name CMCCConnectDesktop -ErrorAction SilentlyContinue
    }
    foreach($name in $script:CmccProjectFiles | Where-Object {$_ -ne 'network.local.json'}){[IO.File]::Delete((Join-Path $root $name))}
    if(Test-Path -LiteralPath $package){
        $info=Get-Item -LiteralPath $package -Force
        if($info.FullName -ne $package -or ($info.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Unexpected package path.'}
        # Delete the known package files and empty directories, preserving any unrelated files.
        foreach($name in 'CMCC-Daemon.ps1','CMCC-Watchdog.ps1','Cmcc-Network.ps1','Cmcc-DesktopBackend.ps1','Cmcc-Power.ps1','Connect-CMCC.ps1','Open-CmccPortal.ps1','Toggle-CMCCDaemon.ps1','settings.schema.json'){
            [IO.File]::Delete((Join-Path $package ('Backend\'+$name)))
        }
        [IO.File]::Delete($exe);[IO.File]::Delete("$exe.config")
        foreach($dir in @((Join-Path $package 'Backend'),(Join-Path $package 'App'),$package)){
            if([IO.Directory]::Exists($dir) -and -not @(Get-ChildItem -LiteralPath $dir -Force).Count){[IO.Directory]::Delete($dir)}
        }
    }
}finally{$guard.Dispose()}
'CMCC Connect program, Watchdog, and launch entries were removed. Local settings, historical evidence, and rollback were retained.'
