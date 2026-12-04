<#
Step-by-step setup for the YouTube Downloader desktop window on Windows.

It walks through everything the app needs, one question at a time, offering a
default for each (press Enter to accept it):

  1. Python    - finds Python 3.11+ (offers to install it with winget), creates
                 venv\ and installs the requirements
  2. Tools     - ffmpeg (best quality and MP3) and Deno (full YouTube support),
                 both optional; offers to install whichever is missing
  3. Shortcut  - a "YouTube Downloader" shortcut on your desktop
  4. Review    - shows the plan; nothing past venv\ is touched until you confirm
                 (apart from Python itself, if you let step 1 install it)
  5. Apply     - installs the chosen tools, creates the shortcut, offers to
                 start the app

Run it from your checkout. Double-click install-program.bat, or from PowerShell:

  powershell -ExecutionPolicy Bypass -File .\install-program.ps1

Re-running it is safe. Remove it again with uninstall-program.bat.
#>

# Native commands (python, pip, winget) report failure through $LASTEXITCODE,
# which is checked explicitly; 'Stop' would also trip on their stderr in 5.1.
$ErrorActionPreference = 'Continue'

$TotalSteps = 5
$Root = $PSScriptRoot
$VenvDir = Join-Path $Root 'venv'
$VenvPy = Join-Path $VenvDir 'Scripts\python.exe'
$VenvPyw = Join-Path $VenvDir 'Scripts\pythonw.exe'
$VenvDeno = Join-Path $VenvDir 'Scripts\deno.exe'
$GuiScript = Join-Path $Root 'youtube_gui.py'
$IconPath = Join-Path $Root 'assets\app_icon.ico'
$ShortcutHelper = Join-Path $Root 'tools\make_shortcut.ps1'
$AppName = 'YouTube Downloader'
$ShortcutName = "$AppName.lnk"
# Must match APP_USER_MODEL_ID in youtube_gui.py.
$AppId = 'ArisMGGR.YoutubeDownloader'
$WingetPythonId = 'Python.Python.3.13'
$WingetFfmpegId = 'Gyan.FFmpeg'
# Set when step 1 installs Python with winget, so "Stopped" can say so.
$installedPython = $false

# --- Prompt helpers ----------------------------------------------------------
function Say([string]$Text = '') { Write-Host $Text }
function Step([int]$N, [string]$Title) {
    Write-Host ''
    Write-Host "[$N/$TotalSteps] $Title" -ForegroundColor Red
}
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

# --- Python helpers ----------------------------------------------------------
# Returns @{ Version; Exe } for a Python that runs, else $null. The Microsoft
# Store "python" alias prints nothing useful and fails, so it's skipped.
function Get-PythonInfo([string]$Command, [string[]]$Arguments = @()) {
    if (-not (Get-Command $Command -ErrorAction SilentlyContinue)) { return $null }
    $out = @(& $Command @Arguments -c "import sys; print('%d.%d.%d' % sys.version_info[:3]); print(sys.executable)" 2>$null)
    if ($LASTEXITCODE -ne 0 -or $out.Count -lt 2) { return $null }
    try { $ver = [version]$out[0].Trim() } catch { return $null }
    return @{ Version = $ver; Exe = $out[1].Trim() }
}

function Test-PythonVersion($Info) { return [bool]($Info -and $Info.Version -ge [version]'3.11') }

# Finds a Python 3.11+ to build the venv from. Sets $script:OldPython to the
# first too-old one seen, so the caller can say what was found.
function Find-Python {
    $candidates = @(
        @{ Cmd = 'py'; Args = @('-3') },
        @{ Cmd = 'python'; Args = @() },
        @{ Cmd = 'python3'; Args = @() }
    )
    # Per-user installs (e.g. just made by winget) that aren't on PATH yet.
    $local = Get-ChildItem "$env:LOCALAPPDATA\Programs\Python\Python3*\python.exe" -ErrorAction SilentlyContinue
    foreach ($f in $local) { $candidates += @{ Cmd = $f.FullName; Args = @() } }

    foreach ($c in $candidates) {
        $info = Get-PythonInfo $c.Cmd $c.Args
        if (Test-PythonVersion $info) { return $info }
        if ($info -and -not $script:OldPython) { $script:OldPython = $info }
    }
    return $null
}

# Re-reads PATH from the registry so something installed by winget a moment
# ago is found without opening a new terminal.
function Update-SessionPath {
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = "$machine;$user"
}

function Test-VenvImport([string]$Module) {
    & $VenvPy -c "import $Module" 2>$null
    return ($LASTEXITCODE -eq 0)
}

function Test-Ffmpeg { return [bool](Get-Command ffmpeg -ErrorAction SilentlyContinue) }
function Test-Deno {
    return [bool]((Test-Path -LiteralPath $VenvDeno) -or (Get-Command deno -ErrorAction SilentlyContinue))
}

# =============================================================================
# Start
# =============================================================================
if (-not (Test-Path -LiteralPath $GuiScript)) {
    Die "can't find youtube_gui.py next to this script. Run it from your checkout ($Root)."
}
if ([Console]::IsInputRedirected) { Die 'this setup asks questions - run it from a terminal or double-click install-program.bat.' }
Set-Location -LiteralPath $Root

Say "$AppName setup"
Say "    folder:  $Root"
Say '    Press Enter to accept the default shown in [brackets].'

# =============================================================================
Step 1 'Python and dependencies'
# =============================================================================
$venvInfo = if (Test-Path -LiteralPath $VenvPy) { Get-PythonInfo $VenvPy } else { $null }
if ($venvInfo -and -not (Test-PythonVersion $venvInfo)) {
    Warn "The existing venv\ uses Python $($venvInfo.Version); the app needs 3.11 or newer."
    $venvInfo = $null
}
if (-not $venvInfo -and (Test-Path -LiteralPath $VenvDir)) {
    if (-not (Confirm-Choice 'venv\ is broken or too old. Delete and recreate it?' 'Y')) {
        Die 'keeping the old venv\ - remove it yourself and re-run.'
    }
    Remove-Item -LiteralPath $VenvDir -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $VenvDir) { Die "couldn't delete venv\. Close the app if it's running and re-run." }
}

if ($venvInfo) {
    Say "    Using the existing venv\ (Python $($venvInfo.Version))."
} else {
    $script:OldPython = $null
    $base = Find-Python
    if (-not $base) {
        if ($script:OldPython) {
            Say "    Found Python $($script:OldPython.Version) at $($script:OldPython.Exe), but the app needs 3.11 or newer."
        } else {
            Say '    No Python 3.11+ found.'
        }
        if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
            Die 'winget is not available to install it. Install Python 3.11+ from https://www.python.org/downloads/ (tick "Add python.exe to PATH"), then re-run.'
        }
        if (-not (Confirm-Choice "Install Python with winget now ($WingetPythonId, just for your user)?" 'Y')) {
            Die 'Python 3.11+ is required. Install it from https://www.python.org/downloads/ and re-run.'
        }
        & winget install --id $WingetPythonId --exact --scope user
        $installedPython = $true
        Update-SessionPath
        $base = Find-Python
        if (-not $base) { Die 'Python still not found after installing. Open a new terminal and re-run this setup.' }
    }
    Say "    Found Python $($base.Version) at $($base.Exe)."
    Say '    Creating venv\ ...'
    & $base.Exe -m venv $VenvDir
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $VenvPy)) { Die "couldn't create the virtualenv in $VenvDir." }
}
if (-not (Test-Path -LiteralPath $VenvPyw)) { Die "venv\ has no pythonw.exe; delete $VenvDir and re-run." }

if (-not (Test-VenvImport 'tkinter')) {
    Die 'this Python was installed without Tk, which the desktop window needs. Re-run the Python installer, choose Modify, tick "tcl/tk and IDLE", then re-run this setup.'
}

Say '    Installing requirements (this can take a minute) ...'
& $VenvPy -m pip install --disable-pip-version-check -q -r (Join-Path $Root 'requirements.txt')
if ($LASTEXITCODE -ne 0 -or -not (Test-VenvImport 'yt_dlp')) {
    Die "couldn't install the requirements. Check your internet connection and re-run."
}
Say '    OK - dependencies ready.'

# =============================================================================
Step 2 'ffmpeg and Deno (optional)'
# =============================================================================
Update-SessionPath
$hasWinget = [bool](Get-Command winget -ErrorAction SilentlyContinue)
$installFfmpeg = $false
$installDeno = $false

if (Test-Ffmpeg) {
    Say '    OK - ffmpeg found.'
} else {
    Say '    ffmpeg is not installed. Without it downloads are limited to about 720p'
    Say '    and "Audio only (MP3)" does not work.'
    if ($hasWinget) {
        $installFfmpeg = Confirm-Choice "Install ffmpeg with winget ($WingetFfmpegId)?" 'Y'
    } else {
        Warn 'winget is not available; install ffmpeg from https://ffmpeg.org/download.html later.'
    }
}

if (Test-Deno) {
    Say '    OK - Deno found.'
} else {
    Say '    Deno is not installed. Without it yt-dlp can reach fewer YouTube formats.'
    $installDeno = Confirm-Choice 'Install Deno into venv\ (pip install deno)?' 'Y'
}

# =============================================================================
Step 3 'Desktop shortcut'
# =============================================================================
$desktop = [Environment]::GetFolderPath('Desktop')
$shortcutPath = Join-Path $desktop $ShortcutName
$existingTarget = ''
if (Test-Path -LiteralPath $shortcutPath) {
    $old = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcutPath)
    $existingTarget = "$($old.TargetPath) $($old.Arguments)".Trim()
    Say "    There's already a '$ShortcutName' on your desktop, pointing to:"
    Say "      $existingTarget"
}
$makeShortcut = Confirm-Choice "Create a '$AppName' shortcut on your desktop?" 'Y'

# =============================================================================
Step 4 'Review'
# =============================================================================
Say '    The setup will:'
if ($installFfmpeg) { Say "      - install ffmpeg with winget ($WingetFfmpegId)" }
if ($installDeno) { Say '      - install Deno into venv\' }
if ($makeShortcut) {
    $verb = if ($existingTarget) { 'replace' } else { 'create' }
    Say "      - $verb the desktop shortcut $shortcutPath"
}
if (-not ($installFfmpeg -or $installDeno -or $makeShortcut)) {
    Say '      - nothing more (the Python environment is already set up)'
}
Say ''
if (-not (Confirm-Choice 'Go ahead?' 'Y')) {
    if ($installedPython) {
        Say "Stopped. Nothing was changed apart from Python ($WingetPythonId, installed with winget) and the Python environment (venv\)."
    } else {
        Say 'Stopped. Nothing was changed apart from the Python environment (venv\).'
    }
    exit 0
}

# =============================================================================
Step 5 'Applying'
# =============================================================================
if ($installFfmpeg) {
    Say '    Installing ffmpeg ...'
    & winget install --id $WingetFfmpegId --exact --accept-package-agreements --accept-source-agreements
    Update-SessionPath
    if (Test-Ffmpeg) {
        Say '    OK - ffmpeg installed.'
    } else {
        Warn 'ffmpeg is not on PATH yet. Sign out and back in (or restart) before using the app.'
    }
}

if ($installDeno) {
    Say '    Installing Deno ...'
    & $VenvPy -m pip install --disable-pip-version-check -q deno
    if (Test-Path -LiteralPath $VenvDeno) {
        Say '    OK - Deno installed.'
    } else {
        Warn "Couldn't install Deno. Downloads still work, with fewer YouTube formats."
    }
}

if ($makeShortcut) {
    # Called in this process, not through another powershell.exe -File: that
    # route strips the quotes around the script path, and a checkout path with
    # a space in it then breaks the shortcut.
    try {
        & $ShortcutHelper -LnkPath $shortcutPath -Target $VenvPyw -Arguments "`"$GuiScript`"" `
            -WorkDir $Root -Icon "$IconPath,0" -Description $AppName -AppId $AppId
        if (-not (Test-Path -LiteralPath $shortcutPath)) { throw 'the shortcut file was not written' }
        Say '    OK - created the desktop shortcut.'
    } catch {
        Warn "Couldn't create the desktop shortcut: $($_.Exception.Message)"
        $makeShortcut = $false
    }
}

Say ''
Say 'Done.'
if ($makeShortcut) {
    Say "    Start the app from the '$AppName' shortcut on your desktop."
} else {
    Say '    Start the app from this folder with:  venv\Scripts\pythonw.exe youtube_gui.py'
}
Say '    Re-run install-program.bat any time; uninstall-program.bat removes it.'
if (Confirm-Choice "Start $AppName now?" 'Y') {
    Start-Process -FilePath $VenvPyw -ArgumentList "`"$GuiScript`"" -WorkingDirectory $Root
}
