param(
    [string]$ProjectPath=(Split-Path $PSScriptRoot -Parent),
    [string]$BuildPath,
    [string]$DataRoot=(Join-Path $env:LOCALAPPDATA 'CMCCConnect'),
    [switch]$Fixture,
    [switch]$ValidateOnly
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Deployment.ps1')
$root=[IO.Path]::GetFullPath($DataRoot).TrimEnd('\')
$installed=Join-Path $env:LOCALAPPDATA 'CMCCConnect'
if(($Fixture -and $root -eq $installed) -or (-not $Fixture -and $root -ne $installed)){throw 'Only an isolated directory may use fixture mode.'}
if($Fixture){$script:CmccTask='CMCCConnect QA '+[IO.Path]::GetFileName($root)}
$backend=Join-Path $ProjectPath 'Backend'
if(-not $BuildPath){
    $BuildPath=Join-Path $ProjectPath 'App'
    if(-not (Test-Path -LiteralPath (Join-Path $BuildPath 'CMCC Connect.exe'))){$BuildPath=Join-Path $ProjectPath 'build'}
}
$binary=Join-Path $BuildPath 'CMCC Connect.exe'
$version='1.0.2'
$backendVersion='1.0.1'
$launcher=Join-Path $BuildPath 'CMCC-Watchdog-Launcher.exe'
if(-not [IO.File]::Exists($launcher) -or -not [IO.File]::Exists("$binary.config")){throw 'The matching client configuration and silent Watchdog launcher are required.'}
if(-not (Test-Path -LiteralPath $binary -PathType Leaf) -or
    ([Diagnostics.FileVersionInfo]::GetVersionInfo($binary)).FileVersion -ne "$version.0"){throw 'The matching Windows x64 executable is required.'}
$files=@('CMCC-Daemon.ps1','CMCC-Watchdog.ps1','Cmcc-Network.ps1','Cmcc-DesktopBackend.ps1','Cmcc-Power.ps1','Connect-CMCC.ps1','Open-CmccPortal.ps1','Toggle-CMCCDaemon.ps1','settings.schema.json')
foreach($leaf in $files){
    $path=Join-Path $backend $leaf
    if(-not (Test-Path -LiteralPath $path -PathType Leaf)){throw "Backend file missing: $leaf"}
    if($leaf -like '*.ps1'){
        $tokens=$null;$issues=$null
        [void][Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$issues)
        if($issues.Count){throw "Backend parse failed: $leaf"}
    }
}
if($ValidateOnly){[pscustomobject]@{Version=$version;Files=$files.Count;Plan='Validated without changes'};return}

$runtime=Join-Path $root 'runtime'
$null=[IO.Directory]::CreateDirectory($runtime)
$gate=Enter-CmccDeploymentLock (Join-Path $runtime 'desktop-deploy.lock')
$startup=if($Fixture){Join-Path $root 'test-startup.vbs'}else{Join-Path ([Environment]::GetFolderPath('Startup')) 'Start-CMCCDaemon.vbs'}
$rollback=Join-Path $root 'Rollback'
$previous=Join-Path $rollback 'previous'
$candidate=Join-Path $rollback ('candidate-'+[guid]::NewGuid().ToString('N'))
$slot="$version-"+[guid]::NewGuid().ToString('N').Substring(0,12)
$package=Join-Path $root "Packages\$slot"
$changed=$false
$hadWorker=$false
$recoverLock=$null
$failure=$null
$installation=$null
$retired=$null
$promote=$false
try {
    $priorTask=Get-CmccExistingTask $root
    $prior=@(Get-CmccWorker $root)
    if($prior.Count -gt 1){throw 'More than one production worker was found.'}
    $hadWorker=$prior.Count -eq 1
    if(-not $hadWorker -and -not $Fixture){
        $profile=& (Join-Path $env:SystemRoot 'System32\netsh.exe') wlan show profile 'name=CMCC-EDU'
        if(-not ($profile -match 'SSID.{0,25}:\s*"?CMCC-EDU"?(?:\s|$)')){throw 'Save or import your authorized CMCC-EDU WLAN profile in Windows first.'}
    }
    Save-CmccDeployment $root $candidate $startup
    foreach($name in 'Deployment.ps1','Restore-Offline.ps1'){
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $candidate
    }
    # Helpers are covered by the same offline integrity manifest.
    $more=@(foreach($name in 'Deployment.ps1','Restore-Offline.ps1'){
        [pscustomobject]@{ File=$name; SHA256=(Get-FileHash -LiteralPath (Join-Path $candidate $name)).Hash }
    })
    $more | Export-Csv -LiteralPath (Join-Path $candidate 'SHA256.csv') -NoTypeInformation -Append -Encoding UTF8
    $program=Join-Path $package 'Backend'
    $app=Join-Path $package 'App'
    $null=[IO.Directory]::CreateDirectory($program);$null=[IO.Directory]::CreateDirectory($app)
    foreach($leaf in $files){Copy-Item -LiteralPath (Join-Path $backend $leaf) -Destination $program}
    Copy-Item -LiteralPath $binary,"$binary.config" -Destination $app
    . (Join-Path $program 'Cmcc-Network.ps1')
    . (Join-Path $program 'Cmcc-DesktopBackend.ps1')
    $oldSnapshot=Read-CmccRuntime (Join-Path $runtime 'current.json')
    $requireOnline=$hadWorker -and $oldSnapshot.Sample.State -eq 'Online' -and -not $Fixture
    $recoverLock=Enter-CmccDeploymentLock (Join-Path $runtime 'recovery.lock')
    $changed=$true
    if($priorTask){Disable-ScheduledTask -TaskName $script:CmccTask | Out-Null}
    if($hadWorker){
        Write-CmccRuntime (Join-Path $runtime 'maintenance-stop.json') @{ Pid=$prior[0].ProcessId;AtUtc=[datetime]::UtcNow.ToString('o');Kind='Upgrade' }
        Stop-CmccWorker $root
    }
    $localInterface=Join-Path $root 'network.local.json'
    if(-not [IO.File]::Exists($localInterface)){
        $legacy=Read-CmccRuntime (Join-Path $root 'settings.schema.json')
        $guid=$legacy.CampusInterface -as [guid]
        if($guid -and $guid -ne [guid]::Empty){Write-CmccRuntime $localInterface @{AdapterGuid=$guid.ToString('D')}}
    }
    foreach($entry in 'CMCC-Watchdog.ps1','CMCC-Daemon.ps1','Connect-CMCC.ps1','Toggle-CMCCDaemon.ps1','Open-CmccPortal.ps1'){
        Set-CmccFile (Join-Path $PSScriptRoot 'Dispatch.ps1') (Join-Path $root $entry)
    }
    Set-CmccFile $launcher (Join-Path $root 'CMCC-Watchdog-Launcher.exe')
    if(-not $Fixture){
        Set-CmccFile (Join-Path $backend 'Start-CMCCDaemon.vbs') (Join-Path $root 'Start-CMCCDaemon.vbs')
        Set-CmccFile (Join-Path $backend 'Start-CMCCDaemon.vbs') $startup
    }
    Write-CmccRuntime (Join-Path $root 'active-package.json') @{Package=$slot;Version=$version}
    $configuration=(Read-CmccConfig $root -Repair).Value
    if($Fixture){
        $configuration.AutoRecover=$false;$configuration.RayRecover=$false;$configuration.Unattended=$false;$configuration.MaintainBypass=$false
        $configuration.Revision=[guid]::NewGuid().ToString('N')
        Write-CmccRuntime (Join-Path $root 'config.json') $configuration
        Write-CmccRuntime (Join-Path $root 'config.good.json') $configuration
    }
    Register-CmccWatcher $root $configuration.BackgroundAtLogon $configuration.WatchdogSec
    $daemon=Join-Path $program 'CMCC-Daemon.ps1'
    $arguments='-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File "{0}" -DataRoot "{1}"' -f $daemon,$root
    if($Fixture){$arguments+=' -Fixture'}
    $worker=Start-Process -FilePath $script:CmccLegacy -ArgumentList $arguments -WindowStyle Hidden -PassThru
    $deadline=[datetime]::UtcNow.AddSeconds(42)
    $proved=$false
    do{
        if($worker.HasExited){throw 'New worker exited before verification.'}
        $heartbeat=Read-CmccRuntime (Join-Path $runtime 'heartbeat.json')
        $newSnapshot=Read-CmccRuntime (Join-Path $runtime 'current.json')
        $proved=$heartbeat.Pid -eq $worker.Id -and $heartbeat.Version -eq $backendVersion -and $heartbeat.ConfigRevision -eq $configuration.Revision -and
            (-not $configuration.Monitoring -or ($newSnapshot.Sample.Pid -eq $worker.Id -and
                (-not $requireOnline -or $newSnapshot.Sample.State -eq 'Online')))
        if(-not $proved){Start-Sleep -Milliseconds 450}
    }until($proved -or [datetime]::UtcNow -ge $deadline)
    if(-not $proved){throw 'New worker did not meet the verification gate.'}

    $exe=Join-Path $app 'CMCC Connect.exe'
    if(-not $Fixture){
        $desktop=[Environment]::GetFolderPath('DesktopDirectory')
        $shell=New-Object -ComObject WScript.Shell
        $shortcut=$shell.CreateShortcut((Join-Path $desktop 'CMCC Connect.lnk'))
        $shortcut.TargetPath=$exe;$shortcut.WorkingDirectory=$app;$shortcut.IconLocation=$exe+',0';$shortcut.Save()
        $legacyLink=Join-Path $desktop 'CMCC Connect\CMCC Connect.lnk'
        if([IO.File]::Exists($legacyLink)){
            $legacy=$shell.CreateShortcut($legacyLink)
            if($legacy.TargetPath -like "$root\*\CMCC Connect.exe"){[IO.File]::Delete($legacyLink)}
        }
        if($configuration.GuiAtLogon){Set-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name CMCCConnectDesktop -Value ('"{0}" --tray' -f $exe)}
    }
    # A repair of this release cannot replace the already-proven previous-version rollback.
    $lastInstall=Read-CmccRuntime (Join-Path $root 'desktop-install.json')
    $promote=($hadWorker -or $priorTask) -and (-not (Test-Path -LiteralPath $previous) -or
        ($lastInstall.Version -and $lastInstall.Version -ne $version))
    $offline=if($promote -or (Test-Path -LiteralPath $previous)){$previous}else{''}
    $installedAt=if($lastInstall.Version -eq $version -and $lastInstall.InstalledAt){$lastInstall.InstalledAt}else{[datetime]::UtcNow.ToString('o')}
    $installation=[ordered]@{Version=$version;Package=$slot;Executable=$exe;Pid=$worker.Id;Internet=$newSnapshot.Sample.State;Rollback=$offline;InstalledAt=$installedAt}
    Write-CmccRuntime (Join-Path $root 'desktop-install.json') $installation
    if($promote){
        $prefix=[IO.Path]::GetFullPath($rollback).TrimEnd('\')+'\'
        if(-not ([IO.Path]::GetFullPath($candidate)).StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or
           -not ([IO.Path]::GetFullPath($previous)).StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)){throw 'Rollback target path mismatch.'}
        if(Test-Path -LiteralPath $previous){
            $retired=Join-Path $rollback ('retired-'+[guid]::NewGuid().ToString('N'))
            if(-not ([IO.Path]::GetFullPath($retired)).StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)){throw 'Retired backup path mismatch.'}
            Move-Item -LiteralPath $previous -Destination $retired
        }
        try{Move-Item -LiteralPath $candidate -Destination $previous}
        catch{
            if($retired -and -not (Test-Path -LiteralPath $previous)){Move-Item -LiteralPath $retired -Destination $previous;$retired=$null}
            throw
        }
    }
} catch {
    $failure=$_
    if($changed){
        if($worker -and -not $worker.HasExited){Stop-Process -InputObject $worker -ErrorAction SilentlyContinue}
        $usable=if(Test-Path -LiteralPath $candidate){$candidate}else{$previous}
        Restore-CmccDeployment $root $usable $startup -NoStart
    }
} finally {
    if($recoverLock){$recoverLock.Dispose()}
    $gate.Dispose()
}
if($failure){
    if($changed -and $hadWorker){Start-CmccWorkerTask $root}
    throw $failure
}
foreach($temporary in @($retired,$candidate)){
    if(-not $temporary -or -not (Test-Path -LiteralPath $temporary)){continue}
    try{
        $resolved=[IO.Path]::GetFullPath($temporary)
        $base=[IO.Path]::GetFullPath($rollback).TrimEnd('\')+'\'
        if(-not $resolved.StartsWith($base,[StringComparison]::OrdinalIgnoreCase) -or
           [IO.Path]::GetFileName($resolved) -notmatch '^(candidate|retired)-[a-f0-9]{32}$'){continue}
        $nodes=@(Get-Item -LiteralPath $resolved -Force)+@(Get-ChildItem -LiteralPath $resolved -Force -Recurse)
        if($nodes | Where-Object {$_.Attributes -band [IO.FileAttributes]::ReparsePoint}){continue}
        [IO.Directory]::Delete($resolved,$true)
    }catch{Write-Warning 'An obsolete rollback staging directory was retained.'}
}
if($configuration.BackgroundAtLogon){Start-ScheduledTask -TaskName $script:CmccTask}
$installation | ConvertTo-Json
