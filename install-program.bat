@echo off
rem Double-click to set up the YouTube Downloader desktop window (runs install-program.ps1).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install-program.ps1" %*
echo.
pause
