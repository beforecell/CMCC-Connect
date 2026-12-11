param(
    [string]$ProjectPath = (Split-Path $PSScriptRoot -Parent),
    [string]$BuildPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'build')
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Deployment.ps1')
$root = Join-Path $env:LOCALAPPDATA 'CMCCConnect'
$startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'Start-CMCCDaemon.vbs'
$runtime = Join-Path $root 'runtime'
$null = [IO.Directory]::CreateDirectory($runtime)
$app = Join-Path $root 'App\1.0.0'
$binary = Join-Path $BuildPath 'CMCC Connect.exe'
if (-not (Test-Path -LiteralPath $binary -PathType Leaf)) { throw 'Build.ps1 must be run before installing.' }
$backend = Join-Path $ProjectPath 'Backend'
foreach ($leaf in $script:CmccProjectFiles) {
    $path = Join-Path $backend $leaf
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing project file $leaf." }
    if ($leaf -like '*.ps1') {
        $tokens=$null; $issues=$null
        [void][Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$issues)
        if ($issues.Count) { throw "Backend parse failed for $leaf." }
    }
}
$task = Get-CmccExistingTask $root
if (-not $task) { throw 'The existing CMCC scheduled task is required for this upgrade.' }
$guard = [IO.File]::Open((Join-Path $runtime 'desktop-deploy.lock'),'OpenOrCreate','ReadWrite','None')
$backup = Join-Path $root ('Archive\Desktop-1.0.0-{0:yyyyMMdd-HHmmss}' -f (Get-Date))
$original = @(Get-CmccWorker $root)
$changed = $false
try {
    Save-CmccDeployment $root $backup $startup
    $null = [IO.Directory]::CreateDirectory($app)
    Set-CmccFile $binary (Join-Path $app 'CMCC Connect.exe')
    Set-CmccFile "$binary.config" (Join-Path $app 'CMCC Connect.exe.config')

    $changed = $true
    # Install dependencies before the scheduled entry points. Keep the existing task enabled
    # so an interrupted installer cannot leave the computer without supervision.
    $order = @('settings.schema.json','Cmcc-DesktopBackend.ps1','Cmcc-Network.ps1') +
        @($script:CmccProjectFiles | Where-Object { $_ -notin @('settings.schema.json','Cmcc-DesktopBackend.ps1','Cmcc-Network.ps1','CMCC-Watchdog.ps1') }) +
        @('CMCC-Watchdog.ps1')
    foreach ($leaf in $order) { Set-CmccFile (Join-Path $backend $leaf) (Join-Path $root $leaf) }
    Set-CmccFile (Join-Path $backend 'Start-CMCCDaemon.vbs') $startup
    . (Join-Path $root 'Cmcc-Network.ps1')
    if ($original.Count -eq 1) {
        Write-CmccRuntime (Join-Path $runtime 'maintenance-stop.json') @{ Pid=$original[0].ProcessId; AtUtc=[datetime]::UtcNow.ToString('o'); Kind='Upgrade' }
    }
    Stop-CmccWorker $root
    Enable-ScheduledTask -TaskName $script:CmccTask | Out-Null
    Start-ScheduledTask -TaskName $script:CmccTask

    . (Join-Path $root 'Cmcc-Network.ps1')
    $deadline = [datetime]::UtcNow.AddSeconds(40)
    $seen = $null
    do {
        $heart = Read-CmccRuntime (Join-Path $runtime 'heartbeat.json')
        $snapshot = Read-CmccRuntime (Join-Path $runtime 'current.json')
        if ($heart.Pid -and $heart.Pid -notin $original.ProcessId -and $snapshot.Sample.Pid -eq $heart.Pid -and
            $snapshot.Sample.Source -eq 'Production' -and $snapshot.Sample.State -eq 'Online') { $seen=$snapshot; break }
        Start-Sleep -Milliseconds 500
    } while ([datetime]::UtcNow -lt $deadline)
    if (-not $seen) { throw 'New backend did not prove live internet reachability. Automatic rollback follows.' }

    $record = [ordered]@{ Version='1.0.0'; At=(Get-Date).ToString('o'); Backup=$backup; Executable=(Join-Path $app 'CMCC Connect.exe'); Pid=$heart.Pid; Internet=$seen.Sample.State }
    Write-CmccRuntime (Join-Path $root 'desktop-install.json') $record
    $record | ConvertTo-Json
} catch {
    if ($changed) { Restore-CmccDeployment $root $backup $startup }
    throw
} finally { $guard.Dispose() }
