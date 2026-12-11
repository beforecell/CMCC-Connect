param([switch]$Preview)
$ErrorActionPreference='Stop'
$root=Join-Path $env:LOCALAPPDATA 'CMCCConnect'
$script=Join-Path $root 'Rollback\previous\Restore-Offline.ps1'
if(-not (Test-Path -LiteralPath $script -PathType Leaf)){throw 'No verified offline rollback is available.'}
& $script -Preview:$Preview
