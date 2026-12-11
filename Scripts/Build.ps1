param([string]$OutputDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) 'build'), [string]$Commit)
$ErrorActionPreference = 'Stop'
$source = Join-Path (Split-Path $PSScriptRoot -Parent) 'Client'
$clr = Join-Path $env:windir 'Microsoft.NET\Framework64\v4.0.30319'
$csc = Join-Path $clr 'csc.exe'
if (-not (Test-Path -LiteralPath $csc)) { throw 'Windows .NET Framework x64 compiler is required.' }
$null = [IO.Directory]::CreateDirectory($OutputDirectory)
$target = Join-Path $OutputDirectory 'CMCC Connect.exe'
$refs = @(
    'System.dll','System.Core.dll','System.Xml.dll','System.Xaml.dll','System.Web.Extensions.dll','System.Windows.Forms.dll',
    'System.Drawing.dll','Microsoft.CSharp.dll','WPF\WindowsBase.dll','WPF\PresentationCore.dll','WPF\PresentationFramework.dll'
)
$flags = @('/nologo','/target:winexe','/platform:x64','/optimize+','/codepage:65001','/warnaserror+',('/out:'+$target),
    ('/win32manifest:'+(Join-Path $source 'app.manifest')),('/win32icon:'+(Join-Path $source 'Cmcc.ico')))
$flags += '/resource:' + (Join-Path $source 'Fluent.xaml') + ',CmccConnect.Fluent.xaml'
$flags += @($refs | ForEach-Object { '/reference:' + (Join-Path $clr $_) })
$files = @(Get-ChildItem -LiteralPath $source -File -Filter '*.cs' | Select-Object -ExpandProperty FullName)
if ($Commit) {
    if ($Commit -notmatch '^[a-f0-9]{40}$') { throw 'Commit must be a complete Git object ID.' }
    $metadata=Join-Path $OutputDirectory 'BuildRevision.cs'
    [IO.File]::WriteAllText($metadata,('[assembly: System.Reflection.AssemblyMetadata("Commit","{0}")]' -f $Commit))
    $files += $metadata
}
try {
    & $csc @flags @files
    if ($LASTEXITCODE -ne 0) { throw "Build failed ($LASTEXITCODE)." }
} finally { if ($metadata) { [IO.File]::Delete($metadata) } }
$launcher = Join-Path $OutputDirectory 'CMCC-Watchdog-Launcher.exe'
& $csc /nologo /target:winexe /platform:x64 /optimize+ /warnaserror+ ("/out:"+$launcher) (Join-Path $PSScriptRoot 'WatchdogLauncher.cs')
if ($LASTEXITCODE -ne 0) { throw "Watchdog launcher build failed ($LASTEXITCODE)." }
$config = '<?xml version="1.0"?><configuration><startup><supportedRuntime version="v4.0" sku=".NETFramework,Version=v4.8"/></startup></configuration>'
[IO.File]::WriteAllText("$target.config", $config, [Text.UTF8Encoding]::new($false))
Get-Item -LiteralPath $target
