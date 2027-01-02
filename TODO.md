# SecureVault Backup Tool — Advanced Enhancement TODO

**Brand:** Complex To Easy  
**Developer:** Aarif Rashid  
**Tracking started:** 2026-12-27

## Current Position

- **Current baseline:** lock/create hardening and pre-open source checks complete; `ADV-01` Restore Experience 2.0, `ADV-02` Integrity Verification & Self-Healing, `ADV-03` Continuous Ransomware Monitoring, `ADV-04` Multiple Vaults per Profile, `ADV-05` Stronger Authentication, `ADV-06` Immutable Offsite Copies, `ADV-07` Tamper-Evident Audit Log, `ADV-08` Protection Health Dashboard, `ADV-09` Signed Installer & Privilege Separation, `ADV-10` Advanced Scheduling & Retention and `ADV-11` Notifications & Reporting complete, `ADV-12` Automated Test Suite & CI complete; intervening user-requested offline Resize Vault feature complete; new-folder ransomware false-positive, least-privilege Robocopy `/COPY:DAT`, single-UAC persistent helper session, move-aware anomaly/burst handling, explicit abort/continue prompts and legacy backup-history normalization fixes complete (updated 2027-01-02).
- **Roadmap progress:** 12 of 12 enhancements complete (`ADV-01` through `ADV-12`). The user-requested offline vault resize is an extra delivered feature and is not counted as a roadmap enhancement.
- **Latest test baseline:** parse 0 errors; single-UAC persistent helper harness 56/56 in PowerShell 5.1 and pwsh (one helper launch across repeated operations, one-shot backward compatibility, 18-operation allowlist, strict session message path/id validation, disallowed-operation rejection, session isolation, stop sentinel and parent-process-exit cleanup, invalid `-BaseDir` rejection, UAC cancel, helper crash recovery, operation failure without restart, admin one-shot path, cleanup and parse/BOM/CRLF checks); new-folder false-positive and least-privilege mirror regression harness 47/47 in PowerShell 5.1 and pwsh (new source folder/files ignored by pre-open source-change and post-backup anomaly checks, additions logged separately, removed sources ignored, modifications/deletions/renames still alert, exclusions honored, full pre-open + Start-VaultBackup flow copies newly added source folder into Backup_Current/manifest without anomaly warning using Robocopy /COPY:DAT, legacy /COPYALL wiring absent, parse/BOM/CRLF checks); ADV-10 advanced scheduling and retention harness 66/66 in PowerShell 5.1 and pwsh (GFS snapshot parsing/bucket selection and retention union, unrecognized snapshot preservation/reporting, negative/out-of-range count clamping, Robocopy `/IPG` derivation, throttled stream/file copies with metadata and read-only destination handling, throttled HTTP stream copy, runtime AC-power/network condition checks, schedule overlap/conflict horizon and disabled-task skip, missed-run anchoring/grace/created-date suppression/placeholder last-run wording, catch-up state persistence/dedupe/`-WhatIf`/disabled paths and PowerShell 7 date coercion, startup catch-up profile/vault/condition filtering, config defaults/round-trip/UI extraction and schedule condition helper wiring, helper `ScheduleRegister` update-existing/condition settings, schedule warnings UI/health integration and parse/BOM/CRLF checks); offline Resize Vault harness 102/102 in PowerShell 5.1 and pwsh (existing helper 18-operation allowlist, diskpart validator expand/extend/range/unknown-command rejection, resize validation/path/size/free-space/2 TB plan, mocked detached expand -> mount -> BitLocker unlock -> partition extend -> re-lock/detach sequence, attached/open-handle/in-use-letter blocks, READ-ONLY clear/restore and restore-warning paths, failure cleanup/fallback detach/hash refresh/audit FAIL, audit OK/WARN/FAIL, UI/static wiring, parse/BOM/CRLF checks) plus resize-dialog live smoke 11/11 in PowerShell 5.1 and pwsh (quick GB presets fill editable MB box, disabled presets at/below current size, custom typing, invalid Continue stays open, Cancel returns null); ADV-09 signed installer, signed update manifest/download verification and privilege-separation helper 575/575 in PowerShell 5.1 and pwsh (version/release notes/About text, RSA-SHA256 manifest sign/verify including tampered/wrong-key/invalid-field/URL-safety cases, update check/download gating on size/hash/Authenticode/thumbprint/version, helper protocol/allowlist/path/diskpart/read-only/WORM/schedule/password non-echo validation, wrapper request-response mapping, installer/build static wiring and parse checks, plus unsigned `Build-Installer.ps1 -SkipSign` build, signed `latest.json` generation and silent per-user install/uninstall smoke test with no leftovers); ADV-08 protection health dashboard 169/169 in PowerShell 5.1 and pwsh (live states, BitLocker states, layer statuses/exact failure reasons, recovery-key tracking, backup staleness/last failure, verification/drill history, schedules, flags, tray tooltip/menu/quick actions, HTML report encoding, layout/wiring/event coverage); ADV-07 tamper-evident audit log 290/290 in PowerShell 5.1 and pwsh (append/chain/sequence/PrevHash, per-vault/profile audit path scoping and legacy migration, head anchor, edit/reorder/middle-delete/tail-truncation/missing-head/corrupt-head/malformed/empty detection, refusal to append to an invalid log, summary counts/status/tooltip, CSV/JSON/JSONL exports including folder destinations and tampered-export warning, URL/query/secret redaction, Verify button handler, HTML report audit summary and HTML encoding, layout/wiring and event coverage); ADV-06 immutable offsite copies 239/239 in PowerShell 5.1 and pwsh (validation, AWS SigV4 known vector and independent signature recomputation, local HTTP S3 Object Lock and Azure immutable blob uploads with header/error checks, rotated folder copies with numbering/read-only/retention, status JSON persistence, lock-flow integration, UI/config extraction, 3-2-1 panel, HTML report and source wiring); built-in README reader 54/54 in PowerShell 5.1 and pwsh (parser/renderer tests plus live dialog smoke test); ADV-05 stronger authentication 42/42 in PowerShell 5.1 and pwsh (mocked BitLocker/manage-bde plus live Windows Hello availability probe); password-change in-place fix 30/30 mocked in PowerShell 5.1 plus live temporary-VHD BitLocker test (ChangePassphrase changed protector id, new password unlocked, old password rejected); ransomware monitor 31/31 (PS 5.1 + pwsh); mount/attach regression 20/20; restore/integrity 44/44; scheduled verify 18/18; restore UI/config smoke 5/5; exclude 33/33; source engine 22/22; source UI passed; schedule 7/7; profile all passed; pre-open checks 15/15, GUI wiring and AutoBackup abort passed. Real cloud endpoint credentials (S3-compatible Object Lock / Azure immutable container) and BitLocker/smartcard/Windows Hello hardware paths still need live validation against the user's own accounts and on an elevated machine with compatible hardware; a live signed installer/update run still needs a real code-signing certificate/PFX and trusted Authenticode status. Live diskpart/BitLocker resize execution also needs an elevated Windows test; this session is non-admin and the real vault was not touched.
- **Latest test addendum (2027-01-02):** ADV-11 notifications/reporting harness 181/181 in PowerShell 5.1 and pwsh (configurable built-in email/Slack/Teams/Discord templates and token expansion, channel auto-detection and per-channel webhook JSON, central dispatcher severity threshold and quiet-hours suppression with Critical bypass, SMTP email validation/attachment-free send and test-email path, dead-man's-switch threshold/dedupe state/health reset/Critical alert history+audit, dependency-free multi-page PDF writer, trend summary aggregation, HTML/PDF/Both report export and report dialog wiring, `$pnlNotify` controls and config round-trip, parse/BOM/CRLF); Jan 2 regression harness 13/13 in PowerShell 5.1 and pwsh (legacy nested history flatten/normalize and clean rewrite on add, burst ignores `Created` while detecting `Changed`/`Deleted`/`Renamed`, source-baseline and manifest move pairing by signature/hash while real modifications/deletions still alert, explicit abort/continue dialog wording). Real state confirmed: latest valid backup `2026-12-29 13:07:03`; legacy malformed history row no longer breaks `Get-BackupHistory`/add/UI/status reads.
- **ADV-12 verification (2027-01-02):** repeatable Pester suite `85/85` in Windows PowerShell 5.1 (Pester 3.4.0) and PowerShell 7.7.1 (Pester 5.7.1), covering vault lifecycle/create/mount/dismount/lock failure paths; CFA, read-only retry/helper, WORM ACL, restore path safety, manifest comparison, restore drill and vault repair; profile/storage scoping and migration, legacy DPAPI config migration; runtime conditions, schedule overlap/conflict, missed-run detection/catch-up, task registration/update/remove/status; helper allowlist/protocol/path/diskpart/atomic response validation; harness AST loading, stubs and isolated APPDATA sandbox. Added `.github/workflows/ci.yml` (parse checks, Pester tests on PS 5.1 and pwsh, documentation generation, smoke/package checks and artifact upload), `Tests/Invoke-SmokeTest.ps1`, `Tests/Run-Tests.ps1`, shared `Tests/TestHarness.ps1`, `RELEASE_CHECKLIST.md`; helper path validation rejects Windows-invalid filename characters; parse 0 errors and BOM/CRLF conventions preserved. Live external-service/certificate/hardware checks remain manual in the release checklist.
- **Recommended next:** `ADV-12` Automated Test Suite & CI.

### Status Legend

- `[ ]` Not started
- `[~]` In progress
- `[x]` Complete
- **Priority:** P0 = next, P1 = high, P2 = later
- **Effort:** S = small, M = medium, L = large

---

## Completed Baseline (2026-12-27)

- [x] Shared `Lock-VaultVHD` flow used by LOCK VAULT, FormClosing, and AutoBackup
- [x] Fixed lock helper output leak causing `Warnings` property error
- [x] Verify actual read-only attribute and handle CFA via `attrib.exe` allowlist
- [x] WORM applied before detach, lifted during backup/restore, re-armed on lock and abort
- [x] Dismount failure throws instead of reporting success
- [x] Surface read-only, VSS, secondary-copy, and BitLocker failures as warnings
- [x] Create-vault input validation, collision pre-check, label check, and partial-VHD cleanup
- [x] Explicit "Vault Created — Encryption Failed" warning when BitLocker fails
- [x] Lock/create verification test, existing regression suites, and documentation updated

## Bug Fixes (2026-12-28)

- [x] Fixed `"Backup error: Vault was attached but drive W: did not appear"` when opening/backing up a vault whose VHD was already attached and BitLocker-locked (filesystem `Test-Path` is false until unlock)
- [x] Made `Mount-VaultVHD` idempotent: skips duplicate attach/assign, accepts locked volumes via `Test-VaultVolumeAssigned`, and reports an actionable error if the vault is attached on a different drive letter
- [x] Unlock waits for the drive filesystem path (`Wait-VaultDrivePath`); AutoBackup waits after unlock and checks accessibility before copying
- [x] Skip offline VHD hash check when the disk is already attached in OPEN+BACKUP, OPEN VAULT ONLY, and AutoBackup
- [x] Regression coverage added: mount/attach tests 20/20 in PowerShell 5.1 and pwsh

## Bug Fixes (2027-01-01)

- [x] Fixed false ransomware alerts when adding new folders/files to an existing vault: pre-open source-change and post-backup anomaly checks now count only modifications/deletions of previously backed-up files, log additions separately, and ignore source roots removed from the configuration
- [x] Preserved genuine detection for in-place encryption, mass deletion and rename (missing old files plus new names), and exclusion rules; added regression coverage in PowerShell 5.1 and pwsh
- [x] Fixed least-privilege mirroring: Robocopy now uses `/COPY:DAT` instead of `/COPYALL` (which failed with exit 16 without the Manage Auditing privilege, copying zero files/new folders in non-elevated mode) and logs exit codes >=8 as warnings
- [x] Fixed repeated Windows UAC prompts for Open/Close vault and other privileged actions: the least-privilege GUI now starts one elevated `SecureVault.Helper.ps1` in persistent session mode on the first privileged operation, reuses it across all calls, and stops it on GUI exit/parent-process exit (one-shot helper protocol kept for already-elevated runs and compatibility); added regression coverage in PowerShell 5.1 and pwsh

---

## Bug Fixes (2027-01-02)

- [x] Fixed residual new-folder false positives: `Test-MonitorBurstAnomaly` ignores `Created` events (additions, new folders, copied files) while still counting `Changed`/`Deleted`/`Renamed` bursts; `Test-SourceChangeAnomaly` and `Test-BackupAnomaly` pair removed baseline/manifest entries with added entries that share the same size+`LastWriteTimeUtc` signature or SHA-256 hash and count them as moved rather than changed, so genuine modifications/deletions still alert. Regression harness 13/13 in PowerShell 5.1 and pwsh.
- [x] Clarified security prompt wording so Yes/No actions are unambiguous: pre-open canary/source-change prompts say click YES to ABORT (recommended) / NO to continue (risky); VHD hash prompts say YES to CONTINUE anyway (risky) / NO to ABORT and keep the vault closed; insufficient-space prompt says YES to continue / NO to abort. Behavior unchanged.
- [x] Fixed legacy "Last Backup" history parsing: older nested `{"value":[...]}` rows (Windows PowerShell `ConvertFrom-Json` pipeline quirk) and malformed rows are flattened/filtered by `Add-HistoryEntryItems`/`ConvertTo-HistoryEntryList`/`Read-BackupHistoryFile` for `Get-BackupHistory`, `Add-BackupHistory` and `Get-VaultStatusInfo`; history is rewritten cleanly on the next add and the latest valid backup date is read correctly by the history list, dashboard and status.
- [x] Verified history behavior against real state: latest valid backup is `2026-12-29 13:07:03`; `Get-BackupHistory`, `Add-BackupHistory`, `Get-VaultStatusInfo` and `Update-Dashboard` all read the clean list (no blank legacy row), and the real history file remains untouched until the next backup writes it cleanly.

## High Priority

### [x] ADV-01 — Restore Experience 2.0
**Priority:** P0 · **Effort:** L · **Depends on:** none

- [x] Add file/folder search inside restore points
- [x] Add file preview for common text/image types before restore
- [x] Add side-by-side comparison between backup points
- [x] Store original drive/path metadata and restore correctly to `D:\`, `E:\`, etc.
- [x] Add conflict handling when a restore target already exists
- [x] Add optional post-restore verification (size + SHA-256 check)

### [x] ADV-02 — Integrity Verification & Self-Healing
**Priority:** P0 · **Effort:** L · **Depends on:** none

- [x] Add scheduled full-vault scrub/verification
- [x] Compare manifest entries against actual files in `Backup_Current`
- [x] Add signed or chained integrity manifest history
- [x] Add one-click repair from secondary copy or VSS snapshot
- [x] Add guided restore drill to verify backups are usable
- [x] Record verification and restore-drill results in backup history/report

### [x] ADV-03 — Continuous Ransomware Monitoring
**Priority:** P1 · **Effort:** L · **Depends on:** canary and manifest engine

- [x] Watch canary files continuously while the app is running
- [x] Detect mass file rename/change/delete bursts in source folders
- [x] Pause active backup and raise an alert on suspicious activity
- [x] Add optional allowed-process/application policy while vault is open
- [x] Optionally trigger a Defender quick scan on detection

### [x] ADV-04 — Multiple Vaults per Profile
**Priority:** P1 · **Effort:** M · **Depends on:** profile/config migration

- [x] Add a vault list per profile (name, path, mount letter, settings)
- [x] Add create/rename/remove/select vault actions
- [x] Keep backward compatibility with one-vault configs
- [x] Scope schedules, history, hashes, and saved passwords to the selected vault
- [x] Add per-vault status to the dashboard and reports

### [x] ADV-05 — Stronger Authentication
**Priority:** P1 · **Effort:** M · **Depends on:** BitLocker protector handling

- [x] Add Windows Hello / TPM-backed unlock option where supported
- [x] Add smartcard/YubiKey protector support where practical
- [x] Add password rotation reminders and age display
- [x] Add recovery-key verification test during setup
- [x] Add optional auto-lock timeout when vault stays open

**Verification (2026-12-29):** ADV-05 harness 42/42 under PowerShell 5.1 and pwsh;
mocked BitLocker recovery-key and smartcard protector add/remove/refusal paths; password
age/rotation reminder; Windows Hello config/availability probe; auto-lock timer/lock
invocation; parse 0 errors. **Password-change fix (2026-12-30):**
`Invoke-BitLockerPasswordChange` updates the existing BitLocker `Password` protector in
place with `Win32_EncryptableVolume.ChangePassphrase` instead of adding a second
protector (which BitLocker rejects with `0x80310031`); 30/30 mocked checks passed and a
live temporary-VHD BitLocker test confirmed the protector id changed, unlock with the
new password worked and the old password was rejected. Hardware-dependent Windows Hello,
smartcard/YubiKey and other BitLocker operations still require live validation on an
elevated PC with compatible hardware. ADV-04 is implemented in `SecureVaultBackup.ps1`
and documented in README, `PROJECT_SUMMARY.md`, `build_doc.ps1` and the regenerated
`.docx`.

---

## Advanced Security

### [x] ADV-06 — Immutable Offsite Copies
**Priority:** P1 · **Effort:** L · **Depends on:** secondary-copy flow

- [x] Add S3-compatible Object Lock support
- [x] Add Azure immutable blob support
- [x] Add rotated USB-copy workflow with copy numbering
- [x] Add retention policy for offsite copies
- [x] Report offsite status in 3-2-1 panel and reports

**Verification (2026-12-30):** ADV-06 harness 239/239 under PowerShell 5.1 and pwsh:
configuration validation for Folder/S3/Azure, AWS SigV4 `get-vanilla` test vector plus
independent signature recomputation from a captured local HTTP request, S3 Object Lock
headers (`x-amz-object-lock-mode`, `x-amz-object-lock-retain-until-date`) and
`GOVERNANCE`/`COMPLIANCE` selection, Azure Put Blob immutable headers
(`x-ms-immutability-policy-mode: locked`, `x-ms-immutability-policy-until-date`,
RFC 1123) with SAS kept out of displayed targets/status, HTTP error-message extraction
(S3 XML / Azure JSON), rotated folder copies named
`<Vault>_Offsite_0001_<yyyyMMdd_HHmmss>.vhd` (read-only, numbering recovered from
files if status is lost), retention policy (newest `Keep last` always kept, older copies
pruned only after `Retention days`), offline per-vault status JSON used by the UI,
3-2-1 panel and HTML report, and lock wiring from LOCK VAULT, auto-lock, FormClosing and
auto-backup (skipped when post-backup verification fails). Real S3-compatible/Azure
endpoints require live credentials and a bucket/container with Object Lock or
version-level immutability enabled. ADV-06 is implemented in `SecureVaultBackup.ps1`
and documented in README, `PROJECT_SUMMARY.md`, `build_doc.ps1` and the regenerated
`.docx`.

### [x] ADV-07 — Tamper-Evident Audit Log
**Priority:** P1 · **Effort:** M · **Depends on:** none

- [x] Log create/open/backup/lock/restore/alert/verify events in an append-only file
- [x] Hash-chain log entries so edits or deletions are detectable
- [x] Add audit-log verification and export
- [x] Include audit summary in HTML reports

**Verification (2026-12-30):** ADV-07 harness 290/290 under PowerShell 5.1 and pwsh:
per-vault/per-profile `audit_log*.jsonl` + `.head.json` path scoping and legacy migration;
append-only JSONL entries with `Seq`, `Timestamp`, `Event`, `Result`, `Profile`,
`VaultId`, `VaultName`, `Actor`, `Machine`, `Details`, `PrevHash`, `Hash` and SHA-256
hash chain from `GENESIS`; head anchor detects tail truncation/deletion; detection of
content edits (with or without rehash), middle deletion, reordering, missing/corrupt
head, missing log, malformed JSON and empty log; `Add-AuditLogEntry` refuses to append
to an invalid log and leaves both files untouched; URL query strings and key=value
secrets redacted; summary counts/status/tooltip; CSV/JSON/JSONL exports including
folder destinations and tampered-export warning; Verify Audit Log handler and HTML
report audit rows with HTML encoding; layout coords, button wiring, per-vault refresh
and event coverage (`Create`, `Open`, `Backup`, `Lock`, `Restore`, `Alert`, `Verify`,
`Repair`, plus failure/abort paths and auto-backup aborts). PowerShell 7.5+ date
coercion is prevented by `ConvertFrom-AuditJson` (`ConvertFrom-Json -DateKind String`)
so hash verification stays stable across PS 5.1 and pwsh. ADV-07 is implemented in
`SecureVaultBackup.ps1` and documented in README, `PROJECT_SUMMARY.md`, `build_doc.ps1`
and the regenerated `.docx`.

### [x] ADV-08 — Protection Health Dashboard
**Priority:** P1 · **Effort:** M · **Depends on:** layer status helpers

- [x] Show live vault state (locked/open/unlocked/encryption status)
- [x] Show last backup, last verification, and last restore drill
- [x] Show per-layer status and exact failure reason
- [x] Flag stale backups, missing recovery key, or failed schedule
- [x] Add tray tooltip/menu summary and quick actions

**Verification (2026-12-30):** ADV-08 harness 169/169 under PowerShell 5.1 and pwsh:
overall health (`PROTECTED`/`ATTENTION`/`AT RISK`) and counts; live vault states
(not configured, missing VHD, locked/offline, still attached, open/locked,
open/unlocked, drive inaccessible, unknown BitLocker); BitLocker method,
protection/volume status and disabled/not-encrypted failures; 13 layers (Vault,
Encryption, Recovery key, Read-only, VSS, WORM, CFA, Secondary copy, Offsite, Last
backup, Last verification, Last restore drill, Schedule) with exact failure reasons;
last successful backup plus latest failed attempt and 7-day staleness; verification
and restore-drill PASS/FAIL/NEVER; recovery-key export/verification timestamps and
missing protector/export flags; secondary-copy missing/stale and offsite failure
states; schedule disabled/failed-result/missed-run detection and scoped task
matching; tray tooltip 63-character limit, header/summary/flags/layer-details submenu
and quick-action enablement; HTML report health summary/layer tables with HTML
encoding; layout/card-border/refresh wiring across verify, open, lock, restore,
drill, export, tray and startup paths. ADV-08 is implemented in
`SecureVaultBackup.ps1` and documented in README, `PROJECT_SUMMARY.md`,
`build_doc.ps1` and the regenerated `.docx`.

---

## Operations & Packaging

### [x] ADV-09 — Signed Installer & Privilege Separation
**Priority:** P1 · **Effort:** L · **Depends on:** release/signing setup

- [x] Package as a signed MSI/EXE with Start Menu and uninstall entries
- [x] Add signed update check/download flow
- [x] Move privileged disk/BitLocker/VSS operations into a narrow helper
- [x] Keep the GUI runnable with least privilege where possible
- [x] Reuse one elevated helper session per GUI run so privileged operations prompt for UAC only once
- [x] Add version display and release notes in the app/About dialog

**Verification (2026-12-31):** ADV-09 harness 575/575 under PowerShell 5.1 and pwsh:
version `2.0.0`/build/publisher/release notes/About dialog text; RSA-SHA256
`latest.json` canonical signing and verification (valid, tampered, wrong key, invalid
fields, URL safety incl. IPv4/IPv6 loopback HTTP); update check/download size, hash,
Authenticode (Valid/NotSigned/null) and pinned-thumbprint/version gating with failed
`.part` cleanup; helper bridge/protocol (Ping, 18-operation allowlist, strict message
paths/ids, 64 KB limit, drive-letter/path/diskpart-script/schedule validation, arbitrary
command rejection, read-only/WORM behavior, password non-echo) and app wrapper
request-response mapping; installer/uninstaller/manifest and `Launch_SecureVault.bat`
static wiring; source parse checks. Also verified `Build-Installer.ps1 -SkipSign`
produces `SecureVaultBackup-Setup-2.0.0.exe` + `.sha256.txt`, a signed `latest.json`
generates with an RSA XML key, and an unsigned silent per-user install/uninstall into a
temporary directory creates the Start Menu/Desktop shortcuts and HKCU uninstall entry
and removes them cleanly. Live signed-build validation still requires a real
code-signing certificate/PFX and trusted Authenticode status. ADV-09 is implemented in
`SecureVaultBackup.ps1`, `SecureVault.Helper.ps1`, `Launch_SecureVault.bat`,
`Build-Installer.ps1`, `Install-SecureVault.ps1`, `Uninstall_SecureVault.ps1`,
`InstallerStub.cs`, `New-SignedUpdateManifest.ps1` and documented in README,
`PROJECT_SUMMARY.md`, `build_doc.ps1` and the regenerated `.docx`.

**Single-UAC follow-up (2027-01-01):** UAC-once persistent helper harness 56/56 in
PowerShell 5.1 and pwsh. The non-elevated GUI starts one elevated helper session
(`-Persistent -SessionId <32hex> -ParentProcessId <pid> -BaseDir <helper-dir>`) on the
first privileged operation and reuses it for every later allowlisted operation; the
helper stops on form close/stop sentinel or parent-process exit, and restarts only if it
dies. One-shot helper mode remains for already-elevated runs and protocol compatibility.

### [x] Vault Resize (offline) - user-requested feature
**Priority:** Delivered intervening request (not part of the 12-item roadmap)

- [x] Add **Resize Vault...** in **Attach Existing Vault** mode only; blocked while open/backup/lock is active
- [x] Replace MB-only input with a resize dialog offering quick 5/6/8/10/12/15/20 GB buttons that auto-fill the editable MB textbox, with live MB/GB + extra-space preview and disabled presets at/below current size
- [x] Validate `.vhd` path, target > current fixed VHD size, target <= 2,097,152 MB (2 TB), growth + 256 MB free space, offline/unattached file (including open-handle guard) and free Mount Letter
- [x] Safely grow locked vault: clear READ-ONLY, detached `expand vdisk maximum=<n>`, verify file growth, attach/unlock BitLocker on temporary letter, extend partition 1, re-lock/detach, restore READ-ONLY, refresh VHD SHA-256 baseline
- [x] Cleanup on failure: attempt lock/detach, fallback `detach vdisk`, restore READ-ONLY, refresh hash when touched, audit `Resize` FAIL; success audited OK/WARN and UI/config/dashboard updated
- [x] Extend existing helper `Diskpart` validator for `expand vdisk maximum=<n>` (1..2097152), `extend` and `extend filesystem` without adding a helper operation

**Verification (2026-12-31):** Vault resize harness 102/102 under PowerShell 5.1 and pwsh:
helper 18-operation allowlist unchanged and diskpart validation (valid full
select/expand/attach/extend script, max 2 TB expand, `extend`/`extend filesystem`,
rejection of zero/over-limit/malformed/negative/shrink/unknown commands and invalid
paths); file-size probe and plan validation (empty/missing/non-VHD/quote path, zero,
same/shrink, >2 TB rejection, max 2 TB accepted, free-space buffer arithmetic);
mocked full resize success order and state (detached expand first, mount on chosen
letter, unlock, partition extend, dismount, READ-ONLY cleared then restored, hash
refreshed, audit OK with sizes); blocked when attached, file handle open, drive
letter in use, or invalid drive letter; expand failure restores READ-ONLY and audits
FAIL; unlock failure dismounts, restores READ-ONLY, explains unextended partition and
retry path, audits FAIL; extend failure cleanup; READ-ONLY restore failure returns
warning and audits WARN; dismount failure falls back to raw detach and audits FAIL;
writable vault leaves state writable; UI button/mode/handler/confirmation/validation
wiring; parse 0 errors, UTF-8 BOM on `SecureVaultBackup.ps1`/`build_doc.ps1` and
pre-existing CRLF-only line endings. Resize dialog live smoke test 11/11 in
PowerShell 5.1 and pwsh (quick GB presets populate the editable MB box, 5 GB disabled
when current size is 5 GB, custom 8192 typing accepted, invalid Continue keeps dialog
open, Cancel returns null). Live diskpart/BitLocker resize validation remains
pending an elevated Windows session; the real vault was not modified. Resize is
implemented in `SecureVaultBackup.ps1` (helper validation in `SecureVault.Helper.ps1`)
and documented in README, `PROJECT_SUMMARY.md`, `build_doc.ps1` and the regenerated
`.docx`.

### [x] ADV-10 — Advanced Scheduling & Retention
**Priority:** P1 · **Effort:** M · **Depends on:** schedule engine

- [x] Add Grandfather-Father-Son retention policies
- [x] Add missed-backup detection and catch-up after boot
- [x] Add AC-power and network condition options
- [x] Add bandwidth throttling for slow/remote destinations
- [x] Add schedule conflict/overlap warnings in the UI

**Verification (2027-01-01):** ADV-10 harness 66/66 under PowerShell 5.1 and pwsh:
snapshot name parsing (`vYYYYMMDD_HHMMSS`) and GFS retention union of newest `KeepCount`
plus latest per day / Monday-start week / month / year, count clamping (last-N 1..20,
negative buckets zero), unrecognized snapshot folders always kept and reported;
Robocopy `/IPG:<ms>` derivation from KB/s (64 KB packets, 1..60000 ms clamp) and
throttled stream/file copy metadata/timestamp/read-only-source and read-only-destination
handling; `Test-RuntimeBackupConditions` AC-power/network checks; schedule overlap and
conflict detection (30-minute window, 14-day horizon, same-vault same-time Conflict,
same-vault/other-vault overlap, disabled tasks skipped); missed-backup report anchoring
from `NextRunTime`/`StartDate`/clock, 15-minute grace, task `CreatedAt` and trigger
`StartDate` gating, Task Scheduler missed counts and placeholder last-run wording;
`Invoke-MissedBackupCatchUp` state persistence/dedupe/`-WhatIf`/disabled behavior and
PowerShell 7 datetime coercion; startup catch-up profile/vault/condition filtering;
config defaults/round-trip/UI extraction, schedule condition helper wiring
(`StartWhenAvailable`, AC-only battery flags, `RunOnlyIfNetworkAvailable`,
`Update-BackupTaskConditions`), helper `ScheduleRegister` update-existing/conditions;
schedule warnings in UI and health layer; AutoBackup runtime condition skip audit
(`WARN`) and source wiring; parse 0 errors + BOM/CRLF checks. ADV-10 is implemented in
`SecureVaultBackup.ps1` (helper settings in `SecureVault.Helper.ps1`) and documented in
README, `PROJECT_SUMMARY.md`, `build_doc.ps1` and the regenerated `.docx`.

### [x] ADV-11 — Notifications & Reporting
**Priority:** P2 · **Effort:** M · **Depends on:** event/alert pipeline

- [x] Add notification templates for email, Slack, Teams, and Discord
- [x] Add dead-man's-switch alert when backups stop arriving
- [x] Add HTML/PDF report export
- [x] Add backup trend summaries (size, duration, changed files, warnings)
- [x] Add configurable alert severity and quiet hours

**Verification (2027-01-02):** ADV-11 harness 181/181 under PowerShell 5.1 and pwsh:
configurable built-in templates (`EmailSubjectTemplate`, `EmailBodyTemplate`,
`SlackTemplate`, `TeamsTemplate`, `DiscordTemplate`) with `{Severity}` `{Title}`
`{Message}` `{Timestamp}` `{Date}` `{Time}` `{Profile}` `{Vault}` `{Tool}` tokens and a
Templates dialog (save/restore defaults); webhook channel detection (Slack/Discord/Teams/
Generic) with channel-specific JSON payloads (`text` for Slack, `content`+`username` for
Discord, Teams `MessageCard` with severity theme colour, generic `text`/`content`/`title`/
`severity`); central `Send-SecureVaultAlert` dispatcher enforcing minimum alert severity
(`AlertMinSeverity` Info/Warning/Critical) and quiet hours (`QuietHoursEnabled`,
`QuietHoursStart`/`End`, overnight ranges supported) with Critical bypassing quiet hours;
SMTP email alert path (`EmailEnabled`, `EmailSmtpServer`, `EmailSmtpPort` 1-65535,
`EmailUseSsl`, `EmailFrom`, `EmailTo` multiple recipients, `EmailUsername`,
`EmailPassword` in DPAPI config) plus Send Test Email; `$pnlNotify` panel controls and
config round-trip; dead-man's-switch (`DeadManSwitchEnabled`, `DeadManSwitchDays` 1-365)
checked at GUI startup, on a 15-minute timer and after auto-backup success/failure, with
persisted per-vault dedupe (`deadman_alert*.json`, compact `yyyyMMddHHmmss` alert key for
PowerShell 7 date compatibility), Critical alert/log/audit/history/webhook/email delivery
and state removal when backups become healthy again; backup trend summary
(`Get-BackupTrendSummary`: successful backups, warning/error count, average/latest
duration, changed-file count and size MB plus history window) shown in HTML/PDF reports;
dependency-free multi-page minimal PDF writer (`New-SimplePdf`) and `New-BackupReport
-Format HTML|PDF|Both -IncludeTrend`; HTML/PDF Report dialog; parse 0 errors; BOM/CRLF
preserved. ADV-11 is implemented in `SecureVaultBackup.ps1` and documented in README,
`PROJECT_SUMMARY.md`, `build_doc.ps1` and the regenerated `.docx`.

---

## Platform & Quality

### [x] ADV-12 — Automated Test Suite & CI
**Priority:** P1 · **Effort:** M · **Depends on:** none

- [x] Convert existing scratch tests into repeatable Pester tests
- [x] Cover vault lifecycle, CFA, WORM, lock failures, and restore paths
- [x] Cover config/profile migration and schedule tasks
- [x] Run parse checks, tests, and doc generation in CI
- [x] Add release checklist and smoke-test script


**Verification (2027-01-02):** ADV-12 Pester suite 85/85 under PowerShell 5.1
(Pester 3.4.0) and PowerShell 7.7.1 (Pester 5.7.1): shared AST-loaded test harness
(`Tests\TestHarness.ps1`) with isolated `APPDATA`/`LOCALAPPDATA` sandbox and
module-scoped cmdlet/function stubs; vault create/mount/dismount/lock lifecycle
and partial-cleanup/failure-warning paths; CFA allowlist, read-only retry/helper,
WORM deny-delete ACLs, restore path/traversal safety, manifest comparison,
restore drill and repair candidates; profile storage scoping/migration and legacy
DPAPI/plain config migration; runtime AC/network conditions, quiet-time values,
schedule overlap/conflict warnings, missed-run report/catch-up dedupe/WhatIf,
task registration/update/removal/status; fixed 18-operation helper allowlist/
version, strict path/drive/diskpart validation (including rejection of Windows-
invalid filename characters), atomic JSON responses and request validation;
`Tests\Run-Tests.ps1` cross-version Pester 3.4/5.x runner with non-zero exit on
failure or zero tests; `.github/workflows/ci.yml` parse checks and Pester tests on
PowerShell 5.1 and pwsh, doc generation, smoke checks and artifact upload;
`Tests\Invoke-SmokeTest.ps1` required-file/version/parse/BOM-CRLF/docx/package
checks (unsigned installer built in a temp folder and SHA-256 sidecar verified);
`RELEASE_CHECKLIST.md` release, signing, install/uninstall, disposable-vault and
manual external-service checklist. Parse 0 errors; encoding conventions preserved.
ADV-12 is implemented in `Tests/`, `.github/workflows/ci.yml` and
`RELEASE_CHECKLIST.md`, and documented in README, `PROJECT_SUMMARY.md`,
`build_doc.ps1` and the regenerated `.docx`.

---

## Tracking Rules

1. Mark a task `[~]` as soon as work starts and keep sub-checkboxes current.
2. Mark a task `[x]` only when its sub-tasks are done and tests pass.
3. Update **Current Position** after each completed enhancement.
4. Keep `README.md`, `PROJECT_SUMMARY.md`, `build_doc.ps1`, and `SecureVault_Documentation.docx` in sync with user-visible changes.
5. Clean up temporary test vaults, recovery keys, drives, and CFA changes before closing a task.
