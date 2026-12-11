param([Parameter(Mandatory)][string]$Client,[Parameter(Mandatory)][string]$WorkDirectory,[Parameter(Mandatory)][string]$ResultPath)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,System.Windows.Forms
$application=[Windows.Application]::new()
$application.ShutdownMode=[Windows.ShutdownMode]::OnExplicitShutdown
$project = Split-Path $PSScriptRoot -Parent
[string]$Fixture = Join-Path $WorkDirectory ('cmcc-tray-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($Fixture)
Copy-Item -LiteralPath (Join-Path $project 'Backend\settings.schema.json') -Destination $Fixture
$asm = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $Client).Path)
$localFlags=[Reflection.BindingFlags]'NonPublic,Public,Instance'
$localType=$asm.GetType('CmccConnect.Local',$true)
$argsLocal = [object[]]@([string]$Fixture, $true)
$local = $localType.GetConstructor($localFlags, $null, [type[]]@([string], [bool]), $null).Invoke($argsLocal)
$windowType=$asm.GetType('CmccConnect.MainWindow',$true)
$window=[Activator]::CreateInstance($windowType,$localFlags,$null,[object[]]@($local,$false),$null)
$tray=$windowType.GetField('tray',$localFlags).GetValue($window)
$onClick=[Windows.Forms.NotifyIcon].GetMethod('OnMouseClick',$localFlags)
if(-not $onClick){throw 'NotifyIcon MouseClick test entry is unavailable.'}
function Send-TrayClick([Windows.Forms.MouseButtons]$Button){
    $eventArgs=[Windows.Forms.MouseEventArgs]::new($Button,1,0,0,0)
    $null=$onClick.Invoke($tray,[object[]]@($eventArgs))
    $window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ApplicationIdle)
}
try {
    $window.Show()
    $window.Close()
    $closedToTray=-not $window.IsVisible -and $tray.Visible
    Send-TrayClick ([Windows.Forms.MouseButtons]::Right)
    $rightDidNotOpen=-not $window.IsVisible
    Send-TrayClick ([Windows.Forms.MouseButtons]::Left)
    $leftRestoresHidden=$window.IsVisible -and $window.WindowState -eq [Windows.WindowState]::Normal
    if(-not $window.IsVisible){$window.Show()}
    $window.WindowState=[Windows.WindowState]::Minimized
    Send-TrayClick ([Windows.Forms.MouseButtons]::Left)
    $leftRestoresMinimized=$window.IsVisible -and $window.WindowState -eq [Windows.WindowState]::Normal
    $check=[ordered]@{Version=$asm.GetName().Version.ToString();CloseHidesToTray=$closedToTray;RightClickDoesNotShowWindow=$rightDidNotOpen;LeftClickShowsHiddenWindow=$leftRestoresHidden;LeftClickRestoresMinimizedWindow=$leftRestoresMinimized;ExistingRightMenu=$tray.ContextMenuStrip.Items[0].Text -eq '打开主界面'}
    $check | ConvertTo-Json | Tee-Object -FilePath $ResultPath
    if($check.Values -contains $false){exit 1}
}finally{
   $null=$windowType.GetMethod('ExitGui',$localFlags).Invoke($window,[object[]]@())
}
