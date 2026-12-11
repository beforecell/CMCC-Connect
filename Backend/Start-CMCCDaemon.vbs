Option Explicit
Dim shell, appData, scriptPath, launcher, filesystem, cmd
Set shell = CreateObject("WScript.Shell")
appData = shell.ExpandEnvironmentStrings("%LOCALAPPDATA%")
scriptPath = appData & "\CMCCConnect\CMCC-Watchdog.ps1"
cmd = "powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File """ & scriptPath & """ -AtLogon"
launcher = appData & "\CMCCConnect\CMCC-Watchdog-Launcher.exe"
Set filesystem = CreateObject("Scripting.FileSystemObject")
If filesystem.FileExists(launcher) Then
    cmd = Chr(34) & launcher & Chr(34) & " " & Chr(34) & scriptPath & Chr(34) & " -AtLogon"
End If
shell.Run cmd, 0, False
