# SecureVault Backup Tool — Project Summary

**Brand:** Complex To Easy  
**Developer:** Aarif Rashid

_Last updated: 2026-12-27 (lock/create hardening + pre-open source checks)_

## What it is

A Windows PowerShell (WinForms GUI) application that maintains an **encrypted, offline
virtual-disk vault** (a `.vhd` file) for backups. Files are copied into the mounted
vault with Robocopy, then the vault is dismounted and locked so ransomware running on
the machine has no drive letter or file path to attack.

## Repository contents

```
D:\Projects\SecureVaultForBackupfiles\
├── SecureVaultBackup.ps1          # Main application (~222 KB, ~4,400 lines, parses clean)
├── Launch_SecureVault.bat         # Launcher — elevates to Admin, starts the GUI (branded banner)
├── README.md                      # End-user guide
├── SecureVault_Documentation.docx # Generated reference document
├── build_doc.ps1                  # Generator script for the .docx (Office Open XML)
├── PROJECT_SUMMARY.md             # This file
├── TODO.md                        # Advanced enhancement roadmap and progress tracker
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

1. **Create vault** — validates path, size, drive letter, existing file and in-use
   letter, creates a `.vhd` via diskpart, mounts it on the chosen drive letter, verifies
   the drive/label, cleans up only its own partial VHD on failure, and optionally enables
   BitLocker (a failed BitLocker step produces an explicit warning, not clean success).
2. **Open + Backup** — before mounting/unlocking, checks source canaries and compares
   current source metadata against the per-profile baseline (`Test-CanaryFiles`,
   `Test-SourceChangeAnomaly`); only then runs the VHD integrity-hash check and
   network-isolation warning, mounts/unlocks the vault, lifts WORM while mounted, copies
   each configured source into the backup mirror using Robocopy while honoring exclude
   rules, records history, and saves a fresh source baseline (`Save-SourceBaseline`).
3. **Lock vault** — shared `Lock-VaultVHD` sequence: applies/re-arms WORM deny-delete
   while still mounted, locks BitLocker, verifies VHD detach (throws if still attached),
   verifies read-only, then VSS/secondary copy. UI, FormClosing and AutoBackup all use
   this helper and surface any layer warnings honestly.
4. **Restore** — built-in restore dialog to pick a backup point and target location.
5. **Change password** — password-strength checked, optionally updates the DPAPI-saved password.

### Feature areas (from functions in the script)

| Area | Functions / behavior |
|---|---|
| Vault lifecycle | `Invoke-DiskpartScript`, `Test-VaultDiskAttached`, `Test-DriveLetterInUse`, `New-VaultVHD`, `Mount-VaultVHD`, `Dismount-VaultVHD`, `Lock-VaultVHD`, `Test-VaultDiskSpace`, `Test-VaultSpace`, `Get-VaultSizeSuggestion` |
| Encryption | `Enable-VaultBitLocker`, `Unlock-VaultBitLocker`, `Export-RecoveryKey`, `Change-VaultPassword`, `Test-PasswordStrength` |
| Backup engine | `Start-VaultBackup`, `Add-BackupHistory`, `Get-BackupHistory`, `New-BackupReport` |
| Exclude rules | `ConvertTo-ExcludeRules` parses rule text (newline/space/comma separated, quoted paths, rejects absolute/`..`); `ConvertTo-SourceExcludeMap` / `Get-EffectiveExcludeRules` combine global rules with optional per-source rules (stored as `SourceExcludes` in the profile config); `Test-PathExcluded` matches file/folder names at any depth (`*.log`, `node_modules`, `.bin`) or source-relative paths (`src\generated`); `Get-SourceSizeBytes` powers `Test-VaultSpace` and `Get-VaultSizeSuggestion`; `Remove-ExcludedFromDestination` cleans stale mirror entries; effective rules also apply to Robocopy `/XF` `/XD`, snapshot pre-copy, and single-file sources |
| Defense layers | `Set-VaultReadOnly`, `Grant-CFAHostAccess`, `Enable-ShadowCopy`, `Enable-CFA` (Controlled Folder Access), `Test-WormDenyAce`, `Set-WormMode`, `Set-VaultWormProtection`, `Copy-VaultToSecondary` |
| Integrity / canary | `Save-VhdHash`, `Test-VhdHash`, `Test-BackupAnomaly`, `Test-VaultHealth`, `Protect-CanaryFiles`, `Test-CanaryFiles`, `Get-SourceBaselinePath`, `Get-SourceStateMap`, `Save-SourceBaseline`, `Test-SourceChangeAnomaly` |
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
- `source_baseline.json` / `source_baseline_<profile>.json` — pre-open source change-detection baseline (size + LastWriteTimeUtc per non-excluded file, per profile)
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
- Lock hardening: CFA allowlists only `attrib.exe` (not PowerShell) so read-only changes
  can still be made under Controlled Folder Access; `Set-VaultReadOnly` verifies the
  real `IsReadOnly` value and reports failure. WORM deny-delete is applied before
  BitLocker lock/detach, lifted while the vault is open for backup/restore, and re-armed
  on lock and auto-backup abort paths. Dismount throws if the VHD remains attached, and
  the lock button/FormClosing copy reports warnings or errors instead of clean success.
- Create hardening: valid single drive letter and safe path/label checks, existing-file
  and in-use-letter prechecks, partial-VHD cleanup limited to files this call created,
  volume label verification, and an explicit "Vault Created — Encryption Failed" warning
  when BitLocker fails.
- Pre-open source checks: GUI OPEN+BACKUP and AutoBackup run `Test-CanaryFiles` and
  `Test-SourceChangeAnomaly` before mounting/unlocking the vault. The source baseline
  stores file size and LastWriteTimeUtc for non-excluded files and ignores files excluded
  by current global/per-source rules; an alert fires at >=40% changed with at least 5
  changed files. GUI shows a Yes/No warning (Yes aborts; vault stays closed); AutoBackup
  aborts with exit code 4 without mounting (and alerts via log/event/webhook). The
  baseline is refreshed after each successful backup, and brand-new sources no longer
  trigger a missing-canary false alarm.
- README, `PROJECT_SUMMARY.md`, `build_doc.ps1` and the regenerated
  `SecureVault_Documentation.docx` describe the current lock/create behavior.
- Git repository initialized on branch `main` (baseline `995ceb7`, BitLocker
  recovery-key fix `59325e3`, UI polish + branding `472e630`).
- `_archive\pre-cleanup-2026-12-24.zip` is a safety backup of removed scratch files and
  duplicate script variants; it can be deleted once no longer needed.
