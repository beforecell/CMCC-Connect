$script:CmccTask = 'CMCCConnect Watchdog'
$script:CmccProjectFiles = @(
    'Cmcc-Network.ps1','Cmcc-DesktopBackend.ps1','CMCC-Daemon.ps1','CMCC-Watchdog.ps1',
    'Connect-CMCC.ps1','Toggle-CMCCDaemon.ps1','Open-CmccPortal.ps1','Start-CMCCDaemon.vbs','settings.schema.json',
    'active-package.json','network.local.json','desktop-install.json','CMCC-Watchdog-Launcher.exe'
)
$script:CmccConfigFiles = @('config.json','config.good.json')
$script:CmccLegacy = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Enter-CmccDeploymentLock {
    param([string]$Path, [ValidateRange(1,60)][int]$TimeoutSeconds=12)
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        try { return [IO.File]::Open($Path,'OpenOrCreate','ReadWrite','None') }
        catch [IO.IOException] {
            $cause=$_.Exception
            while ($cause.InnerException) { $cause=$cause.InnerException }
            if (($cause.HResult -band 0xffff) -notin 32,33) { throw }
            if ($timer.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
                throw [TimeoutException]::new('A CMCC launcher or recovery operation is using the local deployment lock.')
            }
            Start-Sleep -Milliseconds 180
        }
    } while ($true)
}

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
    $backend = [regex]::Escape($Root.TrimEnd('\')+'\Packages\') + '\d+\.\d+\.\d+-[a-f0-9]{12}\\Backend\\CMCC-Daemon\.ps1'
    $match = '(?i)(?:^|\s)-File\s+"?(?:{0}|{1})"?(?:\s|$)' -f [regex]::Escape($scriptFile),$backend
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -OperationTimeoutSec 5 |
        Where-Object { $_.CommandLine -match $match -and $_.CommandLine -notmatch '(?i)(?:^|\s)-ObserveOnly(?:\s|$)' }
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
    $desktop=[Environment]::GetFolderPath('DesktopDirectory')
    $desktopLink=Join-Path $desktop 'CMCC Connect.lnk'
    $legacyDesktopLink=Join-Path $desktop 'CMCC Connect\CMCC Connect.lnk'
    $manageLink=-not $Fixture -and $Root -eq (Join-Path $env:LOCALAPPDATA 'CMCCConnect')
    $hadLink=$manageLink -and [IO.File]::Exists($desktopLink)
    if($hadLink){Copy-Item -LiteralPath $desktopLink -Destination (Join-Path $Backup 'Desktop-CMCC.lnk')}
    $hadLegacyLink=$manageLink -and [IO.File]::Exists($legacyDesktopLink)
    if($hadLegacyLink){Copy-Item -LiteralPath $legacyDesktopLink -Destination (Join-Path $Backup 'Desktop-CMCC-Legacy.lnk')}
    $hadTask = $false
    if (-not $Fixture) {
        $task = Get-CmccExistingTask $Root
        $hadTask = [bool]$task
        if ($task) { Export-ScheduledTask -TaskName $script:CmccTask | Set-Content -LiteralPath (Join-Path $Backup 'task.xml') -Encoding Unicode }
    }
    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    $guiRun = if (-not $Fixture) { (Get-ItemProperty -LiteralPath $runKey -ErrorAction SilentlyContinue).CMCCConnectDesktop }
    $wasRunning = if ($Fixture) { $false } else { [bool]@(Get-CmccWorker $Root).Count }
    $slot=''
    if('active-package.json' -in $had){
        $slot=(Get-Content -LiteralPath (Join-Path $Backup 'active-package.json') -Raw -Encoding UTF8|ConvertFrom-Json).Package
        if($slot -match '^\d+\.\d+\.\d+-[a-f0-9]{12}$'){
            Copy-Item -LiteralPath (Join-Path $Root "Packages\$slot") -Destination (Join-Path $Backup 'Package') -Recurse
        } else { throw 'Existing package pointer is malformed.' }
    }
    if(-not $slot -and (Test-Path -LiteralPath (Join-Path $Root 'App\1.0.0\CMCC Connect.exe'))){
        Copy-Item -LiteralPath (Join-Path $Root 'App\1.0.0') -Destination (Join-Path $Backup 'LegacyApp') -Recurse
    }
    $state = [ordered]@{ Version=1; Root=$Root; Had=$had; HadStartup=$hadStartup; HadTask=$hadTask; WasRunning=$wasRunning; GuiRun=$guiRun; Package=$slot
        ManageLink=$manageLink; HadLink=$hadLink; HadLegacyLink=$hadLegacyLink }
    [IO.File]::WriteAllText((Join-Path $Backup 'desktop-backup.json'), ($state|ConvertTo-Json), [Text.UTF8Encoding]::new($false))
    $hashes = @(Get-ChildItem -LiteralPath $Backup -File -Recurse | Get-FileHash | ForEach-Object {
        [pscustomobject]@{ File=$_.Path.Substring($Backup.TrimEnd('\').Length+1); SHA256=$_.Hash }
    })
    $hashes | Export-Csv -LiteralPath (Join-Path $Backup 'SHA256.csv') -NoTypeInformation -Encoding UTF8
}

function Restore-CmccDeployment {
    param([string]$Root, [string]$Backup, [string]$Startup, [switch]$Fixture, [switch]$NoStart)
    $record = Get-Content -LiteralPath (Join-Path $Backup 'desktop-backup.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($record.Version -ne 1 -or $record.Root -ne $Root) { throw 'Rollback metadata does not match this CMCC folder.' }
    foreach ($hash in Import-Csv -LiteralPath (Join-Path $Backup 'SHA256.csv')) {
        $path=[IO.Path]::GetFullPath((Join-Path $Backup $hash.File))
        if (-not $path.StartsWith($Backup.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase) -or (Get-FileHash -LiteralPath $path).Hash -ne $hash.SHA256) {
            throw 'Rollback backup verification failed.'
        }
    }
    if($record.Package -match '^\d+\.\d+\.\d+-[a-f0-9]{12}$'){
        $package=Join-Path $Root ('Packages\'+$record.Package)
        if(-not (Test-Path -LiteralPath $package)){Copy-Item -LiteralPath (Join-Path $Backup 'Package') -Destination $package -Recurse}
    } elseif ((Test-Path -LiteralPath (Join-Path $Backup 'LegacyApp')) -and -not (Test-Path -LiteralPath (Join-Path $Root 'App\1.0.0'))){
        $null=[IO.Directory]::CreateDirectory((Join-Path $Root 'App'))
        Copy-Item -LiteralPath (Join-Path $Backup 'LegacyApp') -Destination (Join-Path $Root 'App\1.0.0') -Recurse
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
    if($record.ManageLink -and $Root -eq (Join-Path $env:LOCALAPPDATA 'CMCCConnect')){
        $desktop=[Environment]::GetFolderPath('DesktopDirectory')
        $desktopLink=Join-Path $desktop 'CMCC Connect.lnk'
        $legacyDesktopLink=Join-Path $desktop 'CMCC Connect\CMCC Connect.lnk'
        if($record.HadLegacyLink){
            $null=[IO.Directory]::CreateDirectory((Split-Path $legacyDesktopLink -Parent))
            Set-CmccFile (Join-Path $Backup 'Desktop-CMCC-Legacy.lnk') $legacyDesktopLink
        }elseif($record.HadLink -and -not $record.PSObject.Properties['HadLegacyLink']){
            $null=[IO.Directory]::CreateDirectory((Split-Path $legacyDesktopLink -Parent))
            $desktopLink=$legacyDesktopLink
        }
        if($record.HadLink){Set-CmccFile (Join-Path $Backup 'Desktop-CMCC.lnk') $desktopLink}
        elseif([IO.File]::Exists($desktopLink)){[IO.File]::Delete($desktopLink)}
    }
    if (-not $Fixture) {
        if ($record.HadTask) {
            Register-ScheduledTask -TaskName $script:CmccTask -Xml (Get-Content -LiteralPath (Join-Path $Backup 'task.xml') -Raw) -Force | Out-Null
        } elseif (Get-CmccExistingTask $Root) {
            Unregister-ScheduledTask -TaskName $script:CmccTask -Confirm:$false
        }
        $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
        if ($record.GuiRun) { Set-ItemProperty -LiteralPath $runKey -Name CMCCConnectDesktop -Value $record.GuiRun }
        else { Remove-ItemProperty -LiteralPath $runKey -Name CMCCConnectDesktop -ErrorAction SilentlyContinue }
        if ($record.WasRunning -and -not $NoStart) { Start-CmccWorkerTask $Root }
    }
}

function Register-CmccWatcher {
    param([string]$Root,[bool]$Enabled,[int]$Interval)
    $task=Get-CmccExistingTask $Root
    $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $start=(Get-Date).AddMinutes(1).ToString('yyyy-MM-ddTHH:mm:ss')
    $launcher=Join-Path $Root 'CMCC-Watchdog-Launcher.exe'
    if(-not [IO.File]::Exists($launcher)){throw 'The silent Watchdog launcher is missing.'}
    $exe=[Security.SecurityElement]::Escape($launcher)
    $path=[Security.SecurityElement]::Escape((Join-Path $Root 'CMCC-Watchdog.ps1'))
    $working=[Security.SecurityElement]::Escape($Root)
    $state=$Enabled.ToString().ToLowerInvariant()
    $time='PT{0}M' -f ($Interval/60)
    $xml=@"
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>CMCC Connect automatic monitoring guardian.</Description></RegistrationInfo>
  <Triggers>
    <LogonTrigger><Enabled>true</Enabled><UserId>$sid</UserId></LogonTrigger>
    <TimeTrigger><Repetition><Interval>$time</Interval></Repetition><StartBoundary>$start</StartBoundary><Enabled>true</Enabled></TimeTrigger>
  </Triggers>
  <Principals><Principal id="User"><UserId>$sid</UserId><LogonType>InteractiveToken</LogonType><RunLevel>LeastPrivilege</RunLevel></Principal></Principals>
  <Settings><MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy><DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries><StartWhenAvailable>true</StartWhenAvailable><RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <RunOnlyIfIdle>false</RunOnlyIfIdle><WakeToRun>false</WakeToRun><Enabled>$state</Enabled><ExecutionTimeLimit>PT30S</ExecutionTimeLimit>
  </Settings>
  <Actions Context="User"><Exec><Command>$exe</Command><Arguments>&quot;$path&quot;</Arguments><WorkingDirectory>$working</WorkingDirectory></Exec></Actions>
</Task>
"@
    Register-ScheduledTask -TaskName $script:CmccTask -Xml $xml -Force | Out-Null
}
