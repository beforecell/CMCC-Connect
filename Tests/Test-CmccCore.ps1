param([string]$ModulePath = (Join-Path $PSScriptRoot 'Cmcc-Network.ps1'))

$ErrorActionPreference = 'Stop'
. $ModulePath
$results = [Collections.Generic.List[object]]::new()
function Test-CmccCase {
    param([string]$Name, [scriptblock]$Check)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    try {
        $detail = & $Check
        $results.Add([pscustomobject]@{ Case = $Name; Passed = $true; TestMs = $timer.ElapsedMilliseconds; Result = ($detail -join ', ') })
    } catch {
        $results.Add([pscustomobject]@{ Case = $Name; Passed = $false; TestMs = $timer.ElapsedMilliseconds; Result = $_.Exception.Message })
    }
}
function Assert-Cmcc {
    param([bool]$Condition, [string]$Problem)
    if (-not $Condition) { throw $Problem }
}
function New-Reply {
    param([int]$Http, [string]$Body = '', [string]$Location = '', [int]$Curl = 0)
    [pscustomobject]@{ ExitCode = $Curl; Status = $Http; Location = $Location; Body = $Body; Ms = 0 }
}

$script:testSource = [ipaddress]'192.0.2.11'
$script:samplePortal = 'http://wlan.jsyd139.com/?wlanuserip=192.0.2.11&sample=fixture'
$script:replies = @{}
$script:calls = [Collections.Generic.List[string]]::new()
function Invoke-CmccHttp {
    param([uri]$Uri, [ipaddress]$Source, [int]$TimeoutSec)
    Assert-Cmcc ($Source.Equals($script:testSource)) 'Source binding was lost'
    $script:calls.Add($Uri.Host + $Uri.AbsolutePath)
    $key = $Uri.Host + $Uri.AbsolutePath
    if ($script:replies.ContainsKey($key)) { return $script:replies[$key] }
    New-Reply 0 -Curl 28
}
$msKey = 'www.msftconnecttest.com/connecttest.txt'
$hwKey = 'connectivitycheck.platform.hicloud.com/generate_204'
$ggKey = 'connectivitycheck.gstatic.com/generate_204'
$ipKey = '1.1.1.1/'
$campusKey = 'wlan.jsyd139.com/'
$t0 = [datetime]'2026-12-10T01:35:00Z'

Test-CmccCase 'Normal WLAN and two external signatures' {
    $script:replies = @{ $msKey = (New-Reply 200 'Microsoft Connect Test'); $hwKey = (New-Reply 204) }
    $check = Get-CmccInternet $script:testSource
    Assert-Cmcc ($check.State -eq 'Online' -and $check.Probes.Count -eq 2) 'Online signature mismatch'
    'Two signatures, third probe skipped'
}
Test-CmccCase 'One target unavailable and alternate targets verify connectivity' {
    $script:replies = @{ $msKey = (New-Reply 0 -Curl 6); $hwKey = (New-Reply 204); $ggKey = (New-Reply 204) }
    $check = Get-CmccInternet $script:testSource
    Assert-Cmcc ($check.State -eq 'Online' -and $check.Probes.Count -eq 3) 'Ignored redundant probes'
    $script:replies = @{ $hwKey = (New-Reply 204) }
    $check = Get-CmccInternet $script:testSource
    Assert-Cmcc ($check.State -eq 'Partial' -and -not $check.Portal) 'Single endpoint incorrectly implied a general outage or full connectivity'
    'Two of three online, one of three partial'
}
Test-CmccCase 'Short Wi-Fi loss and stable Wi-Fi reconnect' {
    $policy = New-CmccRecoveryState
    Assert-Cmcc (-not (Get-CmccRecoveryAction $policy 'WifiDisconnected' $t0 $false $false)) 'Transient drop caused reconnect'
    Assert-Cmcc (-not (Get-CmccRecoveryAction $policy 'Online' ($t0.AddSeconds(3)) $false $false)) 'Recovery caused reconnect'
    $start = $t0.AddSeconds(20)
    $null = Get-CmccRecoveryAction $policy 'WifiDisconnected' $start $false $false
    Assert-Cmcc (-not (Get-CmccRecoveryAction $policy 'WifiDisconnected' ($start.AddSeconds(6)) $false $true)) 'User network change was overridden'
    Assert-Cmcc ((Get-CmccRecoveryAction $policy 'WifiDisconnected' ($start.AddSeconds(7)) $false $false) -eq 'Wifi') 'Stable drop never requested reconnect'
    Assert-Cmcc (-not (Get-CmccRecoveryAction $policy 'WifiDisconnected' ($start.AddSeconds(12)) $false $false)) 'Reconnect backoff failed'
    'Transient restored at +3 s, sustained request at +7 s simulated'
}
Test-CmccCase 'Associated Wi-Fi with missing IPv4 default route' {
    $policy = New-CmccRecoveryState
    $null = Get-CmccRecoveryAction $policy 'NoIPv4' $t0 $true $false
    Assert-Cmcc (-not (Get-CmccRecoveryAction $policy 'NoIPv4' ($t0.AddSeconds(11)) $true $false)) 'DHCP started before grace period'
    Assert-Cmcc (-not (Get-CmccRecoveryAction $policy 'NoIPv4' ($t0.AddSeconds(12)) $false $false)) 'Attempted renewal with static addressing'
    Assert-Cmcc ((Get-CmccRecoveryAction $policy 'NoIPv4' ($t0.AddSeconds(12)) $true $false) -eq 'Dhcp') 'DHCP renewal not requested'
    Assert-Cmcc (-not (Get-CmccRecoveryAction $policy 'NoIPv4' ($t0.AddSeconds(40)) $true $false)) 'DHCP throttling failed'
    'Renewal requested at +12 s, simulated'
}
Test-CmccCase 'Associated Wi-Fi without Internet or known portal' {
    $script:replies = @{ $msKey = (New-Reply 200 'Unexpected page'); $hwKey = (New-Reply 0 -Curl 28); $ggKey = (New-Reply 502) }
    $check = Get-CmccInternet $script:testSource
    Assert-Cmcc ($check.State -eq 'InternetUnavailable' -and -not $check.Portal) 'Unverified response accepted'
    $policy = New-CmccRecoveryState
    $null = Get-CmccRecoveryAction $policy $check.State $t0 $false $false
    Assert-Cmcc (-not (Get-CmccRecoveryAction $policy $check.State ($t0.AddSeconds(40)) $false $false)) 'An unknown upstream failure would change the link'
    'No destructive action on an unidentified upstream outage'
}
Test-CmccCase 'DNS failures with and without a directly discoverable portal' {
    $dns = New-Reply 0 -Curl 6
    $script:replies = @{ $msKey = $dns; $hwKey = $dns; $ggKey = $dns }
    $check = Get-CmccInternet $script:testSource
    Assert-Cmcc ($check.State -eq 'DnsFailure' -and $check.Probes.Count -eq 4) 'DNS failure not distinguished'
    $script:replies[$ipKey] = New-Reply 302 -Location $script:samplePortal
    Assert-Cmcc ((Get-CmccInternet $script:testSource).State -eq 'Portal') 'DNS-independent portal detection failed'
    'Both classifications verified'
}
Test-CmccCase 'A third-node portal prevents verification even when two signatures pass' {
    $script:replies = @{ $msKey=(New-Reply 200 'Microsoft Connect Test');$hwKey=(New-Reply 204);$ggKey=(New-Reply 302 -Location $script:samplePortal) }
    $normal=Get-CmccInternet $script:testSource
    $confirmation=Get-CmccInternet $script:testSource -VerifyAll
    Assert-Cmcc ($normal.State -eq 'Online' -and $confirmation.State -eq 'Portal' -and $confirmation.Probes.Count -eq 3) 'Portal was ignored during recovery verification'
    'Verification stage checked all three nodes and honoured captive portal evidence'
}
Test-CmccCase 'Captive portal, legitimate silent attempt and fresh connectivity proof' {
    $script:replies = @{ $msKey = (New-Reply 302 -Location $script:samplePortal); $hwKey = (New-Reply 204); $ggKey = (New-Reply 204) }
    $script:calls.Clear()
    $check = Get-CmccInternet $script:testSource
    Assert-Cmcc ($check.State -eq 'Portal' -and $script:calls.Count -eq 1) 'Portal masked by a reachability probe'
    $policy = New-CmccRecoveryState
    Assert-Cmcc (-not (Get-CmccRecoveryAction $policy $check.State $t0 $false $false)) 'Portal action on one sample'
    Assert-Cmcc ((Get-CmccRecoveryAction $policy $check.State ($t0.AddSeconds(6)) $false $false) -eq 'Portal') 'No retry for confirmed portal'
    $script:replies[$campusKey] = New-Reply 302 -Location '/welcome'
    $script:replies['wlan.jsyd139.com/welcome'] = New-Reply 200 '下线'
    Assert-Cmcc ((Invoke-CmccPortal $check.Portal $script:testSource) -eq 'PortalResponse') 'Legitimate flow did not reach the portal'
    Assert-Cmcc ((Get-CmccInternet $script:testSource).State -eq 'Portal') 'Portal text falsely confirmed recovery'
    $script:replies[$msKey] = New-Reply 200 'Microsoft Connect Test'
    Assert-Cmcc ((Get-CmccInternet $script:testSource).State -eq 'Online') 'Fresh probes did not verify recovery'
    'Attempt at +6 s, verified at the next sample, simulated'
}
Test-CmccCase 'IP portal, source binding, HTML link and browser-only policy' {
    $uri = 'http://36.212.17.85:10551/?userip=192.0.2.11&wlanacname=fixture&nasip=192.0.2.9&ssid=CMCC-EDU&usermac=fixture'
    $script:replies = @{ $msKey = (New-Reply 0 -Curl 28); $hwKey = (New-Reply 302 -Location $uri) }
    $script:calls.Clear()
    $check = Get-CmccInternet $script:testSource
    Assert-Cmcc ($check.State -eq 'Portal' -and (Test-CmccBrowserPortal $check.Portal $script:testSource)) 'IP login redirect missed'
    Assert-Cmcc ((Invoke-CmccPortal $check.Portal $script:testSource) -eq 'BrowserRequired' -and $script:calls.Count -eq 2) 'New portal received a silent request'
    $html = '<a href="' + $uri.Replace('&','&amp;') + '#/">login</a>'
    Assert-Cmcc ([bool](Find-CmccPortal (New-Reply 200 $html) $script:testSource)) 'IP portal HTML link missed'
    foreach ($bad in @($uri.Replace(':10551',':10552'), $uri.Replace('36.212.17.85','192.0.2.2'),
        $uri.Replace('192.0.2.11','192.0.2.12'), $uri.Replace('CMCC-EDU','OtherWiFi'),
        $uri.Replace('/?','/logout?'), ($uri+'#/success'), ($uri+'#/devices'), ($uri+'&action=logout'),
        ($uri+'&userip=192.0.2.11'), $uri.Replace('http://','http://user@'))) {
        Assert-Cmcc (-not (Find-CmccPortal (New-Reply 302 -Location $bad) $script:testSource)) 'Non-login redirect accepted'
    }
    $script:replies = @{ $msKey = (New-Reply 302 -Location 'https://example.invalid/login') }
    $unknown = Get-CmccInternet $script:testSource
    Assert-Cmcc ($unknown.State -eq 'UnsupportedPortal' -and -not $unknown.Portal) 'Unknown portal should be manual only'
    'Recognized login only, rejected mismatched and management routes'
}
Test-CmccCase 'Interactive authentication and redirect restrictions' {
    foreach ($bad in @('http://wlan.jsyd139.com.evil.invalid/?wlanuserip=x','http://wlan.jsyd139.com@bad.invalid/?wlanuserip=x',
                       'ftp://wlan.jsyd139.com/?wlanuserip=x','http://wlan.jsyd139.com:1234/?wlanuserip=x',
                       'http://wlan.jsyd139.com/?wlanuserip=x&action=logout','http://wlan.jsyd139.com/logout?wlanuserip=x')) {
        Assert-Cmcc (-not (Get-CmccPortalUri $bad -Initial)) 'Disallowed URL was accepted'
    }
    $script:replies = @{ $campusKey = (New-Reply 302 -Location 'https://outside.invalid/?key=fixture') }
    $script:calls.Clear()
    Assert-Cmcc ((Invoke-CmccPortal $script:samplePortal $script:testSource) -eq 'RedirectStopped' -and $script:calls.Count -eq 1) 'Cross-host redirect was followed'
    $html = '<a href="' + $script:samplePortal.Replace('&', '&amp;') + '">Sign in</a>'
    Assert-Cmcc ((Find-CmccPortal (New-Reply 200 $html)).Host -eq 'wlan.jsyd139.com') 'HTML embedded portal not captured'
    $script:replies = @{ $campusKey = (New-Reply 200 '<input type="password">') }
    Assert-Cmcc ((Invoke-CmccPortal $script:samplePortal $script:testSource) -eq 'InteractiveForm') 'Password form did not stop silent attempts'
    $policy = New-CmccRecoveryState
    $null = Get-CmccRecoveryAction $policy 'Portal' $t0 $false $false
    $policy.InteractiveRequired = $true
    Assert-Cmcc (-not (Get-CmccRecoveryAction $policy 'Portal' ($t0.AddMinutes(5)) $false $false)) 'Interactive portal retried automatically'
    'Form and cross-host follow restrictions verified'
}
Test-CmccCase 'Unknown and multi-adapter WLAN data remain distinct' {
    $mixed = @"
    GUID : 00000000-0000-0000-0000-000000000000
    State : disconnected
    GUID : 36c67955-0b15-4a39-9028-84d792ca8c3d
    SSID : OtherNetwork
    AP BSSID : 00:00:00:00:00:00
"@
    $parsed = @(ConvertFrom-CmccWlan $mixed)
    Assert-Cmcc ($parsed.Count -eq 2 -and $parsed[0].Disconnected -and -not $parsed[0].Ssid -and $parsed[1].Ssid -eq 'OtherNetwork') 'WLAN parsing conflated two adapters'
    Assert-Cmcc (-not @(ConvertFrom-CmccWlan 'Permission denied').Count) 'Unknown WLAN result treated as disconnection'
    'Unknown data suppresses reconnection'
}
Test-CmccCase 'Native command time limit' {
    $result = Invoke-CmccNative 'ping.exe' '-n 15 127.0.0.1' 1
    Assert-Cmcc ($result.ExitCode -eq -1 -and $result.Ms -lt 2500) 'Native timeout missed'
    ('Loopback process stopped after {0} ms' -f $result.Ms)
}
$results | ConvertTo-Json -Depth 4
if ($results.Passed -contains $false) { exit 1 }
