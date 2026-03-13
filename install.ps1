#Requires -Version 5.1
<#
.SYNOPSIS
    DevBuddy installer for Windows
.DESCRIPTION
    Installs Go (if missing), builds DevBuddy, adds it to PATH,
    and optionally registers it as a login-time Task Scheduler entry.
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install.ps1
#>

$ErrorActionPreference = 'Stop'

$BinaryName = 'devbuddy.exe'
$InstallDir = "$env:LOCALAPPDATA\DevBuddy"
$ConfigDir  = "$env:APPDATA\DevBuddy"

function Write-Step { param([string]$msg) Write-Host "`n==> $msg" -ForegroundColor Cyan }
function Write-OK   { param([string]$msg) Write-Host "  [OK] $msg" -ForegroundColor Green }
function Write-Warn { param([string]$msg) Write-Host "  [!]  $msg" -ForegroundColor Yellow }
function Write-Fail { param([string]$msg) Write-Host "  [X]  $msg" -ForegroundColor Red; exit 1 }

function Refresh-Path {
    $env:Path = [System.Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' +
                [System.Environment]::GetEnvironmentVariable('Path', 'User')
}

Write-Host ""
Write-Host "  DevBuddy Installer" -ForegroundColor White -BackgroundColor DarkBlue
Write-Host "  ==================" -ForegroundColor DarkGray
Write-Host ""

# -- Check / install Go -------------------------------------------------------
Write-Step "Checking for Go"

$goCmd = Get-Command go -ErrorAction SilentlyContinue

if (-not $goCmd) {
    Write-Warn "Go not found - attempting automatic installation"

    $winget = Get-Command winget -ErrorAction SilentlyContinue
    $choco  = Get-Command choco  -ErrorAction SilentlyContinue

    if ($winget) {
        Write-Host "  Using winget..." -ForegroundColor DarkGray
        winget install --id GoLang.Go --silent --accept-package-agreements --accept-source-agreements
        Refresh-Path
    }
    elseif ($choco) {
        Write-Host "  Using Chocolatey..." -ForegroundColor DarkGray
        choco install golang -y
        Refresh-Path
    }
    else {
        # Fallback: download MSI directly from go.dev
        $GoVersion = '1.23.4'
        $Msi       = "go$GoVersion.windows-amd64.msi"
        $TmpMsi    = "$env:TEMP\$Msi"

        Write-Host "  Downloading Go $GoVersion from go.dev..." -ForegroundColor DarkGray
        Invoke-WebRequest -Uri "https://go.dev/dl/$Msi" -OutFile $TmpMsi -UseBasicParsing

        Write-Host "  Running installer (this may take a moment)..." -ForegroundColor DarkGray
        Start-Process msiexec.exe -ArgumentList "/i `"$TmpMsi`" /quiet /norestart" -Wait
        Remove-Item $TmpMsi -Force
        Refresh-Path
    }

    $goCmd = Get-Command go -ErrorAction SilentlyContinue
    if (-not $goCmd) {
        Write-Fail "Go installation failed. Please install manually: https://go.dev/dl/"
    }
}

Write-OK "$(go version)"

# -- Build --------------------------------------------------------------------
Write-Step "Building DevBuddy"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $ScriptDir

& go build -ldflags="-s -w" -o $BinaryName .
if ($LASTEXITCODE -ne 0) { Write-Fail "Build failed. Check output above." }

Write-OK "Binary built: $ScriptDir\$BinaryName"

# -- Install binary -----------------------------------------------------------
Write-Step "Installing to $InstallDir"

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
New-Item -ItemType Directory -Force -Path $ConfigDir  | Out-Null
Copy-Item -Force "$ScriptDir\$BinaryName" "$InstallDir\$BinaryName"
Write-OK "Binary installed: $InstallDir\$BinaryName"

$userPath = [System.Environment]::GetEnvironmentVariable('Path', 'User')
if ($userPath -notlike "*$InstallDir*") {
    [System.Environment]::SetEnvironmentVariable('Path', "$userPath;$InstallDir", 'User')
    $env:Path += ";$InstallDir"
    Write-OK "Added $InstallDir to PATH"
}
else {
    Write-OK "$InstallDir already in PATH"
}

# -- Optional: start on login -------------------------------------------------
Write-Host ""
$wantTask = Read-Host "  Start DevBuddy automatically on login? [y/N]"

if ($wantTask -match '^[Yy]') {
    Write-Step "Registering Task Scheduler entry"

    $TaskName = 'DevBuddy'

    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue

    $Action = New-ScheduledTaskAction -Execute "$InstallDir\$BinaryName" -WorkingDirectory $ConfigDir

    $CurrentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name

    $Trigger = New-ScheduledTaskTrigger -AtLogOn -User $CurrentUser

    $Settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -StartWhenAvailable

    $Principal = New-ScheduledTaskPrincipal -UserId $CurrentUser -LogonType Interactive -RunLevel Limited

    Register-ScheduledTask -TaskName $TaskName -Action $Action -Trigger $Trigger -Settings $Settings -Principal $Principal -Force | Out-Null

    Write-OK "Task registered - DevBuddy will start at every login"
    Write-OK "Manage: Task Scheduler Library -> DevBuddy"
}

# -- Optional: start now ------------------------------------------------------
Write-Host ""
$startNow = Read-Host "  Start DevBuddy now? [Y/n]"

if ($startNow -notmatch '^[Nn]') {
    Start-Process "$InstallDir\$BinaryName" -WorkingDirectory $ConfigDir -WindowStyle Hidden
    Start-Sleep -Milliseconds 500
    Write-OK "DevBuddy started"
}

# -- Done ---------------------------------------------------------------------
Write-Host ""
Write-Host "  DevBuddy installed successfully!" -ForegroundColor Green
Write-Host ""
Write-Host "  Run:         devbuddy"
Write-Host "  Custom port: devbuddy -port 9000"
Write-Host "  Web UI:      http://localhost:7000/__devbuddy__/"
Write-Host "  Config:      $ConfigDir\devbuddy.json"
Write-Host ""
