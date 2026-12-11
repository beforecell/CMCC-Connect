$script:CmccTask = 'CMCCConnect Watchdog'
$script:CmccProjectFiles = @(
    'Cmcc-Network.ps1','Cmcc-DesktopBackend.ps1','CMCC-Daemon.ps1','CMCC-Watchdog.ps1',
    'Connect-CMCC.ps1','Toggle-CMCCDaemon.ps1','Open-CmccPortal.ps1','Start-CMCCDaemon.vbs','settings.schema.json'
)
$script:CmccConfigFiles = @('config.json','config.good.json')
$script:CmccLegacy = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Set-CmccFile {
    param([string]$Source, [string]$Target)
    $next = "$Target.$PID.upgrade"
    try {
        Copy-Item -LiteralPath $Source -Destination $next -ErrorAction Stop
        if ([IO.File]::Exists($Target)) { [IO.File]::Replace($next,$Target,[NullString]::Value) }
        else { [IO.File]::Move($next,$Target) }
    } finally { if ([IO.File]::Exists($next)) { [IO.File]::Delete($next) } }
}

function Get-CmccWorker {
    param([string]$Root)
    $scriptFile = Join-Path $Root 'CMCC-Daemon.ps1'
    $match = '(?i)(?:^|\s)-File\s+(?:"{0}"|{0})(?:\s|$)' -f [regex]::Escape($scriptFile)
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -OperationTimeoutSec 5 |
        Where-Object { $_.CommandLine -match $match -and $_.CommandLine -notmatch '(?:^|\s)-ObserveOnly(?:\s|$)' }
}

function Stop-CmccWorker {
    param([string]$Root)
    foreach ($worker in @(Get-CmccWorker $Root)) {
        $process = Get-Process -Id $worker.ProcessId -ErrorAction SilentlyContinue
        if ($process -and [math]::Abs(($process.StartTime-$worker.CreationDate).TotalMilliseconds) -lt 1) {
            Stop-Process -InputObject $process -ErrorAction Stop
            if (-not $process.WaitForExit(3500)) { throw 'CMCC monitor did not exit in time.' }
        }
    }
}

function Get-CmccExistingTask {
    param([string]$Root)
    $task = Get-ScheduledTask -TaskName $script:CmccTask -ErrorAction SilentlyContinue
    if ($task -and ($task.Actions.Count -ne 1 -or $task.Actions[0].Arguments -notlike ('*"{0}"*' -f (Join-Path $Root 'CMCC-Watchdog.ps1')))) {
        throw 'The existing scheduled task action does not belong to CMCC Connect.'
    }
    $task
}

function Start-CmccWorkerTask {
    param([string]$Root)
    $task = Get-CmccExistingTask $Root
    if ($task -and $task.State -ne 'Disabled') {
        Start-ScheduledTask -TaskName $script:CmccTask
        return
    }
    $scriptFile = Join-Path $Root 'Start-CMCCDaemon.vbs'
    if (Test-Path -LiteralPath $scriptFile) {
        Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\wscript.exe') -ArgumentList ('"{0}"' -f $scriptFile) -WindowStyle Hidden
    }
}

function Save-CmccDeployment {
    param([string]$Root, [string]$Backup, [string]$Startup, [switch]$Fixture)
    if (Test-Path -LiteralPath $Backup) { throw 'Backup location already exists.' }
    $null = [IO.Directory]::CreateDirectory($Backup)
    $files = @($script:CmccProjectFiles + $script:CmccConfigFiles)
    $had = @(foreach ($leaf in $files) {
        $path = Join-Path $Root $leaf
        if ([IO.File]::Exists($path)) {
            Copy-Item -LiteralPath $path -Destination (Join-Path $Backup $leaf)
            $leaf
        }
    })
    $hadStartup = [IO.File]::Exists($Startup)
    if ($hadStartup) { Copy-Item -LiteralPath $Startup -Destination (Join-Path $Backup 'Startup-Start-CMCCDaemon.vbs') }
    $hadTask = $false
    if (-not $Fixture) {
        $task = Get-CmccExistingTask $Root
        $hadTask = [bool]$task
        if ($task) { Export-ScheduledTask -TaskName $script:CmccTask | Set-Content -LiteralPath (Join-Path $Backup 'task.xml') -Encoding Unicode }
    }
    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    $guiRun = if (-not $Fixture) { (Get-ItemProperty -LiteralPath $runKey -ErrorAction SilentlyContinue).CMCCConnectDesktop }
    $wasRunning = if ($Fixture) { $false } else { [bool]@(Get-CmccWorker $Root).Count }
    $state = [ordered]@{ Version=1; Root=$Root; Had=$had; HadStartup=$hadStartup; HadTask=$hadTask; WasRunning=$wasRunning; GuiRun=$guiRun }
    [IO.File]::WriteAllText((Join-Path $Backup 'desktop-backup.json'), ($state|ConvertTo-Json), [Text.UTF8Encoding]::new($false))
    $hashes = @(Get-ChildItem -LiteralPath $Backup -File | Get-FileHash | ForEach-Object {
        [pscustomobject]@{ File=Split-Path $_.Path -Leaf; SHA256=$_.Hash }
    })
    $hashes | Export-Csv -LiteralPath (Join-Path $Backup 'SHA256.csv') -NoTypeInformation -Encoding UTF8
}

function Restore-CmccDeployment {
    param([string]$Root, [string]$Backup, [string]$Startup, [switch]$Fixture)
    $record = Get-Content -LiteralPath (Join-Path $Backup 'desktop-backup.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($record.Version -ne 1 -or $record.Root -ne $Root) { throw 'Rollback metadata does not match this CMCC folder.' }
    foreach ($hash in Import-Csv -LiteralPath (Join-Path $Backup 'SHA256.csv')) {
        if ([IO.Path]::GetFileName($hash.File) -ne $hash.File -or (Get-FileHash -LiteralPath (Join-Path $Backup $hash.File)).Hash -ne $hash.SHA256) {
            throw 'Rollback backup verification failed.'
        }
    }
    if (-not $Fixture) {
        $task = Get-CmccExistingTask $Root
        if ($task) {
            Disable-ScheduledTask -TaskName $script:CmccTask | Out-Null
            if ($task.State -eq 'Running') { Stop-ScheduledTask -TaskName $script:CmccTask }
        }
        Stop-CmccWorker $Root
    }
    foreach ($leaf in $script:CmccProjectFiles + $script:CmccConfigFiles) {
        $target = Join-Path $Root $leaf
        if ($leaf -in $record.Had) { Set-CmccFile (Join-Path $Backup $leaf) $target }
        elseif ([IO.File]::Exists($target)) { [IO.File]::Delete($target) }
    }
    if ($record.HadStartup) { Set-CmccFile (Join-Path $Backup 'Startup-Start-CMCCDaemon.vbs') $Startup }
    elseif ([IO.File]::Exists($Startup)) { [IO.File]::Delete($Startup) }
    if (-not $Fixture) {
        if ($record.HadTask) {
            Register-ScheduledTask -TaskName $script:CmccTask -Xml (Get-Content -LiteralPath (Join-Path $Backup 'task.xml') -Raw) -Force | Out-Null
        } elseif (Get-CmccExistingTask $Root) {
            Unregister-ScheduledTask -TaskName $script:CmccTask -Confirm:$false
        }
        $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
        if ($record.GuiRun) { Set-ItemProperty -LiteralPath $runKey -Name CMCCConnectDesktop -Value $record.GuiRun }
        else { Remove-ItemProperty -LiteralPath $runKey -Name CMCCConnectDesktop -ErrorAction SilentlyContinue }
        if ($record.WasRunning) { Start-CmccWorkerTask $Root }
    }
}
