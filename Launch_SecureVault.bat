@echo off
:: SecureVault Backup Tool - Launcher  (Complex To Easy)
:: This batch file launches the PowerShell GUI as Administrator

echo.
echo  =============================================
echo   SecureVault Backup Tool - Complex To Easy
echo   Developed by Aarif Rashid
echo   Launching...
echo  =============================================
echo.

:: Check if already admin
net session >nul 2>&1
if %errorLevel% neq 0 (
    echo  [!] Requesting Administrator privileges...
    powershell -Command "Start-Process cmd -ArgumentList '/c cd /d ""%~dp0"" && powershell -ExecutionPolicy Bypass -File SecureVaultBackup.ps1' -Verb RunAs"
    exit /b
)

:: Already admin — run directly
powershell -ExecutionPolicy Bypass -File "%~dp0SecureVaultBackup.ps1"
pause
