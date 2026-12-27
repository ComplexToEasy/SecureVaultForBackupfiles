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
| Privileges | Must run as **Administrator** |
| BitLocker | Windows 10/11 Pro or Enterprise for encryption |
| Robocopy | Built into Windows |
| Disk space | Enough free space for the `.vhd` (plus source sizes for copying) |

> **Windows Home users:** BitLocker may not be available. The vault still works
> with offline dismount protection, read-only hardening and the other layers
> below — just without full-disk encryption.

---

## Quick Start

### 1. Launch
Double-click **`Launch_SecureVault.bat`**. It requests Administrator privileges
automatically and opens the SecureVault window.

### 2. Configure Vault Settings
| Field | What to enter |
|---|---|
| Vault File (.vhd) | Where to save the vault, e.g. `D:\Backups\MyVault.vhd` |
| Vault Size (MB) | Size of the virtual disk — `5120` = 5 GB, `20480` = 20 GB. **Suggest Vault Size** calculates a value from your sources |
| Mount Letter | Temporary drive letter used only while the vault is open (V, X, Z, etc.) |
| Vault Label | Friendly name shown in Explorer |
| Profile | Switch between saved vault setups (use **+** to add one). Switching saves the current profile first; the last active profile is restored on next launch |

### 3. Set Encryption
- Leave **Enable BitLocker Encryption** checked (recommended).
- Enter and confirm a strong password (8+ characters).
- ⚠ **Write the password down and store it safely** — without it the vault cannot be opened.
- You can also **export the recovery key** after creation (see below).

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
saved after the last successful backup. If a canary is missing/tampered or at least 40%
of source files (minimum 5 files) changed, you get an alert and can abort while the
vault is still closed. If the checks pass, the vault is mounted (unlocked if needed),
every source is copied in with Robocopy into a timestamped folder (e.g.
`Backup_20250601_143022`), and the run is recorded in the history log. If WORM mode is
enabled, its deny-delete ACL is temporarily lifted while the vault is open so backups
and restores can write, then automatically re-armed before the vault is locked. A fresh
source baseline is saved after the backup succeeds.

### 7. Lock the Vault ← most important step
Click **LOCK VAULT**. WORM deny-delete is applied while the vault is still mounted,
then BitLocker is locked, the VHD is dismounted, and the remaining protection
layers (read-only attribute, VSS snapshot, secondary copy) are applied. If a layer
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
| **OPEN+BACKUP** | Checks sources first (canary + source-change baseline), then mounts/unlocks the vault, runs a backup of all sources, updates history |
| **LOCK VAULT** | Dismounts the vault and applies protection layers |
| **OPEN VAULT** | Mounts the vault and opens it in Explorer (for manual restore) |
| **Key** | Exports the BitLocker recovery key |
| **RESTORE** | Opens the restore dialog to copy a backup point back to a chosen location |
| **Change Password** | Changes the vault password (with strength meter and optional update of the saved password) |
| **HTML Report** | Generates a backup report |
| **Secure Delete** | Securely removes files |

---

## Protection Layers (applied on LOCK)

Selectable in the **Protection Layers** section:

1. **BitLocker AES-256 encryption** — the vault contents are unreadable without the password.
2. **Read-only file attribute** — set on the `.vhd` after locking (removed before opening). The tool verifies the attribute actually changed; while Controlled Folder Access is enabled it allowlists only Windows' `attrib.exe` so this setting can still be applied. Most ransomware skips read-only files.
3. **Shadow Copies (VSS)** — a snapshot after each lock, so the `.vhd` can be rolled back via *Previous Versions*. **Configure VSS Now** sets it up immediately.
4. **Controlled Folder Access (Windows Defender)** — blocks unauthorized writes to the vault folder. **Enable CFA Now** turns it on (and allowlists `attrib.exe` for read-only management only; PowerShell and other apps stay blocked).
5. **Secondary copy** — copies the locked `.vhd` to a second path after every lock (USB drive, NAS, or cloud-sync folder).

Additional options:

- **WORM mode** — deny-delete on backup folders, so past backups cannot be deleted even by ransomware with admin rights. Re-applied automatically before lock and suspended only while the vault is open for backup/restore.
- **Canary files** — hidden `_canary_securevault.txt` sentinel files planted in each source folder after a successful backup and verified **before the vault is opened**; a missing or tampered canary alerts you to possible ransomware.
- **Pre-open source change check** — after each successful backup SecureVault saves a size/timestamp baseline of the source files (`source_baseline.json`, per profile). Before mounting the vault it compares the current files; if 40% or more changed (and at least 5 files), it warns you while the vault is still closed. Excluded files are ignored and the baseline is refreshed after the next successful backup.
- **VHD integrity hash** — a baseline hash of the locked `.vhd`; if it doesn't match before opening, SecureVault warns you before proceeding.
- **Backup anomaly check** — after copying, compares the vault manifest with the previous run and flags if more than 40% of file hashes changed.
- **Network isolation warning** — alerts you if a network connection is active when opening the vault.
- **3-2-1 status panel** — tracks whether you have 3 copies, on 2 media, with 1 off-site/secondary.

---

## Scheduled Auto-Backup

The **Scheduled Auto-Backup** section registers a Windows Task Scheduler task
(`SecureVaultAutoBackup`) that runs `SecureVaultBackup.ps1 -AutoBackup` silently.

- Multiple independent schedules are supported (**Add Schedule** / **Remove Selected**).
- Each run opens the vault, performs the backup and locks it again automatically.
- Before mounting the vault, auto-backup runs the same canary and source-change checks. If either alerts, the run aborts without opening the vault (logged to the auto-backup log, Windows Event Log, and webhook).
- **Run Now** executes a schedule immediately; **Refresh** reloads the list.
- **Keep last N backup copies** — older copies inside the vault are pruned automatically.
- Add your backup sources before creating a schedule.
- **Alert webhook URL** — optional Slack/Teams/Discord webhook that receives notifications.
- Logs from scheduled runs are written to `AutoBackup_*.log` in the log folder.

---

## Pre / Post Backup Scripts

Optional `.bat` or `.ps1` scripts can run **before** files are copied and **after**
the backup finishes — useful for stopping services or flushing databases.

---

## Restoring Files

**From the app:** click **RESTORE**, pick the backup point, choose a destination
(or tick *Restore to original location*), and click **Restore Selected**.

**Manually:** click **OPEN VAULT**, copy files out of the mounted drive
(e.g. `V:\Backup_20250601_143022\`), then click **LOCK VAULT** when done.

---

## Recovery Key

After creating an encrypted vault, click **Key** to export the BitLocker recovery
key. Store it offline — on a USB drive kept unplugged, printed paper, or a password
manager. **If you forget the password, the recovery key is the only way in.**

There is no backdoor and no password recovery built into the tool.

---

## Where Settings Are Stored

Everything lives in `%APPDATA%\SecureVaultTool\`:

| File | Contents |
|---|---|
| `config.json` | Default profile settings (DPAPI-encrypted) |
| `config_<profile>.json` | Per-profile settings for named profiles (DPAPI-encrypted) |
| `vaultpwd.dat` | Optional saved password for the Default profile, protected with Windows DPAPI |
| `vaultpwd_<profile>.dat` | Optional saved password for a named profile, protected with Windows DPAPI |
| `backup_history.json` | Backup run history |
| `vault_hash.dat` | Integrity baseline for the `.vhd` |
| `source_baseline.json` / `source_baseline_<profile>.json` | Pre-open source change-detection baseline (file sizes/timestamps, per profile) |
| `profiles.json` | Saved profile names and the last active profile |

Scheduled backups remember the profile they were created under (shown in the
**Profile** column of the schedule list) and pass it to `-AutoBackup -ProfileName`.

---

## Tips for Maximum Protection

1. Keep the vault **locked** whenever you are not backing up or restoring.
2. Place the `.vhd` on a **different drive** than `C:` when possible.
3. **Export the recovery key** and keep it offline.
4. Add a **secondary copy** destination (external drive/NAS) for the 3-2-1 rule.
5. Run backups on a **schedule before you shut down** for the night.
6. Periodically copy the locked `.vhd` to an external drive kept offline.

---

## Troubleshooting

| Problem | Solution |
|---|---|
| "Not Administrator" warning | Right-click `Launch_SecureVault.bat` → Run as administrator |
| Drive letter already in use | Change the mount letter to X, Z, Q, etc. — or click **LOCK VAULT** on the currently open vault before creating another |
| CREATE VAULT fails | Read the error message: it reports an existing file, a drive letter in use, a formatting/diskpart failure, or a failed drive-letter verification |
| "Encryption Failed" after create | BitLocker is unavailable (often Windows Home) or failed to start. The vault is open but unencrypted; check the log, or enable BitLocker / recreate the vault |
| LOCK VAULT says vault may still be mounted | Close any files, Explorer windows, or programs using the vault drive, then click **LOCK VAULT** again. The app will not claim the vault is offline until detach is confirmed |
| "Vault Locked — Warnings" | The vault is offline, but the named layer failed (for example read-only attribute, VSS, or secondary copy). Check the activity log and fix that layer before relying on it |
| BitLocker not available | Windows Home edition — vault still works offline without encryption |
| diskpart fails | Ensure no other diskpart session is running; close Disk Management |
| Can't open vault after reboot | Use **OPEN VAULT** — it remounts the `.vhd` |
| VHD integrity alert on open | The `.vhd` changed while locked; investigate before continuing (a shadow copy may help roll back) |
| "Source Change Alert" before backup | 40% or more of source files (at least 5) changed since the last backup. Investigate the sources for ransomware; choosing Yes/Abort leaves the vault closed and unmounted |
| "Canary Alert" before backup | A canary file in a source is missing or altered. Check the source for ransomware before continuing; aborting keeps the vault closed |
| Scheduled backup didn't run | Check the `AutoBackup_*.log` files and the `SecureVaultAutoBackup` entry in Task Scheduler |
| Backup is too large (e.g. project folders) | Add `node_modules`, `.bin`, `dist`, etc. to **Exclude rules** (global) or to a selected source's own rules; the next backup removes them from `Backup_Current` and size suggestions account for them |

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

To regenerate the Word documentation, run `build_doc.ps1`; it writes
`SecureVault_Documentation.docx` next to itself.

---

*SecureVault Backup Tool — Complex To Easy. Developed by Aarif Rashid. Built for Windows using VHD + BitLocker + Robocopy.*
