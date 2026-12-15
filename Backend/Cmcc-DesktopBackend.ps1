# Local configuration, status and bounded telemetry for the independent daemon.
$script:cmccSchema = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'settings.schema.json') -Raw -Encoding UTF8 | ConvertFrom-Json

function New-CmccConfig {
    $values = @{ Version = [int]$script:cmccSchema.Version }
    foreach ($field in $script:cmccSchema.Fields) { $values[$field.Key] = $field.Default }
    $values.Revision = [guid]::NewGuid().ToString('N')
    $values
}

function Test-CmccConfig {
    param($Value)
    if (-not $Value -or ($Value.Version -isnot [int] -and $Value.Version -isnot [long]) -or $Value.Version -ne $script:cmccSchema.Version) { return $false }
    foreach ($field in $script:cmccSchema.Fields) {
        $entry = $Value.($field.Key)
        if ($field.Default -is [bool]) {
            if ($entry -isnot [bool]) { return $false }
        } elseif ($field.Default -is [int] -or $field.Default -is [long]) {
            if (($entry -isnot [int] -and $entry -isnot [long]) -or $entry -lt $field.Min -or $entry -gt $field.Max -or ($entry - $field.Min) % $field.Step) { return $false }
        } elseif ($field.Key -eq 'Revision') {
            if ($entry -isnot [string] -or $entry -notmatch '^[a-f0-9]{32}$') { return $false }
        } elseif ($entry -isnot [string] -or ($entry -and ($entry -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,7})?Z$' -or -not ($entry -as [datetime])))) {
            return $false
        }
    }
    $true
}

function Read-CmccConfigFile {
    param([string]$Path)
    if ([IO.File]::Exists($Path) -and ([IO.FileInfo]::new($Path)).Length -le 16384) { Read-CmccRuntime $Path }
}

function Convert-CmccConfigV1 {
    param($Value, [string]$Directory)
    if ($Value.Version -ne 1) { return }
    $updated = New-CmccConfig
    foreach ($field in $script:cmccSchema.Fields) {
        if ($field.Key -in @('Revision','Monitoring','Unattended')) { continue }
        if (-not $Value.PSObject.Properties[$field.Key]) { return }
        $updated[$field.Key] = $Value.($field.Key)
    }
    # The old marker participated in the effective setting. Preserve either kind of explicit disable.
    if (-not [IO.File]::Exists((Join-Path $Directory 'service.enabled'))) { $updated.AutoRecover = $false }
    $candidate = [pscustomobject]$updated
    if (Test-CmccConfig $candidate) { $candidate }
}

function Read-CmccConfig {
    param([string]$Directory, [switch]$Repair)
    $current = Join-Path $Directory 'config.json'
    $good = Join-Path $Directory 'config.good.json'
    $guard = $null
    if ($Repair) {
        try { $guard = [IO.File]::Open((Join-Path $Directory 'config.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
        catch [IO.IOException] {}
    }
    try {
        $original = Read-CmccConfigFile $current
        $backup = Read-CmccConfigFile $good
        $state = 'Current'
        $value = $original
        if (-not (Test-CmccConfig $value)) {
            $value = Convert-CmccConfigV1 $original $Directory
            $state = 'Migrated'
            if (-not $value) {
                $state = 'Recovered'
                $value = if (Test-CmccConfig $backup) { $backup } else { Convert-CmccConfigV1 $backup $Directory }
            }
            if (-not $value) {
                $state = if ([IO.File]::Exists($current) -or [IO.File]::Exists($good)) { 'InvalidSafeDefaults' } else { 'Defaults' }
                $value = [pscustomobject](New-CmccConfig)
                if ([IO.File]::Exists((Join-Path $Directory 'portable.instance'))) {
                    $value.AutoRecover = $false; $value.MaintainBypass = $false; $value.BackgroundAtLogon = $false
                }
                if ($state -eq 'InvalidSafeDefaults') { $value.AutoRecover = $false; $value.MaintainBypass = $false }
            }
        }
        if ($guard) {
            if ($state -ne 'Current') { Write-CmccRuntime $current $value }
            if (-not (Test-CmccConfig $backup) -or $backup.Revision -ne $value.Revision) { Write-CmccRuntime $good $value }
        }
        [pscustomobject]@{ Value=$value; State=$state; Accepted=[bool]$guard -or $state -eq 'Current' }
    } finally { if ($guard) { $guard.Dispose() } }
}

function Get-CmccOperatingMode {
    param($Config, [datetime]$Now = [datetime]::UtcNow)
    if (-not $Config.Monitoring) { return 'Stopped' }
    if (-not $Config.AutoRecover) { return 'MonitorOnly' }
    $pause = $Config.PauseUntilUtc -as [datetime]
    if ($pause -and $Now -lt $pause.ToUniversalTime()) { return 'Paused' }
    'Automatic'
}

function Test-CmccAutoRecover {
    param($Config, [datetime]$Now = [datetime]::UtcNow)
    (Get-CmccOperatingMode $Config $Now) -eq 'Automatic'
}

function Set-CmccRecoveryEnabled {
    param([string]$Directory, [Nullable[bool]]$Enabled)
    $path = Join-Path $Directory 'config.json'
    $guard = [IO.File]::Open((Join-Path $Directory 'config.lock'),'OpenOrCreate','ReadWrite','None')
    try {
        $value = (Read-CmccConfig $Directory).Value
        $value.AutoRecover = if ($null -eq $Enabled) { -not $value.AutoRecover } else { [bool]$Enabled }
        $value.Revision = [guid]::NewGuid().ToString('N')
        Write-CmccRuntime $path $value
        Write-CmccRuntime (Join-Path $Directory 'config.good.json') $value
        $value
    } finally { $guard.Dispose() }
}

function Read-CmccProxyState {
    try {
        $reg = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
        if ($reg.ProxyEnable -ne 1) {
            if ($reg.AutoConfigURL) { return 'Pac' }
            return 'Off'
        }
        $target = [regex]::Match([string]$reg.ProxyServer, '(?i)(?:^|[;=])(?:127\.0\.0\.1|localhost|\[::1\]):(\d{1,5})(?=;|$)')
        if (-not $target.Success) { return 'ExternalOrUnknown' }
        $port = [int]$target.Groups[1].Value
        $sockets = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()
        if ($sockets | Where-Object { $_.Port -eq $port -and ([Net.IPAddress]::IsLoopback($_.Address) -or $_.Address.Equals([Net.IPAddress]::Any) -or $_.Address.Equals([Net.IPAddress]::IPv6Any)) }) { return 'LocalListening' }
        'LocalUnavailable'
    } catch { 'Unknown' }
}

function Get-CmccRayState {
    $service = Get-Service -Name RayLinkService -ErrorAction SilentlyContinue
    if (-not $service) { return [pscustomobject]@{ State = 'NotInstalled'; StartMode = 'Unknown'; ServicePid = $null; Watch = $null; Client = $null } }
    $name = 'HKLM:\SYSTEM\CurrentControlSet\Services\RayLinkService'
    $type = (Get-ItemProperty -LiteralPath $name -Name Start -ErrorAction SilentlyContinue).Start
    $mode = switch ($type) { 2 { 'Auto' }; 3 { 'Manual' }; 4 { 'Disabled' }; default { 'Unknown' } }
    $svcProcesses = @(Get-Process -Name RayLinkService -ErrorAction SilentlyContinue)
    [pscustomobject]@{
        State = [string]$service.Status; StartMode = $mode
        ServicePid = ($svcProcesses | Where-Object SessionId -eq 0 | Select-Object -First 1).Id
        Watch = [bool](Get-Process -Name RayLinkWatch -ErrorAction SilentlyContinue)
        Client = [bool](Get-Process -Name RayLink -ErrorAction SilentlyContinue)
    }
}

function Get-CmccWindowsInterface {
    try {
        [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
            Where-Object { ($_.Id -as [guid]) -eq $script:cmccAdapterGuid } | Select-Object -First 1
    } catch [Net.NetworkInformation.NetworkInformationException] { return }
}

function Get-CmccSample {
    param($Link, $Observation, $previous, [datetime]$Now, [int]$Interval, [string]$Dataset, $Process)
    $interface = Get-CmccWindowsInterface
    $stats = $null
    try { if ($interface -and $interface.OperationalStatus -eq 'Up') { $stats = $interface.GetIPStatistics() } }
    catch { $stats = $null }
    $down = $up = $cpu = $jitter = $null
    $seconds = if ($previous) { ($Now - ([datetime]$previous.At).ToUniversalTime()).TotalSeconds }
    $counterRx = if ($stats) { $stats.BytesReceived }
    $counterTx = if ($stats) { $stats.BytesSent }
    $cpuTotal = $Process.TotalProcessorTime.TotalSeconds
    $hits = @($Observation.Probes | Where-Object Target -ne 'PortalFallback')
    $delays = @($hits | Where-Object { $_.Verified -and $null -ne $_.FirstByte } | Select-Object -ExpandProperty FirstByte | Sort-Object)
    $latency = if ($delays.Count) { $delays[[int][math]::Floor(($delays.Count - 1) / 2)] }
    if ($seconds -gt 0.5 -and $seconds -le ($previous.Every + 14)) {
        if ($Link.State -eq 'Associated' -and $null -ne $previous.Rx -and $null -ne $counterRx -and
            $counterRx -ge $previous.Rx -and $counterTx -ge $previous.Tx) {
            $down = [math]::Round(($counterRx - $previous.Rx) / $seconds)
            $up = [math]::Round(($counterTx - $previous.Tx) / $seconds)
        }
        $cpu = [math]::Round(100 * ($cpuTotal - $previous.CpuTotal) / $seconds / [Environment]::ProcessorCount, 3)
        if ($null -ne $latency -and $null -ne $previous.Latency -and $delays.Count -gt 0) {
            $baseTarget = ($hits | Where-Object { $_.Verified -and $_.FirstByte -eq $latency } | Select-Object -First 1).Target
            if ($baseTarget -and $baseTarget -eq $previous.LatencyTarget) { $jitter = [math]::Abs($latency - $previous.Latency) }
        }
    }
    $latencyTarget = if ($null -ne $latency) { ($hits | Where-Object { $_.Verified -and $_.FirstByte -eq $latency } | Select-Object -First 1).Target }
    [pscustomobject]@{
        At=$Now.ToString('o'); Every=$Interval; Pid=$PID; Source=$Dataset; Version='1.0.7'
        ClockMs = [math]::Floor([Diagnostics.Stopwatch]::GetTimestamp() * 1000.0 / [Diagnostics.Stopwatch]::Frequency)
        Threads = $Process.Threads.Count
        State = $Observation.State; Link = $Link.State; Detail = $Link.Detail
        Signal = $Link.Wlan.Signal; Latency = $latency; LatencyTarget = $latencyTarget; Jitter = $jitter
        Hit = @($hits | Where-Object Verified).Count; Total = $hits.Count
        Rx = $counterRx; Tx = $counterTx; Down = $down; Up = $up
        Cpu = $cpu; CpuTotal = $cpuTotal; Memory = [math]::Round($Process.PrivateMemorySize64 / 1MB, 2)
        Http = $Observation.Probes
    }
}

function Get-CmccLinkDetail {
    param($Link)
    $card = if ($Link.AdapterGuid) { [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { [guid]$_.Id -eq $Link.AdapterGuid } | Select-Object -First 1 }
        else { Get-CmccWindowsInterface }
    $ip = $null
    try { if ($card) { $ip = $card.GetIPProperties() } } catch { $ip = $null }
    [ordered]@{
        Name = $Link.Name; Ssid = $Link.Wlan.Ssid; Model = $(if ($card) { $card.Description })
        AdapterId = if ($Link.AdapterGuid) { [string]$Link.AdapterGuid } else { [string]$script:cmccAdapterGuid }
        Band = $Link.Wlan.Band; Channel = $Link.Wlan.Channel; Signal = $Link.Wlan.Signal
        NegotiatedDown = $Link.Wlan.NegotiatedDown; NegotiatedUp = $Link.Wlan.NegotiatedUp
        IPv4 = @($ip.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' } | ForEach-Object { $_.Address.ToString() })
        IPv6 = @($ip.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetworkV6' } | ForEach-Object { $_.Address.ToString() })
        Gateways = @($ip.GatewayAddresses | Where-Object { $_.Address } | ForEach-Object { $_.Address.ToString() })
        Dns = @($ip.DnsAddresses | Where-Object { $_ } | ForEach-Object { $_.ToString() })
    }
}

function Get-CmccPortalLedger {
    param([string]$Path)
    $saved = Read-CmccRuntime $Path
    if ($saved -and $saved.Mode -eq 'Interactive' -and $saved.Last -eq 'BrowserRequired' -and
        $saved.BrowserAttempts -in 1..2 -and $saved.Attempts -eq 0) { return $saved }
    if ($saved -and $saved.Mode -in @('Retry','Interactive','Exhausted') -and ($saved.Attempts -as [int]) -in 1..4) { return $saved }
    [pscustomobject]@{ Mode='Retry'; Attempts=0; NextUtc=''; Last=''; UpdatedAt='' }
}

function Test-CmccPortalDue {
    param($Ledger,[datetime]$Now)
    $next = $Ledger.NextUtc -as [datetime]
    $Ledger.Mode -eq 'Retry' -and (-not $next -or $Now -ge $next.ToUniversalTime())
}

function Start-CmccPortalAttempt {
    param([string]$Path,$Ledger,[datetime]$Now)
    if (-not (Test-CmccPortalDue $Ledger $Now)) { return $false }
    $delays = @(45,120,300,900)
    if ($Ledger.Attempts -ge $delays.Count) { return $false }
    $Ledger.NextUtc = $Now.AddSeconds($delays[$Ledger.Attempts]).ToString('o')
    $Ledger.Attempts++
    if ($Ledger.Attempts -eq $delays.Count) { $Ledger.Mode = 'Exhausted' }
    $Ledger.Last = 'Started'
    $Ledger.UpdatedAt = $Now.ToString('o')
    Write-CmccRuntime $Path $Ledger
    $true
}

function Test-CmccBrowserDue {
    param($Ledger, [datetime]$Now, [switch]$BrowserOnly)
    if (-not $BrowserOnly -and ($Ledger.Attempts -lt 1 -or $Ledger.Last -notin @('PortalResponse','InteractiveForm'))) { return $false }
    $count = [int]$Ledger.BrowserAttempts
    if ($count -eq 0) { return $true }
    if ($count -ne 1) { return $false }
    $previous = $Ledger.BrowserAtUtc -as [datetime]
    if (-not $previous) { return $false }
    $age = ($Now - $previous.ToUniversalTime()).TotalSeconds
    # BrowserRequested can survive a worker exit between reserving and dispatching.
    if ($Ledger.BrowserResult -in @('BrowserFailed','BrowserRequested')) { return $age -ge 60 }
    # A visible interactive form needs the user. Never keep reopening it.
    -not $BrowserOnly -and $Ledger.Mode -eq 'Exhausted' -and $age -ge 900
}

function Open-CmccBrowser {
    param([switch]$Simulation)
    if ($Simulation) { throw 'Fixture cannot launch a real browser.' }
    # Ask the network for a fresh redirect. Never pass the portal query to the shell.
    Start-Process -FilePath 'http://www.msftconnecttest.com/redirect' -ErrorAction Stop
}

function Request-CmccBrowser {
    param([string]$Path, $Ledger, [datetime]$Now, [switch]$Simulation, [switch]$BrowserOnly)
    if (-not (Test-CmccBrowserDue $Ledger $Now -BrowserOnly:$BrowserOnly)) { return }
    if ($BrowserOnly) {
        $Ledger.Mode = 'Interactive'
        $Ledger.Last = 'BrowserRequired'
        $Ledger.NextUtc = ''
        $Ledger.UpdatedAt = $Now.ToString('o')
    }
    # Limit duplicate tabs even if the worker exits during the handoff.
    $count = [int]$Ledger.BrowserAttempts + 1
    $Ledger | Add-Member -NotePropertyName BrowserAttempts -NotePropertyValue $count -Force
    $Ledger | Add-Member -NotePropertyName BrowserAtUtc -NotePropertyValue $Now.ToString('o') -Force
    $Ledger | Add-Member -NotePropertyName BrowserResult -NotePropertyValue 'BrowserRequested' -Force
    Write-CmccRuntime $Path $Ledger
    try {
        Open-CmccBrowser -Simulation:$Simulation
        $Ledger.BrowserResult = 'BrowserDispatched'
    } catch {
        $Ledger.BrowserResult = 'BrowserFailed'
    }
    Write-CmccRuntime $Path $Ledger
    $Ledger.BrowserResult
}

function Add-CmccSample {
    param([string]$Directory, $Sample)
    $prefix = 'samples-{0:yyyyMMdd}' -f [datetime]::Now
    $path = Join-Path $Directory "$prefix.jsonl"
    $archive = Join-Path $Directory "$prefix-part"
    if ([IO.File]::Exists($path) -and ([IO.FileInfo]::new($path)).Length -ge 2MB) {
        $index = 1
        while ([IO.File]::Exists("$archive-$index.jsonl")) { $index++ }
        [IO.File]::Move($path, "$archive-$index.jsonl")
    }
    $line = $Sample | ConvertTo-Json -Depth 6 -Compress
    $stream = [IO.File]::Open($path,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,([IO.FileShare]::Read -bor [IO.FileShare]::Delete))
    try {
        if ($stream.Length -gt 0) {
            $stream.Position = $stream.Length - 1
            if ($stream.ReadByte() -ne 10) { $stream.WriteByte(10) }
        }
        $bytes = $script:cmccEncoding.GetBytes($line + "`n")
        $stream.Write($bytes,0,$bytes.Length)
    } finally { $stream.Dispose() }
}

function Clear-CmccHistory {
    param([string]$Directory, [int]$Days)
    $files = @(Get-ChildItem -LiteralPath $Directory -File | Where-Object Name -match '^(samples|monitor|watchdog|switch|manual)-\d{8}(?:-part-\d+)?\.jsonl$')
    $old = (Get-Date).Date.AddDays(1 - $Days)
    $today = Get-Date -Format yyyyMMdd
    $total = ($files | Measure-Object -Property Length -Sum).Sum
    foreach ($file in $files | Sort-Object LastWriteTimeUtc) {
        $match = [regex]::Match($file.BaseName, '(\d{8})').Value
        $day = [datetime]::MinValue
        if (-not [datetime]::TryParseExact($match,'yyyyMMdd',[cultureinfo]::InvariantCulture,'None',[ref]$day)) { continue }
        $closedPart = $file.BaseName -match '-part-'
        if ($day -lt $old -or ($total -gt 160MB -and ($match -ne $today -or $closedPart))) {
            try { [IO.File]::Delete($file.FullName); $total -= $file.Length } catch [IO.IOException] {}
        }
    }
}
