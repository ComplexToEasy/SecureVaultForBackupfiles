# SecureVault Backup Tool — Project Summary

**Brand:** Complex To Easy  
**Developer:** Aarif Rashid

_Last updated: 2027-01-02 (notifications and reporting: configurable email/Slack/Teams/Discord templates, severity and quiet hours, SMTP email alerts, dead-man's-switch, backup trend summaries, HTML/PDF report export, `$pnlNotify` panel, ADV-11 harness and documentation sync; automated test suite and CI (ADV-12): cross-version Pester harness/suites, runner, smoke test, release checklist and GitHub Actions parse/test/doc workflow; move-aware anomaly/burst handling so new folders and renamed files do not trigger false ransomware alerts, explicit abort/continue prompt wording, and legacy backup-history normalization; advanced scheduling and retention: GFS snapshots, missed-backup catch-up, AC/network conditions, bandwidth throttling, schedule warnings; signed installer and update flow, least-privilege GUI with narrow privileged helper reused as one elevated session per GUI run, offline Resize Vault feature, documentation sync for all completed ADV enhancements; new-folder ransomware false-positive fix, least-privilege Robocopy /COPY:DAT mirroring and single-UAC helper session)_

## What it is

A Windows PowerShell (WinForms GUI) application that maintains an **encrypted, offline
virtual-disk vault** (a `.vhd` file) for backups. Files are copied into the mounted
vault with Robocopy, then the vault is dismounted and locked so ransomware running on
the machine has no drive letter or file path to attack.

## Repository contents

```
D:\Projects\SecureVaultForBackupfiles\
├── SecureVaultBackup.ps1          # Main application (~885 KB, ~17,895 lines, parses clean)
├── Launch_SecureVault.bat         # Least-privilege launcher (--elevated starts GUI as Admin)
├── SecureVault.Helper.ps1         # Narrow allowlisted privileged helper (ADV-09)
├── Build-Installer.ps1            # Builds signed/unsigned self-extracting installer + .sha256
├── Install-SecureVault.ps1        # Per-user or all-users installer (shortcuts + uninstall entry)
├── Uninstall_SecureVault.ps1      # Uninstaller (preserves user data unless -RemoveUserData)
├── InstallerStub.cs               # Bootstrapper compiled into the setup EXE
├── New-SignedUpdateManifest.ps1   # RSA-SHA256 signed latest.json update manifest generator
├── README.md                      # End-user guide
├── SecureVault_Documentation.docx # Generated reference document
├── build_doc.ps1                  # Generator script for the .docx (Office Open XML)
├── PROJECT_SUMMARY.md             # This file
├── TODO.md                        # Advanced enhancement roadmap and progress tracker
├── Tests\                         # Pester harness, suites, runner and release smoke test (ADV-12)
├── .github\workflows\ci.yml       # CI parse/test/doc-generation workflow (ADV-12)
├── RELEASE_CHECKLIST.md           # Release verification and sign-off checklist (ADV-12)
└── _archive\
    └── pre-cleanup-2026-12-24.zip # Snapshot of 33 old/corrupt/scratch files removed on cleanup
```

## Main script (`SecureVaultBackup.ps1`)

- **Requirements:** Windows 10/11, PowerShell 5.1+, Robocopy, BitLocker (Pro/Enterprise
  for encryption; Home still works without encryption). The GUI runs with least
  privilege by default; the first privileged disk/BitLocker/VSS/CFA/WORM/schedule
  operation prompts for UAC once and reuses that elevated helper session for the rest
  of the GUI run. An Administrator account is still required for those operations and
  for `--elevated`/AutoBackup runs.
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
   verifies read-only, then VSS/secondary copy and the optional immutable offsite copy.
   UI, FormClosing, auto-lock and AutoBackup all use this helper and surface any layer
   warnings honestly (offsite failures become lock warnings and are returned in
   `OffsiteResult`).
4. **Restore 2.0** — restore dialog with search, text/image preview, restore-point
   compare tab, conflict policies (Ask/Overwrite/Skip/KeepBoth), original-path metadata
   restore, relative-path folder restore and optional post-restore SHA-256 verification.
5. **Integrity & self-healing** — full-vault scrub (`Verify Vault`), chained manifest
   history, guided restore drill, and one-click `.vhd` repair from secondary copy or VSS
   snapshot (preserving the damaged file as `*.damaged_<timestamp>`). Optional
   `VerifyAfterBackup` runs the scrub after scheduled auto-backup.
6. **Change password** — validates the new password and confirmation in the dialog,
   updates the existing BitLocker `Password` protector in place through
   `Win32_EncryptableVolume.ChangePassphrase` (BitLocker allows only one `Password`
   protector; adding a second fails with `0x80310031`), confirms the returned protector
   id, optionally updates the DPAPI-saved password (reporting failures), and records
   `PasswordChangedAt` for rotation reminders.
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
   and exits with code 5 after locking the vault. `Created` events for new files/copied
   files/new folders are ignored for burst counting; changed/deleted/renamed bursts
   still alert.
10. **Built-in User Guide (README reader)** — the header **User Guide** button opens a
    dark, resizable, read-only reader for `README.md` with markdown headings, bullets,
    tables, quotes and inline formatting rendered, a **Jump to section** list, **Find /
    Find Next** (Enter or F3, wrap-around), **Top** and **Open in Notepad**. A missing
    README shows a clear message instead of an empty window.
11. **Immutable offsite copies (ADV-06)** - the **Immutable Offsite Copies** panel
    configures a per-vault offsite provider: rotated USB/folder copies with copy
    numbering, S3-compatible Object Lock uploads (SigV4 + `x-amz-object-lock-*`) or
    Azure immutable blob Put Blob (`x-ms-immutability-policy-*`), with retention
    days/keep-last policy and offline status JSON. Locked vaults are copied offsite
    by `Lock-VaultVHD` (LOCK VAULT, auto-lock, FormClosing, scheduled auto-backup;
    auto-backup skips the offsite copy when post-backup verification fails), or on
    demand via **Copy Locked Vault Now**. Offsite status/policy/target appear in the
    offsite panel, 3-2-1 status panel and HTML report.
12. **Tamper-evident audit log (ADV-07)** - the **⑧ Tamper-Evident Audit Log** panel
    shows verification status/counts and provides **Verify Audit Log** and **Export
    Audit Log**. Create/open/backup/lock/restore/alert/verify/repair events (including
    failure/abort paths and scheduled auto-backup aborts) are appended to a per-vault
    JSONL file with a SHA-256 hash chain and a `.head.json` anchor that detects edits,
    reordering, middle deletions and tail truncation. Writes are refused when the
    existing log/anchor fails verification; details are redacted before storage, and
    the HTML report includes audit verification, counts and paths.
13. **Protection Health Dashboard (ADV-08)** - the top card shows overall health
    (`PROTECTED`/`ATTENTION`/`AT RISK`), live vault state and BitLocker encryption
    status, last backup/verification/restore drill, flags and a 13-row layer table with
    exact failure reasons. Recovery-key export/verification timestamps are tracked per
    vault; stale backups (older than 7 days), missing recovery keys and failed/missed
    schedules are flagged. The tray tooltip/menu shows the same summary and layer
    details with quick actions (Open + Backup, Open Vault, Lock Vault Now, Verify Vault,
    Restore Files, Restore Drill, Export Recovery Key), and the HTML report adds health
    summary and layer tables.
14. **Signed installer, updates & privilege separation (ADV-09)** - `Launch_SecureVault.bat`
    and installed shortcuts start the GUI with `-PrivilegeSeparation`, routing privileged
    disk, BitLocker, VSS, read-only, WORM, CFA and Task Scheduler operations through the
    allowlisted `SecureVault.Helper.ps1` helper (one elevated persistent helper session
    per GUI run, so only the first privileged operation prompts for UAC). `Build-Installer.ps1`
    packages a self-extracting setup EXE with shortcuts, uninstall registry entry and
    SHA-256 sidecar; `Install-SecureVault.ps1`/`Uninstall_SecureVault.ps1` handle
    per-user/all-users install and clean removal. The header version label and About
    dialog show version, build, privilege mode and release notes; update checks verify
    an RSA-SHA256 signed `latest.json` against a pinned key, and downloads enforce
    size/SHA-256/Authenticode/pinned-thumbprint checks before launching the installer.
15. **Offline vault resize** - **Resize Vault...** appears in **Attach Existing
    Vault** mode only and opens `Show-ResizeVaultDialog` with quick 5/6/8/10/12/15/20 GB
    preset buttons that write the equivalent MB value into an editable MB text box
    (with live MB/GB and extra-space preview). `Test-VaultResizeRequest` validates path/target/free space
    (growth + 256 MB buffer, max 2,097,152 MB / 2 TB); `Resize-VaultVHD` rejects an
    attached/busy vault and in-use mount letter, clears READ-ONLY, expands the
    detached fixed VHD via `diskpart` (`select vdisk` / `expand vdisk maximum=<MB>`),
    mounts on the selected temporary letter, unlocks BitLocker when needed, extends
    partition 1 (`select partition 1` / `extend`), re-locks/detaches with
    `Dismount-VaultVHD -SkipHashUpdate`, restores READ-ONLY, refreshes the VHD hash
    baseline and writes `Resize` audit events. Failures attempt cleanup/detach,
    restore READ-ONLY, refresh the hash when the VHD was touched and audit `FAIL`.
    The UI updates the vault's stored SizeMB and dashboard; the existing helper
    `Diskpart` validator permits `expand vdisk maximum=<n>` (1..2097152),
    `extend` and `extend filesystem` without adding a new helper operation.
16. **Advanced scheduling & retention (ADV-10)** - **Grandfather-Father-Son (GFS)
    retention** is disabled by default; when enabled it keeps the union of the newest
    `KeepCount` snapshots and the latest snapshot in each daily/weekly (Monday-start)/
    monthly/yearly bucket, preserves and reports unrecognized snapshot folders, and is
    configurable per vault (`GfsEnabled`, `GfsDaily` 7, `GfsWeekly` 4, `GfsMonthly` 12,
    `GfsYearly` 3). **Missed-backup detection and catch-up** uses Task Scheduler
    `StartWhenAvailable` plus a GUI-startup check (`Get-MissedBackupReport`,
    `Invoke-MissedBackupCatchUp`, `Invoke-StartupMissedBackupCatchUp`) with 15-minute
    grace, `CreatedAt`/`StartDate` gating for new schedules and `schedule_catchup.json`
    dedupe state. **AC-power / network conditions** (`RunOnACPowerOnly`, `RequireNetwork`)
    are applied when adding schedules or via **Apply Conditions**
    (`Update-BackupTaskConditions`), encoded in Task Scheduler settings, and rechecked in
    AutoBackup at runtime (skip with WARN audit + exit 0). **Bandwidth throttling**
    (`BandwidthLimitKBps`) applies Robocopy `/IPG` for the mirror plus throttled
    stream/file copies for snapshots, single files, secondary copies, rotated-folder
    offsite copies and S3/Azure HTTP uploads. The schedule UI shows **conflict/overlap**
    (30-minute window, 14-day horizon) and **missed-backup** warnings, which are also
    surfaced in the Protection Health Schedule layer/flag.
17. **Notifications & reporting (ADV-11)** - the **Notifications & Reporting** panel
    (`$pnlNotify`) configures minimum alert severity (`AlertMinSeverity`, default
    Info), quiet hours (`QuietHoursEnabled` off, `QuietHoursStart` 22:00,
    `QuietHoursEnd` 07:00; overnight ranges supported; Critical bypasses quiet hours),
    SMTP email alerts (`EmailEnabled` off, `EmailSmtpServer`, `EmailSmtpPort` 587,
    `EmailUseSsl` true, `EmailFrom`, `EmailTo` multiple recipients, `EmailUsername`,
    `EmailPassword` in the DPAPI config), the dead-man's-switch (`DeadManSwitchEnabled`
    off, `DeadManSwitchDays` 3, 1-365), report defaults (`ReportFormat` HTML,
    `ReportIncludeTrendSummary` true) and **Notification Templates...**/**Send Test
    Email** actions. Built-in configurable templates cover email subject/body,
    Slack, Teams and Discord with `{Severity}` `{Title}` `{Message}` `{Timestamp}`
    `{Date}` `{Time}` `{Profile}` `{Vault}` `{Tool}` tokens. The webhook channel is
    detected from the URL (Slack/Discord/Teams/Generic) and sent channel-specific JSON
    (`text` for Slack, `content`+`username` for Discord, Teams `MessageCard` with
    severity theme colour, generic text/content/title/severity). The central
    `Send-SecureVaultAlert` dispatcher enforces severity and quiet hours, then delivers
    to webhook and/or SMTP email (`System.Net.Mail.SmtpClient`). The dead-man's-switch
    checks for no successful backup history at GUI startup, on a 15-minute timer and
    after auto-backup success/failure, raises a Critical log/Event Log/audit/history/
    balloon/webhook/email alert and deduplicates per vault in `deadman_alert*.json`
    (compact `yyyyMMddHHmmss` alert key; state removed when healthy). `Get-BackupTrendSummary`
    aggregates the last 25 history records (successful backups, warnings/errors,
    average/latest duration, changed files and size MB, history window), and
    `New-BackupReport -Format HTML|PDF|Both -IncludeTrend` writes styled HTML and/or a
    dependency-free multi-page PDF (`New-SimplePdf`) from the **HTML/PDF Report**
    export dialog.

### Feature areas (from functions in the script)

| Area | Functions / behavior |
|---|---|
| Vault lifecycle | `Invoke-DiskpartScript`, `Test-VaultDiskAttached`, `Test-DriveLetterInUse`, `Test-VaultVolumeAssigned`, `Wait-VaultDrivePath`, `New-VaultVHD`, `Mount-VaultVHD`, `Dismount-VaultVHD`, `Lock-VaultVHD`, `Test-VaultDiskSpace`, `Test-VaultSpace`, `Get-VaultSizeSuggestion`, `Get-VaultVHDCurrentSizeMB`, `Test-VaultResizeRequest`, `Resize-VaultVHD` (offline grow only: validate, expand detached VHD, mount/unlock, extend partition, re-lock/restore READ-ONLY/hash/audit) |
| Encryption | `Enable-VaultBitLocker`, `Unlock-VaultBitLocker`, `Export-RecoveryKey`, `Change-VaultPassword`, `Test-PasswordStrength` |
| Stronger auth (ADV-05) | `Invoke-BitLockerPasswordChange`, `Test-VaultRecoveryKey`, `Wait-WinRtOperation`, `Test-WindowsHelloSupport`, `Request-WindowsHelloVerification`, `Test-VaultWindowsHelloConfigured`, `Invoke-ManageBde`, `Get-VaultCertificateKind`, `Get-VaultSmartcardCertificates`, `Get-VaultSmartcardProtectors`, `Add-VaultSmartcardProtector`, `Remove-VaultSmartcardProtector`, `Update-SmartcardProtectorList`, `Update-SmartcardCertificateList`, `Show-SmartcardDialog`, `Get-PasswordAgeInfo`, `Set-VaultPasswordChangedAt`, `Update-PasswordAgeStatus`, `Show-PasswordRotationReminder`, `Get-VaultAutoLockMinutes`, `Start-AutoLockTimer`, `Stop-AutoLockTimer`, `Invoke-VaultAutoLock` |
| Multiple vaults (ADV-04) | `Get-DefaultVaultSettings`, `Get-VaultSettingsFromUI`, `ConvertTo-VaultEntryHashtable`, `Get-NormalizedVaultList`, `Find-VaultEntry`, `Get-VaultEntryField`, `Get-SelectedVaultEntry`, `Sync-CurrentVaultEntry`, `Apply-VaultSettingsToUI`, `Update-VaultSelector`, `Add-ProfileVaultEntry`, `Rename-ProfileVault`, `Remove-ProfileVault`, `Update-VaultStoragePaths`, `ConvertTo-ScopedVaultStorage` |
| Backup engine | `Start-VaultBackup`, `Add-HistoryEntryItems`, `ConvertTo-HistoryEntryList`, `Read-BackupHistoryFile`, `Add-BackupHistory`, `Get-BackupHistory`, `New-BackupReport`, `Get-BackupTrendSummary`; writes `_backup_sources.json` and appends to the manifest chain; legacy nested `{"value":[...]}` history rows are flattened and malformed rows filtered for history/dashboard/status reads |
| Restore 2.0 | `Show-RestoreDialog`, `Get-BackupSourceName`, `Get-BackupSourceMap`, `Resolve-OriginalRestorePath`, `Get-NonConflictingPath`, `Test-RestoredFile`, `Get-BackupFiles`, `Test-IsVaultMetadataName`, `Get-BackupPointManifest`, `Compare-BackupPoints` |
| Integrity & repair | `Get-StringSha256`, `Get-ManifestChainPath`, `Add-ManifestChainEntry`, `Test-ManifestChain`, `Test-FolderIntegrity`, `Test-VaultIntegrity`, `Invoke-VaultVerification`, `Invoke-RestoreDrillFiles`, `Start-RestoreDrill`, `Test-VhdFileSignature`, `Get-VaultRepairCandidates`, `Restore-VaultFromCandidate` |
| Exclude rules | `ConvertTo-ExcludeRules` parses rule text (newline/space/comma separated, quoted paths, rejects absolute/`..`); `ConvertTo-SourceExcludeMap` / `Get-EffectiveExcludeRules` combine global rules with optional per-source rules (stored as `SourceExcludes` in the profile config); `Test-PathExcluded` matches file/folder names at any depth (`*.log`, `node_modules`, `.bin`) or source-relative paths (`src\generated`); `Get-SourceSizeBytes` powers `Test-VaultSpace` and `Get-VaultSizeSuggestion`; `Remove-ExcludedFromDestination` cleans stale mirror entries; effective rules also apply to Robocopy `/XF` `/XD`, snapshot pre-copy, and single-file sources |
| Defense layers | `Set-VaultReadOnly`, `Grant-CFAHostAccess`, `Enable-ShadowCopy`, `Enable-CFA` (Controlled Folder Access), `Test-WormDenyAce`, `Set-WormMode`, `Set-VaultWormProtection`, `Copy-VaultToSecondary` |
| Integrity / canary | `Save-VhdHash`, `Test-VhdHash`, `Test-BackupAnomaly`, `Test-VaultHealth`, `Protect-CanaryFiles`, `Test-CanaryFiles`, `Get-SourceBaselinePath`, `Get-SourceStateMap`, `Save-SourceBaseline`, `Test-SourceChangeAnomaly` |
| Ransomware monitor (ADV-03) | `Initialize-MonitorEventType` (C# `FileSystemWatcher` event buffer), `Start-RansomwareMonitor`, `Restart-RansomwareMonitor`, `Stop-RansomwareMonitor`, `Invoke-RansomwareMonitorTick`, `Test-MonitorBurstAnomaly`, `Find-UnauthorizedVaultProcesses`, `Start-DefenderQuickScan`, `Invoke-RansomwareAlert`, `Test-MonitorBackupPausePoint`, `Update-RansomwareMonitorOptions`, `Update-MonitorStatusLabel`; watches canaries continuously, detects mass file change/delete/rename bursts (default 20 distinct files / 10 s, excludes honored; `Created` events for new files/folders are ignored so adding a folder is not ransomware), optional allowed-process policy while vault is open and optional Defender quick scan, records `ALERT` history entries, pauses active backups (AutoBackup exit code 5) |
| Offsite immutable copies (ADV-06) | `Get-OffsiteOptionsFromSettings`, `Test-OffsiteOptions`, `Get-OffsiteRetentionPolicyText`, `Get-OffsiteStatusPath`, `Get-OffsiteStatus`, `Update-OffsiteStatus`, `Get-OffsiteStatusSummary`, `Get-OffsiteLocalCopies`, `Copy-VaultToOffsiteFolder`, `Get-OffsiteS3SignatureHeaders` (AWS SigV4), `Invoke-OffsiteHttpPut`, `Invoke-OffsiteS3Upload` (Object Lock), `Invoke-OffsiteAzureUpload` (immutable blob), `Invoke-OffsiteCopy`, `Get-OffsiteConfigFieldsFromUI`, `Update-OffsiteUIState`, `Update-OffsiteUIFromEvent`; S3/Azure uploads stream from the locked `.vhd` with secret/SAS data kept out of logs, status and displayed targets |
| Tamper-evident audit log (ADV-07) | `Get-AuditLogPathValue`, `Get-AuditHeadPathValue`, `Get-AuditStringHash`, `ConvertTo-AuditLogDetails`, `ConvertFrom-AuditJson`, `Get-AuditEntryField`, `Get-AuditEntryHash`, `Format-AuditLogTime`, `Add-AuditLogEntry`, `Write-AuditEvent`, `Update-AuditStatus`, `Get-AuditLogEntries`, `Test-AuditLog`, `Get-AuditLogSummary`, `Export-AuditLog`; append-only SHA-256 hash chain (`GENESIS` start, `PrevHash`/`Hash`) plus head anchor `.head.json`, pre-append verification guard, redaction of URL query strings and key=value secrets, CSV/JSON/JSONL export, UI panel and report summary; summary counts include `Resize` events alongside Create/Open/Backup/Lock/Restore/Alert/Verify/Repair |
| Protection health (ADV-08) | `Get-HealthProperty`, `ConvertTo-HealthDate`, `Format-HealthDateValue`, `New-HealthLayer`, `Get-HealthTaskRecords`, `Get-HealthLastLockInfo`, `Get-ProtectionHealthReport`, `Update-HealthDashboard`, `Show-HealthDashboard`, `Set-VaultRecoveryKeyState`; computes live vault/encryption state, backup/verification/drill timeline, recovery-key/read-only/VSS/WORM/CFA/secondary/offsite/schedule layers, flags, tray tooltip/menu text and HTML report rows |
| Installer, updates & privilege separation (ADV-09) | `Get-AppVersionInfo`, `Get-ReleaseNotes`, `Get-ReleaseNotesText`, `ConvertTo-AppVersionParts`, `Compare-AppVersion`, `Get-UpdateManifestCanonicalText`, `Test-UpdateUrlSafe`, `Test-UpdateManifestSignature`, `Test-UpdateManifest`, `Invoke-UpdateHttpGet`, `Invoke-UpdateFileDownload`, `Check-ForUpdates`, `Invoke-SignedUpdateDownload`, `Start-UpdateInstaller`, `Get-AboutText`, `Show-AboutDialog`, `Get-PrivilegeHelperPath`, `Test-PrivilegeHelperAvailable`, `Test-UsePrivilegeHelper`, `Get-HelperAllowedOperations`, `Invoke-HelperProcess`, `Invoke-PrivilegedHelper`; version/release notes/About dialog, pinned-RSA-signed update manifest verification with loopback HTTP allowance, verified installer download (size/SHA-256/Authenticode/signer thumbprint), `SecureVault.Helper.ps1` request/response bridge with 18 allowlisted operations, validated paths/drive letters/diskpart scripts/passwords never echoed, and per-vault/helper-aware smartcard and health queries |
| Automation | `Register-BackupTask`, `Update-BackupTaskConditions`, `Remove-BackupTask`, `Get-BackupTaskStatus`, `Update-ScheduleList`, `Register-UsbWatcher`, `Get-Profiles`, `Save-Profile` |
| Advanced scheduling & retention (ADV-10) | `Get-VersionSnapshotTimestamp`, `Get-VersionSnapshotRetention`, `Get-GfsRetentionSummary`, `Get-RobocopyIpgMilliseconds`, `Copy-StreamWithThrottle`, `Copy-FileWithThrottle`, `Get-BandwidthLimitFromConfig`, `Get-BandwidthLimitFromUI`, `Update-AdvancedScheduleOptionsUI`, `Test-RuntimeBackupConditions`, `Get-ScheduleOverlapWarnings`, `Get-MissedBackupReport`, `Invoke-MissedBackupCatchUp`, `Invoke-StartupMissedBackupCatchUp`; GFS snapshot pruning, missed-run detection/catch-up state, runtime AC/network checks, bandwidth-limited mirror/secondary/offsite copies and UI/health schedule warnings; helper `ScheduleRegister` supports `UpdateExisting` + condition settings |
| Alerts / notifications (ADV-11) | `Write-EventNotification`, `Show-BalloonTip`, `Send-WebhookAlert`, `Send-EmailAlert`, tray icon; `Get-DefaultNotificationTemplates`, `Normalize-AlertSeverity`, `Get-AlertSeverityRank`, `Test-QuietTimeValue`, `Test-QuietHours`, `Get-NotificationSettings`, `Expand-NotificationTemplate`, `New-NotificationTokens`, `Get-WebhookChannel`, `New-WebhookPayload`, `Send-SecureVaultAlert`, `Get-BackupTrendSummary`, `Get-DeadManSwitchStatePath`, `Test-DeadMansSwitch`, `Invoke-DeadMansSwitchCheck`, `Invoke-StartupDeadManSwitchCheck`, `Update-NotifyPanelState`; templates/tokens, channel-specific payloads, severity and quiet-hours policy (Critical bypass), SMTP email, dead-man's-switch dedupe state and trend summaries |
| UI | WinForms GUI with top Protection Health card (overall/live/timeline/flags and layer ListView with exact reasons, Refresh), dashboard, offsite copies panel, 3-2-1 status panel (including offsite provider/status/policy), tamper-evident audit log panel (status line with tooltip, Verify Audit Log, Export Audit Log), schedule list, history list, settings, log, and tray health summary/quick actions |
| Built-in user guide | `Show-ReadmeDialog`, `ConvertFrom-ReadmeMarkdown`, `Add-ReadmeBlocks`; header **User Guide** button reads `README.md` next to the script and renders headings/bullets/tables/quotes/inline formatting with section jump, find, top and Notepad |
| Config / secrets | Config + history + hash + profiles + offsite status stored under `%APPDATA%\SecureVaultTool\`; saved vault password protected with Windows DPAPI; per-vault config includes `PasswordChangedAt`, `PasswordRotationDays` (default 90, 0=off), `UseWindowsHelloUnlock` (default false), `AutoLockMinutes` (default 0=off), `RecoveryKeyExportedAt`, `RecoveryKeyVerifiedAt` and offsite settings (`OffsiteProvider` default Off, `OffsiteRetentionDays` default 30, `OffsiteKeepCopies` default 5, Folder/S3/Azure endpoint/target fields, S3 access/secret keys and Object Lock mode, Azure SAS URL); S3 secret key and Azure SAS query are never written to status/log/report output; advanced scheduling keys `GfsEnabled` (default false), `GfsDaily` 7, `GfsWeekly` 4, `GfsMonthly` 12, `GfsYearly` 3, `CatchUpMissedBackups` true, `RunOnACPowerOnly` false, `RequireNetwork` false, `BandwidthLimitKBps` 0; notification/reporting keys `AlertMinSeverity` Info, `QuietHoursEnabled` false, `QuietHoursStart` 22:00, `QuietHoursEnd` 07:00, `EmailEnabled` false, `EmailSmtpPort` 587, `EmailUseSsl` true, SMTP server/from/to/username/password, `EmailSubjectTemplate`, `EmailBodyTemplate`, `SlackTemplate`, `TeamsTemplate`, `DiscordTemplate`, `DeadManSwitchEnabled` false, `DeadManSwitchDays` 3, `ReportFormat` HTML, `ReportIncludeTrendSummary` true, plus `WebhookUrl` |

### Stored data locations (`%APPDATA%\SecureVaultTool\`)

- `config.json` — Default profile settings (DPAPI-encrypted): `Vaults` array (per-vault name, id, path, mount letter, sources, excludes, protection layers, monitor and authentication settings), `SelectedVault`/`SelectedVaultId`, top-level selected-vault fields, and monitor/authentication fields (`MonitorEnabled`, `MonitorDefenderScan`, `MonitorProcessPolicy`, `MonitorAllowedProcesses`, `MonitorBurstThreshold`, `MonitorBurstWindowSeconds`, `PasswordChangedAt`, `PasswordRotationDays`, `UseWindowsHelloUnlock`, `AutoLockMinutes`, `RecoveryKeyExportedAt`, `RecoveryKeyVerifiedAt`, `OffsiteProvider`, `OffsiteLocalPath`, `OffsiteRetentionDays`, `OffsiteKeepCopies`, `OffsiteS3Endpoint`, `OffsiteS3Region`, `OffsiteS3Bucket`, `OffsiteS3Prefix`, `OffsiteS3AccessKey`, `OffsiteS3SecretKey`, `OffsiteS3ObjectLockMode`, `OffsiteAzureContainerUrl`, `OffsiteAzurePrefix`, advanced scheduling/retention `GfsEnabled`, `GfsDaily`, `GfsWeekly`, `GfsMonthly`, `GfsYearly`, `CatchUpMissedBackups`, `RunOnACPowerOnly`, `RequireNetwork`, `BandwidthLimitKBps`)
- `config_<profile>.json` — settings for each named profile, same vault-list format (DPAPI-encrypted); legacy single-vault and older configs load with safe defaults
- `vaultpwd.dat` / `vaultpwd_<profile>.dat` — optional DPAPI-protected saved vault password for the primary vault per profile
- `vaultpwd_<profile>_<vaultId>.dat` — saved password for non-primary vaults (or `vaultpwd_<vaultId>.dat` for Default)
- `backup_history.json` / `backup_history_<profile>.json` and `backup_history_<profile>_<vaultId>.json` — per-vault run history including backup, restore, verify, drill and monitor alert records (`VERIFY`, `VERIFY-FAIL`, `DRILL`, `DRILL-FAIL`, `RESTORE`, `RESTORE-WARN`, `ALERT`, with optional `Details`)
- `vault_hash.dat` / `vault_hash_<profile>.dat` and `vault_hash_<profile>_<vaultId>.dat` — per-vault `.vhd` integrity baselines
- `source_baseline.json` / `source_baseline_<profile>.json` and `source_baseline_<profile>_<vaultId>.json` — per-vault pre-open source change-detection baselines (size + LastWriteTimeUtc per non-excluded file)
- `profiles.json` — named profile list and last active profile
- `offsite_status.json` / `offsite_status_<profile>.json` / `offsite_status_<profile>_<vaultId>.json` — per-vault offsite status (next/last copy number, last success/error, target/object name, retain-until, copy history; newline-delimited JSON written atomically; Azure SAS query strings stripped)
- `audit_log.jsonl` / `audit_log_<profile>.jsonl` / `audit_log_<profile>_<vaultId>.jsonl` — per-vault append-only audit log (JSON Lines: `Seq`, `Timestamp`, `Event`, `Result`, `Profile`, `VaultId`, `VaultName`, `Actor`, `Machine`, `Details`, `PrevHash`, `Hash`); legacy one-vault configs use `audit_log.jsonl` and migrate both audit files to the profile-scoped primary names on first save
- `audit_log*.head.json` — audit head anchor (`Count`, `LastSeq`, `LastHash`, `UpdatedAt`) used to detect tail truncation, tail deletion or a missing/corrupt anchor
- `schedule_catchup.json` ? missed-backup catch-up dedupe state mapping each task name to the last expected run timestamp triggered (delete to reset)
- `deadman_alert*.json` ? per-vault dead-man's-switch dedupe state (`LastAlertAt`, `LastAlertFor` compact last-successful-backup key); created on a Critical dead-man's-switch alert and removed when backups become healthy again
- `%LOCALAPPDATA%\SecureVaultTool\helper\` - privileged helper request/response JSON files (`req_<32hex>.json`, `resp_<32hex>.json`) with matching ids, removed after each request
- `%LOCALAPPDATA%\SecureVaultTool\updates\` - verified installer downloads and temporary `.part` files (failed downloads are removed)
- Installed application files: `%LOCALAPPDATA%\SecureVaultBackup` for a per-user install or `%ProgramFiles%\SecureVaultBackup` for `-AllUsers` (requires Administrator); `install-manifest.json` records installed version/files, and Start Menu/Desktop shortcuts launch with `-PrivilegeSeparation`
- Scheduled tasks: `SecureVaultAutoBackup_<n>` — each task stores its profile in the description and passes `-AutoBackup -ProfileName "<profile>"` so it loads that profile's config and saved password. Schedules registered or updated with **Apply Conditions** also set `StartWhenAvailable` (catch-up), AC-only battery settings and `RunOnlyIfNetworkAvailable` according to the vault's ADV-10 conditions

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
  card-based content area with 1 px outlines around each numbered section (①–⑧);
  the Protection Layers panel includes the Stronger Authentication block (rotation days,
  password age, Windows Hello, auto-lock, Verify Recovery Key, Smartcard / YubiKey); the
  Immutable Offsite Copies panel below it adds provider selection, retention days/keep
  last, provider-specific fields, status line and Save/Validate/Copy Now buttons; the
  3-2-1 panel adds an offsite policy detail line; the ⑧ Tamper-Evident Audit Log panel
  adds a status line (with tooltip) and Verify Audit Log / Export Audit Log buttons;
  the PROTECTION HEALTH card sits first at the top of the scroll area (overall status,
  live vault/encryption line, timeline, flags, 13-layer ListView with exact failure
  reasons and Refresh), shifting all existing sections down by 310 px;
  the Scheduled Auto-Backup panel is expanded to include ADV-10 GFS retention
  checkbox/counts, catch-up, AC-only, require-network and bandwidth controls, an
  Apply Conditions button and a schedule warnings label (missed backups/conflicts/
  overlaps), shifting lower sections so progress/log/history stay non-overlapping;
  the Notifications & Reporting panel (`$pnlNotify`) adds minimum severity, quiet-hours
  From/To, email alerts/SMTP/port/from/to/password/user/SSL, dead-man's-switch days,
  Notification Templates..., Send Test Email, report trend checkbox, report format
  (HTML/PDF/HTML + PDF) and helper text; lower sections are shifted to keep
  progress/log/history non-overlapping; two-row action bar (including Verify Vault,
  Restore Drill and Repair Vault, HTML/PDF Report); activity log; 25-run backup
  history; status bar with brand and developer credit. The restore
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
  webhook/email alerts, immutable offsite copies, tamper-evident audit log, protection
  health dashboard, advanced scheduling & retention (GFS retention, missed-backup
  catch-up, AC/network conditions, bandwidth throttling, schedule warnings),
  notifications & reporting (ADV-11 templates, severity/quiet hours, SMTP email,
  dead-man's-switch, trend summaries, HTML/PDF export), signed installer/update flow,
  least-privilege helper, 3-2-1 tracking, pre/post scripts, profiles, integrity checks,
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
  by current global/per-source rules; an alert fires at >=40% of previously backed-up
  files modified or deleted with at least 5 changed files. New files and newly added
  source folders are normal additions and are excluded from the changed count, and a
  source root removed from the configuration is ignored rather than counted as deleted.
  GUI shows a Yes/No warning (Yes aborts; vault stays closed); AutoBackup aborts with exit
  code 4 without mounting (and alerts via log/event/webhook). The baseline is refreshed
  after each successful backup, and brand-new sources no longer trigger a missing-canary
  false alarm.
- New-folder false-positive fix (2027-01-01): adding folders/files to an existing vault
  no longer triggers a ransomware Source Change Alert or post-backup anomaly warning.
  `Test-SourceChangeAnomaly` and `Test-BackupAnomaly` now report changes only for
  previously baselined files (modifications/deletions, including rename detection), while
  additions are logged separately; moved/renamed files that keep the same size+timestamp
  signature (source baseline) or SHA-256 hash (manifest) are paired and counted as moves
  rather than changes, and `Test-MonitorBurstAnomaly` ignores `Created` events. Genuine
  in-place encryption or mass deletion/rename still raises the alert. Robocopy mirroring now uses `/COPY:DAT` instead of `/COPYALL`,
  which requires the Manage Auditing privilege and failed with exit 16 (copying zero
  files) when the GUI ran with least privilege; Robocopy exit codes >=8 are logged as
  warnings. Regression harness covers the full pre-open check + backup copy flow with a
  newly added source folder.
- Single-UAC helper session fix (2027-01-01): opening/closing a vault and other
  privileged actions no longer spawn a new elevated helper per call (which caused
  repeated Windows UAC prompts). A least-privilege GUI now launches one elevated
  `SecureVault.Helper.ps1` with `-Persistent`, `-SessionId <32hex>`,
  `-ParentProcessId <pid>` and `-BaseDir <helper-dir>` on the first privileged
  operation, reuses it for every later operation, and stops it with a stop sentinel on form close (and the helper exits
  automatically if the parent GUI process dies). Session messages use
  `req_<session>_<id>.json` / `resp_<session>_<id>.json` with strict path/id validation,
  the unchanged 18-operation allowlist, and atomic response writes; the classic one-shot
  `req_<32hex>.json` / `resp_<32hex>.json` protocol remains for an already-elevated GUI
  and backward compatibility. UAC cancellation, helper death/restart, operation failure
  without restart, stale message cleanup and invalid `-BaseDir` rejection are covered by
  a dedicated 56/56 regression harness in PowerShell 5.1 and pwsh.
- Backup-history normalization fix (2027-01-02): older builds could save a nested
  `{"value":[...]}` row inside the history JSON (Windows PowerShell `ConvertFrom-Json`
  pipeline quirk). `Add-HistoryEntryItems`, `ConvertTo-HistoryEntryList` and
  `Read-BackupHistoryFile` flatten nested lists, drop malformed/blank rows, and are used
  by `Get-BackupHistory`, `Add-BackupHistory`, `Get-VaultStatusInfo` and the dashboard so
  the latest valid backup date is read consistently; the file is rewritten cleanly on
  the next add. Real-state check: latest valid backup `2026-12-29 13:07:03` and the
  legacy nested row at index 3 no longer produces a blank history/status entry.
- Security prompt wording fix (2027-01-02): pre-open canary/source-change dialogs now
  say Click YES to ABORT (recommended) / Click NO to continue (RISKY); VHD hash prompts
  say Click YES to CONTINUE anyway (RISKY) / Click NO to ABORT and keep the vault closed;
  insufficient-space says Click YES to continue / Click NO to abort. Behavior unchanged.
- Move-aware anomaly/burst handling (2027-01-02): `Test-MonitorBurstAnomaly` ignores
  `Created` events while still detecting `Changed`/`Deleted`/`Renamed` bursts;
  `Test-SourceChangeAnomaly` and `Test-BackupAnomaly` pair removed entries with added
  entries sharing the same `length|LastWriteTimeUtcTicks` signature or SHA-256 hash and
  count them as moved, not changed; real modifications/deletions still alert. Jan 2
  regression harness: 13/13 in PowerShell 5.1 and pwsh.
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
- Password-change hardening & in-place fix (2026-12-30): `Change-VaultPassword`
  validates inside the dialog, uses case-sensitive confirmation, and delegates to
  `Invoke-BitLockerPasswordChange`. Because BitLocker allows only one `Password`
  protector per volume (adding a second fails with `0x80310031`), the helper calls
  `Win32_EncryptableVolume.ChangePassphrase` on the existing protector using its
  `VolumeKeyProtectorID`, confirms the returned `NewProtectorID` through
  `Get-BitLockerVolume`, and only falls back to adding a protector when none exists.
  It refuses inconsistent multi-password state, reports raw HRESULT hex plus Windows
  message on failure, and never removes the only password protector. `Change-VaultPassword`
  reports DPAPI saved-password update failures, uses dialogs/logging, and
  `Save-VaultPassword` returns `$true/$false`; README password requirement was corrected
  to 12+ chars with complexity. Verified 30/30 mocked checks in PowerShell 5.1 plus a
  live temporary-VHD BitLocker test (ChangePassphrase changed the protector id, new
  password unlocked, old password was rejected).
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
- Built-in User Guide / README reader (2026-12-30): the header **User Guide** button
  opens `Show-ReadmeDialog`, which loads `README.md` from the application folder with
  `ConvertFrom-ReadmeMarkdown` and renders it through `Add-ReadmeBlocks` into a themed
  read-only RichTextBox. The dialog supports Jump to section, Find / Find Next
  (Enter/F3 with wrap-around), Top, and Open in Notepad, and reports a missing or
  unreadable README clearly. Verified 54/54 checks in PowerShell 5.1 and pwsh,
  including parser/renderer tests, a live dialog smoke test with timer-driven
  section-jump/find assertions, and source wiring.
- Immutable Offsite Copies (ADV-06): the **Immutable Offsite Copies** panel (Section 4,
  per-vault settings in the DPAPI profile config) selects Disabled / Rotated USB or
  folder / S3-compatible Object Lock / Azure immutable blob with retention days
  (0-36500, default 30) and keep-last count (1-100, default 5). Rotated folder copies
  are named `<Vault>_Offsite_0001_<yyyyMMdd_HHmmss>.vhd`, set read-only, keep the newest
  N copies even under retention, and prune older copies only once they are both beyond
  N and older than Retention days; numbering is tracked in per-vault offsite status
  JSON and recovers from existing copy numbers if the status file is missing. S3
  uploads compute AWS Signature V4 (`Get-OffsiteS3SignatureHeaders`, tested against
  the AWS `get-vanilla` vector plus independent recomputation) and send
  `x-amz-object-lock-mode` / `x-amz-object-lock-retain-until-date`; Azure uploads use
  Put Blob with `x-ms-immutability-policy-mode: locked` /
  `x-ms-immutability-policy-until-date` (RFC 1123) and keep SAS query strings out of
  status, reports and displayed targets. Both cloud backends use single-request uploads
  (about 5 GiB limit per copy; use rotated folder copies for larger vaults).
  `Lock-VaultVHD` takes optional
  `-OffsiteOptions`/`-OffsiteStatusPath`, runs `Invoke-OffsiteCopy` after the lock,
  turns failures into lock warnings, and returns `OffsiteResult`; LOCK VAULT,
  `Invoke-VaultAutoLock`, FormClosing and auto-backup pass config/UI options
  (auto-backup skips offsite when post-backup verification failed). Status, policy and
  target appear in the offsite panel, `Update-321Status` (Copy 3 + policy line) and
  `New-BackupReport` (Offsite Immutable Copy/Provider/Policy/Target rows). ADV-06
  harness: 239/239 checks in PowerShell 5.1 and pwsh, including real local HTTP uploads
  for S3/Azure success and error paths, folder numbering/read-only/retention, lock-flow
  integration and UI/report/3-2-1 assertions; live S3-compatible/Azure credentials still
  need validation by the user.
- Tamper-Evident Audit Log (ADV-07): `Add-AuditLogEntry` appends JSONL entries to a
  per-vault log (`audit_log*.jsonl`) with `Seq`, UTC ISO timestamp, event/result,
  profile/vault/actor/machine, redacted details, `PrevHash` and SHA-256 `Hash` over the
  canonical fields, then writes the `audit_log*.head.json` anchor (`Count`, `LastSeq`,
  `LastHash`, `UpdatedAt`). `Test-AuditLog` validates the anchor, file presence,
  malformed JSON, sequence, `PrevHash` chain, entry hash and head anchor (detecting
  edits with or without rehash, reordering, middle deletion, tail truncation/deletion,
  missing/corrupt head and empty logs). Before appending, `Add-AuditLogEntry` verifies
  any existing log/head and refuses to extend an invalid log so a deleted tail cannot
  be legitimised. `ConvertFrom-AuditJson` uses `ConvertFrom-Json -DateKind String` on
  PowerShell 7.5+ so ISO timestamps stay text and hashes verify identically under PS
  5.1 and pwsh. `Write-AuditEvent` records `Create`, `Open`, `Backup`, `Lock`,
  `Restore`, `Alert`, `Verify` and `Repair` results including failure/abort paths in
  GUI actions and scheduled auto-backup (canary/source-change/hash-mismatch alerts,
  monitor pause, unlock/space/config/vault failures and catch paths), logs a warning
  if a write is refused, and refreshes the panel via `Update-AuditStatus`. Details are
  flattened, capped at 2,000 characters, stripped of URL query strings and key=value
  secrets (`sig`, `sas`, `password`, `pwd`, `secret`, `token`, `accesskey`,
  `secretkey`). `Export-AuditLog` writes CSV, JSON (with `ExportedAt`, `LogPath`,
  `Verification` and `Entries`) or JSONL, supports folder destinations with a
  timestamped filename, creates parent folders, and warns when the verification result
  is invalid. The Section 8 panel shows status/counts/last event plus **Verify Audit
  Log** and **Export Audit Log**; the HTML report adds a Protection Layers audit row
  and an **Audit Log (ADV-07)** table (verification/detail, event counts, failed/warning
  count, last event, log and head paths), with values HTML-encoded. Legacy one-vault
  audit log/head files migrate into profile-scoped primary names on first save.
  ADV-07 harness: 290/290 checks in PowerShell 5.1 and pwsh (chain/sequence/anchor,
  tamper cases and append refusal, redaction, exports including tampered/empty/folder
  cases, summary/tooltip, Verify handler, report escaping/content, layout/wiring/event
  coverage, storage scoping and migration).
- Protection Health Dashboard (ADV-08): `Get-ProtectionHealthReport` derives a complete
  report for the selected vault without persisting derived state: overall
  `PROTECTED`/`ATTENTION`/`AT RISK` from layer levels, live vault state
  (not configured, missing VHD, locked/offline, still attached, open/locked,
  open/unlocked, inaccessible drive, unknown BitLocker), live BitLocker method/
  protection/volume status while open, last successful/attempted backup with 7-day
  staleness, last verification and restore drill, and 13 layer rows (Vault, Encryption,
  Recovery key, Read-only attribute, Shadow copy, WORM deny-delete, Controlled Folder
  Access, Secondary copy, Offsite immutable copy, Last backup, Last verification, Last
  restore drill, Schedule) with exact failure details. Lock warnings come from the
  latest `Lock` audit event (`Get-HealthLastLockInfo`); schedules come from
  profile/vault-scoped scheduled-task metadata (disabled tasks, non-success last result
  including hex code, missed runs, next run). `Export-RecoveryKey` records
  `RecoveryKeyExportedAt` and `Test-VaultRecoveryKey` records `RecoveryKeyVerifiedAt`
  in the vault entry (`Set-VaultRecoveryKeyState`, saved when changed); missing
  protectors while open and missing exports raise `RecoveryKeyMissing`. Flags cover
  vault/encryption, recovery key, read-only, VSS, WORM, CFA, secondary/offsite, backup
  stale/failure, verification/drill failure and schedule failure. The top PROTECTION
  HEALTH card has Refresh and a row-coloured ListView with tooltips;
  `Update-HealthDashboard` updates text, tooltip, tray tooltip (63-char limit), tray
  header/summary/flags, layer-details submenu and quick-action enabled states. It is
  refreshed after backup/open/lock/verify/restore/drill/export, on startup and when
  the tray menu opens. The HTML report adds **Protection Health (ADV-08)** and
  **Protection Health Layers** tables with HTML-encoded values. ADV-08 harness:
  169/169 checks in
  PowerShell 5.1 and pwsh covering all live/encryption states, 13 layers and failure
  reasons, recovery-key tracking, backup staleness/last failure, schedule
  disabled/failed/missed detection, flags, tray tooltip/menu/quick actions, HTML
  encoding, layout/card border and refresh/event wiring.
- Signed Installer, Updates & Privilege Separation (ADV-09): version `2.0.0`
  (build date 2027-01-01, publisher Complex To Easy, developer Aarif Rashid) is shown
  in the window title, header version label, startup log and **About SecureVault
  Backup** dialog (`Show-AboutDialog`) with release notes, privilege mode and helper
  status. `Get-ReleaseNotes`/`Get-ReleaseNotesText` describe the 2.0.0 features;
  `Compare-AppVersion` implements numeric major.minor.build.revision comparison.
  `New-SignedUpdateManifest.ps1` creates `latest.json` (Version, Channel, Url, Sha256,
  Size, Published, Notes) and signs its canonical field text with RSA-SHA256 using a
  private-key XML, PFX or certificate thumbprint (optionally exporting public key XML).
  `Check-ForUpdates` fetches the HTTPS manifest (loopback `localhost`/`127.0.0.1`/`::1`
  HTTP allowed for local testing; >256 KB rejected), verifies the signature against
  the pinned `$script:UpdatePublicKeyXml` and validates version/URL/SHA-256/size/field
  limits. `Invoke-SignedUpdateDownload` only runs for a newer valid manifest;
  it downloads with max-size enforcement to `%LOCALAPPDATA%\SecureVaultTool\updates`,
  verifies byte length and SHA-256, requires Authenticode `Valid` (plus optional pinned
  signer thumbprint), and moves the verified installer into place only after all checks
  (failed `.part` files are deleted); `Start-UpdateInstaller` launches only that verified
  file after confirmation. `Launch_SecureVault.bat` and installed shortcuts run the GUI
  with `-PrivilegeSeparation` (or `SECUREVAULT_PRIVILEGE_SEPARATION=1`); privileged
  disk/BitLocker/VSS/read-only/WORM/CFA/schedule operations are sent through
  `Invoke-PrivilegedHelper` to `SecureVault.Helper.ps1`. The non-elevated GUI starts the
  helper once via UAC in persistent session mode and `Start-PrivilegeHelperSession`/
  `Wait-PrivilegeHelperSessionResponse`/`Stop-PrivilegeHelperSession` reuse that one
  elevated process for every later call; it exits on a stop sentinel, parent-process exit
  or GUI close. Already-elevated runs keep the classic one-shot helper process (no UAC).
  The helper accepts only 18 allowlisted operations (`Ping`, `Diskpart`, `ReadOnly`,
  `BitLockerStatus`, `BitLockerEnable`, `BitLockerUnlock`, `BitLockerLock`,
  `BitLockerRecoveryKey`, `BitLockerChangePassword`, `BitLockerSmartcardAdd`,
  `BitLockerSmartcardRemove`, `ShadowCopy`, `CfaEnable`, `CfaAllowAttrib`, `WormSet`,
  `ScheduleRegister`, `ScheduleUnregister`, `ScheduleStart`). Protocol validation covers
  64 KB limits, strict one-shot `req_/resp_<32hex>.json` and session
  `req_/resp_<session32hex>_<32hex>.json` paths under the helper folder, matching message
  ids, drive-letter/path/diskpart-script/schedule field validation, refusal of arbitrary
  commands and non-echoing of passwords. Responses are written atomically. Smartcard
  removal/list and health BitLocker queries use the helper when separation is active.
  `Build-Installer.ps1`
  builds `SecureVaultBackup-Setup-<version>.exe` + `.sha256.txt` from the app, helper,
  launcher, installer/uninstaller scripts, docs and compiled `InstallerStub.cs`
  bootstrapper (supports `-PfxPath`/`-PfxPassword`/`-CertificateThumbprint`/
  `-TimestampServer`, `-RequireSignature`, `-SkipSign` for local tests);
  `Install-SecureVault.ps1` performs per-user or `-AllUsers` install with Start
  Menu/Desktop shortcuts, uninstall registry entry and manifest, and
  `Uninstall_SecureVault.ps1` removes shortcuts/registry/files while preserving user
  data unless `-RemoveUserData`. ADV-09 harness: 575/575 checks in PowerShell 5.1 and
  pwsh (version/release notes/About text, RSA manifest sign/verify incl. tampered/wrong
  key/invalid fields/URL safety, update check/download stubs with size/hash/Authenticode
  (Valid/NotSigned/null)/thumbprint/version gating, helper bridge/protocol/allowlist/path
  validation/diskpart/read-only/WORM/schedule/password non-echo, wrapper request-response
  mapping, installer/build static wiring and parse checks), plus single-UAC persistent
  helper session harness 56/56 in PowerShell 5.1 and pwsh (one launcher invocation across
  repeated operations, one-shot backward compatibility, session path/operation/id
  validation, stop sentinel/parent-exit cleanup, UAC cancel, helper crash recovery and
  admin one-shot path), plus unsigned
  `Build-Installer.ps1 -SkipSign` build and silent per-user install/uninstall smoke test
  in a temporary directory with no leftovers and signed `latest.json` generation. Live
  signed-build validation still requires a real code-signing certificate/PFX and a
  trusted Authenticode status.
- Offline Vault Resize (user-requested feature, 2026-12-31): `Attach Existing Vault`
  mode shows **Resize Vault...**, which validates a target larger than the current
  fixed VHD (up to 2,097,152 MB / 2 TB), requires growth + 256 MB free on the vault
  drive, rejects attached/open/in-use vaults and in-use mount letters, then clears
  READ-ONLY, expands the detached VHD, mounts/unlocks BitLocker, extends partition 1,
  re-locks/detaches, restores READ-ONLY, refreshes the VHD hash and audits `Resize`
  (`OK`/`WARN`/`FAIL`). Failures clean up/detach, restore READ-ONLY and audit FAIL.
  The existing 18-operation helper is unchanged except its `Diskpart` validator now
  accepts `expand vdisk maximum=<n>` (1..2097152), `extend` and `extend filesystem`.
  Resize harness: 102/102 checks in PowerShell 5.1 and pwsh (helper allowlist/range
  rejection, resize validation/plan, mocked full diskpart/BitLocker sequence,
  attached/in-use/open-handle blocks, read-only restoration, failure cleanup/hash,
  audit OK/WARN/FAIL, UI/static wiring, parse and encoding/line-ending checks), plus
  11/11 `Show-ResizeVaultDialog` live smoke checks in PowerShell 5.1 and pwsh
  (preset buttons fill the MB box, disabled presets at/below current size, custom
  typing, invalid-size Continue keeps the dialog open, Cancel returns null). Live
  diskpart/BitLocker resize execution still needs an elevated Windows run, because
  this session is non-admin; the real vault was not touched.
- Advanced Scheduling & Retention (ADV-10): `Get-VersionSnapshotRetention` parses snapshot
  names `vYYYYMMDD_HHMMSS`, unions the newest `KeepCount` (1..20) with the latest
  daily/weekly (Monday-start)/monthly/yearly buckets (negative counts clamped to 0, 0
  disables a bucket), always keeps and reports unrecognized folder names, and is called
  by `Start-VaultBackup` Step 5 with per-vault `GfsEnabled`/`GfsDaily`/`GfsWeekly`/
  `GfsMonthly`/`GfsYearly` settings. `Get-BandwidthLimitFromConfig`/
  `Get-BandwidthLimitFromUI` normalize `BandwidthLimitKBps` (0..1,048,576);
  `Get-RobocopyIpgMilliseconds` derives Robocopy `/IPG` (64 KB packet approximation,
  1..60,000 ms); `Copy-StreamWithThrottle`/`Copy-FileWithThrottle` throttle snapshots,
  single-file copies, secondary/rotated-folder copies and S3/Azure uploads (preserving
  timestamps and read-only source attributes; clearing read-only destinations before
  overwrite). `Test-RuntimeBackupConditions` checks AC/battery and network availability;
  AutoBackup enforces `RunOnACPowerOnly`/`RequireNetwork` even for manual/catch-up starts,
  logging `Auto-backup skipped: ...`, recording a `WARN` audit event and exiting 0.
  `Register-BackupTask`, `New-ScheduledTaskConditionSettings` and
  `Update-BackupTaskConditions` map catch-up/AC/network options to Task Scheduler
  settings, and the helper `ScheduleRegister` operation supports `UpdateExisting` plus
  condition fields. `Get-MissedBackupReport` (15-minute grace, `NextRunTime`/`StartDate`
  anchoring, `CreatedAt`/trigger `StartDate` suppression for new schedules) and
  `Invoke-MissedBackupCatchUp`/`Invoke-StartupMissedBackupCatchUp` (GUI startup only,
  current-profile/per-vault filtering and runtime conditions, `schedule_catchup.json`
  dedupe state, PowerShell 7 date coercion handling) implement missed-run detection and
  catch-up. `Get-ScheduleOverlapWarnings` reports same-vault same-time Conflicts and
  within-30-minute Overlaps over a 14-day horizon; warnings appear in the schedule panel,
  Add Schedule result and Protection Health Schedule layer/flag. ADV-10 harness: 66/66
  checks in PowerShell 5.1 and pwsh plus parse/BOM/CRLF checks.
- Notifications & Reporting (ADV-11): `Get-DefaultNotificationTemplates` defines
  configurable email subject/body, Slack, Teams and Discord templates;
  `Normalize-AlertSeverity`/`Get-AlertSeverityRank` map Info/Warning/Critical,
  `Test-QuietHours` supports same-day and overnight windows (equal start/end disables),
  and `Get-NotificationSettings` normalizes per-profile config with defaults (Info,
  quiet hours off 22:00-07:00, email off 587 SSL on, dead-man's-switch off 3 days,
  ReportFormat HTML, trend summary on). `Expand-NotificationTemplate` and
  `New-NotificationTokens` replace `{Severity}` `{Title}` `{Message}` `{Timestamp}`
  `{Date}` `{Time}` `{Profile}` `{Vault}` `{Tool}`; `Get-WebhookChannel` auto-detects
  Slack/Discord/Teams/Generic and `New-WebhookPayload` emits channel-specific JSON
  (Slack `text`, Discord `content`+`username`, Teams `MessageCard` + severity theme
  colour, generic text/content/title/severity). `Send-WebhookAlert` posts with a
  15-second timeout; `Send-EmailAlert` uses `System.Net.Mail.SmtpClient` with multiple
  comma/semicolon recipients, SSL, credentials and disposal; `Send-SecureVaultAlert`
  enforces minimum severity and quiet hours (Critical bypasses) before delivering.
  `Get-BackupTrendSummary` aggregates the last 25 history rows (successful count,
  warnings/errors, avg/latest duration, changed files, size MB, history window).
  `Test-DeadMansSwitch`/`Invoke-DeadMansSwitchCheck`/`Invoke-StartupDeadManSwitchCheck`
  raise a Critical alert at startup, on a 15-minute timer and after auto-backup,
  deduplicate per vault in `deadman_alert*.json` using a compact `yyyyMMddHHmmss`
  key (PowerShell 7 compatible), log/audit/history/balloon/webhook/email and remove
  state when healthy. `ConvertTo-PdfSafeText`/`New-SimplePdf` write a dependency-free
  multi-page PDF; `New-BackupReport -Format HTML|PDF|Both -IncludeTrend` writes the
  selected files and the **HTML/PDF Report** dialog exports them. `$pnlNotify` holds
  the severity/quiet-hours/SMTP/dead-man's-switch/templates/test-email/trend/format
  controls and config round-trip. ADV-11 harness: 181/181 checks in PowerShell 5.1 and
  pwsh plus parse/BOM/CRLF checks. Live SMTP/webhook delivery still needs real
  credentials/endpoints; local mock HTTP and mocked SMTP cover payload/validation.
- Automated Test Suite & CI (ADV-12): `Tests\TestHarness.ps1` AST-loads the 317 main
  and 16 helper functions into an isolated dynamic module (no GUI launch), provides
  Pester 3.4/5.x-compatible `Assert-*` helpers, module-scoped function/cmdlet stubs and
  isolated temp `APPDATA`/`LOCALAPPDATA` sandboxes, and cleans up temp directories.
  Pester suites cover vault lifecycle/create/mount/dismount/lock failures and partial
  cleanup; CFA allowlist, read-only retry/helper paths, WORM ACLs, restore
  path/traversal/manifest comparison, restore drill and vault repair candidates;
  profile storage migration, vault list normalization, DPAPI config save/load and
  legacy plain-JSON migration; runtime conditions, quiet-time validation, schedule
  conflict/overlap warnings, missed-run report/catch-up dedupe/WhatIf and task
  register/update/remove/status; fixed 18-operation helper allowlist/version, strict
  message/file path validation (Windows-invalid characters rejected), diskpart
  validation, atomic JSON responses and request validation. `Tests\Run-Tests.ps1`
  supports Pester 3.4+ (Windows PowerShell 5.1) and Pester 5.x (PowerShell 7) and exits
  non-zero on failures or zero tests. `.github/workflows/ci.yml` runs parse/encoding
  checks and Pester tests on both shells, regenerates `SecureVault_Documentation.docx`,
  runs smoke checks and uploads documentation/unsigned test installer artifacts.
  `Tests\Invoke-SmokeTest.ps1` checks required files/versions/18-operation allowlist,
  parse, BOM/CRLF conventions (BOM+CRLF for `SecureVaultBackup.ps1`/`build_doc.ps1`,
  no-BOM+CRLF for `SecureVault.Helper.ps1`/README/`PROJECT_SUMMARY.md`/`TODO.md`),
  documentation ZIP/XML structure/markers, full Pester suite and a temporary unsigned
  `Build-Installer.ps1 -SkipSign` build with SHA-256 sidecar verification.
  `RELEASE_CHECKLIST.md` covers source/diff review, local/CI verification, signed
  installer/update manifest, disposable-profile install/uninstall, disposable-vault
  smoke and manual external-service/hardware checks. Test baseline: parse 0 errors;
  85/85 Pester tests in Windows PowerShell 5.1 (Pester 3.4.0) and PowerShell 7.7.1
  (Pester 5.7.1). Live signed-build/SMTP/webhook/S3/Azure/hardware validation still
  requires external credentials/certificates/hardware and is tracked manually.
- README, `PROJECT_SUMMARY.md`, `build_doc.ps1` and the regenerated
  `SecureVault_Documentation.docx` describe the current lock/create, resize, restore,
  integrity, continuous-monitoring, multiple-vault, stronger-authentication,
  immutable-offsite-copy, tamper-evident-audit-log, protection-health-dashboard,
  advanced-scheduling-retention, notifications-reporting (ADV-11), automated-test-suite-ci (ADV-12) with release checklist/smoke test/CI workflow, move-aware
  anomaly/burst handling, legacy history normalization, explicit abort/continue prompts,
  signed-installer/update-releasenotes, least-privilege-helper and built-in user-guide
  behavior.
- Git repository initialized on branch `main` (baseline `995ceb7`, BitLocker
  recovery-key fix `59325e3`, UI polish + branding `472e630`).
- `_archive\pre-cleanup-2026-12-24.zip` is a safety backup of removed scratch files and
  duplicate script variants; it can be deleted once no longer needed.
