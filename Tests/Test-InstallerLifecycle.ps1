param([Parameter(Mandatory)][string]$ResultPath)
$ErrorActionPreference='Stop'
$source=Split-Path $PSScriptRoot -Parent
$root=Join-Path (Split-Path $ResultPath -Parent) ('lifecycle-'+[guid]::NewGuid().ToString('N').Substring(0,10))
$taskName='CMCCConnect QA '+(Split-Path $root -Leaf)
. (Join-Path $source 'Backend\Cmcc-Network.ps1')
. (Join-Path $source 'Scripts\Deployment.ps1')
$script:CmccTask=$taskName
$installer=Join-Path $source 'Scripts\Install.ps1'
$uninstaller=Join-Path $source 'Scripts\Uninstall.ps1'
try{
    $fresh=& $installer -DataRoot $root -Fixture | ConvertFrom-Json
    $cfg=Join-Path $root 'config.json'
    $good=Join-Path $root 'config.good.json'
    $lock=[IO.File]::Open((Join-Path $root 'config.lock'),'OpenOrCreate','ReadWrite','None')
    try{
        $wanted=Read-CmccRuntime $good
        $wanted.NormalSec=45
        $wanted.Revision=[guid]::NewGuid().ToString('N')
        Write-CmccRuntime $good $wanted
        [IO.File]::WriteAllText($cfg,'{broken')
    }finally{$lock.Dispose()}
    [IO.File]::Delete((Join-Path $root 'Open-CmccPortal.ps1'))
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    $repaired=& $installer -DataRoot $root -Fixture | ConvertFrom-Json
    $current=Read-CmccRuntime $cfg
    $previous=Join-Path $root 'Rollback\previous'
    $checks=[ordered]@{
        FreshInstall=($fresh.Version -eq '1.0.1' -and $fresh.Pid -gt 0)
        FreshReadOnlyOnline=($fresh.Internet -eq 'Online')
        RepairReplacedWorker=($repaired.Pid -ne $fresh.Pid)
        RepairRecreatedTask=[bool](Get-ScheduledTask -TaskName $taskName)
        RepairPreservedSettings=($current.NormalSec -eq 45 -and -not $current.AutoRecover)
        RepairRecreatedEntry=(Test-Path -LiteralPath (Join-Path $root 'Open-CmccPortal.ps1'))
        OfflineFilesPresent=(Test-Path -LiteralPath (Join-Path $previous 'Restore-Offline.ps1'))
    }
    Restore-CmccDeployment $root $previous (Join-Path $root 'test-startup.vbs') -NoStart
    $checks.IsolatedOfflineRestoredPriorSlot=(Read-CmccRuntime (Join-Path $root 'active-package.json')).Package -eq $fresh.Package
    & $uninstaller -DataRoot $root -Fixture | Out-Null
    $checks.UninstallRemovedTask=-not (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue)
    $checks.UninstallRemovedPointer=-not [IO.File]::Exists((Join-Path $root 'active-package.json'))
    $checks.UninstallKeptConfig=[IO.File]::Exists($good)
    Write-CmccRuntime $ResultPath $checks
    $checks|ConvertTo-Json
    if($checks.Values -contains $false){exit 1}
} finally {
    $task=Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if($task){Disable-ScheduledTask -TaskName $taskName|Out-Null}
    Stop-CmccWorker $root
    if($task){Unregister-ScheduledTask -TaskName $taskName -Confirm:$false}
}
