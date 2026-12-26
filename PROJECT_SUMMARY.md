# SecureVault Backup Tool — Project Summary

**Brand:** Complex To Easy  
**Developer:** Aarif Rashid

_Last updated: 2026-12-24 (UI polish + branding)_

## What it is

A Windows PowerShell (WinForms GUI) application that maintains an **encrypted, offline
virtual-disk vault** (a `.vhd` file) for backups. Files are copied into the mounted
vault with Robocopy, then the vault is dismounted and locked so ransomware running on
the machine has no drive letter or file path to attack.

## Repository contents

```
D:\Projects\SecureVaultForBackupfiles\
├── SecureVaultBackup.ps1          # Main application (~166 KB, 3,296 lines, parses clean)
├── Launch_SecureVault.bat         # Launcher — elevates to Admin, starts the GUI (branded banner)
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
   network-isolation warning, copies each configured source into the backup mirror
   using Robocopy while honoring exclude rules, records history.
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
| Exclude rules | `ConvertTo-ExcludeRules` parses rule text (newline/space/comma separated, quoted paths, rejects absolute/`..`); `ConvertTo-SourceExcludeMap` / `Get-EffectiveExcludeRules` combine global rules with optional per-source rules (stored as `SourceExcludes` in the profile config); `Test-PathExcluded` matches file/folder names at any depth (`*.log`, `node_modules`, `.bin`) or source-relative paths (`src\generated`); `Get-SourceSizeBytes` powers `Test-VaultSpace` and `Get-VaultSizeSuggestion`; `Remove-ExcludedFromDestination` cleans stale mirror entries; effective rules also apply to Robocopy `/XF` `/XD`, snapshot pre-copy, and single-file sources |
| Defense layers | `Set-VaultReadOnly`, `Enable-ShadowCopy`, `Enable-CFA` (Controlled Folder Access), `Set-WormMode`, `Copy-VaultToSecondary` |
| Integrity / canary | `Save-VhdHash`, `Test-VhdHash`, `Test-BackupAnomaly`, `Test-VaultHealth`, `Protect-CanaryFiles`, `Test-CanaryFiles` |
| Automation | `Register-BackupTask`, `Remove-BackupTask`, `Get-BackupTaskStatus`, `Register-UsbWatcher`, `Get-Profiles`, `Save-Profile` |
| Alerts / notifications | `Write-EventNotification`, `Show-BalloonTip`, `Send-WebhookAlert`, `Send-EmailAlert`, tray icon |
| UI | WinForms GUI with dashboard, 3-2-1 status panel, schedule list, history list, settings, log |
| Config / secrets | Config + history + hash + profiles stored under `%APPDATA%\SecureVaultTool\`; saved vault password protected with Windows DPAPI |

### Stored data locations (`%APPDATA%\SecureVaultTool\`)

- `config.json` — Default profile vault path, mount letter, backup sources, settings (DPAPI-encrypted)
- `config_<profile>.json` — settings for each named profile (DPAPI-encrypted)
- `vaultpwd.dat` / `vaultpwd_<profile>.dat` — optional DPAPI-protected saved vault password per profile
- `backup_history.json` — backup run history
- `vault_hash.dat` — `.vhd` integrity baseline
- `profiles.json` — named profile list and last active profile
- Scheduled tasks: `SecureVaultAutoBackup_<n>` — each task stores its profile in the description and passes `-AutoBackup -ProfileName "<profile>"` so it loads that profile's config and saved password

## UI design, colours and branding

- **Brand & developer:** `Complex To Easy` and developer `Aarif Rashid` appear in the
  window title bar (`SecureVault Backup Tool — Complex To Easy`), the header lockup
  (`SECUREVAULT BACKUP` · `by Complex To Easy` · `• Aarif Rashid, Developer`), the
  status bar (`Complex To Easy` · `• Aarif Rashid`), the tray icon tooltip and
  context menu (`About SecureVault Backup`), the startup activity log, the launcher
  banner, the README, `PROJECT_SUMMARY.md` and the generated Word documentation
  (cover, stats table, footer, and document properties with creator `Aarif Rashid`).
- **Palette:** dark navy canvas `#0F111A`, panel `#191D2D`, input `#1E2337`, border
  `#343C5C`, teal accent `#00C8A0`, green `#00D278`, danger `#FF5064`, orange
  `#FFA500`, primary text `#DCE1F0`, muted text `#8B95B8`, brand gold `#F5C551`.
- **Layout:** 820×756 fixed window; 92 px header with a vector shield/keyhole logo,
  16 pt teal wordmark, gold brand line, developer credit, subtitle, live
  vault-status line, profile selector and admin-status indicator; scrollable
  card-based content area with 1 px outlines around each numbered section (①–⑦);
  two-row action bar; activity log; 25-run backup history; status bar with brand
  and developer credit.
- **Polish:** emoji glyphs (which rendered as missing-glyph boxes on some Windows
  systems) replaced with text labels and a painted vector logo; dark owner-drawn
  combo boxes; secondary buttons use readable `#DCE1F0` text; long protection
  labels shortened so the action buttons no longer overlap or clip; list views use
  the dark input colour with grid lines removed.

## Notes / known issues

- `build_doc.ps1` now writes `SecureVault_Documentation.docx` next to itself via
  `$PSScriptRoot` (previously hard-coded to the old `Downloads` folder) and carries a
  UTF-8 BOM so Windows PowerShell 5.1 reads its Unicode text correctly.
- `README.md` has been rewritten to cover both the basic workflow and the advanced
  features (scheduling, WORM mode, canary files, webhook alerts, 3-2-1 tracking,
  pre/post scripts, profiles, integrity checks, exclude rules).
- Exclude rules are source-relative: bare names/wildcards match any file or folder at
  any depth; rules containing `\` target a path under each source root. Adding or
  changing a rule cleans stale matching items from `Backup_Current` on the next backup.
- Per-source exclude rules are edited in the Backup Sources panel for the selected
  source only and saved as `SourceExcludes` (`[{ Source, Rules }]`) in each profile's
  config; global `ExcludePatterns` still apply to every source. Older configs without
  `SourceExcludes` load cleanly with no per-source rules, and removing a source or
  switching profiles clears/resets the per-source editor state.
- Git repository initialized on branch `main` (baseline `995ceb7`, BitLocker
  recovery-key fix `59325e3`, UI polish + branding `472e630`).
- `_archive\pre-cleanup-2026-12-24.zip` is a safety backup of removed scratch files and
  duplicate script variants; it can be deleted once no longer needed.
