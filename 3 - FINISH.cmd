@echo off
net session >nul 2>&1
if not errorlevel 1 goto run
set "SETUP_SELF=%~f0"
powershell.exe -NoProfile -Command "Start-Process -FilePath $env:SETUP_SELF -Verb RunAs"
exit /b
:run
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Setup-BayPC.ps1" -Finish -Apply
pause
