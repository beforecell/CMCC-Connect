@echo off
setlocal
set "NET="
for /f "tokens=3" %%i in ('"%SystemRoot%\System32\reg.exe" query "HKLM\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full" /v Release 2^>nul') do set /a NET=%%i
if not defined NET goto runtime
if %NET% LSS 528040 goto runtime
if not exist "%~dp0CMCC Connect.exe" (
    echo Missing CMCC Connect.exe. Extract the complete portable ZIP.
    pause
    exit /b 1
)
start "" "%~dp0CMCC Connect.exe" --diagnose
exit /b 0
:runtime
echo CMCC Connect needs Microsoft .NET Framework 4.8 or later.
echo https://learn.microsoft.com/dotnet/framework/install/
pause
exit /b 1
