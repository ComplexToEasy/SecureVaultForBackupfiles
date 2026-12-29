# SecureVault Backup Tool — Project Summary

**Brand:** Complex To Easy  
**Developer:** Aarif Rashid

_Last updated: 2026-12-29 (multiple vaults per profile, stronger authentication, password-change hardening)_

## What it is

A Windows PowerShell (WinForms GUI) application that maintains an **encrypted, offline
virtual-disk vault** (a `.vhd` file) for backups. Files are copied into the mounted
vault with Robocopy, then the vault is dismounted and locked so ransomware running on
the machine has no drive letter or file path to attack.

## Repository contents

```
D:\Projects\SecureVaultForBackupfiles\
├── SecureVaultBackup.ps1          # Main application (~451 KB, ~8,520 lines, parses clean)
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
   rules, writes `_backup_sources.json` source-path metadata, hashes every file into the
   SHA-256 manifest, appends a manifest hash-chain entry, records history, and saves a
   fresh source baseline (`Save-SourceBaseline`).
3. **Lock vault** — shared `Lock-VaultVHD` sequence: applies/re-arms WORM deny-delete
   while still mounted, locks BitLocker, verifies VHD detach (throws if still attached),
   verifies read-only, then VSS/secondary copy. UI, FormClosing and AutoBackup all use
   this helper and surface any layer warnings honestly.
4. **Restore 2.0** — restore dialog with search, text/image preview, restore-point
   compare tab, conflict policies (Ask/Overwrite/Skip/KeepBoth), original-path metadata
   restore, relative-path folder restore and optional post-restore SHA-256 verification.
5. **Integrity & self-healing** — full-vault scrub (`Verify Vault`), chained manifest
   history, guided restore drill, and one-click `.vhd` repair from secondary copy or VSS
   snapshot (preserving the damaged file as `*.damaged_<timestamp>`). Optional
   `VerifyAfterBackup` runs the scrub after scheduled auto-backup.
6. **Change password** — strengthens the confirmation/validation flow, verifies the new
   BitLocker password protector before removing old protectors, optionally updates the
   DPAPI-saved password (reporting failures), and records `PasswordChangedAt` for
   rotation reminders.
7. **Multiple vaults per profile (ADV-04)** — each profile holds a vault list (`Vaults`)
   with stable ids, names, paths, mount letters and complete per-vault settings; the
   header **Vault** selector supports add/rename/remove, storage (history, hash, saved
   password, source baseline, schedules) is scoped per vault, and the dashboard/HTML
   report show per-vault status. Legacy single-vault configs migrate transparently.
8. **Stronger authentication (ADV-05)** — password rotation reminders with age display,
   optional Windows Hello verification gate for GUI unlock (using the saved DPAPI
   password, with password-prompt fallback), smartcard/YubiKey BitLocker certificate
   protector management, recovery-key verification during setup plus a manual button,
   and an optional auto-lock timer using the shared `Lock-VaultVHD` flow.
9. **Continuous ransomware monitoring (ADV-03)** — while the app is open, a
   `FileSystemWatcher`-backed monitor watches source changes and rechecks canary files,
   flags mass change/rename/delete bursts per source (honoring global/per-source
   exclude rules), optionally runs an allowed-process policy while the vault is open,
   and raises history/Event Log/webhook/balloon alerts plus an optional Defender quick
   scan. Active backups pause at checkpoints; AutoBackup applies the same checkpoints
   and exits with code 5 after locking the vault.

### Feature areas (from functions in the script)

| Area | Functions / behavior |
|---|---|
| Vault lifecycle | `Invoke-DiskpartScript`, `Test-VaultDiskAttached`, `Test-DriveLetterInUse`, `Test-VaultVolumeAssigned`, `Wait-VaultDrivePath`, `New-VaultVHD`, `Mount-VaultVHD`, `Dismount-VaultVHD`, `Lock-VaultVHD`, `Test-VaultDiskSpace`, `Test-VaultSpace`, `Get-VaultSizeSuggestion` |
| Encryption | `Enable-VaultBitLocker`, `Unlock-VaultBitLocker`, `Export-RecoveryKey`, `Change-VaultPassword`, `Test-PasswordStrength` |
| Stronger auth (ADV-05) | `Test-VaultRecoveryKey`, `Wait-WinRtOperation`, `Test-WindowsHelloSupport`, `Request-WindowsHelloVerification`, `Test-VaultWindowsHelloConfigured`, `Invoke-ManageBde`, `Get-VaultCertificateKind`, `Get-VaultSmartcardCertificates`, `Get-VaultSmartcardProtectors`, `Add-VaultSmartcardProtector`, `Remove-VaultSmartcardProtector`, `Update-SmartcardProtectorList`, `Update-SmartcardCertificateList`, `Show-SmartcardDialog`, `Get-PasswordAgeInfo`, `Set-VaultPasswordChangedAt`, `Update-PasswordAgeStatus`, `Show-PasswordRotationReminder`, `Get-VaultAutoLockMinutes`, `Start-AutoLockTimer`, `Stop-AutoLockTimer`, `Invoke-VaultAutoLock` |
| Multiple vaults (ADV-04) | `Get-DefaultVaultSettings`, `Get-VaultSettingsFromUI`, `ConvertTo-VaultEntryHashtable`, `Get-NormalizedVaultList`, `Find-VaultEntry`, `Get-VaultEntryField`, `Get-SelectedVaultEntry`, `Sync-CurrentVaultEntry`, `Apply-VaultSettingsToUI`, `Update-VaultSelector`, `Add-ProfileVaultEntry`, `Rename-ProfileVault`, `Remove-ProfileVault`, `Update-VaultStoragePaths`, `ConvertTo-ScopedVaultStorage` |
| Backup engine | `Start-VaultBackup`, `Add-BackupHistory`, `Get-BackupHistory`, `New-BackupReport`; writes `_backup_sources.json` and appends to the manifest chain |
| Restore 2.0 | `Show-RestoreDialog`, `Get-BackupSourceName`, `Get-BackupSourceMap`, `Resolve-OriginalRestorePath`, `Get-NonConflictingPath`, `Test-RestoredFile`, `Get-BackupFiles`, `Test-IsVaultMetadataName`, `Get-BackupPointManifest`, `Compare-BackupPoints` |
| Integrity & repair | `Get-StringSha256`, `Get-ManifestChainPath`, `Add-ManifestChainEntry`, `Test-ManifestChain`, `Test-FolderIntegrity`, `Test-VaultIntegrity`, `Invoke-VaultVerification`, `Invoke-RestoreDrillFiles`, `Start-RestoreDrill`, `Test-VhdFileSignature`, `Get-VaultRepairCandidates`, `Restore-VaultFromCandidate` |
| Exclude rules | `ConvertTo-ExcludeRules` parses rule text (newline/space/comma separated, quoted paths, rejects absolute/`..`); `ConvertTo-SourceExcludeMap` / `Get-EffectiveExcludeRules` combine global rules with optional per-source rules (stored as `SourceExcludes` in the profile config); `Test-PathExcluded` matches file/folder names at any depth (`*.log`, `node_modules`, `.bin`) or source-relative paths (`src\generated`); `Get-SourceSizeBytes` powers `Test-VaultSpace` and `Get-VaultSizeSuggestion`; `Remove-ExcludedFromDestination` cleans stale mirror entries; effective rules also apply to Robocopy `/XF` `/XD`, snapshot pre-copy, and single-file sources |
| Defense layers | `Set-VaultReadOnly`, `Grant-CFAHostAccess`, `Enable-ShadowCopy`, `Enable-CFA` (Controlled Folder Access), `Test-WormDenyAce`, `Set-WormMode`, `Set-VaultWormProtection`, `Copy-VaultToSecondary` |
| Integrity / canary | `Save-VhdHash`, `Test-VhdHash`, `Test-BackupAnomaly`, `Test-VaultHealth`, `Protect-CanaryFiles`, `Test-CanaryFiles`, `Get-SourceBaselinePath`, `Get-SourceStateMap`, `Save-SourceBaseline`, `Test-SourceChangeAnomaly` |
| Ransomware monitor (ADV-03) | `Initialize-MonitorEventType` (C# `FileSystemWatcher` event buffer), `Start-RansomwareMonitor`, `Restart-RansomwareMonitor`, `Stop-RansomwareMonitor`, `Invoke-RansomwareMonitorTick`, `Test-MonitorBurstAnomaly`, `Find-UnauthorizedVaultProcesses`, `Start-DefenderQuickScan`, `Invoke-RansomwareAlert`, `Test-MonitorBackupPausePoint`, `Update-RansomwareMonitorOptions`, `Update-MonitorStatusLabel`; watches canaries continuously, detects mass file change/rename/delete bursts (default 20 distinct files / 10 s, excludes honored), optional allowed-process policy while vault is open and optional Defender quick scan, records `ALERT` history entries, pauses active backups (AutoBackup exit code 5) |
| Automation | `Register-BackupTask`, `Remove-BackupTask`, `Get-BackupTaskStatus`, `Register-UsbWatcher`, `Get-Profiles`, `Save-Profile` |
| Alerts / notifications | `Write-EventNotification`, `Show-BalloonTip`, `Send-WebhookAlert`, `Send-EmailAlert`, tray icon |
| UI | WinForms GUI with dashboard, 3-2-1 status panel, schedule list, history list, settings, log |
| Config / secrets | Config + history + hash + profiles stored under `%APPDATA%\SecureVaultTool\`; saved vault password protected with Windows DPAPI; per-vault config includes `PasswordChangedAt`, `PasswordRotationDays` (default 90, 0=off), `UseWindowsHelloUnlock` (default false) and `AutoLockMinutes` (default 0=off) |

### Stored data locations (`%APPDATA%\SecureVaultTool\`)

- `config.json` — Default profile settings (DPAPI-encrypted): `Vaults` array (per-vault name, id, path, mount letter, sources, excludes, protection layers, monitor and authentication settings), `SelectedVault`/`SelectedVaultId`, top-level selected-vault fields, and monitor/authentication fields (`MonitorEnabled`, `MonitorDefenderScan`, `MonitorProcessPolicy`, `MonitorAllowedProcesses`, `MonitorBurstThreshold`, `MonitorBurstWindowSeconds`, `PasswordChangedAt`, `PasswordRotationDays`, `UseWindowsHelloUnlock`, `AutoLockMinutes`)
- `config_<profile>.json` — settings for each named profile, same vault-list format (DPAPI-encrypted); legacy single-vault and older configs load with safe defaults
- `vaultpwd.dat` / `vaultpwd_<profile>.dat` — optional DPAPI-protected saved vault password for the primary vault per profile
- `vaultpwd_<profile>_<vaultId>.dat` — saved password for non-primary vaults (or `vaultpwd_<vaultId>.dat` for Default)
- `backup_history.json` / `backup_history_<profile>.json` and `backup_history_<profile>_<vaultId>.json` — per-vault run history including backup, restore, verify, drill and monitor alert records (`VERIFY`, `VERIFY-FAIL`, `DRILL`, `DRILL-FAIL`, `RESTORE`, `RESTORE-WARN`, `ALERT`, with optional `Details`)
- `vault_hash.dat` / `vault_hash_<profile>.dat` and `vault_hash_<profile>_<vaultId>.dat` — per-vault `.vhd` integrity baselines
- `source_baseline.json` / `source_baseline_<profile>.json` and `source_baseline_<profile>_<vaultId>.json` — per-vault pre-open source change-detection baselines (size + LastWriteTimeUtc per non-excluded file)
- `profiles.json` — named profile list and last active profile
- Scheduled tasks: `SecureVaultAutoBackup_<n>` — each task stores its profile in the description and passes `-AutoBackup -ProfileName "<profile>"` so it loads that profile's config and saved password

Vault-internal metadata (excluded from manifests, scans and restore trees):

- `_backup_sources.json` — maps each flattened source folder/file name to its original absolute source path (written to `Backup_Current` and snapshots; drives original-location restore for D:\ E:\ etc.)
- `_backup_manifest_sha256.json` — SHA-256 of every backed-up file in `Backup_Current`
- `_manifest_before.json` / `_manifest_after.json` — pre-run and post-run manifests kept with delta snapshots for point comparison
- `Backup_Integrity\manifest_chain.json` — hash-chained history of manifest hashes (`Seq`, `Timestamp`, `ManifestSha256`, `PrevHash`, `ChainHash`, `Note`; `GENESIS` start, material `PrevHash|Seq|Timestamp|ManifestSha256|Note`)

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
  vault-status line, profile and vault selectors and admin-status indicator; scrollable
  card-based content area with 1 px outlines around each numbered section (①–⑦);
  the Protection Layers panel includes the Stronger Authentication block (rotation days,
  password age, Windows Hello, auto-lock, Verify Recovery Key, Smartcard / YubiKey) and
  lower sections are shifted to keep progress/log/history non-overlapping; two-row
  action bar (including Verify Vault, Restore Drill and Repair Vault); activity
  log; 25-run backup history; status bar with brand and developer credit. The restore
  dialog (1086×680) has restore-point selector, search box with match counts, tree,
  destination/browse, original-location checkbox, conflict policy combo, optional
  SHA-256 verification checkbox, Preview and Compare Points tabs, log and summary.
- **Polish:** emoji glyphs (which rendered as missing-glyph boxes on some Windows
  systems) replaced with text labels and a painted vector logo; dark owner-drawn
  combo boxes; secondary buttons use readable `#DCE1F0` text; long protection
  labels shortened so the action buttons no longer overlap or clip; the Protection
  Layers panel adds the continuous ransomware monitor enable/Defender/process-policy
  controls and status line, with lower sections shifted so progress, activity log
  and backup history do not overlap; list views use the dark input colour with the
  grid lines removed.

## Notes / known issues

- `build_doc.ps1` now writes `SecureVault_Documentation.docx` next to itself via
  `$PSScriptRoot` (previously hard-coded to the old `Downloads` folder) and carries a
  UTF-8 BOM so Windows PowerShell 5.1 reads its Unicode text correctly.
- `README.md` has been rewritten to cover both the basic workflow and the advanced
  features (scheduling, WORM mode, canary files, continuous ransomware monitoring,
  webhook alerts, 3-2-1 tracking, pre/post scripts, profiles, integrity checks,
  exclude rules).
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
- Restore Experience 2.0 (ADV-01): `Show-RestoreDialog` now supports file/folder search
  with match count, preview of common text/image types (with metadata and manifest hash),
  Compare Points tab (`Added`/`Removed`/`Changed`/`Unchanged`), conflicts
  (Ask/Overwrite/Skip/KeepBoth with `name (restored).ext` naming), original-path restore
  via `_backup_sources.json` (traversal/unmapped paths rejected; legacy snapshots without
  metadata must restore to a folder), folder restore preserving relative paths, and
  post-restore SHA-256 verification against the restore-point manifest (falling back to
  source/destination hash). Restore results are recorded as `RESTORE` / `RESTORE-WARN`.
- Integrity Verification & Self-Healing (ADV-02): every backup appends a hash-chained
  entry to `Backup_Integrity\manifest_chain.json`; Verify Vault runs `Test-VaultIntegrity`
  comparing all `Backup_Current` files against the manifest (missing/modified/extra) and
  binds the current manifest to the chain's latest hash; Restore Drill copies up to 5
  sample files to a temp folder and verifies SHA-256; Repair Vault offers secondary-copy
  and VSS-snapshot candidates, validates the VHD signature (`conectix`), preserves the
  damaged `.vhd` as `*.damaged_<timestamp>`, replaces it and re-applies read-only.
  Verification/drill results are recorded in history/HTML report. The Section 5
  `Verify after backup (SHA-256)` checkbox persists as `VerifyAfterBackup` (default
  false); scheduled auto-backup runs verification after backup, alerts on failure (exit
  code 6), skips overwriting the secondary copy, and still locks the vault.
- Continuous Ransomware Monitoring (ADV-03): a C# `SecureVaultMonitorBuffer`
  (`Initialize-MonitorEventType`, thread-safe `ConcurrentQueue`) receives
  `FileSystemWatcher` events on the watcher thread; a WinForms timer drains the buffer
  on the UI thread (`Invoke-RansomwareMonitorTick`). The tick watches canaries
  (cached tracked-source baseline, rechecked on canary events and every 2 seconds),
  detects bursts of distinct change/create/delete/rename paths within 10 seconds
  (`Test-MonitorBurstAnomaly`, default 20 files; repeated events for one path count
  once; global and per-source excludes are applied), and checks the optional
  allowed-process policy while the vault is open (`Find-UnauthorizedVaultProcesses`
  flags executables under the vault drive or command lines referencing it, allowing
  names without `.exe` or full paths and skipping the app's own PID). Alerts go
  through `Invoke-RansomwareAlert` with 60 s cooldown, red log entry, `ALERT` history
  row, Event Log entry, webhook, tray balloon, status bar and GUI warning (suppressed
  during active backup/silent mode); optional `Start-DefenderQuickScan` runs
  `Start-MpScan -ScanType QuickScan` in a hidden PowerShell process. `Start-VaultBackup`
  checks `Test-MonitorBackupPausePoint` at start, before/after each source mirror,
  before/after manifest generation and before completion; an alert sets the pause
  flag and throws, and the GUI shows a paused-backup message. AutoBackup starts the
  monitor with saved settings, applies the same checkpoints, locks the vault on pause
  and exits with code 5. Monitor settings persist per profile in the DPAPI config
  (defaults: enabled on, Defender scan off, process policy off, allowlist
  `explorer.exe, powershell.exe, pwsh.exe`, burst 20 files / 10 s); older configs load
  safely. The monitor restarts on source/exclude/profile/config changes and stops on
  FormClosed. ADV-03 harness: 31/31 checks under PowerShell 5.1 and pwsh, covering
  burst logic, process policy, Defender helper, live watcher capture, canary tamper,
  excluded files, cooldowns, pause checkpoints, history/alert wiring and source
  integration points.
- Mount/attach hardening (2026-12-28): `Mount-VaultVHD` is now idempotent when the
  `.vhd` disk is already attached, skips `diskpart` attach/assign when already done,
  and confirms the drive letter through `Test-VaultVolumeAssigned` (partition-to-VHD
  mapping + `Get-Partition`) instead of requiring `Test-Path` on the filesystem. A
  BitLocker-locked attached volume therefore no longer fails with "Vault was attached
  but drive X: did not appear"; mount continues to the unlock prompt, which now uses
  `Wait-VaultDrivePath` after `Unlock-BitLocker`. If the attached vault uses a
  different drive letter than configured, mount reports an actionable error telling
  the user to lock or switch the letter. OPEN+BACKUP, OPEN VAULT ONLY, and AutoBackup
  skip the offline VHD hash check when the disk is already attached, and AutoBackup
  waits after unlocking and verifies the drive is accessible before copying; the
  auto-backup error path still detaches an attached/locked vault.
- Password-change hardening (2026-12-29): `Change-VaultPassword` validates inside the
  dialog, uses case-sensitive confirmation, verifies the new BitLocker password
  protector before removing old protectors, reports DPAPI saved-password update
  failures, uses dialogs/logging, and `Save-VaultPassword` now returns `$true/$false`.
  README password requirement corrected to 12+ chars with complexity.
- Multiple Vaults per Profile (ADV-04): each profile stores a `Vaults` list with stable
  ids (`v_<8hex>`, primary `primary`), names, paths, mount letters and full settings
  snapshots. Header **Vault** selector supports select/add/rename/remove (blocked while a
  vault is open or a backup/lock is running). Schedules, history, VHD hash, saved
  password and source baseline are scoped per vault; dashboard and HTML report show
  per-vault status. Legacy one-vault configs upgrade transparently while keeping old
  file names for the primary vault. Earlier harness checks for profile/schedule/
  source/restore/integrity/monitor suites pass.
- Stronger Authentication (ADV-05): per-vault `PasswordChangedAt` +
  `PasswordRotationDays` power an age/overdue status label and one-time overdue
  reminder; `Test-VaultRecoveryKey` verifies a readable 48-digit RecoveryPassword
  protector during encrypted-vault setup and via the **Verify Recovery Key** button
  (offering to create one if missing while unlocked). Optional Windows Hello unlock is
  gated by `UserConsentVerifier` (WinRT, PS 5.1 STA), uses the saved DPAPI password via
  `Unlock-BitLocker` + `Wait-VaultDrivePath`, and always falls back to the password
  prompt if unavailable/cancelled/failed/no saved password; enabling requires support
  and a saved DPAPI password. Smartcard/YubiKey dialog lists `CurrentUser\My`
  certificates and BitLocker protectors, adds a `PublicKey` protector with
  `manage-bde -protectors -add <mount> -Certificate -ct <thumbprint>` (confirming via
  `Get-BitLockerVolume`), removes only `PublicKey` protectors and refuses if no
  `Password` protector would remain. Optional `AutoLockMinutes` timer locks via
  `Lock-VaultVHD` after the vault stays open, defers during backup/lock, refreshes on
  successful backup and stops on normal lock/exit. Harness: 42/42 checks in PowerShell
  5.1 and pwsh (mocked BitLocker/manage-bde plus live Windows Hello availability probe);
  real BitLocker/smartcard/Windows Hello hardware paths still require live validation
  on an elevated machine with compatible hardware.
- README, `PROJECT_SUMMARY.md`, `build_doc.ps1` and the regenerated
  `SecureVault_Documentation.docx` describe the current lock/create, restore,
  integrity, continuous-monitoring, multiple-vault and stronger-authentication behavior.
- Git repository initialized on branch `main` (baseline `995ceb7`, BitLocker
  recovery-key fix `59325e3`, UI polish + branding `472e630`).
- `_archive\pre-cleanup-2026-12-24.zip` is a safety backup of removed scratch files and
  duplicate script variants; it can be deleted once no longer needed.
