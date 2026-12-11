param([string]$Backup, [switch]$Preview)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Deployment.ps1')
$root = Join-Path $env:LOCALAPPDATA 'CMCCConnect'
$startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'Start-CMCCDaemon.vbs'
$install = Get-Content -LiteralPath (Join-Path $root 'desktop-install.json') -Raw -Encoding UTF8 | ConvertFrom-Json
if (-not $Backup) { $Backup=$install.Backup }
$resolved = [IO.Path]::GetFullPath($Backup)
$prefix = (Join-Path $root 'Archive').TrimEnd('\')+'\'
if (-not $resolved.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or
    -not (Test-Path -LiteralPath (Join-Path $resolved 'desktop-backup.json') -PathType Leaf)) { throw 'CMCC desktop rollback backup not found.' }
if ($Preview) {
    [pscustomobject]@{ Project=$root; Backup=$resolved; Task=$script:CmccTask; Action='Restore prior backend, startup and settings' }
    return
}
Restore-CmccDeployment $root $resolved $startup
'Previous CMCC backend was restored.'
