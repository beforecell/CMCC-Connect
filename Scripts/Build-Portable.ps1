param(
    [Parameter(Mandatory)][string]$OutputDirectory,
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40}$')][string]$Commit
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$work = [IO.Directory]::CreateDirectory($OutputDirectory).FullName
$temporary = Join-Path $work ('package-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($temporary)
$program = Join-Path $temporary 'portable'
$null = [IO.Directory]::CreateDirectory($program)
try {
    & (Join-Path $PSScriptRoot 'Build.ps1') -OutputDirectory $program -Commit $Commit | Out-Null
    $exe = Join-Path $program 'CMCC Connect.exe'
    $version = ([Diagnostics.FileVersionInfo]::GetVersionInfo($exe)).FileVersion -replace '\.0$',''
    $backend = Join-Path $program 'Backend'
    $null = [IO.Directory]::CreateDirectory($backend)
    foreach ($leaf in 'CMCC-Daemon.ps1','CMCC-Watchdog.ps1','Cmcc-Network.ps1','Cmcc-DesktopBackend.ps1',
        'Cmcc-Power.ps1','Open-CmccPortal.ps1','settings.schema.json') {
        Copy-Item -LiteralPath (Join-Path $repo ("Backend\"+$leaf)) -Destination $backend
    }
    foreach ($leaf in 'LICENSE','LICENSE_SCOPE.md','CHANGELOG.md') {
        Copy-Item -LiteralPath (Join-Path $repo $leaf) -Destination $program
    }
    Copy-Item -LiteralPath (Join-Path $repo 'Docs\Portable.md') -Destination (Join-Path $program '使用说明.md')
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Portable-Diagnostics.cmd') -Destination $program
    Get-ChildItem -LiteralPath $backend -File | Sort-Object Name | ForEach-Object {
        '{0}  {1}' -f (Get-FileHash -LiteralPath $_.FullName).Hash.ToLowerInvariant(),$_.Name
    } | Set-Content -LiteralPath (Join-Path $program 'backend.sha256') -Encoding ASCII
    [IO.File]::WriteAllText((Join-Path $program 'portable.mode'),"CMCC Connect Portable $version")
    [IO.File]::Delete((Join-Path $program 'CMCC-Watchdog-Launcher.exe'))
    $zip = Join-Path $work "CMCC-Connect-v$version-win-x64-portable.zip"
    if ([IO.File]::Exists($zip)) { throw 'Release file exists. Choose a new output directory.' }
    Compress-Archive -Path (Join-Path $program '*') -DestinationPath $zip -CompressionLevel Optimal
    $hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText("$zip.sha256", $hash + '  ' + [IO.Path]::GetFileName($zip) + [Environment]::NewLine)
    Get-Item -LiteralPath $zip
}
finally {
    $prefix = [IO.Path]::GetFullPath($work).TrimEnd('\') + '\'
    $target = [IO.Path]::GetFullPath($temporary)
    if ($target.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -and
        [IO.Path]::GetFileName($target) -match '^package-[a-f0-9]{32}$' -and [IO.Directory]::Exists($target)) {
        [IO.Directory]::Delete($target,$true)
    }
}
