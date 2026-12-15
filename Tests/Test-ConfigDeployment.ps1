param([Parameter(Mandatory)][string]$ResultPath)
$ErrorActionPreference='Stop'
$base=Split-Path $PSScriptRoot -Parent
$source=Join-Path $base 'Backend'
. (Join-Path $source 'Cmcc-Network.ps1')
. (Join-Path $source 'Cmcc-DesktopBackend.ps1')
. (Join-Path $base 'Scripts\Deployment.ps1')
$fixture=Join-Path (Split-Path $ResultPath -Parent) ('settings-fixture-' + [guid]::NewGuid().ToString('N'))
$root=Join-Path $fixture 'project'
$null=[IO.Directory]::CreateDirectory($root)
$startup=Join-Path $fixture 'autostart-fixture.vbs'
$configPath=Join-Path $root 'config.json'
$original=[pscustomobject](New-CmccConfig)
$cases=[ordered]@{}
$initial=Read-CmccConfig $root -Repair
$cases.DefaultRecoveryEnabled=$initial.Value.AutoRecover -and -not $initial.Value.RayRecover
$original.NormalSec=45
Write-CmccRuntime $configPath $original
$cases.AcceptedNewInterval=(Read-CmccConfig $root -Repair).Value.NormalSec -eq 45
[IO.File]::WriteAllText($configPath,'{broken')
$recovered=Read-CmccConfig $root -Repair
$cases.CorruptFileRestored=($recovered.State -eq 'Recovered' -and (Read-CmccRuntime $configPath).NormalSec -eq 45)
$original.WatchdogSec=61
Write-CmccRuntime $configPath $original
$cases.InvalidWatchdogStepRejected=(Read-CmccConfig $root -Repair).State -eq 'Recovered'
$original=(Read-CmccConfig $root).Value
$marker=Join-Path $root 'service.enabled'
[IO.File]::WriteAllText($marker,'Enabled')
$now=[datetime]::UtcNow
$original.PauseUntilUtc=$now.AddMinutes(10).ToString('o')
$cases.PauseDisablesActionsOnly=(-not (Test-CmccAutoRecover $original $now)) -and (Test-CmccAutoRecover $original $now.AddMinutes(11))
$legacy=[ordered]@{Version=1}
foreach($field in $script:cmccSchema.Fields){if($field.Key -notin @('Revision','Monitoring','Unattended')){$legacy[$field.Key]=$field.Default}}
[IO.File]::Delete($marker)
$migrated=Convert-CmccConfigV1 ([pscustomobject]$legacy) $root
$cases.OldMarkerOffPreserved=($migrated.Version -eq 2 -and (Get-CmccOperatingMode $migrated) -eq 'MonitorOnly')
$migrated.PauseUntilUtc=$now.AddMinutes(10).ToString('o')
$cases.PauseNeverReenablesPermanentOff=(Get-CmccOperatingMode $migrated $now.AddMinutes(30)) -eq 'MonitorOnly'
$migrated.Monitoring=$false
$cases.StopOverridesRecovery=(Get-CmccOperatingMode $migrated) -eq 'Stopped'
$policyPath=Join-Path $root 'portal-unit.json'
$portal=Get-CmccPortalLedger $policyPath
$cases.PortalAttemptPersists=(Start-CmccPortalAttempt $policyPath $portal $now) -and
    -not (Test-CmccPortalDue (Get-CmccPortalLedger $policyPath) $now.AddSeconds(5))
$portal.Mode='Interactive'
Write-CmccRuntime $policyPath $portal
$cases.InteractiveSurvivesReload=-not (Test-CmccPortalDue (Get-CmccPortalLedger $policyPath) $now.AddHours(6))
$cases.NoBrowserBeforePortalResponse = -not (Test-CmccBrowserDue $portal $now)
$portal.Last='InteractiveForm'
function Open-CmccBrowser { param([switch]$Simulation) if (-not $Simulation) { throw 'Expected isolated handoff' } }
$browserPath = Join-Path $root 'browser-only.json'
$newPortal = Get-CmccPortalLedger $browserPath
$cases.BrowserFirstWithoutSilentGet = (Request-CmccBrowser $browserPath $newPortal $now -Simulation -BrowserOnly) -eq 'BrowserDispatched'
$restored = Get-CmccPortalLedger $browserPath
$cases.BrowserFirstPersists = $restored.Attempts -eq 0 -and $restored.BrowserAttempts -eq 1 -and
    -not (Test-CmccBrowserDue $restored $now.AddHours(2) -BrowserOnly) -and -not (Test-CmccPortalDue $restored $now)
$restored.BrowserResult = 'BrowserRequested'
Write-CmccRuntime $browserPath $restored
$interrupted = Get-CmccPortalLedger $browserPath
$cases.InterruptedBrowserBackoff = -not (Test-CmccBrowserDue $interrupted $now.AddSeconds(59) -BrowserOnly) -and
    (Test-CmccBrowserDue $interrupted $now.AddSeconds(60) -BrowserOnly)
$cases.InterruptedBrowserRetry = (Request-CmccBrowser $browserPath $interrupted $now.AddSeconds(61) -BrowserOnly -Simulation) -eq 'BrowserDispatched'
$cases.InterruptedBrowserBound = $interrupted.BrowserAttempts -eq 2 -and -not (Test-CmccBrowserDue $interrupted $now.AddDays(1) -BrowserOnly)
$cases.InteractiveCanOpenOnce = (Request-CmccBrowser $policyPath $portal $now -Simulation) -eq 'BrowserDispatched'
$portal = Get-CmccPortalLedger $policyPath
$cases.InteractiveNeverReopens = -not (Test-CmccBrowserDue $portal $now.AddHours(6))
$portal.Mode='Exhausted'
$portal.Last='PortalResponse'
$portal.Attempts=4
$cases.NoRepeatBeforeCooldown = -not (Test-CmccBrowserDue $portal $now.AddMinutes(14))
$cases.ExhaustedBrowserRetry = (Request-CmccBrowser $policyPath $portal $now.AddMinutes(15) -Simulation) -eq 'BrowserDispatched'
$cases.BrowserLimitSurvivesRestart = -not (Test-CmccBrowserDue (Get-CmccPortalLedger $policyPath) $now.AddDays(1))
$legacyPortal = [pscustomobject]@{Mode='Exhausted'; Last='PortalResponse'; Attempts=4; NextUtc=''; UpdatedAt=''}
$cases.OldExhaustedLedgerCanRecover = Test-CmccBrowserDue $legacyPortal $now
function Open-CmccBrowser { param([switch]$Simulation) throw 'Simulated Windows association failure' }
$cases.LaunchFailureRecorded = (Request-CmccBrowser $policyPath $legacyPortal $now -Simulation) -eq 'BrowserFailed'
$cases.LaunchFailureBackoff = -not (Test-CmccBrowserDue $legacyPortal $now.AddSeconds(59)) -and
    (Test-CmccBrowserDue $legacyPortal $now.AddSeconds(60))

$main=Join-Path $root 'CMCC-Daemon.ps1'
$new=Join-Path $root 'Open-CmccPortal.ps1'
[IO.File]::WriteAllText($main,'old fixture')
[IO.File]::WriteAllText($startup,'old startup fixture')
$backup=Join-Path $fixture 'backup'
Save-CmccDeployment $root $backup $startup -Fixture
try {
    [IO.File]::WriteAllText($main,'replaced fixture')
    [IO.File]::WriteAllText($new,'new fixture')
    [IO.File]::WriteAllText($startup,'new startup fixture')
    throw [Management.Automation.RuntimeException]::new('Injected deployment failure')
} catch [Management.Automation.RuntimeException] {
    Restore-CmccDeployment $root $backup $startup -Fixture
}
$cases.DeploymentFailureRestoresFiles=([IO.File]::ReadAllText($main) -eq 'old fixture' -and
    [IO.File]::ReadAllText($startup) -eq 'old startup fixture' -and -not [IO.File]::Exists($new) -and (Read-CmccConfig $root).Value.NormalSec -eq 45)
Write-CmccRuntime $ResultPath $cases
$cases
if($cases.Values -contains $false){exit 1}
