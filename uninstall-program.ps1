<#
Uninstaller for the YouTube Downloader desktop window on Windows. It removes
the desktop shortcut made by install-program.ps1, then offers to delete the
virtualenv (venv\) - kept by default, because the command-line tool uses it
too.

The code in this folder and everything you downloaded are always left in
place, and so are ffmpeg and Python (remove those from Settings > Apps).
Double-click uninstall-program.bat, or from PowerShell:

  powershell -ExecutionPolicy Bypass -File .\uninstall-program.ps1
#>

$ErrorActionPreference = 'Continue'

$Root = $PSScriptRoot
$VenvDir = Join-Path $Root 'venv'
$GuiScript = Join-Path $Root 'youtube_gui.py'

function Say([string]$Text = '') { Write-Host $Text }
function Warn([string]$Text) { Write-Host "    ! $Text" -ForegroundColor Yellow }
function Die([string]$Text) {
    Write-Host "error: $Text" -ForegroundColor Red
    exit 1
}

# Confirm-Choice "Question" [Y|N] - $true on yes.
function Confirm-Choice([string]$Question, [string]$Default = 'Y') {
    $hint = if ($Default -eq 'Y') { 'Y/n' } else { 'y/N' }
    while ($true) {
        $ans = Read-Host "    $Question [$hint]"
        if ([string]::IsNullOrWhiteSpace($ans)) { $ans = $Default }
        if ($ans -match '^[Yy]') { return $true }
        if ($ans -match '^[Nn]') { return $false }
        Say '    Please answer y or n.'
    }
}

function Test-InVenv([string]$Path) {
    return [bool]($Path -and $Path.StartsWith($VenvDir + '\', [StringComparison]::OrdinalIgnoreCase))
}

if ([Console]::IsInputRedirected) { Die 'this asks questions - run it from a terminal or double-click uninstall-program.bat.' }

Say 'YouTube Downloader - uninstall'
Say "    folder:  $Root"
Say ''

# Desktop shortcuts that start this checkout's youtube_gui.py. Shortcuts to
# other checkouts are left alone.
$shell = New-Object -ComObject WScript.Shell
$desktop = [Environment]::GetFolderPath('Desktop')
$shortcuts = @(Get-ChildItem -LiteralPath $desktop -Filter '*.lnk' -ErrorAction SilentlyContinue |
    Where-Object {
        $lnk = $shell.CreateShortcut($_.FullName)
        (Test-InVenv $lnk.TargetPath) -and $lnk.Arguments.Trim('"') -ieq $GuiScript
    })
$hasVenv = Test-Path -LiteralPath $VenvDir

if ($shortcuts.Count -eq 0 -and -not $hasVenv) {
    Say 'Nothing to remove: no venv\ and no desktop shortcut to this folder.'
    exit 0
}

if ($shortcuts.Count -gt 0) {
    Say '    This removes:'
    foreach ($s in $shortcuts) { Say "      - the desktop shortcut $($s.FullName)" }
}
Say '    Always kept:'
Say "      - the code in $Root"
Say '      - everything you downloaded'
Say '      - ffmpeg and Python, if the installer added them (Settings > Apps)'
Say ''

if ($shortcuts.Count -gt 0) {
    if (-not (Confirm-Choice 'Go ahead?' 'Y')) {
        Say 'Stopped. Nothing was changed.'
        exit 0
    }
    foreach ($s in $shortcuts) {
        Remove-Item -LiteralPath $s.FullName -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $s.FullName) { Warn "Couldn't remove $($s.FullName)." } else { Say "    OK - removed $($s.Name) from the desktop." }
    }
}

if ($hasVenv) {
    if (Confirm-Choice "Also delete the Python environment (also used by the command-line tool)? $VenvDir" 'N') {
        # Files in venv\ can't be deleted while the app (or anything else) runs from it.
        $running = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
            try { Test-InVenv $_.Path } catch { $false }
        })
        if ($running.Count -gt 0) {
            Say '    These programs are running from venv\ and have to close first:'
            foreach ($p in $running) { Say "      - $($p.ProcessName) (pid $($p.Id))" }
            if (-not (Confirm-Choice 'Close them now?' 'Y')) { Die 'close them yourself, then run this again.' }
            $running | Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 1
        }
        Remove-Item -LiteralPath $VenvDir -Recurse -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $VenvDir) { Warn "Couldn't fully remove $VenvDir; delete what's left by hand." } else { Say '    OK - removed venv\.' }
    } else {
        Say '    Kept venv\.'
    }
}

Say ''
Say 'Done. Run install-program.bat to set it up again.'
