# Local configuration, status and bounded telemetry for the independent daemon.
$script:cmccSchema = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'settings.schema.json') -Raw -Encoding UTF8 | ConvertFrom-Json

function New-CmccConfig {
    $values = @{ Version = [int]$script:cmccSchema.Version }
    foreach ($field in $script:cmccSchema.Fields) { $values[$field.Key] = $field.Default }
    $values
}

function Test-CmccConfig {
    param($Value)
    if (-not $Value -or $Value.Version -isnot [int] -or $Value.Version -ne $script:cmccSchema.Version) { return $false }
    foreach ($field in $script:cmccSchema.Fields) {
        $entry = $Value.($field.Key)
        if ($field.Default -is [bool]) {
            if ($entry -isnot [bool]) { return $false }
        } elseif ($field.Default -is [int]) {
            if ($entry -isnot [int] -or $entry -lt $field.Min -or $entry -gt $field.Max -or ($entry - $field.Min) % $field.Step) { return $false }
        } elseif ($entry -isnot [string] -or ($entry -and ($entry -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,7})?Z$' -or -not ($entry -as [datetime])))) {
            return $false
        }
    }
    $true
}

function Read-CmccConfig {
    param([string]$Directory, [switch]$Repair)
    $current = Join-Path $Directory 'config.json'
    $good = Join-Path $Directory 'config.good.json'
    $value = if ([IO.File]::Exists($current) -and ([IO.FileInfo]::new($current)).Length -le 16384) { Read-CmccRuntime $current }
    if (Test-CmccConfig $value) {
        $state = 'Current'
    } else {
        $value = if ([IO.File]::Exists($good) -and ([IO.FileInfo]::new($good)).Length -le 16384) { Read-CmccRuntime $good }
        if (Test-CmccConfig $value) {
            $state = 'Recovered'
        } else {
            $state = if ([IO.File]::Exists($current) -or [IO.File]::Exists($good)) { 'InvalidSafeDefaults' } else { 'Defaults' }
            $value = [pscustomobject](New-CmccConfig)
            if ($state -eq 'InvalidSafeDefaults') { $value.AutoRecover = $false; $value.MaintainBypass = $false }
        }
    }
    if ($Repair) {
        try {
            $guard = [IO.File]::Open((Join-Path $Directory 'config.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
        } catch [IO.IOException] { $guard = $null }
        if ($guard) {
            try {
                $original = if ([IO.File]::Exists($current) -and ([IO.FileInfo]::new($current)).Length -le 16384) { Read-CmccRuntime $current }
                if (Test-CmccConfig $original) {
                    $value = $original
                    if ((($value | ConvertTo-Json -Compress)) -ne ((Read-CmccRuntime $good | ConvertTo-Json -Compress))) {
                        Write-CmccRuntime $good $value
                    }
                } elseif ($state -in @('Defaults','Recovered','InvalidSafeDefaults')) {
                    Write-CmccRuntime $current $value
                    Write-CmccRuntime $good $value
                }
            } finally { $guard.Dispose() }
        }
    }
    [pscustomobject]@{ Value = $value; State = $state }
}

function Test-CmccAutoRecover {
    param($Config, [string]$SwitchFile, [datetime]$Now = [datetime]::UtcNow)
    $pause = $Config.PauseUntilUtc -as [datetime]
    $Config.AutoRecover -and [IO.File]::Exists($SwitchFile) -and (-not $pause -or $Now -ge $pause.ToUniversalTime())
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
    if (-not $service) { return [pscustomobject]@{ State = 'Unknown'; StartMode = 'Unknown'; ServicePid = $null; Watch = $null; Client = $null } }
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
        At = $Now.ToString('o'); Every = $Interval; Pid = $PID; Source = $Dataset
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
    $card = Get-CmccWindowsInterface
    $ip = $null
    try { if ($card) { $ip = $card.GetIPProperties() } } catch { $ip = $null }
    [ordered]@{
        Name = $Link.Name; Ssid = $Link.Wlan.Ssid; Model = $(if ($card) { $card.Description })
        Band = $Link.Wlan.Band; Channel = $Link.Wlan.Channel; Signal = $Link.Wlan.Signal
        NegotiatedDown = $Link.Wlan.NegotiatedDown; NegotiatedUp = $Link.Wlan.NegotiatedUp
        IPv4 = @($ip.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' } | ForEach-Object { $_.Address.ToString() })
        IPv6 = @($ip.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetworkV6' } | ForEach-Object { $_.Address.ToString() })
        Gateways = @($ip.GatewayAddresses | ForEach-Object { $_.Address.ToString() })
        Dns = @($ip.DnsAddresses | ForEach-Object { $_.ToString() })
    }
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
