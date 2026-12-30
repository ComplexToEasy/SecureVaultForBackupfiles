#Requires -Version 5.1
<#
.SYNOPSIS
    Uninstalls SecureVault Backup Tool and removes Start Menu / Add/Remove Programs entries.
.DESCRIPTION
    ADV-09 uninstaller. Works from the installed copy (UninstallString from Windows
    Settings) or from the repository. Removes shortcuts, uninstall registry entry
    and program files. User vaults and %APPDATA%\SecureVaultTool data are kept by
    default; pass -RemoveUserData to delete SecureVaultTool app data/config too.
#>
param(
    [string]$InstallDir = "",
    [switch]$AllUsers,
    [switch]$RemoveUserData,
    [switch]$Silent
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Show-UninstallMessage {
    param([string]$Text, [string]$Caption = "SecureVault Backup Uninstall", [string]$Icon = "Information")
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

function Test-UninstallAdmin {
    try {
        $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $p = New-Object System.Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

try {
    $keys = @(
        "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\SecureVaultBackup",
        "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\SecureVaultBackup"
    )
    $regPath = ""
    foreach ($k in $keys) {
        if (Test-Path -LiteralPath $k) { $regPath = $k; break }
    }

    if ([string]::IsNullOrWhiteSpace($InstallDir)) {
        if ($regPath) {
            try {
                $props = Get-ItemProperty -Path $regPath -ErrorAction Stop
                if ($props.PSObject.Properties.Match("InstallLocation").Count -gt 0 -and $props.InstallLocation) {
                    $InstallDir = [string]$props.InstallLocation
                }
                if ($props.PSObject.Properties.Match("InstallScope").Count -gt 0 -and [string]$props.InstallScope -eq "AllUsers") {
                    $AllUsers = $true
                }
            } catch { }
        }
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

    $removed = New-Object System.Collections.Generic.List[string]

    # Remove shortcuts
    if ($AllUsers) {
        $programsRoot = [Environment]::GetFolderPath("CommonPrograms")
        $desktopDir = [Environment]::GetFolderPath("CommonDesktopDirectory")
        if ([string]::IsNullOrWhiteSpace($programsRoot)) { $programsRoot = Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs" }
    } else {
        $programsRoot = [Environment]::GetFolderPath("Programs")
        $desktopDir = [Environment]::GetFolderPath("DesktopDirectory")
    }
    $startMenuFolder = Join-Path $programsRoot "SecureVault Backup"
    if (Test-Path -LiteralPath $startMenuFolder) {
        Remove-Item -LiteralPath $startMenuFolder -Recurse -Force -ErrorAction SilentlyContinue
        $removed.Add($startMenuFolder) | Out-Null
    }
    foreach ($lnk in @((Join-Path $programsRoot "SecureVault Backup.lnk"), (Join-Path $desktopDir "SecureVault Backup.lnk"))) {
        if ($lnk -and (Test-Path -LiteralPath $lnk)) {
            Remove-Item -LiteralPath $lnk -Force -ErrorAction SilentlyContinue
            $removed.Add($lnk) | Out-Null
        }
    }

    # Remove registry uninstall entries (both scopes are harmless to check)
    foreach ($k in $keys) {
        if (Test-Path -LiteralPath $k) {
            $needAdmin = $k.StartsWith("HKLM:")
            if ($needAdmin -and -not (Test-UninstallAdmin)) {
                Write-Warning "Administrator rights are required to remove the all-users uninstall entry: $k"
                continue
            }
            try {
                Remove-Item -Path $k -Recurse -Force -ErrorAction Stop
                $removed.Add($k) | Out-Null
            } catch {
                Write-Warning "Could not remove registry key ${k}: $($_.Exception.Message)"
            }
        }
    }

    # Remove installed files. Keep a small self-delete fallback for the running script.
    if (Test-Path -LiteralPath $InstallDir) {
        $selfName = "Uninstall_SecureVault.ps1"
        Get-ChildItem -LiteralPath $InstallDir -Force -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                if ($_.PSIsContainer) {
                    Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
                } else {
                    Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
                }
            } catch { }
        }
        if (-not (Get-ChildItem -LiteralPath $InstallDir -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne $selfName })) {
            try { Remove-Item -LiteralPath $InstallDir -Recurse -Force -ErrorAction Stop } catch { }
        }
        if (Test-Path -LiteralPath $InstallDir) {
            # Schedule removal of the remaining folder after this process exits.
            $cmd = 'ping -n 3 127.0.0.1 >nul & rmdir /s /q "' + $InstallDir + '"'
            try { Start-Process -FilePath "cmd.exe" -ArgumentList '/c ' + $cmd -WindowStyle Hidden -ErrorAction SilentlyContinue | Out-Null } catch { }
        }
        $removed.Add($InstallDir) | Out-Null
    }

    if ($RemoveUserData) {
        $dataDir = Join-Path $env:APPDATA "SecureVaultTool"
        if (Test-Path -LiteralPath $dataDir) {
            Remove-Item -LiteralPath $dataDir -Recurse -Force -ErrorAction SilentlyContinue
            $removed.Add($dataDir) | Out-Null
        }
        $localData = Join-Path $env:LOCALAPPDATA "SecureVaultTool"
        if (Test-Path -LiteralPath $localData) {
            Remove-Item -LiteralPath $localData -Recurse -Force -ErrorAction SilentlyContinue
            $removed.Add($localData) | Out-Null
        }
    }

    Show-UninstallMessage "SecureVault Backup Tool has been uninstalled.`r`n`r`nUser vaults were not deleted."
    exit 0
} catch {
    Show-UninstallMessage ("Uninstall failed:`r`n" + $_.Exception.Message) "SecureVault Backup Uninstall" "Error"
    Write-Error $_.Exception.Message
    exit 1
}
