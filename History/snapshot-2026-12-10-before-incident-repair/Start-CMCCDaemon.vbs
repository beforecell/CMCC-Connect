Option Explicit
Dim shell, appData, scriptPath, cmd
Set shell = CreateObject("WScript.Shell")
appData = shell.ExpandEnvironmentStrings("%LOCALAPPDATA%")
scriptPath = appData & "\CMCCConnect\CMCC-Daemon.ps1"
cmd = "powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & scriptPath & """"
shell.Run cmd, 0, False
