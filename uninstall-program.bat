@echo off
rem Double-click to remove the YouTube Downloader desktop shortcut (runs uninstall-program.ps1).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0uninstall-program.ps1" %*
echo.
pause
