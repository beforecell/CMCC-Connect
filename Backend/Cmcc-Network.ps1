# Shared by the background and interactive entry points. Windows PowerShell 5.1.
$script:cmccSsid = 'CMCC-EDU'
$script:cmccAdapterGuid = [guid]::Empty
$script:cmccAdapterPinned = $false
$script:cmccPortable = $false
$script:cmccPortalHost = 'wlan.jsyd139.com'
$script:cmccBrowserPortal = '36.212.17.85:10551'
$script:cmccMicrosoftProbe = 'http://www.msftconnecttest.com/connecttest.txt'
$script:cmccEncoding = [Text.UTF8Encoding]::new($false)
$script:cmccJsonDateStrings = (Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')

function Initialize-CmccInterface {
    param([string]$Directory)
    $local = Read-CmccRuntime (Join-Path $Directory 'network.local.json')
    $script:cmccPortable = [IO.File]::Exists((Join-Path $Directory 'portable.instance'))
    $script:cmccSsid = 'CMCC-EDU'
    if ($script:cmccPortable -and $local.CampusSsid -is [string] -and
        $local.CampusSsid -match '^[^"\x00-\x1f]{1,32}$') { $script:cmccSsid = $local.CampusSsid }
    $id = $local.AdapterGuid -as [guid]
    $script:cmccAdapterPinned = $null -ne $id -and $id -ne [guid]::Empty
    if ($script:cmccAdapterPinned) { $script:cmccAdapterGuid = $id } else { $script:cmccAdapterGuid = [guid]::Empty }
}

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
    $nativeBytes = if ($Name -eq 'netsh.exe') { [IO.MemoryStream]::new() }
    try {
        [void]$process.Start()
        $output = if ($nativeBytes) { $process.StandardOutput.BaseStream.CopyToAsync($nativeBytes) }
            else { $process.StandardOutput.ReadToEndAsync() }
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
        if ($nativeBytes) {
            try { $text = [Text.UTF8Encoding]::new($false,$true).GetString($nativeBytes.ToArray()) }
            catch [Text.DecoderFallbackException] { $text = [Text.Encoding]::Default.GetString($nativeBytes.ToArray()) }
        } else { $text = $output.Result }
        [pscustomobject]@{ ExitCode = $process.ExitCode; Text = $text; Ms = $timer.ElapsedMilliseconds }
    } finally {
        $process.Dispose()
        if ($nativeBytes) { $nativeBytes.Dispose() }
    }
}

function Test-CmccBrowserPortal {
    param([uri]$Uri, [ipaddress]$Source)
    if (-not $Uri -or $Uri.Authority -ne $script:cmccBrowserPortal -or
        $Uri.Scheme -notin @('http','https') -or $Uri.UserInfo -or $Uri.AbsolutePath -ne '/' -or
        $Uri.Fragment -notin @('', '#/', '#/login')) { return $false }
    # Only the initial login route. Success and device-management views share this origin.
    $fields = @{}
    foreach ($pair in $Uri.Query.TrimStart('?').Split('&')) {
        $parts = $pair -split '=', 2
        if ($parts.Count -ne 2 -or $parts[0] -notin @('userip','wlanacname','nasip','ssid','usermac') -or
            $fields.ContainsKey($parts[0])) { return $false }
        $fields[$parts[0]] = [Net.WebUtility]::UrlDecode($parts[1])
    }
    $address = $fields.userip -as [ipaddress]
    return $null -ne $address -and $address.AddressFamily -eq 'InterNetwork' -and
        $fields.userip -eq $address.ToString() -and (-not $Source -or $Source.Equals($address)) -and
        $fields.wlanacname -match '^[A-Za-z0-9_.-]{1,128}$' -and $fields.ssid -ceq $script:cmccSsid
}

function Get-CmccPortalUri {
    param([string]$Candidate, [uri]$Base, [switch]$Initial, [ipaddress]$Source)
    if (-not $Candidate -or $Candidate.Length -gt 4096) { return }
    $candidateText = [Net.WebUtility]::HtmlDecode($Candidate).Trim()
    if ($candidateText -match '[\x00-\x20\x7f"\\]') { return }
    $uri = $null
    if ($Base) { $parsed = [uri]::TryCreate($Base, $candidateText, [ref]$uri) }
    else { $parsed = [uri]::TryCreate($candidateText, [UriKind]::Absolute, [ref]$uri) }
    if ($parsed -and $Initial -and -not $Base -and (Test-CmccBrowserPortal $uri $Source)) { return $uri }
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
    $curlArgs = '-q --config - --silent --globoff --ipv4 --noproxy "*" --interface "{0}" --connect-timeout {1} --max-time {2} --max-filesize 65536 --proto =http,https --include --write-out "\nCMCC_TIMING %{{time_namelookup}} %{{time_connect}} %{{time_starttransfer}} %{{time_total}} %{{size_request}} %{{size_header}} %{{size_download}}"' -f $Source, $connectLimit, $TimeoutSec
    # The URL can contain provider parameters. Pass it by stdin so it stays out of the command line.
    $escapedUrl = $Uri.AbsoluteUri.Replace('\', '\\').Replace('"', '\"')
    $run = Invoke-CmccNative 'curl.exe' $curlArgs ($TimeoutSec + 2) ('url = "{0}"' -f $escapedUrl)
    $status = 0
    $location = ''
    $body = [string]$run.Text
    $timing = [regex]::Match($body, '\r?\nCMCC_TIMING ((?:[0-9]+(?:\.[0-9]+)? ?){7})\s*\z')
    $values = if ($timing.Success) { @($timing.Groups[1].Value.Trim() -split ' ' | ForEach-Object { [double]::Parse($_,[cultureinfo]::InvariantCulture) }) }
        else { @(0,0,0,0,0,0,0) }
    if ($timing.Success) { $body = $body.Substring(0,$timing.Index) }
    while ($body -match '^HTTP/\S+\s+(\d{3})[^\r\n]*\r?\n') {
        $status = [int]$Matches[1]
        $parts = $body -split '\r?\n\r?\n', 2
        $location = [regex]::Match($parts[0], '(?im)^Location:[ \t]*([^\r\n]+)').Groups[1].Value.Trim()
        $body = if ($parts.Count -eq 2) { $parts[1] } else { '' }
        if ($status -ge 200) { break }
    }
    [pscustomobject]@{
        ExitCode = $run.ExitCode; Status = $status; Location = $location; Body = $body; Ms = $run.Ms
        Dns = $(if ($values[0] -gt 0 -and -not $Uri.HostNameType.Equals([UriHostNameType]::IPv4)) { [math]::Round(1000*$values[0], 1) })
        Connect = $(if ($values[1] -gt 0) { [math]::Round(1000*($values[1]-$values[0]), 1) })
        FirstByte = $(if ($values[2] -gt 0) { [math]::Round(1000*$values[2], 1) })
        TotalTime = $(if ($values[3] -gt 0) { [math]::Round(1000*$values[3], 1) })
        Bytes = $(if ($timing.Success) { [long]($values[4]+$values[5]+$values[6]) })
    }
}

function Find-CmccPortal {
    param($Response, [ipaddress]$Source)
    if ($Response.Status -ge 300 -and $Response.Status -lt 400 -and $Response.Location) {
        $uri = Get-CmccPortalUri $Response.Location -Initial -Source $Source
        if ($uri) { return $uri }
    }
    if ($Response.ExitCode -in @(0, 63) -and $Response.Status -ge 200 -and $Response.Status -lt 400) {
        $body = [Net.WebUtility]::HtmlDecode($Response.Body)
        $pattern = '(?i)https?://(?:wlan\.jsyd139\.com|' + [regex]::Escape($script:cmccBrowserPortal) + ')(?=[:/?])[^\s"''<>\\]+'
        foreach ($link in [regex]::Matches($body, $pattern)) {
            $uri = Get-CmccPortalUri $link.Value -Initial -Source $Source
            if ($uri) { return $uri }
        }
    }
}

function Get-CmccProbeSample {
    param([string]$Target, $Response, [bool]$Verified)
    [pscustomobject]@{
        Target = $Target; Http = $Response.Status; Curl = $Response.ExitCode; Verified = $Verified; Ms = $Response.Ms
        Dns = $Response.Dns; Connect = $Response.Connect; FirstByte = $Response.FirstByte
        TotalTime = $Response.TotalTime; Bytes = $Response.Bytes
    }
}

function Get-CmccInternet {
    param([ipaddress]$Source, [int]$TimeoutSec = 3, [switch]$VerifyAll)
    $probes = @(
        @{ Label = 'Microsoft'; Url = $script:cmccMicrosoftProbe; Status = 200; Body = 'Microsoft Connect Test' }
        @{ Label = 'Huawei'; Url = 'http://connectivitycheck.platform.hicloud.com/generate_204'; Status = 204 }
        @{ Label = 'Google'; Url = 'http://connectivitycheck.gstatic.com/generate_204'; Status = 204 }
    )
    $results = @()
    $portal = $null
    $confirmed = 0
    $dnsFailures = 0
    $otherPortal = $false
    foreach ($probe in $probes) {
        $response = Invoke-CmccHttp $probe.Url $Source $TimeoutSec
        $verified = $response.ExitCode -eq 0 -and $response.Status -eq $probe.Status -and
            (-not $probe.Body -or $response.Body.Trim() -ceq $probe.Body)
        if ($verified) { $confirmed++ }
        if ($response.ExitCode -eq 6) { $dnsFailures++ }
        $results += Get-CmccProbeSample $probe.Label $response $verified
        $portal = Find-CmccPortal $response $Source
        if (-not $verified -and
            (($response.Status -in @(301,302,303,307,308) -and $response.Location) -or $response.Body -match '(?i)<input\b[^>]*type\s*=\s*["'']?password\b')) {
            $otherPortal = $true
        }
        if ($portal -or ($confirmed -ge 2 -and -not $VerifyAll)) { break }
    }
    if (-not $portal -and $confirmed -eq 0) {
        # A name-independent HTTP request can expose the provider portal when DNS is broken.
        $fallback = Invoke-CmccHttp 'http://1.1.1.1/' $Source ([math]::Min(3,$TimeoutSec))
        $portal = Find-CmccPortal $fallback $Source
        $results += Get-CmccProbeSample 'PortalFallback' $fallback $false
    }
    $status = if ($portal) { 'Portal' } elseif ($confirmed -ge 2) { 'Online' } elseif ($otherPortal) { 'UnsupportedPortal' } elseif ($confirmed -eq 1) { 'Partial' }
        elseif ($dnsFailures -eq $probes.Count) { 'DnsFailure' } else { 'InternetUnavailable' }
    [pscustomobject]@{ State = $status; Portal = $portal; Probes = $results }
}

function Invoke-CmccPortal {
    param([uri]$Uri, [ipaddress]$Source)
    if ($Uri.Authority -eq $script:cmccBrowserPortal) { return 'BrowserRequired' }
    $next = Get-CmccPortalUri $Uri.AbsoluteUri -Initial -Source $Source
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
            $entry = [pscustomobject]@{ Guid = [guid]$Matches[1]; Ssid = ''; Disconnected = $false; Signal = $null; Band = ''; Channel = $null; NegotiatedUp = $null; NegotiatedDown = $null }
            $entry
        } elseif ($entry -and $line -match '^\s*SSID\s*:\s*(.+)$') {
            $entry.Ssid = $Matches[1].Trim()
        } elseif ($entry -and $line -match '^\s*(?:State|状态)\s*:\s*(?:disconnected|已断开连接|已断开|断开连接|未连接)\s*$') {
            $entry.Disconnected = $true
        } elseif ($entry -and $line -match '^\s*(?:Signal|信号)\s*:\s*(\d{1,3})\s*%') {
            $entry.Signal = [Math]::Min(100,[int]$Matches[1])
        } elseif ($entry -and $line -match '^\s*(?:Band|频段|波段)\s*:\s*(.+)$') {
            $entry.Band = $Matches[1].Trim()
        } elseif ($entry -and $line -match '^\s*(?:Channel|信道|通道)\s*:\s*(\d+)$') {
            $entry.Channel = [int]$Matches[1]
        } elseif ($entry -and $line -match '^\s*(Receive rate|Transmit rate|接收速率|传输速率|发送速率)\s*\([^)]*\)\s*:\s*(\d+(?:[.,]\d+)?)\s*$') {
            $speed = [double]::Parse($Matches[2].Replace(',','.'), [cultureinfo]::InvariantCulture)
            if ($Matches[1] -match 'Receive|接收') { $entry.NegotiatedDown = $speed }
            else { $entry.NegotiatedUp = $speed }
        }
    }
}

function Get-CmccLink {
    $wlan = Invoke-CmccNative 'netsh.exe' 'wlan show interfaces' 5
    $state = [pscustomobject]@{ State = 'LinkUnknown'; Detail = ''; Name = ''; Source = $null; Dhcp = $false; Alternate = $false; Wlan = $null }
    if ($wlan.ExitCode -ne 0) { if ($script:cmccPortable) { return Get-CmccGenericLink @() }; return $state }
    $interfaces = @(ConvertFrom-CmccWlan $wlan.Text)
    if (-not $script:cmccAdapterPinned) {
        if ($script:cmccPortable -and $script:cmccSsid -eq 'CMCC-EDU') {
            $known = @($interfaces | Where-Object {$_.Ssid -match '^CMCC[-_ ]EDU(?:[-_ ].+)?$' -and $_.Ssid -match '^[^"\x00-\x1f]{1,32}$'})
            if ($known.Count -eq 1) { $script:cmccSsid = $known[0].Ssid }
        }
        $associated = @($interfaces | Where-Object Ssid -eq $script:cmccSsid)
        if ($associated.Count -eq 1) { $script:cmccAdapterGuid = $associated[0].Guid }
        elseif ($interfaces.Count -eq 1) { $script:cmccAdapterGuid = $interfaces[0].Guid }
        else { $script:cmccAdapterGuid = [guid]::Empty }
    }
    $campus = $interfaces | Where-Object Guid -eq $script:cmccAdapterGuid | Select-Object -First 1
    $state.Wlan = $campus
    $state.Alternate = [bool]($interfaces | Where-Object { $_.Ssid -and $_.Ssid -ne $script:cmccSsid })
    if (-not $campus) { if ($script:cmccPortable) { return Get-CmccGenericLink $interfaces }; return $state }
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
    if ($campus.Ssid -and $campus.Ssid -ne $script:cmccSsid) { if ($script:cmccPortable) { return Get-CmccGenericLink $interfaces }; $state.State = 'OtherWifi'; return $state }
    if ($campus.Disconnected) {
        if ($script:cmccPortable) {
            $generic = Get-CmccGenericLink $interfaces
            if ($generic.Source) { return $generic }
        }
        $state.State = 'WifiDisconnected'; return $state
    }
    if ($campus.Ssid -ne $script:cmccSsid) { return $state }

    $ipconfig = Get-NetIPConfiguration -InterfaceIndex $adapter.ifIndex -ErrorAction Stop
    $address = $ipconfig.IPv4Address | Where-Object {
        $_.AddressState -eq 'Preferred' -and $_.IPAddress -notlike '169.254.*' -and $_.IPAddress -notlike '127.*' -and $_.IPAddress -ne '0.0.0.0'
    } | Select-Object -First 1
    $gateway = $ipconfig.IPv4DefaultGateway | Where-Object { $_.NextHop -and $_.NextHop -ne '0.0.0.0' }
    if (-not $address -or -not $gateway) {
        $state.State = 'NoIPv4'
        $state.Detail = if (-not $address) { 'MissingAddress' } else { 'MissingGateway' }
        $state.Dhcp = $ipconfig.NetIPv4Interface.Dhcp -eq 'Enabled'
        return $state
    }
    $state.State = 'Associated'
    $state.Source = [ipaddress]$address.IPAddress
    $state
}

function Get-CmccGenericLink {
    param($WlanInterfaces)
    $result = [pscustomobject]@{State='LinkOffline'; Detail=''; Name=''; Source=$null; Dhcp=$false; Alternate=$true; Wlan=$null; AdapterGuid=[guid]::Empty}
    $physical = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object Status -eq 'Up')
    $ports = @(Get-NetIPConfiguration -ErrorAction SilentlyContinue | Where-Object {
        $_.InterfaceIndex -in $physical.ifIndex -and $_.IPv4DefaultGateway
    } | Sort-Object {$_.NetIPv4Interface.InterfaceMetric})
    foreach ($port in $ports) {
        $address = $port.IPv4Address | Where-Object {
            $_.AddressState -eq 'Preferred' -and $_.IPAddress -notlike '169.254.*' -and $_.IPAddress -notlike '127.*' -and $_.IPAddress -ne '0.0.0.0'
        } | Select-Object -First 1
        if (-not $address) { continue }
        $adapter = $physical | Where-Object ifIndex -eq $port.InterfaceIndex | Select-Object -First 1
        $result.Source = [ipaddress]$address.IPAddress
        $result.AdapterGuid = $adapter.InterfaceGuid -as [guid]
        $result.Name = $adapter.Name
        $result.Wlan = $WlanInterfaces | Where-Object Guid -eq $result.AdapterGuid | Select-Object -First 1
        $result.State = if ($result.Wlan -or [string]$adapter.NdisPhysicalMedium -match '802\.11|Wireless') { 'OtherWifi' } else { 'OtherNetwork' }
        return $result
    }
    $result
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
    param($Policy, [string]$Status, [datetime]$Now, [bool]$Dhcp, [bool]$Defer, [int]$ConfirmCount = 2)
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
    if ($Defer -or $Policy.Count -lt $ConfirmCount) { return }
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
        try {
            $text=$reader.ReadToEnd()
            if($script:cmccJsonDateStrings){$text|ConvertFrom-Json -DateKind String -ErrorAction Stop}
            else{$text|ConvertFrom-Json -ErrorAction Stop}
        }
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
    try {
        if ($Component -eq 'monitor' -and [IO.File]::Exists($path) -and ([IO.FileInfo]::new($path)).Length -ge 2MB) {
            $base = [IO.Path]::GetFileNameWithoutExtension($path)
            $part = 1
            $target = Join-Path $Directory "$base-part-$part.jsonl"
            while ([IO.File]::Exists($target)) { $part++; $target = Join-Path $Directory "$base-part-$part.jsonl" }
            [IO.File]::Move($path,$target)
        }
        $entry = [ordered]@{ Time=$date.ToString('o'); Component=$Component; Pid=$PID; Event=$Event; Data=$Data
            Dataset = $(if ($script:cmccDataset) { $script:cmccDataset } else { 'Production' }) }
        [IO.File]::AppendAllText($path, (($entry | ConvertTo-Json -Depth 6 -Compress) + [Environment]::NewLine), $script:cmccEncoding)
    } catch [IO.IOException] {} catch [UnauthorizedAccessException] {}
}
