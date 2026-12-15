param([Parameter(Mandatory)][string]$WorkDirectory)

$ErrorActionPreference = 'Stop'
$source = Join-Path (Split-Path $PSScriptRoot -Parent) 'Backend'
$fixtureRoot = Join-Path $WorkDirectory ('daemon-integration-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($fixtureRoot)
$legacy = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$shim = @'

# Simulation adapter. This version is never copied into the installed project.
$script:testMode = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'scenario.txt')).Trim()
$script:recoveredFlag = Join-Path $PSScriptRoot 'recovered.test'
function Get-CmccLink {
    $recovered = Test-Path -LiteralPath $script:recoveredFlag
    $linkState = if (-not $recovered -and $script:testMode -eq 'Wifi') { 'WifiDisconnected' }
        elseif (-not $recovered -and $script:testMode -eq 'Dhcp') { 'NoIPv4' }
        else { 'Associated' }
    [pscustomobject]@{ State = $linkState; Detail = ''; Name = 'Simulated WLAN'; Source = [ipaddress]'192.0.2.11'; Dhcp = $true; Alternate = $false; Wlan=$null }
}
function Invoke-CmccNative {
    param([string]$Name, [string]$Arguments, [int]$TimeoutSec)
    if ($Name -ne 'ipconfig.exe' -or $script:testMode -ne 'Dhcp' -or $Arguments -ne '/renew "Simulated WLAN"') { throw 'Unexpected fixture native process' }
    [IO.File]::WriteAllText($script:recoveredFlag, 'simulated')
    [pscustomobject]@{ ExitCode = 0; Ms = 1 }
}
function Invoke-CmccWifiConnect {
    param([string]$InterfaceName)
    if ($script:testMode -ne 'Wifi' -or $InterfaceName -ne 'Simulated WLAN') { throw 'Unexpected fixture association' }
    [IO.File]::WriteAllText($script:recoveredFlag, 'simulated')
    [pscustomobject]@{ ExitCode = 0; Ms = 1 }
}
function Invoke-CmccHttp {
    param([uri]$Uri, [ipaddress]$Source, [int]$TimeoutSec)
    if (-not $Source.Equals([ipaddress]'192.0.2.11')) { throw 'Unexpected fixture source' }
    $portalPending = $script:testMode -in @('Portal','Browser','BrowserFirst') -and -not (Test-Path -LiteralPath $script:recoveredFlag)
    $reply = @{ ExitCode = 0; Status = 204; Location = ''; Body = ''; Ms = 1 }
    switch ($Uri.Host) {
        'www.msftconnecttest.com' {
            if ($portalPending -and $script:testMode -eq 'BrowserFirst') {
                $reply.Status = 302
                $reply.Location = 'http://36.212.17.85:10551/?userip=192.0.2.11&wlanacname=fixture&ssid=CMCC-EDU'
            }
            elseif ($portalPending) { $reply.Status = 302; $reply.Location = 'http://wlan.jsyd139.com/?wlanuserip=192.0.2.11&fixture=synthetic' }
            else { $reply.Status = 200; $reply.Body = 'Microsoft Connect Test' }
        }
        'wlan.jsyd139.com' {
            if (-not $portalPending) { throw 'Unexpected fixture authentication' }
            if ($script:testMode -eq 'Portal') { [IO.File]::WriteAllText($script:recoveredFlag, 'simulated') }
            $reply.Status = 200
            $reply.Body = 'simulated portal return'
        }
    }
    [pscustomobject]$reply
}
'@
$telemetry = @'

function Get-CmccWindowsInterface {}
function Open-CmccBrowser {
    param([switch]$Simulation)
    if (-not $Simulation -or $script:testMode -notin @('Browser','BrowserFirst')) { throw 'Unexpected browser handoff' }
    # The browser can open while the network is still captive.
    if ($script:testMode -eq 'Browser') { [IO.File]::WriteAllText($script:recoveredFlag, 'simulated browser completed') }
}
function Read-CmccProxyState { 'Unknown' }
function Get-CmccRayState { [pscustomobject]@{ State='Unknown'; StartMode='Unknown'; ServicePid=$null; Watch=$null; Client=$null } }
'@
$processes = @()
try {
    foreach ($mode in @('Wifi','Dhcp','Portal','Browser','BrowserFirst')) {
        $dir = Join-Path $fixtureRoot $mode
        if (Test-Path -LiteralPath $dir) { throw 'Use a fresh fixture directory' }
        $null = [IO.Directory]::CreateDirectory($dir)
        $daemon = Join-Path $dir 'CMCC-Daemon.ps1'
        Copy-Item -LiteralPath (Join-Path $source 'CMCC-Daemon.ps1') -Destination $daemon
        Copy-Item -LiteralPath (Join-Path $source 'settings.schema.json') -Destination $dir
        Copy-Item -LiteralPath (Join-Path $source 'Cmcc-Power.ps1') -Destination $dir
        $base = [IO.File]::ReadAllText((Join-Path $source 'Cmcc-Network.ps1'))
        [IO.File]::WriteAllText((Join-Path $dir 'Cmcc-Network.ps1'), ($base + $shim), [Text.UTF8Encoding]::new($true))
        $metrics = [IO.File]::ReadAllText((Join-Path $source 'Cmcc-DesktopBackend.ps1'))
        [IO.File]::WriteAllText((Join-Path $dir 'Cmcc-DesktopBackend.ps1'),($metrics+$telemetry),[Text.UTF8Encoding]::new($true))
        Set-Content -LiteralPath (Join-Path $dir 'scenario.txt') -Value $mode -Encoding ascii
        Set-Content -LiteralPath (Join-Path $dir 'service.enabled') -Value Enabled -Encoding ascii
        $argsLine = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File "{0}" -Fixture' -f $daemon
        $processes += [pscustomobject]@{ Scenario = $mode; Dir = $dir; Process = (Start-Process -FilePath $legacy -ArgumentList $argsLine -WindowStyle Hidden -PassThru) }
    }

    $deadline = [datetime]::UtcNow.AddSeconds(55)
    do {
        $results = foreach ($run in $processes) {
            $log = Join-Path $run.Dir ('runtime\monitor-{0:yyyyMMdd}.jsonl' -f (Get-Date))
            $records = if (Test-Path -LiteralPath $log) {
                @(Get-Content -LiteralPath $log | ForEach-Object { try { $_ | ConvertFrom-Json } catch [ArgumentException] {} })
            }
            $first = $records | Where-Object Event -eq 'Probe' | Select-Object -First 1
            $attempt = $records | Where-Object Event -eq 'ReconnectAttempt' | Select-Object -First 1
            $verified = $records | Where-Object Event -eq 'InternetRecovered' | Select-Object -First 1
            $expected = if ($run.Scenario -eq 'Browser') { 'Portal' } else { $run.Scenario }
            $handoffs = @($records | Where-Object { $_.Event -eq 'ReconnectResult' -and $_.Data.Action -eq 'PortalBrowser' })
            if ($run.Scenario -eq 'BrowserFirst' -and -not $attempt) {
                $attempt = $handoffs | Select-Object -First 1
                $expected = 'PortalBrowser'
                $flag = Join-Path $run.Dir 'recovered.test'
                if ($attempt -and -not (Test-Path -LiteralPath $flag)) {
                    $pending = $records | Where-Object {
                        $_.Event -eq 'Probe' -and $_.Data.Internet -eq 'Portal' -and
                        [datetimeoffset]$_.Time -gt [datetimeoffset]$attempt.Time
                    } | Select-Object -First 1
                    if ($verified -or $handoffs.Count -gt 1) { throw 'Premature recovery or duplicate browser request' }
                    if ($pending) {
                        $snapshot = Get-Content -LiteralPath (Join-Path $run.Dir 'runtime\current.json') -Raw | ConvertFrom-Json
                        if ($snapshot.Sample.State -ne 'Portal') { throw 'Captive state missing from snapshot' }
                        [IO.File]::WriteAllText($flag, 'simulated provider completed')
                        $request = @{Id=[guid]::NewGuid().ToString('N');AtUtc=[datetime]::UtcNow.ToString('o')}
                        [IO.File]::WriteAllText((Join-Path $run.Dir 'runtime\check-request.json'), ($request | ConvertTo-Json))
                    }
                }
            }
            $properHandoff = if ($run.Scenario -in @('Browser','BrowserFirst')) {
                $handoffs.Count -eq 1 -and $handoffs[0].Data.Result -eq 'BrowserDispatched' -and
                    $verified -and ([datetimeoffset]$verified.Time -gt [datetimeoffset]$handoffs[0].Time) -and
                    -not (Test-Path -LiteralPath (Join-Path $run.Dir 'runtime\portal-state.json'))
            } else { $handoffs.Count -eq 0 }
            $errors = $records | Where-Object Event -in @('ProbeError','SampleWriteFailed')
            if ($first -and $attempt -and $verified -and $attempt.Data.Action -eq $expected -and $properHandoff -and -not $errors) {
                [pscustomobject]@{
                    Scenario = $run.Scenario; Passed = $true; Initial = $first.Data.Internet
                    BrowserRequests = $handoffs.Count
                    AttemptSeconds = [Math]::Round((([datetimeoffset]$attempt.Time) - ([datetimeoffset]$first.Time)).TotalSeconds, 2)
                    VerifiedSeconds = [Math]::Round((([datetimeoffset]$verified.Time) - ([datetimeoffset]$first.Time)).TotalSeconds, 2)
                    Mode = 'Simulated interfaces, real daemon process'
                }
            } else { [pscustomobject]@{ Scenario = $run.Scenario; Passed = $false; Initial = $first.Data.Internet } }
        }
        if ($results.Passed -notcontains $false -or $processes.Process.HasExited -contains $true) { break }
        Start-Sleep -Milliseconds 500
    } while ([datetime]::UtcNow -lt $deadline)

    $results | ConvertTo-Json -Depth 4
    if ($results.Passed -contains $false) { exit 1 }
} finally {
    foreach ($run in $processes) {
        if (-not $run.Process.HasExited) {
            $run.Process.Kill()
            [void]$run.Process.WaitForExit(3000)
        }
        $run.Process.Dispose()
    }
}
