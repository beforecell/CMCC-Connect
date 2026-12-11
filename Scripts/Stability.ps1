param([ValidateSet(24,72)][int]$Hours=24)
$ErrorActionPreference='Stop'
$root=Join-Path $env:LOCALAPPDATA 'CMCCConnect'
$active=Get-Content -LiteralPath (Join-Path $root 'active-package.json') -Raw -Encoding UTF8|ConvertFrom-Json
if($active.Package -notmatch '^\d+\.\d+\.\d+-[a-f0-9]{12}$'){throw 'No valid CMCC Connect package.'}
$exe=Join-Path $root ('Packages\'+$active.Package+'\App\CMCC Connect.exe')
$result=Join-Path $root ('runtime\stability-{0}.json' -f $Hours)
$worker=Start-Process -FilePath $exe -ArgumentList ('--stability {0} --result "{1}"' -f $Hours,$result) -WindowStyle Hidden -PassThru
if(-not $worker.WaitForExit(30000) -or $worker.ExitCode -ne 0){throw 'Stability snapshot was not written.'}
Get-Content -LiteralPath $result -Raw -Encoding UTF8|ConvertFrom-Json|Format-List
