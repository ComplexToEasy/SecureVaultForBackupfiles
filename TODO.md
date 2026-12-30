# SecureVault Backup Tool — Advanced Enhancement TODO

**Brand:** Complex To Easy  
**Developer:** Aarif Rashid  
**Tracking started:** 2026-12-27

## Current Position

- **Current baseline:** lock/create hardening and pre-open source checks complete; `ADV-01` Restore Experience 2.0, `ADV-02` Integrity Verification & Self-Healing, `ADV-03` Continuous Ransomware Monitoring, `ADV-04` Multiple Vaults per Profile, `ADV-05` Stronger Authentication, `ADV-06` Immutable Offsite Copies, `ADV-07` Tamper-Evident Audit Log and `ADV-08` Protection Health Dashboard complete (updated 2026-12-30).
- **Roadmap progress:** 8 of 12 enhancements complete (`ADV-01` through `ADV-08`).
- **Latest test baseline:** parse 0 errors; ADV-08 protection health dashboard 169/169 in PowerShell 5.1 and pwsh (live states, BitLocker states, layer statuses/exact failure reasons, recovery-key tracking, backup staleness/last failure, verification/drill history, schedules, flags, tray tooltip/menu/quick actions, HTML report encoding, layout/wiring/event coverage); ADV-07 tamper-evident audit log 290/290 in PowerShell 5.1 and pwsh (append/chain/sequence/PrevHash, per-vault/profile audit path scoping and legacy migration, head anchor, edit/reorder/middle-delete/tail-truncation/missing-head/corrupt-head/malformed/empty detection, refusal to append to an invalid log, summary counts/status/tooltip, CSV/JSON/JSONL exports including folder destinations and tampered-export warning, URL/query/secret redaction, Verify button handler, HTML report audit summary and HTML encoding, layout/wiring and event coverage); ADV-06 immutable offsite copies 239/239 in PowerShell 5.1 and pwsh (validation, AWS SigV4 known vector and independent signature recomputation, local HTTP S3 Object Lock and Azure immutable blob uploads with header/error checks, rotated folder copies with numbering/read-only/retention, status JSON persistence, lock-flow integration, UI/config extraction, 3-2-1 panel, HTML report and source wiring); built-in README reader 54/54 in PowerShell 5.1 and pwsh (parser/renderer tests plus live dialog smoke test); ADV-05 stronger authentication 42/42 in PowerShell 5.1 and pwsh (mocked BitLocker/manage-bde plus live Windows Hello availability probe); password-change in-place fix 30/30 mocked in PowerShell 5.1 plus live temporary-VHD BitLocker test (ChangePassphrase changed protector id, new password unlocked, old password rejected); ransomware monitor 31/31 (PS 5.1 + pwsh); mount/attach regression 20/20; restore/integrity 44/44; scheduled verify 18/18; restore UI/config smoke 5/5; exclude 33/33; source engine 22/22; source UI passed; schedule 7/7; profile all passed; pre-open checks 15/15, GUI wiring and AutoBackup abort passed. Real cloud endpoint credentials (S3-compatible Object Lock / Azure immutable container) and BitLocker/smartcard/Windows Hello hardware paths still need live validation against the user's own accounts and on an elevated machine with compatible hardware.
- **Recommended next:** `ADV-09` Signed Installer & Privilege Separation.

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

---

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

### [ ] ADV-09 — Signed Installer & Privilege Separation
**Priority:** P1 · **Effort:** L · **Depends on:** release/signing setup

- [ ] Package as a signed MSI/EXE with Start Menu and uninstall entries
- [ ] Add signed update check/download flow
- [ ] Move privileged disk/BitLocker/VSS operations into a narrow helper
- [ ] Keep the GUI runnable with least privilege where possible
- [ ] Add version display and release notes in the app/About dialog

### [ ] ADV-10 — Advanced Scheduling & Retention
**Priority:** P1 · **Effort:** M · **Depends on:** schedule engine

- [ ] Add Grandfather-Father-Son retention policies
- [ ] Add missed-backup detection and catch-up after boot
- [ ] Add AC-power and network condition options
- [ ] Add bandwidth throttling for slow/remote destinations
- [ ] Add schedule conflict/overlap warnings in the UI

### [ ] ADV-11 — Notifications & Reporting
**Priority:** P2 · **Effort:** M · **Depends on:** event/alert pipeline

- [ ] Add notification templates for email, Slack, Teams, and Discord
- [ ] Add dead-man's-switch alert when backups stop arriving
- [ ] Add HTML/PDF report export
- [ ] Add backup trend summaries (size, duration, changed files, warnings)
- [ ] Add configurable alert severity and quiet hours

---

## Platform & Quality

### [ ] ADV-12 — Automated Test Suite & CI
**Priority:** P1 · **Effort:** M · **Depends on:** none

- [ ] Convert existing scratch tests into repeatable Pester tests
- [ ] Cover vault lifecycle, CFA, WORM, lock failures, and restore paths
- [ ] Cover config/profile migration and schedule tasks
- [ ] Run parse checks, tests, and doc generation in CI
- [ ] Add release checklist and smoke-test script

---

## Tracking Rules

1. Mark a task `[~]` as soon as work starts and keep sub-checkboxes current.
2. Mark a task `[x]` only when its sub-tasks are done and tests pass.
3. Update **Current Position** after each completed enhancement.
4. Keep `README.md`, `PROJECT_SUMMARY.md`, `build_doc.ps1`, and `SecureVault_Documentation.docx` in sync with user-visible changes.
5. Clean up temporary test vaults, recovery keys, drives, and CFA changes before closing a task.
