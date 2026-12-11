# Shared by the background and interactive entry points. Windows PowerShell 5.1.
$script:cmccSsid = 'CMCC-EDU'
$script:cmccAdapterGuid = [guid]'00000000-0000-0000-0000-000000000000'
$script:cmccPortalHost = 'wlan.jsyd139.com'
$script:cmccMicrosoftProbe = 'http://www.msftconnecttest.com/connecttest.txt'
$script:cmccEncoding = [Text.UTF8Encoding]::new($false)

function Invoke-CmccNative {
    param([string]$Name, [string]$Arguments, [int]$TimeoutSec, [string]$InputText)

    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = Join-Path $env:SystemRoot "System32\$Name"
    $info.Arguments = $Arguments
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.RedirectStandardInput = $PSBoundParameters.ContainsKey('InputText')
    if ($Name -eq 'curl.exe') { $info.StandardOutputEncoding = $script:cmccEncoding }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $info
    $timer = [Diagnostics.Stopwatch]::StartNew()
    try {
        [void]$process.Start()
        $output = $process.StandardOutput.ReadToEndAsync()
        $null = $process.StandardError.ReadToEndAsync()
        if ($info.RedirectStandardInput) {
            $process.StandardInput.WriteLine($InputText)
            $process.StandardInput.Close()
        }
        if (-not $process.WaitForExit($TimeoutSec * 1000)) {
            try { $process.Kill() } catch [InvalidOperationException] {}
            return [pscustomobject]@{ ExitCode = -1; Text = ''; Ms = $timer.ElapsedMilliseconds }
        }
        # The exit can precede completion of the asynchronous pipe read.
        if (-not $output.Wait(500)) {
            return [pscustomobject]@{ ExitCode = -1; Text = ''; Ms = $timer.ElapsedMilliseconds }
        }
        [pscustomobject]@{ ExitCode = $process.ExitCode; Text = $output.Result; Ms = $timer.ElapsedMilliseconds }
    } finally {
        $process.Dispose()
    }
}

function Get-CmccPortalUri {
    param([string]$Candidate, [uri]$Base, [switch]$Initial)
    if (-not $Candidate -or $Candidate.Length -gt 4096) { return }
    $candidateText = [Net.WebUtility]::HtmlDecode($Candidate).Trim()
    if ($candidateText -match '[\x00-\x20\x7f"\\]') { return }
    $uri = $null
    if ($Base) { $parsed = [uri]::TryCreate($Base, $candidateText, [ref]$uri) }
    else { $parsed = [uri]::TryCreate($candidateText, [UriKind]::Absolute, [ref]$uri) }
    if ($parsed -and $uri.Scheme -in @('http', 'https') -and $uri.Host -eq $script:cmccPortalHost -and
        $uri.IsDefaultPort -and -not $uri.UserInfo -and
        (-not $Base -or $Base.Scheme -ne 'https' -or $uri.Scheme -eq 'https') -and
        $uri.AbsolutePath -notmatch '(?i)(?:logout|logoff|offline|disconnect)' -and
        $uri.Query -notmatch '(?i)(?:^|[?&])(?:action|op|method)=(?:logout|logoff|offline|disconnect)(?:&|$)' -and
        (-not $Initial -or $uri.Query -match '(?:^|[?&])wlanuserip=[^&]+')) {
        $uri
    }
}

function Invoke-CmccHttp {
    param([uri]$Uri, [ipaddress]$Source, [ValidateRange(1, 10)][int]$TimeoutSec = 4)
    if (-not $Source -or $Source.AddressFamily -ne 'InterNetwork') { throw [ArgumentException]::new('IPv4 source required') }
    $connectLimit = [Math]::Min(3, $TimeoutSec)
    $curlArgs = '-q --config - --silent --globoff --ipv4 --noproxy "*" --interface "{0}" --connect-timeout {1} --max-time {2} --max-filesize 65536 --proto =http,https --include' -f $Source, $connectLimit, $TimeoutSec
    # The URL can contain provider parameters. Pass it by stdin so it stays out of the command line.
    $escapedUrl = $Uri.AbsoluteUri.Replace('\', '\\').Replace('"', '\"')
    $run = Invoke-CmccNative 'curl.exe' $curlArgs ($TimeoutSec + 2) ('url = "{0}"' -f $escapedUrl)
    $status = 0
    $location = ''
    $body = [string]$run.Text
    while ($body -match '^HTTP/\S+\s+(\d{3})[^\r\n]*\r?\n') {
        $status = [int]$Matches[1]
        $parts = $body -split '\r?\n\r?\n', 2
        $location = [regex]::Match($parts[0], '(?im)^Location:[ \t]*([^\r\n]+)').Groups[1].Value.Trim()
        $body = if ($parts.Count -eq 2) { $parts[1] } else { '' }
        if ($status -ge 200) { break }
    }
    [pscustomobject]@{ ExitCode = $run.ExitCode; Status = $status; Location = $location; Body = $body; Ms = $run.Ms }
}

function Find-CmccPortal {
    param($Response)
    if ($Response.Status -ge 300 -and $Response.Status -lt 400 -and $Response.Location) {
        $uri = Get-CmccPortalUri $Response.Location -Initial
        if ($uri) { return $uri }
    }
    if ($Response.ExitCode -in @(0, 63) -and $Response.Status -ge 200 -and $Response.Status -lt 400) {
        $body = [Net.WebUtility]::HtmlDecode($Response.Body)
        $link = [regex]::Match($body, '(?i)https?://wlan\.jsyd139\.com(?=[:/?])[^\s"''<>\\]+')
        if ($link.Success) { Get-CmccPortalUri $link.Value -Initial }
    }
}

function Get-CmccInternet {
    param([ipaddress]$Source)
    $probes = @(
        @{ Label = 'Microsoft'; Url = $script:cmccMicrosoftProbe; Status = 200; Body = 'Microsoft Connect Test' }
        @{ Label = 'Huawei'; Url = 'http://connectivitycheck.platform.hicloud.com/generate_204'; Status = 204 }
        @{ Label = 'Google'; Url = 'http://connectivitycheck.gstatic.com/generate_204'; Status = 204 }
    )
    $results = @()
    $portal = $null
    $confirmed = 0
    $dnsFailures = 0
    foreach ($probe in $probes) {
        $response = Invoke-CmccHttp $probe.Url $Source
        $verified = $response.ExitCode -eq 0 -and $response.Status -eq $probe.Status -and
            (-not $probe.Body -or $response.Body.Trim() -ceq $probe.Body)
        if ($verified) { $confirmed++ }
        if ($response.ExitCode -eq 6) { $dnsFailures++ }
        $results += [pscustomobject]@{ Target = $probe.Label; Http = $response.Status; Curl = $response.ExitCode; Verified = $verified; Ms = $response.Ms }
        $portal = Find-CmccPortal $response
        if ($portal -or $confirmed -ge 2) { break }
    }
    if (-not $portal -and $confirmed -eq 0) {
        # A name-independent HTTP request can expose the provider portal when DNS is broken.
        $fallback = Invoke-CmccHttp 'http://1.1.1.1/' $Source 3
        $portal = Find-CmccPortal $fallback
        $results += [pscustomobject]@{ Target = 'PortalFallback'; Http = $fallback.Status; Curl = $fallback.ExitCode; Verified = $false; Ms = $fallback.Ms }
    }
    $status = if ($portal) { 'Portal' } elseif ($confirmed -ge 2) { 'Online' } elseif ($confirmed -eq 1) { 'Partial' }
        elseif ($dnsFailures -eq $probes.Count) { 'DnsFailure' } else { 'InternetUnavailable' }
    [pscustomobject]@{ State = $status; Portal = $portal; Probes = $results }
}

function Invoke-CmccPortal {
    param([uri]$Uri, [ipaddress]$Source)
    $next = Get-CmccPortalUri $Uri.AbsoluteUri -Initial
    for ($hop = 0; $next -and $hop -lt 3; $hop++) {
        $reply = Invoke-CmccHttp $next $Source 4
        if ($reply.ExitCode -ne 0 -and $reply.ExitCode -ne 63) { return 'TransportFailure' }
        if ($reply.Status -ge 200 -and $reply.Status -lt 300) {
            if ($reply.Body -match '(?i)<input\b[^>]*type\s*=\s*["'']?password\b|短信验证码|动态密码|重新认证') { return 'InteractiveForm' }
            return 'PortalResponse'
        }
        if ($reply.Status -lt 300 -or $reply.Status -ge 400) { return 'HttpFailure' }
        $next = Get-CmccPortalUri $reply.Location -Base $next
    }
    'RedirectStopped'
}

function ConvertFrom-CmccWlan {
    param([string]$Text)
    $entry = $null
    foreach ($line in $Text -split '\r?\n') {
        if ($line -match '^\s*GUID\s*:\s*([0-9a-f-]{36})\s*$') {
            $entry = [pscustomobject]@{ Guid = [guid]$Matches[1]; Ssid = ''; Disconnected = $false }
            $entry
        } elseif ($entry -and $line -match '^\s*SSID\s*:\s*(.+)$') {
            $entry.Ssid = $Matches[1].Trim()
        } elseif ($entry -and $line -match '^\s*(?:State|状态)\s*:\s*(?:disconnected|已断开连接|已断开|断开连接|未连接)\s*$') {
            $entry.Disconnected = $true
        }
    }
}

function Get-CmccLink {
    $wlan = Invoke-CmccNative 'netsh.exe' 'wlan show interfaces' 5
    $state = [pscustomobject]@{ State = 'LinkUnknown'; Name = ''; Source = $null; Dhcp = $false; Alternate = $false }
    if ($wlan.ExitCode -ne 0) { return $state }
    $interfaces = @(ConvertFrom-CmccWlan $wlan.Text)
    $campus = $interfaces | Where-Object Guid -eq $script:cmccAdapterGuid | Select-Object -First 1
    $state.Alternate = [bool]($interfaces | Where-Object { $_.Ssid -and $_.Ssid -ne $script:cmccSsid })
    if (-not $campus) { return $state }
    $physical = @(Get-NetAdapter -Physical -ErrorAction Stop)
    $adapter = $physical | Where-Object { [guid]$_.InterfaceGuid -eq $script:cmccAdapterGuid } | Select-Object -First 1
    if (-not $adapter -or $adapter.Name -match '["\r\n]') { return $state }
    $state.Name = $adapter.Name
    if (-not $state.Alternate) {
        $otherUp = @($physical | Where-Object { $_.ifIndex -ne $adapter.ifIndex -and $_.Status -eq 'Up' }).ifIndex
        if ($otherUp) {
            $state.Alternate = [bool](Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object {
                $_.InterfaceIndex -in $otherUp -and ($_.IPv4Connectivity -eq 'Internet' -or $_.IPv6Connectivity -eq 'Internet')
            })
        }
    }
    if ($campus.Ssid -and $campus.Ssid -ne $script:cmccSsid) { $state.State = 'OtherWifi'; return $state }
    if ($campus.Disconnected) { $state.State = 'WifiDisconnected'; return $state }
    if ($campus.Ssid -ne $script:cmccSsid) { return $state }

    $ipconfig = Get-NetIPConfiguration -InterfaceIndex $adapter.ifIndex -ErrorAction Stop
    $address = $ipconfig.IPv4Address | Where-Object {
        $_.AddressState -eq 'Preferred' -and $_.IPAddress -notlike '169.254.*' -and $_.IPAddress -notlike '127.*' -and $_.IPAddress -ne '0.0.0.0'
    } | Select-Object -First 1
    $gateway = $ipconfig.IPv4DefaultGateway | Where-Object { $_.NextHop -and $_.NextHop -ne '0.0.0.0' }
    if (-not $address -or -not $gateway) {
        $state.State = 'NoIPv4'
        $state.Dhcp = $ipconfig.NetIPv4Interface.Dhcp -eq 'Enabled'
        return $state
    }
    $state.State = 'Associated'
    $state.Source = [ipaddress]$address.IPAddress
    $state
}

function Invoke-CmccWifiConnect {
    param([string]$InterfaceName)
    Invoke-CmccNative 'netsh.exe' ('wlan connect name="{0}" ssid="{0}" interface="{1}"' -f $script:cmccSsid, $InterfaceName) 8
}

function New-CmccRecoveryState {
    @{
        Status = ''; Count = 0; Since = [datetime]::MinValue
        Attempts = @{ Wifi = 0; Dhcp = 0; Portal = 0 }
        Next = @{ Wifi = [datetime]::MinValue; Dhcp = [datetime]::MinValue; Portal = [datetime]::MinValue }
        InteractiveRequired = $false
    }
}

function Get-CmccRecoveryAction {
    param($Policy, [string]$Status, [datetime]$Now, [bool]$Dhcp, [bool]$Defer)
    if ($Policy.Status -ne $Status) {
        $Policy.Status = $Status
        $Policy.Since = $Now
        $Policy.Count = 0
        if ($Status -in @('Online', 'WifiDisconnected', 'OtherWifi')) {
            $Policy.InteractiveRequired = $false
            $Policy.Attempts.Portal = 0
            $Policy.Next.Portal = [datetime]::MinValue
        }
        if ($Status -in @('Online', 'Portal', 'Partial', 'DnsFailure', 'InternetUnavailable')) {
            foreach ($name in @('Wifi', 'Dhcp')) {
                $Policy.Attempts[$name] = 0
                $Policy.Next[$name] = [datetime]::MinValue
            }
        }
    }
    $Policy.Count++
    if ($Defer -or $Policy.Count -lt 2) { return }
    $elapsed = ($Now - $Policy.Since).TotalSeconds
    $action = switch ($Status) {
        'WifiDisconnected' { if ($elapsed -ge 4) { 'Wifi' } }
        'NoIPv4' { if ($Dhcp -and $elapsed -ge 12) { 'Dhcp' } }
        'Portal' { if (-not $Policy.InteractiveRequired -and $elapsed -ge 4) { 'Portal' } }
    }
    if (-not $action -or $Now -lt $Policy.Next[$action]) { return }
    $delays = switch ($action) {
        'Wifi' { @(15, 30, 60, 120, 300) }
        'Dhcp' { @(60, 120, 300) }
        'Portal' { @(30, 90, 300, 900) }
    }
    $index = [Math]::Min($Policy.Attempts[$action], $delays.Count - 1)
    $Policy.Next[$action] = $Now.AddSeconds($delays[$index])
    $Policy.Attempts[$action] = $index + 1
    $action
}

function Enter-CmccRecovery {
    param([string]$Runtime)
    try {
        [IO.File]::Open((Join-Path $Runtime 'recovery.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    } catch [IO.IOException] { return }
}

function Read-CmccRuntime {
    param([string]$Path)
    try {
        $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
        $file = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, $share)
        $reader = [IO.StreamReader]::new($file)
        try { $reader.ReadToEnd() | ConvertFrom-Json -ErrorAction Stop }
        catch [ArgumentException] { return }
        finally { $reader.Dispose() }
    } catch [IO.FileNotFoundException] {
        return
    } catch [IO.DirectoryNotFoundException] {
        return
    }
}

function Write-CmccRuntime {
    param([string]$Path, $Value)
    $temp = "$Path.$PID.tmp"
    try {
        $json = $Value | ConvertTo-Json -Depth 6 -Compress
        [IO.File]::WriteAllText($temp, $json, $script:cmccEncoding)
        if ([IO.File]::Exists($Path)) {
            [IO.File]::Replace($temp, $Path, [NullString]::Value)
        } else {
            [IO.File]::Move($temp, $Path)
        }
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

function Write-CmccLog {
    param([string]$Directory, [string]$Component, [string]$Event, $Data)
    $date = [DateTimeOffset]::Now
    $name = '{0}-{1:yyyyMMdd}.jsonl' -f $Component, $date
    $path = Join-Path $Directory $name
    $entry = [ordered]@{ Time = $date.ToString('o'); Component = $Component; Pid = $PID; Event = $Event; Data = $Data }
    [IO.File]::AppendAllText($path, (($entry | ConvertTo-Json -Depth 6 -Compress) + [Environment]::NewLine), $script:cmccEncoding)
}
