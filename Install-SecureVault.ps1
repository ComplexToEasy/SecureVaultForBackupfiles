#Requires -Version 5.1
<#
.SYNOPSIS
    Installs SecureVault Backup Tool per-user (default, no admin) or for all users.
.DESCRIPTION
    ADV-09 installer payload script. Copies the application files, creates Start Menu
    and Desktop shortcuts, and registers Add/Remove Programs uninstall entries.
    Per-user installs write HKCU and %LOCALAPPDATA%; the GUI then runs with least
    privilege and uses SecureVault.Helper.ps1 for privileged operations.
.PARAMETER PayloadDir
    Directory containing the application files (defaults to this script's folder).
.PARAMETER InstallDir
    Destination directory. Defaults to %LOCALAPPDATA%\SecureVaultBackup (per-user)
    or %ProgramFiles%\SecureVaultBackup (AllUsers).
.PARAMETER AllUsers
    Install for all users (requires Administrator; writes HKLM and Common Start Menu).
.PARAMETER Silent
    Suppress completion message boxes.
#>
param(
    [string]$PayloadDir = "",
    [string]$InstallDir = "",
    [string]$Version = "",
    [switch]$AllUsers,
    [switch]$Silent,
    [switch]$NoDesktopShortcut
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Show-InstallMessage {
    param([string]$Text, [string]$Caption = "SecureVault Backup Setup", [string]$Icon = "Information")
    if ($Silent) { return }
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
        $mbIcon = [System.Windows.Forms.MessageBoxIcon]::$Icon
        [System.Windows.Forms.MessageBox]::Show($Text, $Caption,
            [System.Windows.Forms.MessageBoxButtons]::OK, $mbIcon) | Out-Null
    } catch {
        Write-Host $Text
    }
}

function Test-InstallAdmin {
    try {
        $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $p = New-Object System.Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

try {
    if ([string]::IsNullOrWhiteSpace($PayloadDir)) { $PayloadDir = $PSScriptRoot }
    if (-not (Test-Path -LiteralPath $PayloadDir -PathType Container)) {
        throw "Installer payload folder was not found: $PayloadDir"
    }

    $sourceRoot = (Resolve-Path -LiteralPath $PayloadDir).Path
    $mainSource = Join-Path $sourceRoot "SecureVaultBackup.ps1"
    if (-not (Test-Path -LiteralPath $mainSource -PathType Leaf)) {
        throw "SecureVaultBackup.ps1 was not found in the payload folder."
    }

    if ([string]::IsNullOrWhiteSpace($Version)) {
        $rawMain = [System.IO.File]::ReadAllText($mainSource, [System.Text.Encoding]::UTF8)
        if ($rawMain -match '\$script:AppVersion\s*=\s*"([^"]+)"') { $Version = $Matches[1] } else { $Version = "0.0.0" }
    }
    if ([string]::IsNullOrWhiteSpace($InstallDir)) {
        if ($AllUsers) {
            $base = [Environment]::GetFolderPath("ProgramFiles")
            if ([string]::IsNullOrWhiteSpace($base)) { $base = $env:ProgramFiles }
            $InstallDir = Join-Path $base "SecureVaultBackup"
        } else {
            $base = [Environment]::GetFolderPath("LocalApplicationData")
            if ([string]::IsNullOrWhiteSpace($base)) { $base = $env:LOCALAPPDATA }
            $InstallDir = Join-Path $base "SecureVaultBackup"
        }
    }
    $InstallDir = [System.IO.Path]::GetFullPath($InstallDir)

    if ($AllUsers -and -not (Test-InstallAdmin)) {
        throw "Installing for all users requires Administrator rights. Re-run the installer elevated or use the default per-user install."
    }

    if (-not (Test-Path -LiteralPath $InstallDir)) {
        New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    }

    $filesToInstall = @(
        "SecureVaultBackup.ps1",
        "SecureVault.Helper.ps1",
        "Launch_SecureVault.bat",
        "Uninstall_SecureVault.ps1",
        "README.md",
        "PROJECT_SUMMARY.md",
        "SecureVault_Documentation.docx"
    )
    $installedFiles = New-Object System.Collections.Generic.List[string]
    foreach ($name in $filesToInstall) {
        $src = Join-Path $sourceRoot $name
        if (Test-Path -LiteralPath $src -PathType Leaf) {
            $dst = Join-Path $InstallDir $name
            Copy-Item -LiteralPath $src -Destination $dst -Force -ErrorAction Stop
            $installedFiles.Add($name) | Out-Null
        }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $InstallDir "SecureVaultBackup.ps1") -PathType Leaf)) {
        throw "Installation failed: SecureVaultBackup.ps1 was not copied."
    }
    if (-not (Test-Path -LiteralPath (Join-Path $InstallDir "SecureVault.Helper.ps1") -PathType Leaf)) {
        throw "Installation failed: SecureVault.Helper.ps1 was not copied."
    }

    # Start Menu shortcuts
    if ($AllUsers) {
        $programsRoot = [Environment]::GetFolderPath("CommonPrograms")
        if ([string]::IsNullOrWhiteSpace($programsRoot)) { $programsRoot = Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs" }
    } else {
        $programsRoot = [Environment]::GetFolderPath("Programs")
    }
    $startMenuFolder = Join-Path $programsRoot "SecureVault Backup"
    if (-not (Test-Path -LiteralPath $startMenuFolder)) {
        New-Item -ItemType Directory -Path $startMenuFolder -Force | Out-Null
    }

    $wsh = New-Object -ComObject WScript.Shell
    $psExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    if (-not (Test-Path -LiteralPath $psExe)) { $psExe = "powershell.exe" }
    $mainTarget = Join-Path $InstallDir "SecureVaultBackup.ps1"
    $launchArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $mainTarget + '" -PrivilegeSeparation'
    $iconLocation = Join-Path $env:SystemRoot "System32\shell32.dll,77"

    $lnkPath = Join-Path $startMenuFolder "SecureVault Backup.lnk"
    $sc = $wsh.CreateShortcut($lnkPath)
    $sc.TargetPath = $psExe
    $sc.Arguments = $launchArgs
    $sc.WorkingDirectory = $InstallDir
    $sc.Description = "SecureVault Backup Tool v$Version"
    $sc.IconLocation = $iconLocation
    $sc.Save()

    $uninstallScript = Join-Path $InstallDir "Uninstall_SecureVault.ps1"
    $uninstallLnk = Join-Path $startMenuFolder "Uninstall SecureVault Backup.lnk"
    $sc2 = $wsh.CreateShortcut($uninstallLnk)
    $sc2.TargetPath = $psExe
    $sc2.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $uninstallScript + '"' + $(if ($AllUsers) { ' -AllUsers' } else { '' })
    $sc2.WorkingDirectory = $InstallDir
    $sc2.Description = "Uninstall SecureVault Backup Tool"
    $sc2.IconLocation = $iconLocation
    $sc2.Save()

    $desktopLnk = ""
    if (-not $NoDesktopShortcut) {
        if ($AllUsers) {
            $desktopDir = [Environment]::GetFolderPath("CommonDesktopDirectory")
        } else {
            $desktopDir = [Environment]::GetFolderPath("DesktopDirectory")
        }
        if (-not [string]::IsNullOrWhiteSpace($desktopDir) -and (Test-Path -LiteralPath $desktopDir)) {
            $desktopLnk = Join-Path $desktopDir "SecureVault Backup.lnk"
            $sc3 = $wsh.CreateShortcut($desktopLnk)
            $sc3.TargetPath = $psExe
            $sc3.Arguments = $launchArgs
            $sc3.WorkingDirectory = $InstallDir
            $sc3.Description = "SecureVault Backup Tool v$Version"
            $sc3.IconLocation = $iconLocation
            $sc3.Save()
        }
    }

    # Add/Remove Programs uninstall entry
    $uninstallKeyPath = if ($AllUsers) {
        "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\SecureVaultBackup"
    } else {
        "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\SecureVaultBackup"
    }
    if (-not (Test-Path -LiteralPath $uninstallKeyPath)) {
        New-Item -Path $uninstallKeyPath -Force | Out-Null
    }
    $quietUninstall = '-NoProfile -ExecutionPolicy Bypass -File "' + $uninstallScript + '" -Silent' + $(if ($AllUsers) { ' -AllUsers' } else { '' })
    $uninstallCmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "' + $uninstallScript + '"' + $(if ($AllUsers) { ' -AllUsers' } else { '' })
    $estimatedKb = 0
    try {
        $sum = (Get-ChildItem -LiteralPath $InstallDir -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
        if ($sum) { $estimatedKb = [int][Math]::Ceiling($sum / 1KB) }
    } catch { }
    $regValues = [ordered]@{
        DisplayName          = "SecureVault Backup Tool"
        DisplayVersion       = [string]$Version
        Publisher            = "Complex To Easy"
        Developer            = "Aarif Rashid"
        DisplayIcon          = $iconLocation
        InstallLocation      = $InstallDir
        InstallDate          = (Get-Date -Format "yyyyMMdd")
        UninstallString      = $uninstallCmd
        QuietUninstallString = $quietUninstall
        EstimatedSize        = [int]$estimatedKb
        NoModify             = 1
        NoRepair             = 1
        InstallScope         = $(if ($AllUsers) { "AllUsers" } else { "PerUser" })
    }
    foreach ($k in $regValues.Keys) {
        New-ItemProperty -Path $uninstallKeyPath -Name $k -Value $regValues[$k] -PropertyType $(if ($regValues[$k] -is [int]) { "DWord" } else { "String" }) -Force | Out-Null
    }

    # Install manifest for uninstall/diagnostics
    $manifest = [ordered]@{
        Product       = "SecureVault Backup Tool"
        Version       = [string]$Version
        Publisher     = "Complex To Easy"
        Scope         = $(if ($AllUsers) { "AllUsers" } else { "PerUser" })
        InstallDir    = $InstallDir
        InstalledAt   = (Get-Date).ToString("o")
        StartMenuLnk  = $lnkPath
        UninstallLnk  = $uninstallLnk
        DesktopLnk    = $desktopLnk
        UninstallKey  = $uninstallKeyPath
        Files         = @($installedFiles.ToArray())
    }
    $manifestPath = Join-Path $InstallDir "install-manifest.json"
    $json = $manifest | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($manifestPath, $json, (New-Object System.Text.UTF8Encoding($false)))

    Show-InstallMessage "SecureVault Backup Tool v$Version has been installed to:`r`n$InstallDir`r`n`r`nLaunch it from the Start Menu: SecureVault Backup"
    exit 0
} catch {
    Show-InstallMessage ("Installation failed:`r`n" + $_.Exception.Message) "SecureVault Backup Setup" "Error"
    Write-Error $_.Exception.Message
    exit 1
}
