param([string]$DataRoot = $PSScriptRoot)
$ErrorActionPreference = 'Stop'
try {
    . (Join-Path $PSScriptRoot 'Cmcc-Network.ps1')
    . (Join-Path $PSScriptRoot 'Cmcc-DesktopBackend.ps1')
    Initialize-CmccInterface $DataRoot
    $link = Get-CmccLink
    if ($link.State -ne 'Associated' -and -not ($script:cmccPortable -and $link.Source)) { exit 2 }
    $config = (Read-CmccConfig $DataRoot).Value
    $probe = Get-CmccInternet $link.Source $config.TimeoutSec
    if ($script:cmccPortable -and ($probe.State -eq 'UnsupportedPortal' -or ($probe.Portal -and $link.State -ne 'Associated'))) {
        Start-Process -FilePath $script:cmccMicrosoftProbe
        exit 4
    }
    if (-not $probe.Portal) { exit 3 }
    Start-Process -FilePath $probe.Portal.AbsoluteUri
} catch { exit 1 }
