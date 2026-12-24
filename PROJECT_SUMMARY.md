# SecureVault Backup Tool — Project Summary

_Last updated: 2026-12-24_

## What it is

A Windows PowerShell (WinForms GUI) application that maintains an **encrypted, offline
virtual-disk vault** (a `.vhd` file) for backups. Files are copied into the mounted
vault with Robocopy, then the vault is dismounted and locked so ransomware running on
the machine has no drive letter or file path to attack.

## Repository contents

```
D:\Projects\SecureVaultForBackupfiles\
├── SecureVaultBackup.ps1          # Main application (~163 KB, 3,147 lines, parses clean)
├── Launch_SecureVault.bat         # Launcher — elevates to Admin, starts the GUI
├── README.md                      # End-user guide
├── SecureVault_Documentation.docx # Generated reference document
├── build_doc.ps1                  # Generator script for the .docx (Office Open XML)
├── PROJECT_SUMMARY.md             # This file
└── _archive\
    └── pre-cleanup-2026-12-24.zip # Snapshot of 33 old/corrupt/scratch files removed on cleanup
```

## Main script (`SecureVaultBackup.ps1`)

- **Requirements:** Windows 10/11, PowerShell 5.1+, Administrator privileges, Robocopy,
  BitLocker (Pro/Enterprise for encryption; Home still works without encryption).
- **Encoding:** UTF-8 with BOM; uses real Unicode (em-dashes, box drawing, arrows) in the UI.
- **Entry point:** GUI by default; supports `-AutoBackup` switch for silent runs via
  Task Scheduler.
- **State:** uses strict mode and stops on errors.

### Core workflow

1. **Create vault** — checks disk space, creates a `.vhd` via diskpart, initializes and
   mounts it on the chosen drive letter, optionally enables BitLocker.
2. **Open + Backup** — mounts/unlocks the vault, runs the VHD integrity-hash check and
   network-isolation warning, copies each configured source into a timestamped backup
   folder using Robocopy, records history.
3. **Lock vault** — flushes, dismounts, marks the `.vhd` read-only, stores/refreshes the
   integrity baseline.
4. **Restore** — built-in restore dialog to pick a backup point and target location.
5. **Change password** — password-strength checked, optionally updates the DPAPI-saved password.

### Feature areas (from functions in the script)

| Area | Functions / behavior |
|---|---|
| Vault lifecycle | `New-VaultVHD`, `Mount-VaultVHD`, `Dismount-VaultVHD`, `Test-VaultDiskSpace`, `Test-VaultSpace`, `Get-VaultSizeSuggestion` |
| Encryption | `Enable-VaultBitLocker`, `Unlock-VaultBitLocker`, `Export-RecoveryKey`, `Change-VaultPassword`, `Test-PasswordStrength` |
| Backup engine | `Start-VaultBackup`, `Add-BackupHistory`, `Get-BackupHistory`, `New-BackupReport` |
| Defense layers | `Set-VaultReadOnly`, `Enable-ShadowCopy`, `Enable-CFA` (Controlled Folder Access), `Set-WormMode`, `Copy-VaultToSecondary` |
| Integrity / canary | `Save-VhdHash`, `Test-VhdHash`, `Test-BackupAnomaly`, `Test-VaultHealth`, `Protect-CanaryFiles`, `Test-CanaryFiles` |
| Automation | `Register-BackupTask`, `Remove-BackupTask`, `Get-BackupTaskStatus`, `Register-UsbWatcher`, `Get-Profiles`, `Save-Profile` |
| Alerts / notifications | `Write-EventNotification`, `Show-BalloonTip`, `Send-WebhookAlert`, `Send-EmailAlert`, tray icon |
| UI | WinForms GUI with dashboard, 3-2-1 status panel, schedule list, history list, settings, log |
| Config / secrets | Config + history + hash + profiles stored under `%APPDATA%\SecureVaultTool\`; saved vault password protected with Windows DPAPI |

### Stored data locations (`%APPDATA%\SecureVaultTool\`)

- `config.json` — vault path, mount letter, backup sources, settings
- `vaultpwd.dat` — DPAPI-protected saved password (optional)
- `backup_history.json` — backup run history
- `vault_hash.dat` — `.vhd` integrity baseline
- `profiles.json` — named configuration profiles
- Scheduled task name: `SecureVaultAutoBackup`

## Notes / known issues

- `build_doc.ps1` now writes `SecureVault_Documentation.docx` next to itself via
  `$PSScriptRoot` (previously hard-coded to the old `Downloads` folder) and carries a
  UTF-8 BOM so Windows PowerShell 5.1 reads its Unicode text correctly. Regenerated
  output: 21.3 KB, 12 sections, 9 tables.
- `README.md` has been rewritten to cover both the basic workflow and the advanced
  features (scheduling, WORM mode, canary files, webhook alerts, 3-2-1 tracking,
  pre/post scripts, profiles, integrity checks).
- The directory is not a Git repository.
- `_archive\pre-cleanup-2026-12-24.zip` is a safety backup of removed scratch files and
  duplicate script variants; it can be deleted once no longer needed.
