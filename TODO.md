# SecureVault Backup Tool — Advanced Enhancement TODO

**Brand:** Complex To Easy  
**Developer:** Aarif Rashid  
**Tracking started:** 2026-12-27

## Current Position

- **Current baseline:** lock/create hardening complete and verified.
- **Roadmap progress:** 0 of 12 enhancements started.
- **Latest test baseline:** parse 0 errors; exclude 33/33; source engine 22/22; source UI 15/15; schedule 7/7; profile all passed; vault lock/create test all passed.
- **Recommended next:** `ADV-01` (restore experience) and `ADV-02` (integrity verification).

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

---

## High Priority

### [ ] ADV-01 — Restore Experience 2.0
**Priority:** P0 · **Effort:** L · **Depends on:** none

- [ ] Add file/folder search inside restore points
- [ ] Add file preview for common text/image types before restore
- [ ] Add side-by-side comparison between backup points
- [ ] Store original drive/path metadata and restore correctly to `D:\`, `E:\`, etc.
- [ ] Add conflict handling when a restore target already exists
- [ ] Add optional post-restore verification (size + SHA-256 check)

### [ ] ADV-02 — Integrity Verification & Self-Healing
**Priority:** P0 · **Effort:** L · **Depends on:** none

- [ ] Add scheduled full-vault scrub/verification
- [ ] Compare manifest entries against actual files in `Backup_Current`
- [ ] Add signed or chained integrity manifest history
- [ ] Add one-click repair from secondary copy or VSS snapshot
- [ ] Add guided restore drill to verify backups are usable
- [ ] Record verification and restore-drill results in backup history/report

### [ ] ADV-03 — Continuous Ransomware Monitoring
**Priority:** P1 · **Effort:** L · **Depends on:** canary and manifest engine

- [ ] Watch canary files continuously while the app is running
- [ ] Detect mass file rename/change/delete bursts in source folders
- [ ] Pause active backup and raise an alert on suspicious activity
- [ ] Add optional allowed-process/application policy while vault is open
- [ ] Optionally trigger a Defender quick scan on detection

### [ ] ADV-04 — Multiple Vaults per Profile
**Priority:** P1 · **Effort:** M · **Depends on:** profile/config migration

- [ ] Add a vault list per profile (name, path, mount letter, settings)
- [ ] Add create/rename/remove/select vault actions
- [ ] Keep backward compatibility with one-vault configs
- [ ] Scope schedules, history, hashes, and saved passwords to the selected vault
- [ ] Add per-vault status to the dashboard and reports

### [ ] ADV-05 — Stronger Authentication
**Priority:** P1 · **Effort:** M · **Depends on:** BitLocker protector handling

- [ ] Add Windows Hello / TPM-backed unlock option where supported
- [ ] Add smartcard/YubiKey protector support where practical
- [ ] Add password rotation reminders and age display
- [ ] Add recovery-key verification test during setup
- [ ] Add optional auto-lock timeout when vault stays open

---

## Advanced Security

### [ ] ADV-06 — Immutable Offsite Copies
**Priority:** P1 · **Effort:** L · **Depends on:** secondary-copy flow

- [ ] Add S3-compatible Object Lock support
- [ ] Add Azure immutable blob support
- [ ] Add rotated USB-copy workflow with copy numbering
- [ ] Add retention policy for offsite copies
- [ ] Report offsite status in 3-2-1 panel and reports

### [ ] ADV-07 — Tamper-Evident Audit Log
**Priority:** P1 · **Effort:** M · **Depends on:** none

- [ ] Log create/open/backup/lock/restore/alert/verify events in an append-only file
- [ ] Hash-chain log entries so edits or deletions are detectable
- [ ] Add audit-log verification and export
- [ ] Include audit summary in HTML reports

### [ ] ADV-08 — Protection Health Dashboard
**Priority:** P1 · **Effort:** M · **Depends on:** layer status helpers

- [ ] Show live vault state (locked/open/unlocked/encryption status)
- [ ] Show last backup, last verification, and last restore drill
- [ ] Show per-layer status and exact failure reason
- [ ] Flag stale backups, missing recovery key, or failed schedule
- [ ] Add tray tooltip/menu summary and quick actions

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
