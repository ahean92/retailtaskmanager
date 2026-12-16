@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Schedule.ps1" -Remove
set "rc=%errorlevel%"
pause
exit /b %rc%
