param([Parameter(Mandatory)][string]$ResultPath)
$ErrorActionPreference='Stop'
$source=Join-Path (Split-Path $PSScriptRoot -Parent) 'Backend'
. (Join-Path $source 'Cmcc-Network.ps1')
$legacy=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$sandbox=Join-Path (Split-Path $ResultPath -Parent) ('guardian-'+[guid]::NewGuid().ToString('N'))
$fixtureScript=@'
param([string]$DataRoot=$PSScriptRoot)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Cmcc-Network.ps1')
if(Test-Path -LiteralPath (Join-Path $DataRoot 'fail.test')){exit 47}
$rt=Join-Path $DataRoot 'runtime'
$self=Get-Process -Id $PID
while($true){
    if(Test-Path -LiteralPath (Join-Path $DataRoot "normal-$PID.test")){exit 0}
    if(-not (Test-Path -LiteralPath (Join-Path $DataRoot "freeze-$PID.test"))){
        Write-CmccRuntime (Join-Path $rt 'heartbeat.json') @{Pid=$PID;StartUtcTicks=$self.StartTime.ToUniversalTime().Ticks;AtUtc=[datetime]::UtcNow.ToString('o');State='Fixture';ObserveOnly=$false}
    }
    Start-Sleep -Milliseconds 700
}
'@

function New-Scenario([string]$name) {
    $dir=Join-Path $sandbox $name
    $null=[IO.Directory]::CreateDirectory((Join-Path $dir 'runtime'))
    foreach($leaf in 'Cmcc-Network.ps1','Cmcc-DesktopBackend.ps1','CMCC-Watchdog.ps1','settings.schema.json'){
        Copy-Item -LiteralPath (Join-Path $source $leaf) -Destination $dir
    }
    [IO.File]::WriteAllText((Join-Path $dir 'CMCC-Daemon.ps1'),$fixtureScript,[Text.UTF8Encoding]::new($true))
    $dir
}
function Start-Scenario([string]$dir,[string]$file='CMCC-Daemon.ps1'){
    $arg='-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File "{0}"' -f (Join-Path $dir $file)
    Start-Process -FilePath $legacy -ArgumentList $arg -WindowStyle Hidden -PassThru
}
function Invoke-Guardian([string]$dir){
    & $legacy -NoProfile -NonInteractive -File (Join-Path $dir 'CMCC-Watchdog.ps1') -OnEnable
    if($LASTEXITCODE -ne 0){throw 'Isolated watchdog invocation failed.'}
}
function Read-Scenario([string]$dir,[int]$differentFrom=0){
    $deadline=[datetime]::UtcNow.AddSeconds(10)
    do{
        $beat=Read-CmccRuntime (Join-Path $dir 'runtime\heartbeat.json')
        if($beat.State -eq 'Fixture' -and $beat.Pid -ne $differentFrom){return $beat}
        Start-Sleep -Milliseconds 250
    }until([datetime]::UtcNow -ge $deadline)
    throw 'Isolated worker did not generate a new heartbeat.'
}
function Measure-Scenario([string]$name,[datetime]$from,$before,$after){
    [pscustomobject]@{Case=$name;Passed=$after.Pid -ne $before;Seconds=[math]::Round(([datetime]::UtcNow-$from).TotalSeconds,2)}
}

$rows=@()
$started=@()
try{
    # Let only the hung fixture age while independent scenarios run.
    $hung=New-Scenario 'corrupt'
    $stale=Start-Scenario $hung;$started+=$stale
    $orig=Read-Scenario $hung
    [IO.File]::WriteAllText((Join-Path $hung "freeze-$($orig.Pid).test"),'fixture')
    Start-Sleep -Seconds 1
    [IO.File]::WriteAllText((Join-Path $hung 'runtime\heartbeat.json'),'{broken')

    foreach($kind in 'NormalExit','UnexpectedExit'){
        $dir=New-Scenario $kind
        $p=Start-Scenario $dir;$started+=$p
        $old=Read-Scenario $dir
        if($kind -eq 'NormalExit'){[IO.File]::WriteAllText((Join-Path $dir "normal-$($old.Pid).test"),'fixture')}
        else{Stop-Process -InputObject $p}
        if(-not $p.WaitForExit(5000)){throw 'Could not stop isolated worker.'}
        $t=[datetime]::UtcNow
        Invoke-Guardian $dir
        $new=Read-Scenario $dir $old.Pid
        $rows+=Measure-Scenario $kind $t $old.Pid $new
    }
    $dir=New-Scenario 'pid-reuse'
    [IO.File]::WriteAllText((Join-Path $dir 'Unrelated.ps1'),'Start-Sleep -Seconds 120')
    $unrelated=Start-Scenario $dir 'Unrelated.ps1';$started+=$unrelated
    Write-CmccRuntime (Join-Path $dir 'runtime\heartbeat.json') @{Pid=$unrelated.Id;StartUtcTicks=$unrelated.StartTime.ToUniversalTime().Ticks-123;AtUtc=[datetime]::UtcNow.ToString('o')}
    $t=[datetime]::UtcNow
    Invoke-Guardian $dir
    $new=Read-Scenario $dir $unrelated.Id
    $identity=Measure-Scenario 'ReusedPidSimulation' $t $unrelated.Id $new
    $identity.Passed=$identity.Passed -and -not $unrelated.HasExited
    $rows+=$identity

    $dir=New-Scenario 'backoff'
    [IO.File]::WriteAllText((Join-Path $dir 'fail.test'),'fixture')
    Invoke-Guardian $dir
    Start-Sleep -Seconds 1
    Invoke-Guardian $dir
    $last=Read-CmccRuntime (Join-Path $dir 'runtime\watchdog-status.json')
    $rows+=[pscustomobject]@{Case='StartupFailureBackoff';Passed=$last.State -eq 'Backoff';Seconds=$null}

    $grace=$stale.StartTime.ToUniversalTime().AddSeconds(31)
    while([datetime]::UtcNow -lt $grace){Start-Sleep -Milliseconds 500}
    $t=[datetime]::UtcNow
    Invoke-Guardian $hung
    if($stale.HasExited){throw 'Corrupt heartbeat caused premature termination.'}
    Start-Sleep -Seconds 21
    Invoke-Guardian $hung
    $new=Read-Scenario $hung $orig.Pid
    $row=Measure-Scenario 'CorruptHeartbeatAndHungWorker' $t $orig.Pid $new
    $row.Passed=$row.Passed -and $stale.HasExited
    $rows+=$row
    $times=@($rows|Where-Object {$_.Passed -and $null -ne $_.Seconds}|Select-Object -ExpandProperty Seconds|Sort-Object)
    $count=$times.Count
    $stats=$times|Measure-Object -Minimum -Maximum -Average
    $median=if($count % 2){$times[[int](($count-1)/2)]}else{($times[$count/2-1]+$times[$count/2])/2}
    $result=[ordered]@{Mode='isolated process invocation';Cases=$rows;Min=$stats.Minimum;Average=[math]::Round($stats.Average,2);Median=$median;Max=$stats.Maximum}
    Write-CmccRuntime $ResultPath $result
    $result|ConvertTo-Json -Depth 5
    if($rows.Passed -contains $false){exit 1}
} finally {
    foreach($item in $started){if(-not $item.HasExited){Stop-Process -InputObject $item -ErrorAction SilentlyContinue}}
    $scope=[regex]::Escape($sandbox.TrimEnd('\')+'\')
    $pattern='(?i)(?:^|\s)-File\s+"?'+$scope+'[a-z-]+\\(?:CMCC-Daemon|Unrelated)\.ps1"?(?:\s|$)'
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -OperationTimeoutSec 4 |
        Where-Object CommandLine -match $pattern | ForEach-Object {
            $p=Get-Process -Id $_.ProcessId -ErrorAction SilentlyContinue
            if($p -and [math]::Abs(($p.StartTime-$_.CreationDate).TotalMilliseconds) -lt 1){Stop-Process -InputObject $p -ErrorAction SilentlyContinue}
        }
}
