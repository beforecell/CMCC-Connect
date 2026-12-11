Option Explicit
Dim shell, appData, scriptPath, cmd
Set shell = CreateObject("WScript.Shell")
appData = shell.ExpandEnvironmentStrings("%LOCALAPPDATA%")
scriptPath = appData & "\CMCCConnect\CMCC-Watchdog.ps1"
cmd = "powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File """ & scriptPath & """ -AtLogon"
shell.Run cmd, 0, False
