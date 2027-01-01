@echo off
:: SecureVault Backup Tool - Least-Privilege Launcher (Complex To Easy)
:: Default: runs the GUI as the signed-in user and routes privileged disk,
:: BitLocker, VSS, read-only, WORM, CFA and Task Scheduler operations through
:: SecureVault.Helper.ps1 (one UAC prompt per GUI session via a reused elevated helper session).
:: Pass --elevated to start the whole app elevated instead.

if /i "%~1"=="--elevated" goto elevated

start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0SecureVaultBackup.ps1" -PrivilegeSeparation
exit /b 0

:elevated
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell.exe -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"\"%~dp0SecureVaultBackup.ps1\"\"'"
exit /b 0
