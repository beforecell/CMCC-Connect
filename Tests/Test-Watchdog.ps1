param([Parameter(Mandatory)][string]$ResultPath)
$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot 'Test-WatchdogMatrix.ps1') -ResultPath $ResultPath
exit $LASTEXITCODE
