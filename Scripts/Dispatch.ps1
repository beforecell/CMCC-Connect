param([switch]$OnEnable,[switch]$AtLogon,[switch]$InspectOnly,[switch]$NoWait,[switch]$ObserveOnly)
$ErrorActionPreference='Stop'
try {
    $gate=Join-Path $PSScriptRoot 'runtime\desktop-deploy.lock'
    try {$lease=[IO.File]::Open($gate,'OpenOrCreate','ReadWrite',([IO.FileShare]::ReadWrite))}
    catch [IO.IOException] { if($OnEnable -or $InspectOnly){exit 4}; return }
    try {
        $name=$MyInvocation.MyCommand.Name
        $slot=(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'active-package.json') -Raw -Encoding UTF8 | ConvertFrom-Json).Package
        if($slot -notmatch '^\d+\.\d+\.\d+-[a-f0-9]{12}$' -or $name -notin @('CMCC-Daemon.ps1','CMCC-Watchdog.ps1','Connect-CMCC.ps1','Toggle-CMCCDaemon.ps1','Open-CmccPortal.ps1')){exit 2}
        $options=@{DataRoot=$PSScriptRoot}
        foreach($flag in $PSBoundParameters.Keys){if($PSBoundParameters[$flag]){$options[$flag]=$true}}
        if($name -eq 'CMCC-Daemon.ps1' -and -not $ObserveOnly){$name='CMCC-Watchdog.ps1';$options.OnEnable=$true}
        $entry=Join-Path $PSScriptRoot "Packages\$slot\Backend\$name"
        if(-not [IO.File]::Exists($entry)){exit 3}
        if($ObserveOnly){$lease.Dispose()}
        & $entry @options
    } finally {$lease.Dispose()}
} catch { exit 1 }
