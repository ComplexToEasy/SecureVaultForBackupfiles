# 🔐 SecureVault Backup Tool — User Guide

**Complex To Easy** · Developed by **Aarif Rashid**

**Anti-ransomware encrypted offline vault for Windows**

SecureVault creates an **encrypted virtual drive** (a `.vhd` file), copies your
important files into it, then **locks and dismounts** the drive so it disappears
from the operating system — and from any malware or ransomware running on it.

> **The security logic:** while LOCKED, the vault is just an encrypted `.vhd` file.
> There is no drive letter, no file system and no open handle for ransomware to
> attack. Only someone with the vault password can mount it again.

---

## Requirements

| Requirement | Details |
|---|---|
| OS | Windows 10 / 11 |
| PowerShell | 5.1+ (built into Windows) |
| Privileges | Least privilege by default (`Launch_SecureVault.bat`); privileged disk/BitLocker/VSS operations use one elevated helper session (a single UAC prompt per GUI session) through the narrow helper. An **Administrator** account is required for those operations. Use `--elevated` to run the whole GUI as Administrator |
| BitLocker | Windows 10/11 Pro or Enterprise for encryption |
| Robocopy | Built into Windows |
| Disk space | Enough free space for the `.vhd` (plus source sizes for copying) |

> **Windows Home users:** BitLocker may not be available. The vault still works
> with offline dismount protection, read-only hardening and the other layers
> below — just without full-disk encryption.

---

## Quick Start

### 1. Launch
Double-click **`Launch_SecureVault.bat`** (or the installed Start Menu / Desktop
shortcut). It starts the GUI with least privilege (`-PrivilegeSeparation`) and routes
privileged disk, BitLocker, VSS, read-only, WORM, CFA and Task Scheduler operations
through the narrow allowlisted `SecureVault.Helper.ps1` helper. The first privileged
action asks for UAC confirmation once, then reuses that elevated helper session for the
rest of the GUI session (it stops when the app exits). To start the whole GUI as
Administrator instead, run `Launch_SecureVault.bat --elevated`.

Click **User Guide** in the top-right header at any time to open the built-in README
reader: it shows this guide with formatted headings, a **Jump to section** list,
**Find / Find Next** (Enter or F3), **Top**, and **Open in Notepad**. The reader loads
`README.md` from the same folder as `SecureVaultBackup.ps1`.

### 2. Configure Vault Settings
| Field | What to enter |
|---|---|
| Vault File (.vhd) | Where to save the vault, e.g. `D:\Backups\MyVault.vhd` |
| Vault Size (MB) | Size of the virtual disk when creating a vault — `5120` = 5 GB, `20480` = 20 GB. **Suggest Vault Size** calculates a value from your sources. To grow an existing vault, use **Resize Vault...** in **Attach Existing Vault** mode |
| Resize Vault... | Shown in **Attach Existing Vault** mode only. Safely grows an existing locked/offline `.vhd`; see **Resize an Existing Vault** below |
| Mount Letter | Temporary drive letter used only while the vault is open (V, X, Z, etc.) |
| Vault Label | Friendly name shown in Explorer |
| Profile | Switch between saved profiles (use **+** to add one). Each profile can hold multiple vaults. Switching saves the current profile first; the last active profile is restored on next launch |
| Vault | Selects which vault in the current profile is active. Use the **+** button to add a vault, **Rename** to rename the selected vault, and **Remove** to remove its entry from the profile (the `.vhd` and its history/password files are not deleted). Switching, renaming or removing is blocked while the vault is open or a backup/lock is running |

### 3. Set Encryption
- Leave **Enable BitLocker Encryption** checked (recommended).
- Enter and confirm a strong password (12+ characters with uppercase, lowercase, digit and special character).
- ⚠ **Write the password down and store it safely** — without it the vault cannot be opened.
- You can also **export the recovery key** after creation (see below). SecureVault verifies the recovery-key protector automatically during setup and records the password-change date for rotation reminders.

### 4. Add Backup Sources
- **Add Folder** — whole directories (Documents, Desktop, project folders, …)
- **Add File** — individual files
- **Remove** — drop the selected source
- Optional: **per-source exclude rules** — select a source in the list, then enter rules that apply only to that source (e.g. skip `node_modules` in one project but keep it in another). The box is disabled when no source is selected.
- Optional: **global exclude rules** — apply to every source (for example `node_modules`, `.bin`, `dist`, `*.log`). See below for rule syntax.
- Optional: **Keep version history** — saves changed/deleted files before they are overwritten, enabling point-in-time restore

**Exclude rules** are entered one per line (spaces or commas also work):

- **Name or wildcard** — `*.tmp`, `*.log`, `~$*`, `Thumbs.db`, `node_modules`, `.bin`, `dist`. Matches any file or folder with that name at any depth inside every source (or only the selected source for per-source rules).
- **Source-relative path** — `src\generated` skips that folder and everything under it inside each source. Quote paths containing spaces, e.g. `"src\my folder"`.
- **Global + per-source** — each source's effective rules are the global rules plus the rules saved for that source. Per-source rules are optional and stored alongside the source path in the profile config; remove a source to drop its rules.
- Rules are saved per profile and applied to **OPEN+BACKUP**, scheduled auto-backup, **Suggest Vault Size**, and the pre-backup space check.
- When a rule is added, previously mirrored copies of that file/folder are removed from `Backup_Current` on the next backup, and excluded files are not saved in version snapshots. Removing a rule later lets matching source files be copied again on the next backup.
- Absolute paths (`C:\...`, `\\server\...`) and `..` traversal are rejected and logged.
- Default rules: `*.tmp  *.log  ~$*  Thumbs.db`.

### 5. Create the Vault
Click **CREATE VAULT**. SecureVault validates the path, size, and chosen drive
letter before calling diskpart (rejecting an existing file or a drive letter
already in use), creates and formats the `.vhd`, waits for the drive to appear,
and verifies the volume label. If a step fails, only the partially created VHD
from that attempt is cleaned up. BitLocker is enabled when selected; if
encryption fails, the vault is still saved but the app shows a
**"Vault Created — Encryption Failed"** warning instead of claiming clean success.

### 6. Run a Backup
Click **OPEN+BACKUP**. First, **before the vault is mounted or unlocked**, SecureVault
checks the backup sources: it verifies the hidden canary files (for sources covered by
a previous backup) and compares current source sizes/timestamps against the baseline
saved after the last successful backup. New files and newly added source folders are
treated as normal additions and do not count toward the change alert; only modifications
or deletions of previously backed-up files count; moved/renamed files that keep the same size and timestamp are paired and counted as moved instead of changed. If a canary is missing/tampered or at
least 40% of previously backed-up files (minimum 5 files) were modified or deleted, you
get an alert and can abort while the vault is still closed. If the checks pass, the vault is mounted (unlocked if needed),
every source is copied in with Robocopy into a timestamped folder (e.g.
`Backup_20250601_143022`), and the run is recorded in the history log. If WORM mode is
enabled, its deny-delete ACL is temporarily lifted while the vault is open so backups
and restores can write, then automatically re-armed before the vault is locked. A fresh
source baseline is saved after the backup succeeds.

### 7. Lock the Vault ← most important step
Click **LOCK VAULT**. WORM deny-delete is applied while the vault is still mounted,
then BitLocker is locked, the VHD is dismounted, and the remaining protection
layers (read-only attribute, VSS snapshot, secondary copy, immutable offsite copy) are applied. If a layer
reports a problem, the app tells you which layers warned rather than claiming full
success. If the VHD cannot be detached (for example a file is still open from the
vault), the lock stops with an error and the vault remains mounted.

> **Daily routine:** open the tool → **OPEN+BACKUP** → **LOCK VAULT**. Keep the
> vault locked except while actively backing up or restoring.

---

## Main Controls

| Button | What it does |
|---|---|
| **CREATE VAULT** | Creates and formats the `.vhd`, mounts it, enables BitLocker |
| **Resize Vault...** | Attach Existing Vault mode only: grows a locked/offline existing `.vhd` (expand, unlock, extend partition, re-lock, restore READ-ONLY, refresh hash and audit) |
| **OPEN+BACKUP** | Checks sources first (canary + source-change baseline), then mounts/unlocks the vault, runs a backup of all sources, updates history |
| **LOCK VAULT** | Dismounts the vault and applies protection layers |
| **OPEN VAULT** | Mounts the vault and opens it in Explorer (for manual restore) |
| **Key** | Exports the BitLocker recovery key |
| **RESTORE** | Opens Restore 2.0: search, preview, compare points, conflict handling, original-path restore and optional SHA-256 verification |
| **Verify Vault** | Full integrity scrub of `Backup_Current`: compares every file against the SHA-256 manifest and validates the chained manifest history |
| **Restore Drill** | Restores up to 5 sample files to a temporary folder, verifies their SHA-256 hashes against the manifest, cleans up and records the result |
| **Repair Vault** | Replaces a damaged offline `.vhd` from the secondary copy or a VSS snapshot, preserving the damaged file as `*.damaged_<timestamp>` |
| **Verify Audit Log** | Recomputes the SHA-256 hash chain and head anchor of the selected vault's audit log and reports valid/empty/TAMPERED with details |
| **Export Audit Log** | Saves the audit log as CSV, JSON (with embedded verification result) or JSON Lines through a Save dialog |
| **Refresh (Protection Health)** | Recomputes the top Protection Health panel: live vault/encryption state, timeline, flags and every layer's status and exact failure reason |
| **Version label (`v2.0.0`)** | Click the header version label (or tray **About / Updates**) to open the About dialog: version/build/publisher/developer, current privilege mode, release notes, and signed **Check for Updates** / **Download Update** actions |
| **Change Password** | Changes the vault password in place via BitLocker `ChangePassphrase` (Windows allows only one `Password` protector per volume), with strength meter, confirmation of the new protector id, optional update of the saved password, and resets the password age |
| **Verify Recovery Key** | Checks that the open vault has a readable `RecoveryPassword` protector with a valid 48-digit recovery key; offers to add one if missing (Protection Layers) |
| **Smartcard / YubiKey...** | Opens the certificate protector dialog to add or remove a BitLocker `PublicKey` (PIV smartcard / YubiKey) protector while the vault is open |
| **Windows Hello / TPM** | Optional unlock gate (checkbox + **Check Windows Hello**) using Windows Hello verification and the saved DPAPI password where supported |
| **HTML/PDF Report** | Opens the report dialog: choose **HTML**, **PDF** or **HTML + PDF**, include or omit the backup trend summary, then pick a destination folder. The report covers history, trend summary, protection layers, audit log, protection health and per-vault status |
| **Notification Templates...** | Edits the email subject/body and Slack/Teams/Discord message templates (tokens `{Severity}` `{Title}` `{Message}` `{Timestamp}` `{Profile}` `{Vault}` etc.); **Restore Defaults** resets them |
| **Send Test Email** | Sends a test email using the SMTP server, port, SSL, from/to and credential fields in the Notifications & Reporting panel |
| **Copy Locked Vault Now** | Offsite panel: immediately copies the locked vault to the configured rotated USB/folder, S3-compatible Object Lock bucket or Azure immutable container |
| **User Guide** | Opens the built-in README reader from the top-right header: formatted view of this guide with Jump to section, Find / Find Next (Enter/F3), Top and Open in Notepad |
| **Secure Delete** | Securely removes files |
| **Vault selector / + / Rename / Remove** | Choose, add, rename or remove vaults in the current profile (Section 1) |

---

## Resize an Existing Vault

Existing SecureVault vaults are fixed-size `.vhd` files, so they do not grow
automatically. To increase an existing vault's capacity without losing data:

1. Make sure the vault is **locked and offline** (not mounted as a drive letter)
   and that no backup, lock, restore or scheduled task is using it.
2. Select **Attach Existing Vault** and verify the Vault File path and Mount Letter.
   The **Resize Vault...** button appears only in this mode.
3. Click **Resize Vault...**. In the resize dialog, click a quick preset
   (**5 GB**, **6 GB**, **8 GB**, **10 GB**, **12 GB**, **15 GB** or **20 GB**) to
   automatically fill the editable **New total size (MB)** box with that size in
   MB, or type any whole MB value yourself (for example `8192` for 8 GB or
   `15360` for 15 GB). The dialog shows the new size in MB/GB and the extra disk
   space needed (plus the 256 MB safety buffer) as you type; presets at or below
   the current size are disabled. The new size must be larger than the current
   `.vhd` size and cannot exceed **2,097,152 MB (2 TB)**.
4. Review the confirmation. It shows current size, new size, extra disk space
   needed (growth plus a **256 MB safety buffer**) and available free space on the
   vault drive. The allocated `.vhd` grows on disk by the difference, so that
   much free space must be available before starting.
5. SecureVault validates the path, `.vhd` extension, target size and free space,
   rejects a vault that is attached, open or has an open file handle, and rejects
   a Mount Letter already in use.
6. During resize the vault stays offline except for the temporary Mount Letter:
   SecureVault clears the READ-ONLY attribute, runs detached
   `diskpart` (`select vdisk` / `expand vdisk maximum=<new size MB>`), verifies
   the file grew, attaches the vault on the selected letter, unlocks BitLocker
   if encrypted (using the password/recovery-key prompt), waits for the drive,
   extends partition 1 with `diskpart` (`select partition 1` / `extend`),
   dismounts and re-locks BitLocker, and restores the original READ-ONLY state.
7. On success SecureVault saves a fresh SHA-256 integrity baseline for the
   resized `.vhd`, updates the selected vault's stored SizeMB, refreshes the
   dashboard/views, shows the new size and records a `Resize` audit event
   (`OK`, or `WARN` if READ-ONLY could not be restored). Failures are audited as
   `Resize` / `FAIL`.

**Safety notes:**

- Resizing never shrinks a vault and never deletes backup data inside it.
- The MB box is always editable: quick GB buttons just fill it, so you can pick
  a preset and still adjust the value before clicking **Continue**.
- Do not interrupt the resize, close the app, or power off the PC while it runs.
- Keep the BitLocker recovery key safe; an encrypted vault must be unlocked
  temporarily to extend its partition. If unlock is cancelled after the `.vhd`
  was expanded, the file is at the new maximum size but the partition is not yet
  extended: retry with a slightly larger target (for example current + 1 MB) or
  extend the partition in Disk Management.
- On any failure SecureVault attempts to lock/detach the vault (with a fallback
  `detach vdisk`), restores the original READ-ONLY attribute, refreshes the hash
  if the VHD was touched, and reports the error.
- Privileged diskpart, BitLocker and READ-ONLY operations use the existing
  allowlisted helper when least-privilege mode is active; the helper's diskpart
  validator permits `expand vdisk maximum=<n>` (1..2097152 MB), `extend` and
  `extend filesystem` and still rejects unknown commands.
- Live resize/BitLocker diskpart steps require an administrator-approved
  elevation path (helper session UAC or `--elevated`); tests without elevation use the
  same validation logic and mocked diskpart/BitLocker operations.

---

## Multiple Vaults per Profile (ADV-04)

Each profile can manage a **vault list** instead of a single vault. Every vault entry
stores its own name, `.vhd` path, mount letter and complete settings snapshot (sources,
global/per-source excludes, protection layers, scripts, webhook, monitor options,
verify-after-backup, WORM and so on). The compact **Vault** dropdown and **+**,
**Rename**, **Remove** buttons sit in Section 1 beside the Profile selector.

- **Selecting a vault** saves the current vault's settings, applies the selected
  vault's settings to the UI, and refreshes the vault-scoped history, dashboard,
  schedule list and 3-2-1 status. If the ransomware monitor is running it restarts
  against the selected vault's sources and baseline.
- **Adding a vault** creates a new entry (stable id `v_<8hex>`, default settings,
  unused mount letter) and selects it. On a profile that still has only the untouched
  first-vault placeholder, **+** names that primary placeholder instead of leaving a
  blank extra vault behind.
- **Renaming a vault** keeps its stable id, so schedules pinned to it keep working
  and the new name is shown in the schedule list.
- **Removing a vault** only removes its entry from the profile; the `.vhd`, backup
  history, VHD hash, saved password and source baseline remain on disk. At least one
  vault must remain.
- Vault names are 1-60 characters using letters, numbers, spaces and `_ . - ( ) + @ #`;
  names must be unique within the profile (case-insensitive).
- Switching, adding, renaming or removing vaults is blocked while a vault is open
  (mounted) or while a backup/lock operation is in progress.

**Backward compatibility:** a legacy one-vault config (no `Vaults` array) loads as the
`primary` vault named **Main Vault** using the old file names. The first save upgrades
it to the vault-list format, copies the old global history/hash into the profile-scoped
primary files, and still keeps top-level selected-vault fields so older tooling can read
the config. Legacy one-vault tasks stay compatible with the original schedule command
line.

**Per-vault storage scoping:** schedules, backup history, VHD integrity hashes, saved
passwords and source-change baselines belong to the selected vault. The profile's
primary vault uses `backup_history[_profile].json` and `vault_hash[_profile].dat`
(legacy configs keep `backup_history.json` / `vault_hash.dat` until saved); additional
vaults append `_<vaultId>` to the password, history, hash and baseline file names.
Pre-open checks (canary and source-change baseline) and all backup/verify/restore
history run against the selected vault only.

**Dashboard and reports:** the dashboard shows the selected vault's name and position
(e.g. `Vault: Archive (2/2)`) with a tooltip listing every vault in the profile (name,
id, status, mount letter, path). The HTML report adds selected-vault badges and a
**Profile Vaults** table with each vault's name, VHD path, mount letter, status, last
backup and size.

---

## Protection Layers (applied on LOCK)

Selectable in the **Protection Layers** section:

1. **BitLocker AES-256 encryption** — the vault contents are unreadable without the password.
2. **Read-only file attribute** — set on the `.vhd` after locking (removed before opening). The tool verifies the attribute actually changed; while Controlled Folder Access is enabled it allowlists only Windows' `attrib.exe` so this setting can still be applied. Most ransomware skips read-only files.
3. **Shadow Copies (VSS)** — a snapshot after each lock, so the `.vhd` can be rolled back via *Previous Versions*. **Configure VSS Now** sets it up immediately.
4. **Controlled Folder Access (Windows Defender)** — blocks unauthorized writes to the vault folder. **Enable CFA Now** turns it on (and allowlists `attrib.exe` for read-only management only; PowerShell and other apps stay blocked).
5. **Secondary copy** — copies the locked `.vhd` to a second path after every lock (USB drive, NAS, or cloud-sync folder).

6. **Immutable offsite copies (ADV-06)** - copies the locked `.vhd` offsite on every lock with retention (rotated read-only USB/folder copies, S3-compatible Object Lock or Azure immutable blobs; see **Immutable Offsite Copies (ADV-06)** below).

Additional options:

- **WORM mode** — deny-delete on backup folders, so past backups cannot be deleted even by ransomware with admin rights. Re-applied automatically before lock and suspended only while the vault is open for backup/restore.
- **Canary files** — hidden `_canary_securevault.txt` sentinel files planted in each source folder after a successful backup and verified **before the vault is opened**; a missing or tampered canary alerts you to possible ransomware.
- **Pre-open source change check** — after each successful backup SecureVault saves a size/timestamp baseline of the source files (`source_baseline.json`, per profile, with `_<vaultId>` appended for non-primary vaults). Before mounting the vault it compares the current files; if 40% or more of previously backed-up files were modified or deleted (and at least 5 files), it warns you while the vault is still closed (Click YES to ABORT the backup now (recommended), Click NO to continue anyway (RISKY)). New files and newly added source folders are additions and do not trigger the alert; moved/renamed files that keep the same size and `LastWriteTimeUtc` are paired and counted as moves, not changes. Excluded files and sources removed from the configuration are ignored, and the baseline is refreshed after the next successful backup.
- **Continuous ransomware monitoring** — live canary watch, mass file change/rename/delete burst detection, optional allowed-process policy and optional Defender quick scan while SecureVault is running (see **Continuous Ransomware Monitoring (ADV-03)** below).
- **VHD integrity hash** — a baseline hash of the locked `.vhd`; if it doesn't match before opening, SecureVault warns you before proceeding (Click YES to CONTINUE anyway (RISKY) / Click NO to ABORT and keep the vault closed).
- **Backup anomaly check** — after copying, compares the vault manifest with the previous run and flags if more than 40% of previously backed-up files were modified or deleted. Newly added files (including newly added source folders) are counted as additions and do not trigger a warning; missing previous-manifest hashes that reappear under a new path with the same SHA-256 hash are paired as moves, not changes.
- **Network isolation warning** — alerts you if a network connection is active when opening the vault.
- **3-2-1 status panel** — tracks whether you have 3 copies, on 2 media, with 1 off-site/secondary.
- **Tamper-evident audit log (ADV-07)** - append-only JSONL log with a SHA-256 hash chain and head anchor recording create, open, backup, lock, restore, alert and verify events (see **Tamper-Evident Audit Log (ADV-07)** below).
- **Protection health dashboard (ADV-08)** - live vault/encryption state, last backup/verification/restore drill, per-layer status with exact failure reasons, stale-backup/missing-recovery-key/failed-schedule flags, and tray tooltip/menu quick actions (see **Protection Health Dashboard (ADV-08)** below).

- **Advanced scheduling & retention (ADV-10)** - GFS snapshot retention (keep last N plus daily/weekly/monthly/yearly), missed-backup detection and catch-up after boot, AC-power/network task conditions, bandwidth throttling for mirror/secondary/offsite copies, and schedule conflict/overlap/missed-run warnings in the UI and health layer (see **Scheduled Auto-Backup** below).
- **Notifications & reporting (ADV-11)** - configurable email/Slack/Teams/Discord templates, minimum alert severity and quiet hours (Critical bypasses quiet hours), SMTP email alerts, dead-man's-switch when no successful backup arrives within N days, backup trend summaries, and HTML/PDF report export (see **Notifications & Reporting (ADV-11)** below).

---

## Immutable Offsite Copies (ADV-06)

The **Immutable Offsite Copies** panel (Section 4, below Protection Layers) copies the
locked, encrypted `.vhd` offsite after every lock so ransomware or a disaster on the
primary machine cannot destroy the third copy. Settings are stored per vault in the
DPAPI-encrypted profile config; provider credentials (S3 secret key, Azure SAS URL)
are only kept there and are never written to logs, status files or reports. Choose
one **Offsite provider**:

| Provider | What it does | Required setup |
|---|---|---|
| **Rotated USB / folder** | Copies the locked `.vhd` to a local/USB/synced folder as read-only rotated copies named `<Vault>_Offsite_0001_<yyyyMMdd_HHmmss>.vhd`. Numbering never reuses a number, even if the status file is lost (it resumes after the highest existing copy). | A folder path (USB drive, NAS or cloud-sync folder) |
| **S3-compatible Object Lock** | Uploads with a PutObject request signed with AWS Signature V4 and sends `x-amz-object-lock-mode` (`COMPLIANCE` or `GOVERNANCE`) and `x-amz-object-lock-retain-until-date` (now + Retention days). | Endpoint URL (`https://...`), region, bucket with Object Lock enabled, prefix, access key, secret key, lock mode |
| **Azure immutable blob** | Uploads a Block Blob with `x-ms-immutability-policy-mode: locked` and `x-ms-immutability-policy-until-date` (now + Retention days, RFC 1123). | Container SAS URL with write permission on a container with version-level immutability enabled, blob prefix |

- **Retention days** (0-36500, default 30): sets the locked retain-until date for
  S3/Azure copies and the minimum age before old rotated folder copies may be pruned.
- **Keep last** (1-100, default 5): the newest N rotated folder copies are always kept.
  Older copies are deleted only when they are both beyond N and older than Retention
  days (set Retention days to `0` to prune by Keep last only).
- **Copy Locked Vault Now** runs an offsite copy immediately (requires the vault to be
  closed/locked). **Validate Config** checks the selected provider without uploading
  anything; **Save Settings** saves the panel to the encrypted config.
- Locked vaults are copied offsite automatically after **LOCK VAULT**, auto-lock and
  closing the app, and during scheduled auto-backup. Open vaults are never copied
  offsite. If post-backup verification fails during auto-backup, the offsite copy is
  skipped so the last good copy remains intact. Offsite failures never claim success:
  they appear as lock warnings/log entries and keep the last error in the status JSON.
- **Status:** the panel status line, the **3-2-1 Backup Status** panel (Copy 3 and the
  policy detail line) and the HTML report (Offsite Immutable Copy, Offsite Provider,
  Offsite Policy and Offsite Target rows) show the provider, last copy number/time,
  next copy number, last error, retention policy and target. Azure SAS query strings
  are stripped from displayed targets and status files.

Enable object lock / version-level immutability on the bucket or container before
enabling this feature; S3-compatible providers must support path-style Object Lock
uploads. S3 PutObject and Azure Put Blob use a single upload request, so cloud copies
are limited to about 5 GiB per copy (use the rotated folder backend for larger vaults).
Test with **Validate Config** and **Copy Locked Vault Now** before relying on it in an
emergency.

---

## Tamper-Evident Audit Log (ADV-07)

The **⑧ Tamper-Evident Audit Log** panel (Section 8, below the 3-2-1 panel) keeps an
append-only JSON Lines log of security-relevant actions per profile and vault. The
status line shows the verification result and entry count, the last event with its
details, and event counts; hover it for the full verification message and file paths.
Use **Verify Audit Log** to re-check the chain and **Export Audit Log** to save a copy.

**Recorded events:** `Create`, `Open`, `Backup`, `Lock`, `Resize`, `Restore`, `Alert`,
`Verify` and `Repair` (restore/vault repair), plus failure and abort variants (`OK`,
`WARN`, `FAIL`, `ABORT`, `ALERT`). Both GUI actions and scheduled auto-backup runs record
events: pre-open canary/source-change/hash-mismatch abort alerts, monitor pauses,
unlock failures, insufficient vault space, no-source warnings, lock failures and
unexpected errors. Auto-backup events use the profile/vault the task was pinned to.

**Entry format and tamper detection:** each line is a compressed JSON object with
`Seq`, `Timestamp` (UTC ISO-8601), `Event`, `Result`, `Profile`, `VaultId`,
`VaultName`, `Actor`, `Machine`, `Details`, `PrevHash` and `Hash`. The first entry
links to `GENESIS`; each later entry's `PrevHash` equals the previous entry's `Hash`,
and `Hash` is the SHA-256 of the canonical fields (sequence, timestamp, event, result,
profile, vault id/name, actor, machine, details, previous hash). A sidecar head anchor
(`audit_log*.head.json`) stores the latest count, sequence, hash and timestamp. This
detects edited entries (with or without a recomputed entry hash), reordered entries,
deleted/inserted middle entries, deleted/truncated tail entries, a missing log file, a
missing/corrupt head anchor, malformed JSON and empty logs. **New audit writes are
refused while an existing log or head anchor fails verification**, so a deleted tail
cannot be masked by a later append; the failure is logged as a warning and surfaced
in the panel, Verify dialog and HTML report.

**Privacy/redaction:** `Details` is single-line and capped at 2,000 characters.
URL query strings are stripped and key/value secrets (`password`, `pwd`, `secret`,
`token`, `sas`, `sig`, `accesskey`, `secretkey`) are replaced with `<redacted>` before
writing.

**Export:** **Export Audit Log** offers CSV, JSON and JSONL. CSV writes a typed
header row plus all entries; JSON embeds `ExportedAt`, `LogPath`, the full
`Verification` result and `Entries`; JSONL writes the raw entry objects. Exporting a
tampered log still writes the file but reports `WARNING: audit verification failed`
and embeds the invalid verification result. A folder destination creates a
timestamped `SecureVault_Audit_<yyyyMMdd_HHmmss>.<ext>` file; missing parent folders
are created.

**Reports:** the HTML report adds a **Tamper-evident audit log** row to Protection
Layers and an **Audit Log (ADV-07)** table showing verification status/detail, event
counts, failed/warning event count, last event, log path and head anchor. All values
are HTML-encoded.

**Storage:** the audit log uses `audit_log.jsonl` for the Default primary vault,
`audit_log_<profile>.jsonl` for named profiles, and appends `_<vaultId>` for
non-primary vaults (for example `audit_log_Work_vault_2.jsonl`); the head anchor is
the same name with `.head.json` instead of `.jsonl`. Legacy one-vault configs keep
using `audit_log.jsonl` / `audit_log.head.json` and migrate both files into the
profile-scoped primary names on the first save. Audit logging never blocks a vault
operation: write failures are logged as warnings.

---

## Protection Health Dashboard (ADV-08)

The **PROTECTION HEALTH** panel is the first card at the top of the scrollable area,
above the Vault section. It refreshes automatically after backup, open/lock, verify,
restore, restore drill, recovery-key export and on tray menu opening or startup; use
**Refresh** to recompute it immediately. Hover the panel for the full plain-text report
including every layer and its exact reason.

- **Overall status:** `PROTECTED` (all checked layers OK), `ATTENTION` (one or more
  warnings) or `AT RISK` (one or more errors), with counts of OK, warning and error
  layers.
- **Live vault state:** `Not configured`, `VHD missing`, `LOCKED (offline)`,
  `ATTACHED (locked)` (still mounted as a disk), `OPEN - UNLOCKED on X:`,
  `OPEN - LOCKED on X:` (BitLocker locked while attached), drive-not-accessible or
  BitLocker-status-unknown states. Encryption shows the live BitLocker method,
  protection status and volume status while open, configured status while locked, or
  an explicit failure when encryption is disabled, locked or not encrypted. VHD size is
  shown when the file exists.
- **Timeline:** last successful backup and age, last verification and last restore
  drill, each with `OK`, `PASS`, `FAIL`, `STALE` or `NEVER` state. A backup older than
  7 days (or with no successful backup) is flagged stale. The latest failed backup
  attempt is shown with its error detail even if an older successful backup exists.
- **Layer table:** `Layer`, `Status` and `Detail / exact failure reason` columns cover:
  Vault, Encryption (BitLocker), Recovery key, Read-only attribute, Shadow copy (VSS),
  WORM deny-delete, Controlled Folder Access, Secondary copy, Offsite immutable copy,
  Last backup, Last verification, Last restore drill and Schedule. Each row explains
  the exact failure or warning (for example a read-only lock warning, VSS/WORM failure
  from the last lock audit event, missing or stale secondary copy, offsite last error,
  failed verification/drill details, or a disabled failed/missed-run schedule).
- **Flags:** the flags line highlights backup problems (`Stale backup`, `Last backup
  failed`), recovery-key problems (`Missing recovery key`), encryption/read-only/VSS/
  WORM/CFA failures, secondary/offsite failures, failed verification or restore drill
  and failed or missed schedules. Flags are also shown in the tray menu and HTML report.
- **Recovery-key tracking:** a successful recovery-key export records
  `RecoveryKeyExportedAt` on the selected vault, and `Test-VaultRecoveryKey` records
  `RecoveryKeyVerifiedAt`. While the vault is open, the panel also checks live
  BitLocker for a readable `RecoveryPassword` protector. A missing protector or no
  recorded export is flagged; export the key with **Key** and keep it offline.
- **Tray summary and quick actions:** the tray tooltip shows short overall/live/backup
  status (truncated to the Windows 63-character limit). The tray menu shows
  `Protection: <status>`, a live-state/last-backup summary, visible flags (hidden when
  none), a **Layer details** submenu with all layers, **Show Protection Health** and
  **Refresh Health**. Quick actions are **Open + Backup**, **Open Vault**, **Lock Vault
  Now**, **Verify Vault**, **Restore Files**, **Restore Drill** and **Export Recovery
  Key**; actions that require an open vault are disabled while it is locked. The menu
  refreshes whenever it opens.
- **HTML report:** adds a **Protection Health (ADV-08)** table (overall health, live
  state/encryption, last backup/verification/drill, flags) and a **Protection Health
  Layers** table with layer, status and detail; all values are HTML-encoded.
- **Storage:** health is derived from the selected vault's settings, history, offsite
  status, scheduled-task metadata and the latest `Lock` audit event; the only new
  persisted fields are `RecoveryKeyExportedAt` and `RecoveryKeyVerifiedAt` in the
  vault's config entry.

---

## Signed Installer, Updates & Privilege Separation (ADV-09)

The app displays its version (`v2.0.0`) in the window title, the header version label
and the startup log; click the header version or tray **About / Updates** for the About
dialog with release notes and update actions.

### Installer & uninstall

- **Build:** `Build-Installer.ps1` packages `SecureVaultBackup.ps1`,
  `SecureVault.Helper.ps1`, `Launch_SecureVault.bat`, the installer/uninstaller scripts
  and docs into a self-extracting `SecureVaultBackup-Setup-<version>.exe` (compiled with
  the built-in .NET Framework `csc.exe`, no WiX/Inno/NSIS) plus a `.sha256.txt` sidecar.
  Sign it with `-PfxPath` / `-PfxPassword` or `-CertificateThumbprint` (optionally
  `-TimestampServer`); `-RequireSignature` fails builds without a signing certificate.
  `-SkipSign` is only for local testing and produces an unsigned installer.
- **Install:** the bootstrapper accepts `/silent`, `/allusers`, `/uninstall` and
  `/dir=<path>`. `Install-SecureVault.ps1` installs per-user by default
  (`%LOCALAPPDATA%\SecureVaultBackup`, HKCU `Uninstall\SecureVaultBackup` entry, Start
  Menu and Desktop shortcuts, `install-manifest.json`). `-AllUsers` requires
  Administrator and installs to `%ProgramFiles%\SecureVaultBackup` with HKLM/common Start
  Menu entries. The installed shortcut starts with `-PrivilegeSeparation` so the GUI
  stays least-privileged.
- **Uninstall:** `Uninstall_SecureVault.ps1` removes shortcuts, the uninstall registry
  entry and installed program files; user data in `%APPDATA%\SecureVaultTool` and
  `%LOCALAPPDATA%\SecureVaultTool` is preserved unless `-RemoveUserData` is passed.

### Signed update check & download

- **Manifest:** `New-SignedUpdateManifest.ps1` creates `latest.json` from a release
  package (`Version`, `Channel`, `Url`, `Sha256`, `Size`, `Published`, `Notes`) and signs
  the canonical field text with RSA SHA-256 using `-PrivateKeyXmlPath`, `-PfxPath` or
  `-CertificateThumbprint` (optionally writing the public key XML). The app pins its
  public key in `$script:UpdatePublicKeyXml`; keep the private key offline.
- **Check:** **Check for Updates** fetches the manifest from the configured HTTPS feed
  (HTTP is allowed only for loopback `localhost`/`127.0.0.1`/`::1` for local testing),
  rejects feeds larger than 256 KB, verifies the RSA signature against the pinned key,
  validates version/URL/SHA-256/size/field lengths, and compares versions. Errors are
  reported in the About dialog without changing the vault.
- **Download:** **Download Update** only runs for a newer valid manifest. It downloads
  to `%LOCALAPPDATA%\SecureVaultTool\updates\`, enforces the maximum size, checks the
  actual byte length and SHA-256, verifies the installer's Authenticode signature is
  `Valid` (optionally matching `-SignerThumbprint`/`$script:UpdateSignerThumbprint`), and
  only then moves the verified `.exe` into place. Failed downloads delete the `.part`
  file. **Start-UpdateInstaller** launches the verified installer after you confirm.

### Least-privilege GUI & narrow privileged helper

- **Default mode:** `Launch_SecureVault.bat` (and installed shortcuts) pass
  `-PrivilegeSeparation` (also enabled by `SECUREVAULT_PRIVILEGE_SEPARATION=1`), so the
  GUI runs as the signed-in user. Privileged disk, BitLocker, VSS, read-only, WORM, CFA
  and Task Scheduler operations are sent to `SecureVault.Helper.ps1` through
  `Invoke-PrivilegedHelper`. On the first privileged operation the helper is started
  once with UAC `RunAs` in persistent session mode (`-Persistent -SessionId <32hex>
  -ParentProcessId <gui-pid>`), then reused for every later operation in that GUI
  session. This gives one UAC confirmation per GUI session instead of one per call. The
  elevated helper exits on the stop sentinel, when the GUI closes, or automatically when
  the parent GUI process ends; if it dies unexpectedly the next privileged call starts a
  fresh session (one new UAC prompt).
- **Allowlist:** the helper accepts only 18 named operations (`Ping`, `Diskpart`,
  `ReadOnly`, `BitLockerStatus`, `BitLockerEnable`, `BitLockerUnlock`, `BitLockerLock`,
  `BitLockerRecoveryKey`, `BitLockerChangePassword`, `BitLockerSmartcardAdd`,
  `BitLockerSmartcardRemove`, `ShadowCopy`, `CfaEnable`, `CfaAllowAttrib`, `WormSet`,
  `ScheduleRegister`, `ScheduleUnregister`, `ScheduleStart`). Requests are
  `SecureVaultHelper/1` JSON files in `%LOCALAPPDATA%\SecureVaultTool\helper` with
  strict `req_<32hex>.json` / `resp_<32hex>.json` names for one-shot calls (used by an
  already-elevated GUI) and `req_<session32hex>_<32hex>.json` /
  `resp_<session32hex>_<32hex>.json` names for a persistent helper session, matching
  ids, a 64 KB limit, and validated drive letters, paths, diskpart scripts and
  scheduled-task fields. Arbitrary commands/scripts are rejected and passwords are never
  echoed in responses.
- **Fallback:** if privilege separation is off or the helper script is missing, the app
  uses the legacy elevated path; `Launch_SecureVault.bat --elevated` requests
  Administrator for the whole GUI. Non-elevated use without the helper is shown as a
  persistent warning in the header and About dialog.
- **Version & About:** `Get-AppVersionInfo`, `Get-ReleaseNotes`,
  `Get-ReleaseNotesText`, `Compare-AppVersion`, the header/window title, tray menu and
  **About SecureVault Backup** dialog show the current version, build date, publisher,
  developer, privilege mode, helper path and release notes.

---

## Stronger Authentication (ADV-05)

The **Protection Layers** panel includes a **Stronger Authentication** block with these
optional controls (saved per vault in the profile config):

- **Password rotation reminder and age display** — **Rotate password every N days**
  (default `90`, `0` disables reminders). When a vault is created or its password is
  changed, SecureVault records `PasswordChangedAt`; the status line shows the password
  age and days remaining until rotation is due (green when fresh, red when overdue).
  Opening/unlocking a vault whose password is overdue shows a one-time reminder per
  session (age/rotation combination) telling you to use **Change Password**. Changing
  the password updates the existing BitLocker `Password` protector in place via
  `Win32_EncryptableVolume.ChangePassphrase` (BitLocker rejects adding a second
  `Password` protector with `0x80310031`) and confirms the returned protector id.
- **Windows Hello / TPM-backed unlock (where supported)** — tick **Require Windows
  Hello / TPM verification to unlock** (use **Check Windows Hello** to probe support on
  this PC). On a locked vault, after Windows Hello verifies you, SecureVault uses the
  optional DPAPI-saved password to unlock without the password dialog. If Windows Hello
  is unavailable, cancelled or fails — or no saved password exists — it logs the reason
  and falls back to the normal password dialog. The vault password is never bypassed
  for auto-backup; this is a GUI convenience gate using the same per-vault saved
  password. Windows Hello availability depends on the PC/user having a PIN, fingerprint
  or face device configured.
- **Smartcard / YubiKey protector support** — click **Smartcard / YubiKey...** while the
  vault is open to list user certificates (`CurrentUser\My` with a private key) and the
  vault's BitLocker protectors. Selecting a certificate and clicking **Add Selected
  Certificate as Protector** adds a BitLocker certificate (`PublicKey`) protector via
  `manage-bde -protectors -add <drive>: -Certificate -ct <thumbprint>` (requires an
  elevated session). **Remove Selected PublicKey Protector** removes only a `PublicKey`
  protector and refuses if no `Password` protector would remain, so the password unlock
  path is never lost. The dialog lists the result of each action and logs it.
- **Recovery-key verification** — after creating an encrypted vault (after the recovery
  key export prompt), SecureVault calls `Test-VaultRecoveryKey` to confirm a readable
  `RecoveryPassword` protector with a valid 48-digit recovery key exists and logs the
  result, warning if setup verification fails. Run **Verify Recovery Key** at any time
  while the vault is open to re-check it; if the protector is missing, the dialog offers
  to add one (`-CreateIfMissing`, requires the vault to be unlocked).
- **Optional auto-lock timeout** — **Auto-lock after N minutes open** (default `0` =
  off, up to 1440). When enabled, SecureVault starts a timer after the vault is opened
  or created and refreshes it when a backup finishes; if the vault remains open for the
  configured time it locks and dismounts using the shared `Lock-VaultVHD` flow (applying
  the selected read-only, VSS, WORM and secondary-copy layers), updates the dashboard
  and shows a tray notification. Auto-lock defers while a backup or another lock is in
  progress and stops when you lock the vault normally or close the app.

All four per-vault settings persist in the DPAPI-encrypted config as
`PasswordChangedAt`, `PasswordRotationDays`, `UseWindowsHelloUnlock` and
`AutoLockMinutes`; older configs load with safe defaults (`PasswordRotationDays = 90`,
`UseWindowsHelloUnlock = false`, `AutoLockMinutes = 0`).

---

## Continuous Ransomware Monitoring (ADV-03)

While SecureVault is open, a built-in monitor watches every configured source folder
and rechecks the hidden canary files continuously (default every 2 seconds, and
immediately when a canary change event is seen). A background `FileSystemWatcher`
feeds a thread-safe event buffer; the monitor raises a **Burst** alert when at least
**20 distinct** non-excluded files change, are deleted or are renamed within **10 seconds**.
`Created` events (new files, copied files and newly added folders) are recorded in the
event breakdown but deliberately do not count toward the burst threshold, so adding a
new folder or copying files into a source is not treated as ransomware. Global and
per-source exclude rules are honored, repeated events for the same file count once, and
excluded temporary/log files do not trigger false alarms.

Enable or tune it in the **Protection Layers** panel:

- **Enable continuous monitoring** (on by default) — live canary watch + mass file
  change/delete/rename burst detection (`Created` events are not counted). The status line shows the number of watched
  sources and which optional policies are active.
- **Trigger Windows Defender quick scan on detection** (off by default) — starts
  `Start-MpScan -ScanType QuickScan` in a hidden background PowerShell process when
  Defender is available.
- **Allowed-process policy while vault is open** (off by default) — alerts when a
  process other than the allowlist has an executable inside the vault drive or has
  the vault drive letter (for example `W:\`) in its command line. Allowed processes
  can be entered as names (with or without `.exe`) or full executable paths,
  separated by comma, semicolon, or new line; the default list is
  `explorer.exe, powershell.exe, pwsh.exe`. The running SecureVault PowerShell
  process and system PIDs are ignored.

On any alert (canary tampered/missing, burst, watcher error/buffer overflow, or
process-policy violation) SecureVault:

- logs a red **RANSOMWARE MONITOR ALERT** line and updates the status bar;
- records an `ALERT` entry in Backup History (with alert kind and details) and in the HTML/PDF report;
- writes to the Windows Application Event Log and sends the configured webhook/email alert through the severity and quiet-hours dispatcher;
- shows a tray balloon and, in interactive GUI mode, a warning dialog;
- optionally starts a Windows Defender quick scan.

**During an active backup**, alert handling is non-blocking: the monitor marks the
backup for pause, and `Start-VaultBackup` stops at the next checkpoint (at start,
before/after each source mirror, before/after manifest generation, or before
completion). The vault is left for you to review, and the GUI tells you the backup
was paused. Scheduled auto-backup starts the same monitor for the run, applies the
same pause checkpoints, locks the vault, and exits with code **5** when paused.

All monitor settings persist per profile in the DPAPI-encrypted config:
`MonitorEnabled` (default `true`), `MonitorDefenderScan` (default `false`),
`MonitorProcessPolicy` (default `false`), `MonitorAllowedProcesses` (default
`explorer.exe, powershell.exe, pwsh.exe`), `MonitorBurstThreshold` (default `20`),
and `MonitorBurstWindowSeconds` (default `10`). Older configs without these fields
load with those defaults. Watchers restart automatically when sources, global
exclusions, per-source exclusions, the active profile, or the enable checkbox
change, and are disposed on exit.

---

## Scheduled Auto-Backup

The **Scheduled Auto-Backup** section registers a Windows Task Scheduler task
(`SecureVaultAutoBackup`) that runs `SecureVaultBackup.ps1 -AutoBackup` silently.

- Multiple independent schedules are supported (**Add Schedule** / **Remove Selected**).
- Each run opens the vault, performs the backup and locks it again automatically.
- Each schedule is scoped to the selected vault. While a profile has only its single primary vault, a schedule keeps the original description `SecureVault profile: <profile>` and arguments `-AutoBackup -ProfileName "<profile>"`. Once a profile has multiple vaults or a non-primary vault is selected, the task is pinned with `-VaultName "<name>" -VaultId "<id>"` and gets a description suffix `| vault: <name> | id: <id>`.
- Auto-backup resolves `-VaultId` first (rename-safe), then `-VaultName`; a task without either argument binds the primary vault. If an explicit vault (or the primary vault) is missing, the run aborts with exit code **1** before opening the vault.
- The schedule list includes a **Vault** column. Explicit tasks show the current name of the vault with that id (or **Unknown vault** if it was removed from the profile); legacy tasks without vault arguments show the profile's primary vault.
- Before mounting the vault, auto-backup runs the same canary and source-change checks against the selected vault's scoped baseline. If either alerts, the run aborts without opening the vault (logged to the auto-backup log, Windows Event Log, and webhook).
- When continuous monitoring is enabled, scheduled runs also start the ransomware monitor with the selected vault's saved settings. If it alerts during the run, the backup pauses at the next checkpoint, the vault is locked, and auto-backup exits with code **5** (see **Continuous Ransomware Monitoring (ADV-03)** above). Only the selected vault's history, hash, saved password and baseline are updated.
- **Run Now** executes a schedule immediately; **Refresh** reloads the list.
- **Keep last N backup copies** — older copies inside the vault are pruned automatically (1-20; default 5). With **ADV-10 GFS retention** enabled, pruning keeps the union of the newest N snapshots and the latest snapshot in each configured GFS bucket.
- **Verify after backup (SHA-256)** — optional (default off). When enabled, each scheduled run performs a full vault verification after the backup: every file in `Backup_Current` is compared with the SHA-256 manifest and the manifest hash chain is checked. The result is recorded in history/report (`VERIFY` or `VERIFY-FAIL`). On failure SecureVault raises Event Log and webhook/email alerts (through the severity/quiet-hours dispatcher), skips overwriting the secondary copy so the last good copy stays available for repair, locks the vault, and exits with code **6**.
- Add your backup sources before creating a schedule.
- **Alert webhook URL** — optional Slack/Teams/Discord/generic webhook that receives notifications through the severity and quiet-hours dispatcher (channel type auto-detected from the URL; see **Notifications & Reporting (ADV-11)** below).
- Logs from scheduled runs are written to `AutoBackup_*.log` in the log folder.
- **Grandfather-Father-Son (GFS) retention (ADV-10)** - off by default. Enable **Grandfather-Father-Son (GFS) snapshot retention** and set **Daily** (default 7, 0-365), **Weekly** (default 4, 0-104), **Monthly** (default 12, 0-120) and **Yearly** (default 3, 0-50). Retention keeps the union of the newest **Keep last N** snapshots and the latest snapshot in each configured daily, weekly (Monday-start), monthly and yearly bucket. Snapshot folders use the `vYYYYMMDD_HHMMSS` name; a bucket count of `0` disables that bucket, keep-last N is always preserved, and unrecognized snapshot folder names are always kept and reported in the retention summary. Settings are per vault (`GfsEnabled`, `GfsDaily`, `GfsWeekly`, `GfsMonthly`, `GfsYearly`).
- **Missed-backup detection and catch-up after boot (ADV-10)** - enabled by default (`CatchUpMissedBackups`). New tasks are registered with Task Scheduler `StartWhenAvailable`, and GUI startup runs a missed-backup check that compares enabled schedules with the expected run time (anchored from `NextRunTime`, trigger `StartDate` or clock time, with a 15-minute grace period and Task Scheduler missed-run counts). A schedule created recently is not flagged for runs that predate its creation/trigger start. Catch-up triggers only schedules for the current profile whose vault has catch-up enabled and whose runtime AC/network conditions are met; the last triggered run per task is remembered in `schedule_catchup.json` so the same missed run is not triggered twice (delete that file to reset dedupe state). AutoBackup/SilentMode does not run the GUI startup catch-up.
- **AC-power and network condition options (ADV-10)** - choose **Run only on AC power (skip on battery)** (`RunOnACPowerOnly`) and/or **Run only when a network connection is available** (`RequireNetwork`). Adding a schedule applies them to the new task; **Apply Conditions** updates all existing SecureVault schedules. AC-only tasks do not allow starting on batteries (`AllowStartIfOnBatteries`/`DontStopIfGoingOnBatteries` left at default); network tasks use Task Scheduler `RunOnlyIfNetworkAvailable`. AutoBackup also rechecks these conditions at runtime for any scheduled/manual/catch-up launch, logs `Auto-backup skipped: ...`, records a `WARN` audit event and exits 0 when the condition is not met.
- **Bandwidth throttling (ADV-10)** - enable **Limit transfer bandwidth to** and set KB/s (0 = unlimited, up to 1,048,576) to persist `BandwidthLimitKBps`. Throttling applies to the vault mirror and snapshots/single-file copies (Robocopy `/IPG:<ms>` derived from 64 KB packets; throttled stream/file copies preserve timestamps and read-only source attributes), secondary copies, rotated-folder offsite copies and S3/Azure HTTP uploads.
- **Schedule conflict/overlap and missed-run warnings (ADV-10)** - the schedule panel shows missed-backup warnings and conflict/overlap warnings for enabled schedules across the next 14 days with a 30-minute overlap window: the same vault at the same time is a **Conflict**; schedules on the same vault within the window, or other tasks within the window, are **Overlap**. Warnings also appear after adding a schedule and in the Protection Health Schedule layer/flag. The advanced options are saved per vault with defaults GFS off, catch-up on, AC-only off, network off and bandwidth 0.

---

## Notifications & Reporting (ADV-11)

The **Notifications & Reporting (ADV-11)** panel collects alert templates, delivery
settings, the minimum alert severity, quiet hours, the dead-man's-switch, and report
export defaults. All settings are stored per profile/vault in the DPAPI-encrypted
profile config; older configs load with the defaults below.

### Panel controls and defaults

| Control / field | Config key | Default | Behavior |
|---|---|---|---|
| Minimum alert severity | `AlertMinSeverity` | `Info` | `Info`, `Warning` or `Critical`. Alerts below the minimum are suppressed (logged) before any webhook or email is attempted |
| Quiet hours + From / To | `QuietHoursEnabled`, `QuietHoursStart`, `QuietHoursEnd` | off, `22:00`-`07:00` | Suppresses non-Critical webhook/email deliveries in the window (overnight ranges such as 22:00-07:00 are supported; equal start/end disables the window). **Critical alerts bypass quiet hours** |
| Email alerts, SMTP, Port, From, To, SMTP password, SMTP user, Use SSL/TLS | `EmailEnabled`, `EmailSmtpServer`, `EmailSmtpPort`, `EmailFrom`, `EmailTo`, `EmailPassword`, `EmailUsername`, `EmailUseSsl` | off, port `587`, SSL on | Sends alerts through `System.Net.Mail.SmtpClient`; `EmailTo` accepts multiple recipients separated by commas or semicolons; the SMTP password is stored only in the DPAPI-encrypted config |
| Dead-man's-switch + days | `DeadManSwitchEnabled`, `DeadManSwitchDays` | off, `3` (1-365) | Raises a **Critical** alert when no successful backup has been recorded within the threshold |
| Notification Templates... | `EmailSubjectTemplate`, `EmailBodyTemplate`, `SlackTemplate`, `TeamsTemplate`, `DiscordTemplate` | built-in templates | Opens the Templates dialog; **Restore Defaults** resets the templates |
| Send Test Email | - | - | Sends a test message using the current SMTP fields (requires Email alerts or the SMTP fields filled in) |
| Include trend summary in reports / Report format | `ReportIncludeTrendSummary`, `ReportFormat` | on, `HTML` | Defaults for report export (`HTML`, `PDF` or `HTML + PDF` / `Both`) |

Alert delivery from backup completion, failures, ransomware-monitor alerts, scheduled
runs and the dead-man's-switch goes through the central `Send-SecureVaultAlert`
dispatcher: it applies the minimum severity and quiet-hours policy (Critical bypasses
quiet hours), then sends to the configured webhook and/or email channel.

### Templates and tokens

Templates are plain text and support these tokens, replaced before sending:

`{Severity}` `{Title}` `{Message}` `{Timestamp}` (`yyyy-MM-dd HH:mm:ss`)
`{Date}` (`yyyy-MM-dd`) `{Time}` (`HH:mm:ss`) `{Profile}` `{Vault}` and `{Tool}`.

Default templates:

- Email subject: `[SecureVault] {Severity}: {Title}`
- Email body: severity, event, profile, vault, time, message and signature block
- Slack: `*{Severity}* {Title}` + newline + `{Message}`
- Teams: `**{Severity}** {Title}` + blank line + `{Message}`
- Discord: `**{Severity}** {Title}` + newline + `{Message}`

### Webhook channels

The webhook URL is configured in **Scheduled Auto-Backup** (`WebhookUrl`) and the channel
is detected from the URL: `hooks.slack.com` -> **Slack**, `discord.com` /
`discordapp.com` -> **Discord**, Teams/Outlook/Office/Logic Apps webhook hosts ->
**Teams**, anything else -> **Generic**. The JSON payload is channel-specific:

- Slack: `{ "text": "<rendered Slack template>" }`
- Discord: `{ "content": "<rendered Discord template>", "username": "SecureVault" }`
- Teams: a `MessageCard` with `summary`, `title`, `text` and a severity `themeColor`
  (green generic, amber Warning, red Critical)
- Generic: `{ "text": "...", "content": "...", "title": "...", "severity": "..." }`

### Dead-man's-switch

When enabled, SecureVault checks the backup history for the latest successful (`OK`)
backup at GUI startup, on a 15-minute timer while the GUI runs, and after every
scheduled auto-backup success or failure. If no successful backup exists or the latest
success is at least `DeadManSwitchDays` old, it raises a **Critical** alert (log, Event
Log, audit `Alert`, `ALERT` history row, tray balloon, webhook/email through the
dispatcher, which bypasses quiet hours). The alert is deduplicated per vault in
`deadman_alert*.json` (next to the vault's history file) using the last-successful
backup timestamp as the alert key; when a newer successful backup arrives the state
file is removed and the switch re-arms.

### Backup trend summary and reports

`Get-BackupTrendSummary` aggregates the last 25 history records: total runs, successful
backups, warnings/errors, average and latest duration, average and latest changed-file
count, average and latest backup size in MB (when size data is recorded) and the
history date window.

The **HTML/PDF Report** action (or `New-BackupReport -Format HTML|PDF|Both -IncludeTrend
$true|$false`) writes to a destination folder:

- **HTML** - styled report with the optional **Backup Trend Summary (ADV-11)** table,
  last 25 runs with Details, latest verification/drill/monitor summaries, protection
  layers, offsite status, audit log verification/counts/paths, protection health
  summary and 13-layer table, and per-vault status.
- **PDF** - a minimal dependency-free multi-page PDF (`New-SimplePdf`; Helvetica text,
  ASCII-safe rendering of non-ASCII characters) containing the generated time, vault
  and profile summary, trend summary, last 25 runs and protection/health sections.
- **Both / HTML + PDF** - writes both files with the same timestamped base name.

The report dialog opens when you click **HTML/PDF Report**: choose the format, tick or
clear **Include backup trend summary**, pick a folder and export. HTML output (HTML or
HTML + PDF) also opens in the default browser after export; PDF files are written to
the selected folder only. The dialog shows the exported file paths when finished.

---

## Pre / Post Backup Scripts

Optional `.bat` or `.ps1` scripts can run **before** files are copied and **after**
the backup finishes — useful for stopping services or flushing databases.

---

## Restoring Files

**From the app:** click **RESTORE**, pick the backup point, search or browse, preview
files, choose a destination (or tick *Restore to original location*), and click
**Restore Selected**.

- **Search** — type in the *Search* box to filter the restore-point tree by file, folder, or relative path; the match count is shown beside it.
- **Preview** — selecting a file shows its size, timestamp and manifest SHA-256. Common text/code/config files (up to 512 KB, first 12,000 characters) are displayed in the Preview tab; common image types (PNG, JPG, BMP, GIF, ICO, TIF, up to 10 MB) are rendered as a thumbnail. Folder selections show file count and total size.
- **Compare Points** — the *Compare Points* tab compares any two restore points and lists Added / Removed / Changed files (size in point A and B) with a summary line; unchanged files are counted but not listed.
- **Restore to folder** — preserves each file's relative path from the backup root under the chosen destination folder, so `SourceFolder\sub\file.txt` restores to `<destination>\SourceFolder\sub\file.txt`.
- **Restore to original location** — each backup stores source-path metadata (`_backup_sources.json`), so files return to their real source drive/path (e.g. `D:\Projects\...` or `E:\...`) instead of being guessed as `C:\`. Path traversal/unmapped entries are rejected with a clear log line, and older snapshots without metadata must be restored to a folder instead.
- **Conflict handling** — *If file exists* offers Ask each time (Yes = overwrite, No = skip, Cancel = abort restore), Overwrite all, Skip existing, or Keep both (rename) which saves as `name (restored).ext`, then `name (restored 2).ext`, etc.
- **Verify after restore (SHA-256)** — enabled by default; each copied file is checked against its restore-point manifest hash (or source/destination hash when no manifest entry exists) and failures are logged and counted.
- Restore results are recorded in history as `RESTORE` or `RESTORE-WARN` (with details such as restored/skipped/failed/verified counts).

**Manually:** click **OPEN VAULT**, copy files out of the mounted drive
(e.g. `V:\Backup_20250601_143022\`), then click **LOCK VAULT** when done.

---

## Integrity Verification, Restore Drill & Repair

Open the vault first (**OPEN VAULT**), then use the buttons in the action bar:

- **Verify Vault** — runs the full scrub (`Test-VaultIntegrity`): hashes every non-metadata file in `Backup_Current`, reports missing, modified and extra/unexpected files, and validates the chained manifest history. The result is appended to the manifest chain and recorded in history (`VERIFY` / `VERIFY-FAIL`) and in the HTML report.
- **Restore Drill** — restores up to 5 evenly spaced sample files from `Backup_Current` to a temporary folder, verifies each against the manifest SHA-256, deletes the temporary files, and records `DRILL` / `DRILL-FAIL` in history.
- **Repair Vault** — while the vault is locked and offline, choose a valid `.vhd` replacement from the configured **secondary copy** or a **VSS snapshot** of the vault drive. The current file is preserved as `<vault>.vhd.damaged_<timestamp>`, the replacement is copied in, verified for the VHD signature (`conectix`) and set read-only. Reopen and run Verify Vault / Restore Drill afterwards.

**Manifest hash chain:** every backup appends an entry to `Backup_Integrity\manifest_chain.json` inside the vault, linking the previous chain hash, sequence number, timestamp, manifest SHA-256 and note. Verification recomputes each link, so editing or deleting an older entry (or tampering with the current manifest) is detected. Upgrading an existing vault seeds the chain on the first verification.

**Backup history / HTML report** include verification, restore-drill and ransomware-monitor rows (statuses `VERIFY`, `VERIFY-FAIL`, `DRILL`, `DRILL-FAIL`, `RESTORE`, `RESTORE-WARN`, `ALERT`), a Details column, and the latest verification/drill and monitor-alert summaries.

---

## Recovery Key

After creating an encrypted vault, click **Key** to export the BitLocker recovery
key. Store it offline — on a USB drive kept unplugged, printed paper, or a password
manager. **If you forget the password, the recovery key is the only way in.**

During encrypted-vault setup SecureVault immediately verifies that the vault has a
readable `RecoveryPassword` protector with a valid 48-digit recovery key and reports the
result in the log (and a warning if verification fails). Use **Verify Recovery Key** in
**Protection Layers** at any time while the vault is open to repeat the check; if the
protector is missing, SecureVault offers to add a new one while the vault is unlocked.

There is no backdoor and no password recovery built into the tool.

---

## Where Settings Are Stored

Everything lives in `%APPDATA%\SecureVaultTool\`:

| File | Contents |
|---|---|
| `config.json` | Default profile settings (DPAPI-encrypted), including `Vaults`, `SelectedVault`, `SelectedVaultId`, selected-vault settings, monitor settings, per-vault authentication/recovery-key tracking (`PasswordChangedAt`, `PasswordRotationDays`, `UseWindowsHelloUnlock`, `AutoLockMinutes`, `RecoveryKeyExportedAt`, `RecoveryKeyVerifiedAt`) and offsite copy settings (`OffsiteProvider`, `OffsiteLocalPath`, `OffsiteRetentionDays`, `OffsiteKeepCopies`, `OffsiteS3Endpoint`, `OffsiteS3Region`, `OffsiteS3Bucket`, `OffsiteS3Prefix`, `OffsiteS3AccessKey`, `OffsiteS3SecretKey`, `OffsiteS3ObjectLockMode`, `OffsiteAzureContainerUrl`, `OffsiteAzurePrefix`), advanced scheduling/retention settings (`GfsEnabled`, `GfsDaily`, `GfsWeekly`, `GfsMonthly`, `GfsYearly`, `CatchUpMissedBackups`, `RunOnACPowerOnly`, `RequireNetwork`, `BandwidthLimitKBps`) and notification/reporting settings (`AlertMinSeverity`, `QuietHoursEnabled`, `QuietHoursStart`, `QuietHoursEnd`, `EmailEnabled`, `EmailSmtpServer`, `EmailSmtpPort`, `EmailUseSsl`, `EmailFrom`, `EmailTo`, `EmailUsername`, `EmailPassword`, `EmailSubjectTemplate`, `EmailBodyTemplate`, `SlackTemplate`, `TeamsTemplate`, `DiscordTemplate`, `DeadManSwitchEnabled`, `DeadManSwitchDays`, `ReportFormat`, `ReportIncludeTrendSummary`, `WebhookUrl`) |
| `config_<profile>.json` | Per-profile settings for named profiles, same format (DPAPI-encrypted) |
| `vaultpwd.dat` / `vaultpwd_<profile>.dat` | Optional saved password for the primary vault of the Default/named profile (Windows DPAPI) |
| `vaultpwd_<profile>_<vaultId>.dat` | Optional saved password for a non-primary vault (Windows DPAPI) |
| `backup_history.json` / `backup_history_<profile>.json` | Backup run history (legacy one-vault configs use `backup_history.json`; non-legacy primary vaults are profile-scoped) |
| `backup_history_<profile>_<vaultId>.json` | Backup run history for non-primary vaults (or `backup_history_<vaultId>.json` for Default) |
| `vault_hash.dat` / `vault_hash_<profile>.dat` | Integrity baseline for the primary `.vhd` (legacy configs use `vault_hash.dat`) |
| `vault_hash_<profile>_<vaultId>.dat` | Integrity baseline for non-primary vaults (or `vault_hash_<vaultId>.dat` for Default) |
| `source_baseline.json` / `source_baseline_<profile>.json` | Pre-open source change-detection baseline for the primary vault (file sizes/timestamps) |
| `source_baseline_<profile>_<vaultId>.json` | Pre-open source baseline for non-primary vaults (or `source_baseline_<vaultId>.json` for Default) |
| `profiles.json` | Saved profile names and the last active profile |
| `offsite_status.json` / `offsite_status_<profile>.json` | Offsite copy status for the primary vault (assigns next copy number, last result/error, target and retain-until; Azure SAS query strings and S3 secret keys are never stored) |
| `offsite_status_<profile>_<vaultId>.json` | Offsite copy status for non-primary vaults (or `offsite_status_<vaultId>.json` for Default) |
| `audit_log.jsonl` / `audit_log_<profile>.jsonl` | Append-only hash-chained audit log for the primary vault (legacy one-vault configs use `audit_log.jsonl`) |
| `audit_log_<profile>_<vaultId>.jsonl` | Audit log for non-primary vaults (or `audit_log_<vaultId>.jsonl` for Default) |
| `audit_log*.head.json` | Audit head anchor (latest count/sequence/hash/timestamp) that detects tail truncation or deletion |
| `schedule_catchup.json` | Missed-backup catch-up dedupe state: task name mapped to the last expected run timestamp triggered (delete to reset) |
| `deadman_alert*.json` | Per-vault dead-man's-switch dedupe state (`LastAlertAt`, `LastAlertFor`); created when a dead-man's-switch alert is raised and removed when backups are healthy again |

Inside the vault, SecureVault stores `_backup_sources.json` (original source path metadata), `_backup_manifest_sha256.json` (SHA-256 of every backed-up file), per-snapshot `_manifest_before.json` / `_manifest_after.json`, and `Backup_Integrity\manifest_chain.json` (hash-chained manifest history). These metadata files are excluded from manifests, integrity scans and restore trees.

Scheduled backups remember the profile they were created under (shown in the
**Profile** column of the schedule list) and pass it to `-AutoBackup -ProfileName`.
Multi-vault / non-primary schedules also pass `-VaultName` and `-VaultId` and show
the vault in the **Vault** column (see **Scheduled Auto-Backup** above).

---

## Tips for Maximum Protection

1. Keep the vault **locked** whenever you are not backing up or restoring.
2. Place the `.vhd` on a **different drive** than `C:` when possible.
3. **Export the recovery key** and keep it offline.
4. Add a **secondary copy** destination (external drive/NAS) for the 3-2-1 rule.
5. Run backups on a **schedule before you shut down** for the night.
6. Periodically copy the locked `.vhd` to an external drive kept offline.
7. Configure **Immutable Offsite Copies (ADV-06)** so every lock also writes a retained, locked offsite copy.
8. Periodically click **Verify Audit Log** and **Export Audit Log**, and keep an exported copy off the machine so audit tampering/deletion can be compared independently.
9. Check the **PROTECTION HEALTH** panel (or tray **Layer details**) regularly and resolve any `AT RISK`/`ATTENTION` flag, especially stale backups and missing recovery keys.
10. Enable the **dead-man's-switch** and configure webhook/email alerts so you are notified if backups stop arriving; use quiet hours for non-Critical alerts and leave Critical alerts unmuted.
11. Export an **HTML/PDF Report** with the trend summary periodically as an offline record of backup health, sizes, durations and warning counts.

---

## Automated Tests, CI & Release Checks (ADV-12)

The repository includes a repeatable cross-version Pester suite, a release smoke test and a GitHub Actions CI workflow. The tests load the functions from `SecureVaultBackup.ps1` and `SecureVault.Helper.ps1` through the PowerShell AST into an isolated module, stub disk/BitLocker/VSS/CFA/WORM/Task Scheduler operations, redirect `%APPDATA%`/`%LOCALAPPDATA%` to a temporary sandbox and never mount or modify a real vault.

- `Tests\TestHarness.ps1` - shared AST loader, `Assert-*` helpers (Pester 3.4 and 5.x compatible), function/cmdlet stubs, temp directories and isolated app-data sandbox.
- `Tests\VaultLifecycle.Tests.ps1` - `New-VaultVHD` validation/creation/label/cleanup, `Mount-VaultVHD`, `Dismount-VaultVHD` and `Lock-VaultVHD` failure and warning paths.
- `Tests\ProtectionRestore.Tests.ps1` - CFA allowlist, read-only retry/helper paths, WORM deny-delete ACLs, restore path/traversal safety, manifest comparison, restore drill and vault repair candidates.
- `Tests\ConfigProfile.Tests.ps1` - profile storage scoping/migration, vault list normalization, DPAPI config save/load and legacy plain JSON migration.
- `Tests\Schedule.Tests.ps1` - runtime AC/network conditions, quiet-time validation, schedule conflict/overlap warnings, missed-run detection and catch-up dedupe/WhatIf, task registration/update/removal/status.
- `Tests\HelperProtocol.Tests.ps1` - fixed 18-operation helper allowlist/version, strict path/drive/diskpart validation, atomic JSON responses and request validation.
- `Tests\Run-Tests.ps1` - runs the suite with Pester 3.4+ on Windows PowerShell 5.1 or Pester 5.x on PowerShell 7 and exits non-zero on failures or zero tests.
- `Tests\Invoke-SmokeTest.ps1` - release smoke test: required files/version/allowlist checks, parse checks, BOM/CRLF conventions, documentation package structure/content, Pester suite and a temporary unsigned installer build with SHA-256 sidecar verification.
- `.github/workflows/ci.yml` - CI: parse/encoding checks and Pester tests on PowerShell 5.1 and PowerShell 7, Word documentation generation, smoke checks and artifact upload.
- `RELEASE_CHECKLIST.md` - source, CI, signing, install/uninstall, disposable-vault and external-service (SMTP/webhook/S3/Azure/hardware) release checklist.

Run the automated checks from the repository root:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File Tests\Run-Tests.ps1
pwsh -NoProfile -ExecutionPolicy Bypass -File Tests\Run-Tests.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File Tests\Invoke-SmokeTest.ps1
```

The tests and smoke test are non-destructive: they do not open a real vault, change Defender/CFA/WORM/read-only state, prompt for UAC or touch recovery-key files. Live signed-installer/update, SMTP, webhook, S3/Azure and hardware-dependent checks remain manual steps in `RELEASE_CHECKLIST.md`.

---

## Troubleshooting

| Problem | Solution |
|---|---|
| "Not Administrator" warning | Right-click `Launch_SecureVault.bat` → Run as administrator |
| Drive letter already in use | Change the mount letter to X, Z, Q, etc. — or click **LOCK VAULT** on the currently open vault before creating another |
| "Vault was attached but drive X: did not appear" | The vault disk was already attached while its BitLocker volume was still locked, so the filesystem was not visible yet. Current builds detect the attached partition/volume and continue to the password unlock; if another volume owns the letter, pick a different letter or click **LOCK VAULT** first |
| Vault is already attached as a different drive letter | The `.vhd` is mounted on another letter than the profile setting. Click **LOCK VAULT** to detach it, or select the drive letter named in the message and try again |
| CREATE VAULT fails | Read the error message: it reports an existing file, a drive letter in use, a formatting/diskpart failure, or a failed drive-letter verification |
| Resize Vault... button is missing | Switch to **Attach Existing Vault** mode. The button is intentionally hidden while creating a new vault |
| Resize Vault refuses to start | The vault must be locked and offline, not attached/open, and the selected Mount Letter must be free. Close Explorer windows/programs using the vault and click **LOCK VAULT** first |
| Resize says insufficient disk space | The drive holding the `.vhd` needs the growth amount plus a 256 MB safety buffer free. Free space or move the vault to a larger drive before resizing |
| Resize failed after "Could not unlock" | The `.vhd` file was expanded but partition 1 was not extended yet. Re-run Resize with a slightly larger target size (for example current size + 1 MB), or unlock the vault and extend the partition in Disk Management |
| Resize failed after partition extend/dismount | Read the error and check the log; SecureVault attempts to detach and restore READ-ONLY and refresh the integrity hash. Close any program using the temporary drive letter, then verify the vault opens and run **Verify Vault** |
| "Encryption Failed" after create | BitLocker is unavailable (often Windows Home) or failed to start. The vault is open but unencrypted; check the log, or enable BitLocker / recreate the vault |
| LOCK VAULT says vault may still be mounted | Close any files, Explorer windows, or programs using the vault drive, then click **LOCK VAULT** again. The app will not claim the vault is offline until detach is confirmed |
| "Vault Locked — Warnings" | The vault is offline, but the named layer failed (for example read-only attribute, VSS, or secondary copy). Check the activity log and fix that layer before relying on it |
| BitLocker not available | Windows Home edition — vault still works offline without encryption |
| diskpart fails | Ensure no other diskpart session is running; close Disk Management |
| Can't open vault after reboot | Use **OPEN VAULT** — it remounts the `.vhd` |
| VHD integrity alert on open | The `.vhd` changed while locked; investigate before continuing (a shadow copy may help roll back) |
| "Source Change Alert" before backup | 40% or more of previously backed-up source files (at least 5) were modified or deleted since the last backup. New files and newly added source folders do not count as changes. Investigate the modified/deleted files for ransomware; choosing Yes/Abort leaves the vault closed and unmounted |
| New folder added to vault looked like ransomware | Fixed: source-change and post-backup anomaly checks now treat new files/new source folders as normal additions; only modifications or deletions of previously backed-up files can trigger the alert |
| Backup copied 0 files / new folders missing in least-privilege mode | Fixed: Robocopy mirroring uses `/COPY:DAT` instead of `/COPYALL`, which needed the Manage Auditing privilege and failed with exit 16 in a non-elevated GUI. If a Robocopy exit code >=8 warning still appears, check source permissions and free space |
| "Canary Alert" before backup | A canary file in a source is missing or altered. Check the source for ransomware before continuing; aborting keeps the vault closed |
| "Ransomware Monitor Alert" | The continuous monitor found a tampered/missing canary, a mass file activity burst, a watcher overflow/error, or an unauthorized process using the open vault. Review the sources immediately; an active backup stops at the next checkpoint. Lock the vault when safe and investigate before continuing |
| Scheduled backup exited with code 5 | The ransomware monitor paused the scheduled run and the vault was locked. Check the `AutoBackup_*.log`, the `ALERT` history entry, Event Log and webhook/email alerts for the detected kind (Canary, Burst, ProcessPolicy or MonitorError) |
| Scheduled backup aborted with missing vault | The task was pinned to a vault that no longer exists in the profile (or the profile has no primary vault for a legacy task). Recreate the schedule from the desired vault; check the `AutoBackup_*.log` and the **Vault** column in the schedule list (removed vaults show **Unknown vault**) |
| Cannot switch, add, rename or remove a vault | Lock the vault first and wait for any backup or lock operation to finish. Vault changes are blocked while a vault is open |
| Scheduled backup didn't run | Check the `AutoBackup_*.log` files and the `SecureVaultAutoBackup` entry in Task Scheduler |
| Scheduled backup missed or did not catch up after boot | Check the schedule warning line in Scheduled Auto-Backup and the Protection Health Schedule layer. Missed runs are detected from Task Scheduler's missed count or the expected run time (15-minute grace). Catch-up requires `Catch up missed backups after boot` on the vault and runs at GUI startup (not in `-AutoBackup`/silent mode); AC-only/network conditions must also be met. Inspect `schedule_catchup.json` if a run was already triggered |
| Schedule conflict/overlap warning | Same-vault same-time schedules are Conflicts; runs within 30 minutes (same or different vault) are Overlaps over the next 14 days. Stagger start times or remove the duplicate schedule. `Apply Conditions` only changes conditions on existing tasks, not times |
| Auto-backup skipped: on battery power / no network connection | A vault condition (`RunOnACPowerOnly` or `RequireNetwork`) was not met. The run exits 0 with a WARN log/audit entry and no vault opens. Connect AC/network or clear the condition and click Apply Conditions |
| Bandwidth limit not applied to mirror | Robocopy throttling uses `/IPG` with an approximate 64 KB packet model; other copies and cloud/uploads use throttled streams. Ensure the checkbox is enabled and saved, and set a nonzero KB/s. 0 means unlimited |
| Old snapshots pruned unexpectedly with GFS | With GFS enabled, only snapshots selected by keep-last N or one of the four buckets are kept. A bucket count of 0 disables that bucket; unrecognized folder names are always preserved. Check the retention policy line in the log |
| Verify Vault reports FAILED | A file in `Backup_Current` is missing/modified/extra, or the manifest chain is broken. Review the listed files; if the `.vhd` itself is damaged, lock the vault and use **Repair Vault** from the secondary copy or a VSS snapshot |
| Restore says "no stored original path" | The restore point has no `_backup_sources.json` metadata (older backup) or the path is unsafe/unmapped. Restore to a folder instead |
| "Restore Conflict" prompt | Choose Yes to overwrite, No to skip, Cancel to abort — or preselect a policy in *If file exists* (Overwrite all / Skip existing / Keep both) |
| Scheduled verify failed (exit 6) | Check the `AutoBackup_*.log`, Event Log and webhook/email alerts. The vault is still locked and the existing secondary copy was intentionally left unchanged for repair |
| Backup is too large (e.g. project folders) | Add `node_modules`, `.bin`, `dist`, etc. to **Exclude rules** (global) or to a selected source's own rules; the next backup removes them from `Backup_Current` and size suggestions account for them |
| Adding a new folder or copying files triggers a ransomware burst alert | Fixed: `Test-MonitorBurstAnomaly` ignores `Created` events, so new files/folders do not count toward the 20-file/10-second burst (Changed/Deleted/Renamed still do). Moved/renamed files that keep the same size+timestamp or SHA-256 hash are paired as moves by the source/manifest anomaly checks. If an alert still appears, review the listed changed/deleted patterns in the log |
| Dead-man's-switch alert does not repeat every check | Expected: the alert is deduplicated per vault in `deadman_alert*.json` using the last successful backup timestamp (`LastAlertFor`). When a new successful backup is recorded the state file is removed and the switch re-arms; delete the file to force a re-check |
| Quiet hours suppress an alert | Quiet hours suppress `Info` and `Warning` webhook/email deliveries between the configured From/To times. `Critical` alerts (and dead-man's-switch) bypass quiet hours. Check `AlertMinSeverity` and the From/To fields; equal times disable the window |
| Webhook/email alerts are not delivered | Make sure a webhook URL or Email alerts + SMTP server/From/To are configured, the minimum severity allows the alert, and the log does not report `Alert suppressed`; webhook delivery uses a 15-second timeout and email uses the configured port/SSL/credentials. Test with **Send Test Email** and check the activity log |
| Report dialog / PDF export | **HTML/PDF Report** opens the export dialog (format, include trend, destination folder). PDF export uses the built-in dependency-free writer; non-ASCII characters are rendered as `?`. Ensure the destination folder is writable |
| Windows Hello checkbox turns itself off / says unavailable | Run **Check Windows Hello** — this PC/user needs a PIN, fingerprint or face device configured. The password prompt always remains available, and Windows Hello unlock also needs a saved DPAPI password for the vault |
| Smartcard / YubiKey protector cannot be added | Open and unlock the vault first, run SecureVault as Administrator, and make sure a current user certificate with a private key is present in `CurrentUser\My`. Remove only `PublicKey` protectors; the last password protector is never removed |
| "Password rotation due" reminder | Change the vault password from **Protection Layers → Change Password** to reset the age, or set **Rotate password every** to `0` to turn reminders off |
| Change Password fails with `0x80310031` / "Only one key protector of this type is allowed" | Current builds update the single BitLocker `Password` protector in place with `ChangePassphrase` instead of trying to add a second password protector. If you see this error, unlock the vault, update to the current build and retry; the old password stays active until the change succeeds |
| Vault locks unexpectedly while open | Auto-lock timeout is active (**Auto-lock after N minutes open**). Set it to `0` to disable; auto-lock is deferred while a backup or lock is running |
| Offsite copy failed after lock | Lock warnings and the activity log name the failing provider; the last error is also kept in the offsite status line/3-2-1 panel/report. Check the folder path, S3 endpoint/region/bucket/Object Lock/credentials or Azure SAS URL/immutability policy, then use **Validate Config** and **Copy Locked Vault Now** |
| Offsite configuration is invalid | Open the Immutable Offsite Copies panel: Folder needs a valid path, S3 needs a valid http(s) endpoint, region, bucket, lock mode, access key and secret key, Azure needs a container SAS URL with a query string. Retention days 0-36500, keep last 1-100 |
| S3 upload returns HTTP 403 / AccessDenied | Check access key/secret key and region, that the bucket exists with Object Lock enabled, and that the credentials allow PutObject with object lock retention headers |
| Azure upload returns HTTP 403 / AuthorizationFailure | Check that the SAS URL is current, grants write permission on the container, and the storage account/container has version-level immutability enabled |
| Offsite copy did not run on auto-backup | Auto-backup skips the offsite copy when post-backup verification fails (exit code 6). Check the Verify Vault result/log; open vaults and the Disabled provider are also skipped |
| User Guide says README.md was not found | Keep `README.md` in the same folder as `SecureVaultBackup.ps1`. The built-in reader loads it from the application folder; **Open in Notepad** in the reader or viewing the file directly still works |
| Protection Health shows AT RISK or ATTENTION | Read the **Detail / exact failure reason** column (or tray **Layer details**). Common causes: missing/stale backup, missing recovery-key export or protector, read-only/VSS/WORM/CFA failure, missing/stale secondary copy, offsite error, failed verification/drill or a disabled/failed schedule. Fix the named layer and click **Refresh** |
| Protection Health says "Missing recovery key" while a protector exists | No recovery-key export is recorded for this vault yet. Unlock the vault, click **Key** to export the key to offline media, and run **Verify Recovery Key**; then click **Refresh** |
| Protection Health says schedule failed/missed | Check Task Scheduler for the named SecureVaultAutoBackup task, the `AutoBackup_*.log` files and the last-run result shown in the detail column. Recreate the schedule from the desired vault if it was removed or disabled |
| Tray quick action is greyed out | Actions that need an open vault (Lock Vault Now, Verify Vault, Restore Files, Restore Drill, Export Recovery Key) are disabled while the vault is locked; Open Vault is disabled while it is open, and Open + Backup is disabled while a backup is running |
| Audit status shows TAMPERED / "Audit log write failed" | The audit log or its `.head.json` head anchor was edited, truncated, reordered, deleted, corrupted or cannot be verified. Do not trust that log; investigate the machine, export what remains for evidence, and note that new audit writes are refused until the log is reviewed/restored from a known-good copy |
| Audit log says "No audit events yet" | No audited action has been recorded yet for the selected profile/vault, or the log is in a different profile/vault scope. Switch to the right vault/profile or run an action; the panel tooltip shows the exact expected log and head paths |
| Verify Audit Log reports a broken entry number | Entry numbers are 1-based lines in the log. `hash mismatch` means an entry was edited; `sequence break` or `hash chain break` means entries were inserted, deleted or reordered; `head anchor` mismatch means tail entries were deleted/truncated; missing/corrupt head means the anchor file was removed or damaged |
| Export Audit Log says verification failed | The export still completes and embeds the verification result so it can be kept as evidence. Check **Verify Audit Log** and the activity log for the failure reason |
| Audit log grows large | The log is append-only by design. Export and archive periodically if needed; do not hand-edit the `.jsonl` or `.head.json` files |
| Update check fails or says the feed is unreachable/empty | The default `$script:UpdateFeedUrl` is a placeholder (`securevault.example.invalid`). Configure your HTTPS `latest.json` feed and replace the pinned `$script:UpdatePublicKeyXml` with the public key written by `New-SignedUpdateManifest.ps1` |
| Download Update rejects an installer | Only a newer manifest accepted by **Check for Updates** can be downloaded. The app verifies the SHA-256, byte size, Authenticode `Valid` status and optional signer thumbprint; sign the installer in `Build-Installer.ps1` and keep the manifest package hash in sync |
| Windows SmartScreen warns about the installer | A local test build made with `-SkipSign` is unsigned. For release builds supply a trusted code-signing PFX/certificate (optionally `-TimestampServer`) and sign the EXE |
| UAC prompts while using the GUI | Fixed: the first privileged operation prompts once and the elevated helper is reused for the rest of the GUI session, so Open/Close vault and other actions no longer ask repeatedly. The session helper stops on app exit. To start the whole GUI as Administrator instead run `Launch_SecureVault.bat --elevated`; AutoBackup tasks run elevated as scheduled |
| Uninstall left settings/history behind | `Uninstall_SecureVault.ps1` preserves `%APPDATA%\SecureVaultTool` and `%LOCALAPPDATA%\SecureVaultTool` user data by default. Pass `-RemoveUserData` (or remove those folders manually) to delete profiles, audit logs, history and saved settings |

---

## Credits

- **Brand:** Complex To Easy
- **Developer:** Aarif Rashid

---

## Documentation

- `README.md` — this guide
- `SecureVault_Documentation.docx` — detailed reference document
- `PROJECT_SUMMARY.md` — technical overview of the codebase
- `TODO.md` — prioritized enhancement roadmap and progress tracker
- `Launch_SecureVault.bat` - least-privilege launcher (`--elevated` for whole-app admin)
- `SecureVault.Helper.ps1` - narrow allowlisted privileged helper (ADV-09)
- `Build-Installer.ps1` / `Install-SecureVault.ps1` / `Uninstall_SecureVault.ps1` / `InstallerStub.cs` - installer build, install and uninstall (ADV-09)
- `New-SignedUpdateManifest.ps1` - RSA-signed update manifest generator (ADV-09)
- `RELEASE_CHECKLIST.md` - release verification and sign-off checklist (ADV-12)
- `.github/workflows/ci.yml` - GitHub Actions parse, test and documentation CI workflow (ADV-12)
- `Tests\` - Pester harness, test suites, runner and release smoke test (ADV-12)

To regenerate the Word documentation, run `build_doc.ps1`; it writes `SecureVault_Documentation.docx` next to itself. Run `Tests\Invoke-SmokeTest.ps1` afterwards to verify the documentation package, encoding conventions, parse checks, tests and an unsigned test installer build.
`SecureVault_Documentation.docx` next to itself.

---

*SecureVault Backup Tool — Complex To Easy. Developed by Aarif Rashid. Built for Windows using VHD + BitLocker + Robocopy.*
