#Requires -Version 5.1
<#
  SecureVault Backup Tool — Complex To Easy — Documentation Generator
  Developer: Aarif Rashid
  Creates SecureVault_Documentation.docx from scratch using Word Open XML.
  No Node.js or Python required — pure PowerShell + System.IO.Compression.
#>

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$OutPath = Join-Path $PSScriptRoot "SecureVault_Documentation.docx"

# -- XML namespace shortcuts ----------------------------------------------------
$W  = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'
$WP = 'http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing'
$R  = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'

# -- Colors --------------------------------------------------------------------
$BLUE1  = '1F3864'   # dark navy  – H1
$BLUE2  = '2E75B6'   # mid blue   – H2
$TEAL   = '00A896'   # teal       – accents
$GOLD   = 'B8860B'   # brand gold – Complex To Easy branding
$ORANGE = 'C55A11'   # orange     – warnings/notes
$DGRAY  = '404040'   # dark gray  – body text
$LGRAY  = 'F2F2F2'   # light gray – code bg / table header bg
$MGRAY  = 'D9D9D9'   # mid gray   – table borders
$WHITE  = 'FFFFFF'
$BLACK  = '000000'

# ══════════════════════════════════════════════════════════════════════════════
#  XML BUILDER HELPERS
# ══════════════════════════════════════════════════════════════════════════════

# Return a w:r (run) element XML string
function Run {
    param(
        [string]$Text,
        [bool]$Bold      = $false,
        [bool]$Italic    = $false,
        [string]$Color   = $DGRAY,
        [string]$Font    = 'Calibri',
        [int]$Size       = 22,          # half-points
        [bool]$Code      = $false,
        [bool]$Preserve  = $true
    )
    if ($Code) { $Font = 'Courier New'; $Size = 18 }
    $rpr = "<w:rPr>"
    if ($Bold)   { $rpr += "<w:b/><w:bCs/>" }
    if ($Italic) { $rpr += "<w:i/><w:iCs/>" }
    $rpr += "<w:color w:val='$Color'/>"
    $rpr += "<w:sz w:val='$Size'/><w:szCs w:val='$Size'/>"
    $rpr += "<w:rFonts w:ascii='$Font' w:hAnsi='$Font' w:cs='$Font'/>"
    if ($Code)   { $rpr += "<w:shd w:val='clear' w:color='auto' w:fill='$LGRAY'/>" }
    $rpr += "</w:rPr>"
    $sp = if ($Preserve) { ' xml:space="preserve"' } else { '' }
    $escaped = $Text -replace '&','&amp;' -replace '<','&lt;' -replace '>','&gt;' -replace '"','&quot;'
    return "<w:r>$rpr<w:t$sp>$escaped</w:t></w:r>"
}

# Paragraph with optional style, spacing, border, shading
function Para {
    param(
        [string]$Content  = '',         # inner XML (runs already built)
        [string]$Style    = 'Normal',
        [string]$Align    = 'left',
        [int]$SpaceBefore = 0,
        [int]$SpaceAfter  = 160,
        [bool]$PageBreak  = $false,
        [string]$BgFill   = '',         # shading fill color
        [int]$IndLeft     = 0,
        [int]$IndHanging  = 0,
        [string]$NumId    = '',
        [string]$NumIlvl  = '0'
    )
    $ppr  = "<w:pPr>"
    $ppr += "<w:pStyle w:val='$Style'/>"
    if ($NumId) {
        $ppr += "<w:numPr><w:ilvl w:val='$NumIlvl'/><w:numId w:val='$NumId'/></w:numPr>"
    }
    $ppr += "<w:spacing w:before='$SpaceBefore' w:after='$SpaceAfter'/>"
    if ($IndLeft -gt 0) { $ppr += "<w:ind w:left='$IndLeft' w:hanging='$IndHanging'/>" }
    if ($Align -ne 'left') { $ppr += "<w:jc w:val='$Align'/>" }
    if ($BgFill) { $ppr += "<w:shd w:val='clear' w:color='auto' w:fill='$BgFill'/>" }
    $ppr += "</w:pPr>"
    $pb = if ($PageBreak) { '<w:r><w:br w:type="page"/></w:r>' } else { '' }
    return "<w:p>$ppr$pb$Content</w:p>"
}

# Heading 1
function H1 {
    param([string]$Text)
    $run = Run -Text $Text -Bold $true -Color $BLUE1 -Size 32 -Font 'Calibri'
    return Para -Content $run -Style 'Heading1' -SpaceBefore 320 -SpaceAfter 120
}

# Heading 2
function H2 {
    param([string]$Text)
    $run = Run -Text $Text -Bold $true -Color $BLUE2 -Size 26 -Font 'Calibri'
    return Para -Content $run -Style 'Heading2' -SpaceBefore 240 -SpaceAfter 80
}

# Heading 3
function H3 {
    param([string]$Text)
    $run = Run -Text $Text -Bold $true -Color $TEAL -Size 22 -Font 'Calibri'
    return Para -Content $run -Style 'Heading3' -SpaceBefore 160 -SpaceAfter 60
}

# Body paragraph
function Body {
    param([string]$Text, [string]$Color = $DGRAY)
    $run = Run -Text $Text -Color $Color
    return Para -Content $run -SpaceAfter 120
}

# Code / monospace paragraph with light-gray background
function Code {
    param([string]$Text)
    $run = Run -Text $Text -Code $true -Color '1A1A1A'
    return Para -Content $run -BgFill $LGRAY -SpaceBefore 40 -SpaceAfter 40 -IndLeft 360
}

# Bullet list item (numId=1)
function Bullet {
    param([string]$Text, [string]$BoldPrefix = '')
    $content = ''
    if ($BoldPrefix) { $content += Run -Text $BoldPrefix -Bold $true -Color $BLUE2 }
    $content += Run -Text $Text -Color $DGRAY
    return Para -Content $content -NumId '1' -NumIlvl '0' -SpaceAfter 80 -IndLeft 720 -IndHanging 360
}

# Numbered list item (numId=2)
function Numbered {
    param([string]$Text, [string]$BoldPrefix = '')
    $content = ''
    if ($BoldPrefix) { $content += Run -Text "$BoldPrefix " -Bold $true -Color $BLUE2 }
    $content += Run -Text $Text -Color $DGRAY
    return Para -Content $content -NumId '2' -NumIlvl '0' -SpaceAfter 80 -IndLeft 720 -IndHanging 360
}

# Note / callout paragraph (teal background)
function Note {
    param([string]$Label, [string]$Text)
    $content  = Run -Text "$Label  " -Bold $true -Color $TEAL -Size 20
    $content += Run -Text $Text -Color $DGRAY -Size 20
    return Para -Content $content -BgFill 'E6F4F2' -SpaceBefore 80 -SpaceAfter 80 -IndLeft 360
}

# Warning paragraph (orange)
function Warn {
    param([string]$Text)
    $content = Run -Text "⚠  " -Bold $true -Color $ORANGE
    $content += Run -Text $Text -Color $ORANGE
    return Para -Content $content -BgFill 'FFF3E0' -SpaceBefore 80 -SpaceAfter 80 -IndLeft 360
}

# -- Table builder --------------------------------------------------------------
function TableCell {
    param(
        [string]$Text,
        [string]$Width    = '2268',   # DXA
        [bool]$Header     = $false,
        [bool]$Bold       = $false,
        [bool]$Code       = $false,
        [string]$BgFill   = $WHITE,
        [string]$Align    = 'left',
        [string]$Color    = $DGRAY
    )
    $borders = @"
<w:tcBorders>
  <w:top    w:val="single" w:sz="4" w:color="$MGRAY"/>
  <w:bottom w:val="single" w:sz="4" w:color="$MGRAY"/>
  <w:left   w:val="single" w:sz="4" w:color="$MGRAY"/>
  <w:right  w:val="single" w:sz="4" w:color="$MGRAY"/>
</w:tcBorders>
"@
    $shd = "<w:shd w:val='clear' w:color='auto' w:fill='$BgFill'/>"
    $margins = "<w:tcMar><w:top w:w='80' w:type='dxa'/><w:bottom w:w='80' w:type='dxa'/><w:left w:w='120' w:type='dxa'/><w:right w:w='120' w:type='dxa'/></w:tcMar>"
    $tcpr = "<w:tcPr><w:tcW w:w='$Width' w:type='dxa'/>$borders$shd$margins</w:tcPr>"

    $sz     = if ($Header) { 20 } else { 20 }
    $fc     = if ($Header) { $WHITE } else { $Color }
    $run    = Run -Text $Text -Bold ($Header -or $Bold) -Color $fc -Size $sz -Code $Code
    $jc     = if ($Align -ne 'left') { "<w:jc w:val='$Align'/>" } else { '' }
    $ppr    = "<w:pPr><w:spacing w:before='40' w:after='40'/>$jc</w:pPr>"
    $inner  = "<w:p>$ppr$run</w:p>"
    return "<w:tc>$tcpr$inner</w:tc>"
}

function TableHeaderRow {
    param([string[]]$Headers, [string[]]$Widths)
    $cells = ''
    for ($i = 0; $i -lt $Headers.Length; $i++) {
        $w = if ($i -lt $Widths.Length) { $Widths[$i] } else { '2268' }
        $cells += TableCell -Text $Headers[$i] -Width $w -Header $true -BgFill $BLUE1
    }
    $trpr = "<w:trPr><w:tblHeader/></w:trPr>"
    return "<w:tr>$trpr$cells</w:tr>"
}

function TableDataRow {
    param([string[]]$Cells, [string[]]$Widths, [bool]$Alt = $false, [bool[]]$CodeCols = @())
    $bg    = if ($Alt) { 'F7F9FC' } else { $WHITE }
    $inner = ''
    for ($i = 0; $i -lt $Cells.Length; $i++) {
        $w    = if ($i -lt $Widths.Length) { $Widths[$i] } else { '2268' }
        $code = if ($i -lt $CodeCols.Length) { $CodeCols[$i] } else { $false }
        $inner += TableCell -Text $Cells[$i] -Width $w -BgFill $bg -Code $code
    }
    return "<w:tr>$inner</w:tr>"
}

function Table {
    param([string]$Rows, [int]$TotalWidth = 9072)
    $tblpr = @"
<w:tblPr>
  <w:tblW w:w="$TotalWidth" w:type="dxa"/>
  <w:tblBorders>
    <w:top    w:val="single" w:sz="4" w:color="$MGRAY"/>
    <w:bottom w:val="single" w:sz="4" w:color="$MGRAY"/>
    <w:left   w:val="single" w:sz="4" w:color="$MGRAY"/>
    <w:right  w:val="single" w:sz="4" w:color="$MGRAY"/>
    <w:insideH w:val="single" w:sz="4" w:color="$MGRAY"/>
    <w:insideV w:val="single" w:sz="4" w:color="$MGRAY"/>
  </w:tblBorders>
  <w:tblCellMar>
    <w:top    w:w="80"  w:type="dxa"/>
    <w:bottom w:w="80"  w:type="dxa"/>
    <w:left   w:w="120" w:type="dxa"/>
    <w:right  w:w="120" w:type="dxa"/>
  </w:tblCellMar>
</w:tblPr>
"@
    return "<w:tbl>$tblpr$Rows</w:tbl>"
}

# Empty paragraph spacer
function Spacer { return "<w:p><w:pPr><w:spacing w:before='0' w:after='80'/></w:pPr></w:p>" }

# Page break paragraph
function PageBreak { return "<w:p><w:pPr><w:spacing w:before='0' w:after='0'/></w:pPr><w:r><w:br w:type='page'/></w:r></w:p>" }

# ══════════════════════════════════════════════════════════════════════════════
#  BUILD DOCUMENT BODY
# ══════════════════════════════════════════════════════════════════════════════

$body = ''

# -- COVER PAGE ----------------------------------------------------------------
$body += "<w:p><w:pPr><w:spacing w:before='2880' w:after='240'/><w:jc w:val='center'/></w:pPr>"
$body += (Run -Text 'SecureVault Backup Tool' -Bold $true -Color $BLUE1 -Size 52 -Font 'Calibri')
$body += "</w:p>"

$body += "<w:p><w:pPr><w:spacing w:before='0' w:after='200'/><w:jc w:val='center'/></w:pPr>"
$body += (Run -Text 'Complex To Easy' -Bold $true -Color $GOLD -Size 30 -Font 'Calibri')
$body += "</w:p>"
$body += "<w:p><w:pPr><w:spacing w:before='0' w:after='160'/><w:jc w:val='center'/></w:pPr>"
$body += (Run -Text 'Complete Developer Documentation' -Bold $false -Color $BLUE2 -Size 32 -Font 'Calibri')
$body += "</w:p>"

$body += "<w:p><w:pPr><w:spacing w:before='0' w:after='200'/><w:jc w:val='center'/></w:pPr>"
$body += (Run -Text 'Developed by Aarif Rashid' -Bold $true -Color $DGRAY -Size 24 -Font 'Calibri')
$body += "</w:p>"

$body += "<w:p><w:pPr><w:jc w:val='center'/><w:spacing w:before='0' w:after='120'/></w:pPr>"
$body += (Run -Text 'A 5-Layer Anti-Ransomware Encrypted Offline Backup System for Windows' -Bold $false -Color '595959' -Size 22 -Font 'Calibri' -Italic $true)
$body += "</w:p>"

$body += "<w:p><w:pPr><w:jc w:val='center'/><w:spacing w:before='240' w:after='240'/></w:pPr>"
$body += (Run -Text '-------------------------------------' -Color $TEAL -Size 22)
$body += "</w:p>"

# Key stats table on cover
$kwCols = @('2268','6804')
$kwRows  = TableHeaderRow -Headers @('Property','Value') -Widths $kwCols
$kwRows += TableDataRow -Cells @('Brand','Complex To Easy') -Widths $kwCols -Alt $false
$kwRows += TableDataRow -Cells @('Developer','Aarif Rashid') -Widths $kwCols -Alt $true
$kwRows += TableDataRow -Cells @('Language','PowerShell 5.1+') -Widths $kwCols -Alt $false
$kwRows += TableDataRow -Cells @('Platform','Windows 10 / Windows 11') -Widths $kwCols -Alt $true
$kwRows += TableDataRow -Cells @('Encryption','BitLocker AES-256') -Widths $kwCols -Alt $false
$kwRows += TableDataRow -Cells @('Privileges Required','Least privilege by default; narrow helper session prompts for UAC once per GUI session') -Widths $kwCols -Alt $true
$kwRows += TableDataRow -Cells @('GUI Framework','Windows Forms (no external dependencies)') -Widths $kwCols -Alt $false
$kwRows += TableDataRow -Cells @('Backup Engine','Robocopy /MIR (built-in Windows)') -Widths $kwCols -Alt $true
$kwRows += TableDataRow -Cells @('Offsite Copies','Rotated USB/folder, S3 Object Lock or Azure immutable blob (ADV-06)') -Widths $kwCols -Alt $false
$kwRows += TableDataRow -Cells @('Audit Log','Append-only SHA-256 hash-chained JSONL with head anchor (ADV-07)') -Widths $kwCols -Alt $true
$kwRows += TableDataRow -Cells @('Protection Health','Live status, 13-layer health table, flags, tray summary and HTML report (ADV-08)') -Widths $kwCols -Alt $false
$kwRows += TableDataRow -Cells @('Advanced Scheduling','GFS retention, missed-backup catch-up, AC/network conditions, bandwidth throttling, conflict/overlap warnings (ADV-10)') -Widths $kwCols -Alt $true
$kwRows += TableDataRow -Cells @('Notifications & Reporting','Email/Slack/Teams/Discord templates, severity policy, quiet hours, SMTP email, dead-man''s-switch, trend summaries, HTML/PDF/Both reports (ADV-11)') -Widths $kwCols -Alt $false
$kwRows += TableDataRow -Cells @('Installer & Updates','Self-extracting EXE, signed update manifest, verified downloads, About/version dialog (ADV-09)') -Widths $kwCols -Alt $true
$kwRows += TableDataRow -Cells @('Vault Resize','Offline grow of an existing fixed-size .vhd via diskpart expand + partition extend (user-requested feature)') -Widths $kwCols -Alt $false
$kwRows += TableDataRow -Cells @('Script File','SecureVaultBackup.ps1') -Widths $kwCols -Alt $true
$kwRows += TableDataRow -Cells @('Version','2.0.0 (December 2026)') -Widths $kwCols -Alt $true
$body   += Table -Rows $kwRows -TotalWidth 9072
$body   += Spacer
$body   += PageBreak

# ══════════════════════════════════════════════════════════════════════════════
#  SECTION 1 — OVERVIEW
# ══════════════════════════════════════════════════════════════════════════════
$body += H1 '1. Overview'
$body += Body 'SecureVault is a fully self-contained Windows PowerShell backup tool that protects your files using a military-grade, multi-layer defence stack. It creates an encrypted Virtual Hard Disk (VHD) vault, mirrors your backup sources into it using Robocopy, then locks and dismounts the vault so it becomes completely invisible to ransomware, malware, and unauthorised processes.'
$body += Spacer
$body += Body 'Unlike traditional backup tools that leave files exposed in a mapped drive or cloud folder, SecureVault''s vault only exists as a locked .vhd file on disk — unreachable to any running process until you explicitly open it. This design means even a fully-compromised system cannot encrypt or delete your backup data while the vault is locked.'
$body += Spacer
$body += Note -Label 'KEY ADVANTAGE:' -Text 'A locked vault is a single encrypted binary file. It has no mounted drive letter, no open handles, and no visible folder structure. Ransomware cannot find, read, encrypt, or delete it.'

# ══════════════════════════════════════════════════════════════════════════════
#  SECTION 2 — PROTECTION LAYERS
# ══════════════════════════════════════════════════════════════════════════════
$body += PageBreak
$body += H1 '2. Protection Layers — The 5-Layer Stack'
$body += Body 'SecureVault stacks five independent protection mechanisms. Each layer compensates for weaknesses in the others. All layers are applied automatically on every vault lock.'
$body += Spacer

$body += H2 'Layer 1 — BitLocker AES-256 Encryption'
$body += Body 'The vault VHD is encrypted with BitLocker using a user-defined password. Password requirements are enforced programmatically:'
$body += Bullet -Text '12 or more characters'
$body += Bullet -Text 'At least one uppercase letter (A–Z)'
$body += Bullet -Text 'At least one lowercase letter (a–z)'
$body += Bullet -Text 'At least one digit (0–9)'
$body += Bullet -Text 'At least one special character (!@#$%^&*)'
$body += Body 'The password is stored using Windows DPAPI (Data Protection API) — bound to the current user account and machine, never stored in plain text. Up to 3 unlock attempts are allowed before lockout with recovery key guidance.'

$body += H2 'Layer 2 — Read-Only File Attribute'
$body += Body 'After every lock the .vhd file is marked read-only and the actual file attribute is verified before success is reported. If Controlled Folder Access or antivirus blocks the change, SecureVault allowlists only Windows'' native attrib.exe through CFA, waits for the policy to apply, and retries with graduated back-off before reporting a lock warning. The attribute is automatically cleared and verified before the next open.'
$body += Note -Label 'WHY IT WORKS:' -Text 'Studies of real-world ransomware families show the majority skip or fail on read-only files as a built-in compatibility measure to avoid system file corruption.'

$body += H2 'Layer 3 — Windows Shadow Copies (VSS)'
$body += Body 'After each lock a VSS snapshot is taken of the drive hosting the vault file via the Win32_ShadowCopy WMI class. This enables point-in-time recovery through Windows Explorer (right-click -> Properties -> Previous Versions), providing a rollback mechanism even if the .vhd itself is somehow tampered with while locked.'

$body += H2 'Layer 4 — Controlled Folder Access (CFA)'
$body += Body 'The vault directory is registered with Windows Defender''s Controlled Folder Access, which blocks all unauthorised applications from writing to that folder. Only applications explicitly whitelisted by the administrator can access it, providing kernel-level write protection independent of the file system. SecureVault allowlists only attrib.exe so it can still set and clear the vault read-only attribute; PowerShell and arbitrary apps remain blocked.'

$body += H2 'Layer 5 — Secondary Copy'
$body += Body 'After every lock, the entire locked and encrypted .vhd file is optionally copied to a secondary destination (USB drive, NAS, or cloud-sync folder). This fulfils the 3-2-1 backup rule: 3 copies of data, on 2 different media types, with 1 copy offsite.'
$body += Body 'The optional Immutable Offsite Copies feature (ADV-06, Section 5) adds a retained third copy: rotated read-only USB/folder copies, S3-compatible Object Lock uploads or Azure immutable blobs, with a retention policy and status in the 3-2-1 panel and HTML report.'
$body += Body 'The Tamper-Evident Audit Log (ADV-07, Section 8) records create, open, backup, lock, resize, restore, alert, verify and repair events in an append-only SHA-256 hash-chained JSONL file with a head anchor, and surfaces verification and export in the audit panel and HTML report.'
$body += Body 'The Protection Health Dashboard (ADV-08, Section 8) gives a live overall verdict (PROTECTED / ATTENTION / AT RISK), live vault and BitLocker state, last backup/verification/restore-drill timeline, flags and a 13-layer table with exact failure reasons; the tray tooltip/menu and HTML report carry the same summary.'
$body += Body 'The Signed Installer & Privilege Separation feature (ADV-09, Section 8) packages the app as a self-extracting setup EXE with shortcuts and an uninstall entry, starts the GUI with least privilege and routes privileged disk/BitLocker/VSS operations through the narrow allowlisted SecureVault.Helper.ps1. The helper is reused as one elevated session per GUI run (single UAC prompt), and the About dialog verifies a signed update manifest plus Authenticode-checked installer downloads.'
$body += Body 'The offline Resize Vault feature (Section 8) grows an existing fixed-size .vhd from Attach Existing Vault mode: it validates target size and free space, expands the detached VHD, unlocks BitLocker temporarily, extends partition 1, re-locks/detaches, restores the read-only attribute, refreshes the VHD SHA-256 baseline and audits Resize events.'
$body += Body 'The Advanced Scheduling & Retention feature (ADV-10, Section 6) adds Grandfather-Father-Son snapshot retention, missed-backup detection with catch-up after boot, AC-power and network task conditions, bandwidth throttling for mirror/secondary/offsite copies, and schedule conflict/overlap/missed-run warnings in the UI and Protection Health dashboard.'
$body += Body 'The Notifications & Reporting feature (ADV-11, Sections 5 and 8) adds configurable email/Slack/Teams/Discord templates, a minimum alert severity and quiet-hours policy (Critical bypasses quiet hours), SMTP email alerts and Send Test Email, a dead-man''s-switch when successful backups stop arriving, backup trend summaries, and HTML/PDF/Both report export from the HTML/PDF Report dialog.'

$body += Body 'The Automated Test Suite & CI feature (ADV-12, Section 12) provides a repeatable cross-version Pester harness and suites with isolated temporary app-data sandboxes and stubbed privileged operations, a PowerShell/Pester 3.4 and 5.x test runner, a GitHub Actions parse/test/documentation workflow, a release smoke test that also builds an unsigned installer in a temp folder, and a release checklist covering signed builds and manual external-service checks.'

$body += H2 'Bonus — WORM Mode'
$body += Body 'An optional Write-Once Read-Many mode applies a deny-delete ACL to the backup folders using the Windows Everyone SID (S-1-1-0). This prevents even administrator-level processes from deleting backup data. On disable, only the SecureVault-added deny entry is removed; pre-existing ACEs on the folder are left intact. It is applied while the vault is still mounted during lock, lifted temporarily while the vault is open for backup or restore, and re-armed before every lock or auto-backup abort.'

# ══════════════════════════════════════════════════════════════════════════════
#  SECTION 3 — BACKUP STORAGE MODEL
# ══════════════════════════════════════════════════════════════════════════════
$body += PageBreak
$body += H1 '3. Backup Storage Model'
$body += Body 'SecureVault uses a smart two-tier storage model inside the vault that is far more space-efficient than traditional full-copy-per-run approaches.'

$body += H2 'Vault Drive Structure'
$body += Code 'Vault:\'
$body += Code '+-- Backup_Current\          <= LATEST full mirror of all sources'
$body += Code '|   +-- Documents\'
$body += Code '|   +-- Photos\'
$body += Code '|   +-- _backup_manifest_sha256.json'
$body += Code '|   +-- _backup_sources.json'
$body += Code '+-- Backup_Integrity\'
$body += Code '|   +-- manifest_chain.json  <= hash-chained manifest history'
$body += Code '+-- Backup_Versions\         <= Delta snapshots (changed/deleted files only)'
$body += Code '    +-- v20260409_100000\    <= 10am snapshot'
$body += Code '    |   +-- Documents\'
$body += Code '    |   +-- _manifest_before.json / _manifest_after.json'
$body += Code '    |   +-- _backup_sources.json'
$body += Code '    +-- v20260409_200000\    <= 8pm snapshot'
$body += Spacer

$body += H2 'Five-Step Backup Pipeline'

$body += H3 'Step 1 — Version Snapshot (Pre-Backup)'
$body += Body 'Before any files are copied, SecureVault compares every file in Backup_Current against the live source. A file is flagged if its size or LastWriteTimeUtc differs, or if it no longer exists in the source. Flagged files are copied to a new timestamped folder in Backup_Versions\, preserving the old version before overwriting. The snapshot also receives the pre-backup manifest (_manifest_before.json) and source-path metadata (_backup_sources.json), so its complete point-in-time state can be compared and previewed.'

$body += H3 'Step 2 — Mirror Sync (Robocopy /MIR)'
$body += Body 'Robocopy mirrors each source path into Backup_Current with the following flags:'
$body += Bullet -BoldPrefix '/MIR' -Text ' — Mirror mode: adds new files, updates changed files, removes deleted files'
$body += Bullet -BoldPrefix '/COPY:DAT' -Text ' — Copies file data, attributes and timestamps without requiring administrator/auditing privileges (keeps least-privilege GUI backups working)'
$body += Bullet -BoldPrefix '/R:2 /W:3' -Text ' — Retry up to 2 times, waiting 3 seconds between attempts'
$body += Bullet -BoldPrefix '/NP /NFL /NDL' -Text ' — Suppresses verbose output for cleaner logs'
$body += Bullet -BoldPrefix '/XF /XD' -Text ' — Applies each source''s effective exclude rules (global plus per-source) to matching files and folders at any depth, or to source-relative paths'
$body += Bullet -BoldPrefix '/IPG:<ms>' -Text ' ? Added when a bandwidth limit is configured (ADV-10): inter-packet gap derived from the KB/s limit assuming 64 KB packets (1..60,000 ms)'
$body += Body 'This is why you see a low file count in logs on subsequent runs — Robocopy only reports files it actually wrote. All other files are still safe in Backup_Current.'
$body += Body 'After mirroring, SecureVault writes _backup_sources.json to Backup_Current (and the snapshot folder). It maps each flattened source folder/file name back to its original absolute path, enabling accurate restore-to-original-location for D:\, E:\ and other drives.'

$body += H3 'Exclude Rules (skip files and folders)'
$body += Body 'Exclude rules control what is left out of the backup mirror. Global rules (Global exclude rules box) apply to every source; per-source rules (Rules for SELECTED source only box) apply only to the source currently selected in the Backup Sources list and are combined with the global rules. Separate rules with new lines, spaces, or commas; quote paths that contain spaces.'
$body += Bullet -BoldPrefix 'Name or wildcard' -Text ' — e.g. *.tmp, *.log, Thumbs.db, node_modules, .bin, dist. Matches any file or folder with that name at any depth inside each applicable source.'
$body += Bullet -BoldPrefix 'Source-relative path' -Text ' — e.g. src\generated or "src\my folder". Skips only that item inside the source folder and everything beneath it.'
$body += Bullet -BoldPrefix 'Scope' -Text ' — global and per-source rules are applied together to Robocopy /XF /XD, the pre-backup space check, vault-size suggestions, incremental version snapshots, and single-file sources. Rules are saved per profile; per-source rules are stored with their source path as SourceExcludes.'
$body += Bullet -BoldPrefix 'Cleanup' -Text ' — when a rule excludes something already present in Backup_Current, the next backup removes it from the mirror. Removing a rule later lets matching source files be copied again.'
$body += Bullet -BoldPrefix 'Validation' -Text ' — absolute paths, UNC paths, and .. traversal are rejected and logged. Defaults (global): *.tmp, *.log, ~$*, Thumbs.db.'
$body += Spacer

$body += H3 'Step 3 — SHA-256 Integrity Manifest & Hash Chain'
$body += Body 'After mirroring, every file in Backup_Current is hashed with SHA-256. The manifest is saved as _backup_manifest_sha256.json and copied into the version snapshot as _manifest_after.json for anomaly detection and point comparison. Metadata files (_backup_manifest_sha256.json, _manifest_before.json, _manifest_after.json, _backup_sources.json) are excluded from the manifest and scans.'
$body += Body 'Each backup then appends an entry to Backup_Integrity\manifest_chain.json. The entry stores sequence number, UTC timestamp, manifest SHA-256, note, previous chain hash and its own chain hash computed over "PrevHash|Seq|Timestamp|ManifestSha256|Note" (starting from GENESIS). Any later edit or deletion of history breaks the chain and is detected by Verify Vault.'

$body += H3 'Step 4 — Anomaly Detection'
$body += Body 'The new manifest is compared against the previous run. If more than 40% of previously backed-up files were modified or deleted in a single run, a ransomware warning alert is triggered in the GUI and logged to the Windows Event Log in auto-backup mode. Newly added files and source folders are normal additions and do not count toward the threshold; the threshold is configurable.'

$body += H3 'Step 5 — Version Snapshot Pruning'
$body += Body 'Old version snapshots are automatically pruned to keep only the last N versions (default: 5, configurable between 1 and 20). With Grandfather-Father-Son (GFS) retention enabled (ADV-10, off by default), pruning keeps the union of the newest N snapshots and the latest snapshot in each configured daily, weekly (Monday-start), monthly and yearly bucket. Snapshot folders use the vYYYYMMDD_HHMMSS name; counts of 0 disable a bucket, negative counts clamp to 0, keep-last N is always preserved, and unrecognized folder names are always kept and reported in the retention log summary.'

$body += Spacer
$body += Note -Label 'DISK USAGE:' -Text 'Total = 1× source size + N × (average changed files per run). Much more efficient than N × full source size used by naive backup tools.'

# ══════════════════════════════════════════════════════════════════════════════
#  SECTION 4 — FILE COPY BEHAVIOUR
# ══════════════════════════════════════════════════════════════════════════════
$body += PageBreak
$body += H1 '4. File Copy Behaviour — Why Only Some Files Are Copied'
$body += Body 'This is the most common question from users encountering the tool for the first time. The answer is rooted in how Robocopy''s mirror mode works.'

$body += H2 'First Run'
$body += Body 'On the very first backup, Backup_Current does not exist yet. Every file from every source path is copied in full. The log reports the complete file count.'

$body += H2 'Subsequent Runs'
$body += Body 'On all subsequent runs, Robocopy compares each source file against the existing mirror. A file is only processed (and counted) if:'
$body += Bullet -Text 'Its size is different from the copy in Backup_Current, OR'
$body += Bullet -Text 'Its LastWriteTimeUtc timestamp is different, OR'
$body += Bullet -Text 'It no longer exists in the source (removed from the mirror)'
$body += Body 'Files that are identical are skipped entirely. They are NOT copied again and are NOT counted. They remain safely in Backup_Current.'

$body += H2 'Worked Example'
$body += Body 'Scenario: 5 users, 10 files each (50 total), automatic backups at 10:00 and 20:00.'

$ex1Cols = @('2268','2268','2268','2268')
$ex1Rows  = TableHeaderRow -Headers @('Run','Time','Files Reported','What Happened') -Widths $ex1Cols
$ex1Rows += TableDataRow -Cells @('1st','10:00 AM','50','First run — all 50 files mirrored into Backup_Current') -Widths $ex1Cols -Alt $false
$ex1Rows += TableDataRow -Cells @('2nd','8:00 PM','4','Only 4 files were modified by users. 46 unchanged files skipped. Version snapshot created for the 4 changed files.') -Widths $ex1Cols -Alt $true
$ex1Rows += TableDataRow -Cells @('3rd','Next 10:00 AM','7','7 files changed overnight. 43 skipped. New snapshot created.') -Widths $ex1Cols -Alt $false
$body += Table -Rows $ex1Rows -TotalWidth 9072
$body += Spacer
$body += Note -Label 'REMEMBER:' -Text 'The file count in the log reflects actual I/O operations, not the total number of files being protected. All 50 files are always safe in Backup_Current.'

# ══════════════════════════════════════════════════════════════════════════════
#  SECTION 5 — SECURITY ARCHITECTURE
# ══════════════════════════════════════════════════════════════════════════════
$body += PageBreak
$body += H1 '5. Security Architecture'

$body += H2 'Password Security'
$body += Body 'The vault password flow is designed so that the correct password can never be bypassed, even when saved:'
$body += Numbered -Text 'User sets password at vault creation (12+ characters with uppercase, lowercase, digit and special character, strength-validated in real time)'
$body += Numbered -Text 'Password is encrypted with DPAPI (ProtectedData.Protect, CurrentUser scope) and stored per vault at %APPDATA%\SecureVaultTool\vaultpwd.dat (or vaultpwd_<profile>_<vaultId>.dat)'
$body += Numbered -Text 'On every GUI unlock, the password dialog is shown and the saved password is only used to pre-fill the field. After 3 incorrect attempts the dialog closes and displays recovery key guidance'
$body += Numbered -Text 'Exceptions: auto-backup mode (Task Scheduler, no GUI) uses the saved password silently; and when the vault has "Require Windows Hello / TPM verification to unlock" enabled on a supported PC, a successful Windows Hello verification allows the saved DPAPI password to unlock the vault without typing it. If Hello is unavailable, cancelled or fails, the password dialog is still shown'
$body += Numbered -Text 'Change Password validates the new password in the dialog, updates the single existing BitLocker Password protector in place via Win32_EncryptableVolume.ChangePassphrase (BitLocker rejects adding a second Password protector with 0x80310031), confirms the returned protector id, reports saved-password update failures, and records PasswordChangedAt'

$body += H2 'Stronger Authentication (ADV-05)'
$body += Body 'The Protection Layers panel includes a Stronger Authentication block. All settings are stored per vault in the DPAPI-encrypted profile config and older configs load with safe defaults.'
$body += Bullet -BoldPrefix 'Password rotation reminders and age display' -Text ': PasswordChangedAt is stamped when a vault is created with encryption or its password is changed. PasswordRotationDays defaults to 90 (0 disables reminders). The status line shows the tracked age and days until rotation is due (green when fresh, red when overdue), and opening/unlocking an overdue vault shows a once-per-session reminder per age/rotation key.'
$body += Bullet -BoldPrefix 'Windows Hello / TPM-backed unlock' -Text ': UseWindowsHelloUnlock (default false) gates GUI unlock with UserConsentVerifier (WinRT) where the PC/user has a PIN, fingerprint or face device configured. After successful verification, the saved DPAPI password is used with Unlock-BitLocker and Wait-VaultDrivePath; otherwise the app logs the reason and falls back to the password dialog. Enabling requires Windows Hello support and a saved DPAPI password; auto-backup keeps its silent saved-password path.'
$body += Bullet -BoldPrefix 'Smartcard / YubiKey protector' -Text ': the Smartcard / YubiKey dialog lists CurrentUser\My certificates with private keys and the open vault''s BitLocker protectors. Adding a protector runs manage-bde -protectors -add <drive>: -Certificate -ct <thumbprint> and confirms a new PublicKey protector through Get-BitLockerVolume; removing only removes PublicKey protectors and refuses if no Password protector would remain. Requires an elevated session and a compatible PIV smartcard/YubiKey certificate.'
$body += Bullet -BoldPrefix 'Recovery-key verification' -Text ': Test-VaultRecoveryKey runs automatically after encrypted-vault setup (after the export prompt) and from the Verify Recovery Key button. It checks for a readable RecoveryPassword protector whose key has the 48-digit format; when missing while the vault is unlocked it can add one if requested. Results are logged and failures shown.'
$body += Bullet -BoldPrefix 'Auto-lock timeout' -Text ': AutoLockMinutes (default 0 = off, up to 1440) starts a 15-second UI timer after a vault opens/creates, refreshes on successful backup, and locks/dismounts after the vault has stayed open for the configured time using Lock-VaultVHD with the selected read-only, VSS, WORM and secondary-copy settings. It defers while a backup or lock is in progress, shows a tray notification, updates the dashboard, and stops on normal lock or exit.'

$body += H2 'Immutable Offsite Copies (ADV-06)'
$body += Body 'The Immutable Offsite Copies panel in Section 4 configures a per-vault offsite copy applied after every lock. Settings are saved in the DPAPI-encrypted profile config; provider credentials are never written to logs, history, reports or status files.'
$body += Bullet -BoldPrefix 'Rotated USB / folder' -Text ': copies the locked .vhd into a folder as read-only files named <Vault>_Offsite_0001_<yyyyMMdd_HHmmss>.vhd. Copy numbers never repeat and recover from the highest existing copy number if the status file is lost.'
$body += Bullet -BoldPrefix 'S3-compatible Object Lock' -Text ': uploads via PutObject signed with AWS Signature V4 (Get-OffsiteS3SignatureHeaders) and sends x-amz-object-lock-mode (COMPLIANCE or GOVERNANCE) and x-amz-object-lock-retain-until-date (now + Retention days); requires a path-style-accessible bucket with Object Lock enabled.'
$body += Bullet -BoldPrefix 'Azure immutable blob' -Text ': Put Blob with x-ms-immutability-policy-mode: locked and x-ms-immutability-policy-until-date (RFC 1123, now + Retention days) using a container SAS URL; requires version-level immutability enabled. SAS query strings are stripped from status, reports and displayed targets.'
$body += Bullet -BoldPrefix 'Retention policy' -Text ': Retention days (0-36500, default 30) sets the locked retain-until date for cloud copies and the minimum age before old rotated folder copies can be pruned. Keep last (1-100, default 5) newest folder copies are always kept; older copies are pruned only when both beyond Keep last and older than Retention days (0 = prune by Keep last only).'
$body += Bullet -BoldPrefix 'Lock integration' -Text ': Lock-VaultVHD accepts optional -OffsiteOptions and -OffsiteStatusPath, runs Invoke-OffsiteCopy after the read-only/VSS/secondary layers, converts failures into lock warnings, and returns OffsiteResult. LOCK VAULT, Invoke-VaultAutoLock, FormClosing and scheduled auto-backup pass options; auto-backup skips offsite when post-backup verification fails. Copy Locked Vault Now runs an immediate copy only while the vault is locked; open vaults are never copied offsite.'
$body += Bullet -BoldPrefix 'Status and reporting' -Text ': per-vault offsite status JSON (offsite_status*.json) tracks next/last copy number, last success/error, target, retain-until and history. The offsite panel status line, the 3-2-1 panel (Copy 3 provider/status plus policy detail line) and the HTML report (Offsite Immutable Copy, Offsite Provider, Offsite Policy, Offsite Target rows) show the result.'

$body += H2 'Tamper-Evident Audit Log (ADV-07)'
$body += Body 'The audit engine appends one compressed JSON object per line to a per-vault JSON Lines file (%APPDATA%\SecureVaultTool\audit_log*.jsonl). Each entry carries Seq, Timestamp (UTC ISO-8601), Event, Result, Profile, VaultId, VaultName, Actor, Machine, Details, PrevHash and Hash. The first entry links to GENESIS; each later entry links to the previous Hash, and Hash is SHA-256 over the canonical fields. A sidecar head anchor (audit_log*.head.json) stores the latest Count, LastSeq, LastHash and UpdatedAt.'
$body += Bullet -BoldPrefix 'Recorded events' -Text ': Create, Open, Backup, Lock, Resize, Restore, Alert, Verify and Repair with result variants OK, WARN, FAIL, ABORT and ALERT. Failures and aborts are recorded in GUI actions and scheduled auto-backup (for example pre-open canary/source-change/hash-mismatch alerts, monitor pauses, unlock failures, insufficient space, missing configuration/vault and unexpected errors). Resize records OK (including READ-ONLY-restore warnings as WARN) and FAIL with old/new sizes and failure reason.'
$body += Bullet -BoldPrefix 'Tamper detection' -Text ': Test-AuditLog validates the head anchor, file presence, JSON parsing, sequence numbers, PrevHash chain, entry hashes and the anchor count/hash. It detects edited entries (with or without recomputed entry hashes), reordered entries, deleted or inserted middle entries, deleted/truncated tails, missing logs, missing/corrupt anchors, malformed JSON and empty logs. Add-AuditLogEntry verifies any existing log or head anchor before appending and refuses to extend an invalid log so a deleted tail cannot be legitimised by the next write. ConvertFrom-AuditJson uses ConvertFrom-Json -DateKind String on PowerShell 7.5+ so timestamps are not coerced into DateTime and hashes verify identically in PowerShell 5.1 and pwsh.'
$body += Bullet -BoldPrefix 'Redaction' -Text ': Details values are flattened to a single line, capped at 2,000 characters, stripped of URL query strings and key=value secrets (sig, sas, password, pwd, secret, token, accesskey, secretkey replaced with <redacted>).'
$body += Bullet -BoldPrefix 'UI, verification and export' -Text ': the Section 8 Tamper-Evident Audit Log panel shows verification status, entry count, last event and event counts with a tooltip for the full message and paths. Verify Audit Log rechecks the chain/anchor and reports valid/empty/TAMPERED details (including broken entry line, anchor mismatch and paths); Export Audit Log saves CSV, JSON (ExportedAt, LogPath, Verification, EntryCount, Entries) or JSONL via a Save dialog. A tampered log still exports but reports WARNING: audit verification failed and embeds the invalid verification result. Folder destinations get a timestamped SecureVault_Audit_<yyyyMMdd_HHmmss> file name and missing folders are created.'
$body += Bullet -BoldPrefix 'Storage and reports' -Text ': audit_log.jsonl is used for the Default primary vault, audit_log_<profile>.jsonl for named profiles and _<vaultId> is appended for non-primary vaults; legacy one-vault audit log/head files migrate into the profile-scoped primary names on first save. The HTML report adds a Tamper-evident audit log Protection Layers row and an Audit Log (ADV-07) table with verification status/detail, event counts, failed/warning event count, last event, log path and head anchor; values are HTML-encoded.'

$body += H2 'Protection Health Dashboard (ADV-08)'
$body += Body 'The PROTECTION HEALTH card is the first section at the top of the scrollable area. Get-ProtectionHealthReport evaluates only the selected vault/profile context and drives the panel, tray summary and HTML report without persisting derived state. Overall status is PROTECTED when every layer is OK, ATTENTION when any layer warns and AT RISK when any layer errors.'
$body += Bullet -BoldPrefix 'Live vault and encryption state' -Text ': reports Not configured, VHD missing, LOCKED (offline), ATTACHED (locked) when the disk is still mounted, OPEN - UNLOCKED on X:, OPEN - LOCKED on X: (BitLocker locked while attached), drive not accessible or BitLocker status unknown. While open, live BitLocker method, ProtectionStatus, VolumeStatus and EncryptionPercentage are shown (including not-encrypted, encryption-in-progress/suspended and protection-off warnings); while locked, Configured or Disabled in vault settings is shown. VHD size is shown when the file exists.'
$body += Bullet -BoldPrefix 'Timeline and backup staleness' -Text ': shows the last successful backup with age, latest backup attempt failure detail, last verification and last restore drill with OK/PASS/FAIL/STALE/NEVER states. A successful backup older than 7 days (or no successful backup / unparseable date) raises the stale-backup flag; a failed attempt newer than the last success raises Last backup failed with its recorded error.'
$body += Bullet -BoldPrefix 'Layer status with exact reasons' -Text ': 13 rows cover Vault, Encryption (BitLocker), Recovery key, Read-only attribute, Shadow copy (VSS), WORM deny-delete, Controlled Folder Access, Secondary copy, Offsite immutable copy, Last backup, Last verification, Last restore drill and Schedule. Details name the exact failure (for example read-only lock warning, VSS/WORM failure from the latest Lock audit event, CFA off/audit-only, missing/stale secondary copy, offsite last error, verification/drill failure detail, or disabled scheduled task, non-success last result with hex code and missed runs).'
$body += Bullet -BoldPrefix 'Recovery-key tracking and flags' -Text ': Export-RecoveryKey records RecoveryKeyExportedAt and Test-VaultRecoveryKey records RecoveryKeyVerifiedAt on the vault entry through Set-VaultRecoveryKeyState (saved when changed). While open, a live RecoveryPassword protector with a readable 48-digit key is checked; a missing protector or missing export raises RecoveryKeyMissing. Other flags cover vault/encryption, read-only, VSS, WORM, CFA, secondary copy, offsite, backup failure/staleness, verification/drill failure and schedule problems.'
$body += Bullet -BoldPrefix 'Refresh, tray and report' -Text ': the card has Refresh plus per-layer ListView tooltips; Update-HealthDashboard refreshes after backup/open/lock/verify/restore/drill/recovery-key export, on startup and when the tray menu opens. The tray tooltip is limited to 63 characters; the tray menu shows Protection status, live/last-backup summary, visible flags, a Layer details submenu and quick actions (Open + Backup, Open Vault, Lock Vault Now, Verify Vault, Restore Files, Restore Drill, Export Recovery Key) with state-based enablement. The HTML report adds Protection Health (ADV-08) and Protection Health Layers tables with HTML-encoded values.'

$body += H2 'VHD Integrity Verification'
$body += Body 'Before every mount, a SHA-256 hash of the entire .vhd file is computed and compared against a DPAPI-encrypted baseline stored at %APPDATA%\SecureVaultTool\vault_hash.dat. A mismatch indicates the vault was modified while offline (e.g. by ransomware targeting backup files directly).'
$body += Bullet -Text 'GUI mode: user is warned and can proceed at their own risk (Click YES to CONTINUE anyway (RISKY); Click NO to ABORT and keep the vault closed)'
$body += Bullet -Text 'Auto-backup mode: backup is aborted, event is logged to Windows Event Log, webhook/email alert is sent through the severity/quiet-hours dispatcher'
$body += Spacer
$body += Warn 'A VHD hash mismatch is a serious security event. Do not proceed without investigating the cause.'

$body += H2 'Vault Integrity Verification (Full Scrub)'
$body += Body 'With the vault open, Verify Vault runs Test-VaultIntegrity: every non-metadata file in Backup_Current is hashed and compared against _backup_manifest_sha256.json, reporting missing files, modified files, and extra/unexpected files. It also validates the manifest hash chain in Backup_Integrity\manifest_chain.json (recomputing every link from GENESIS) and checks that the current manifest hash matches the latest chain entry, so manifest tampering is detected too. Results are recorded in history as VERIFY or VERIFY-FAIL and summarised in the HTML report.'
$body += Bullet -BoldPrefix 'Manifest chain' -Text ' — each backup and verification appends a hash-chained entry (PrevHash, Seq, Timestamp, ManifestSha256, Note, ChainHash). Editing or deleting an older entry breaks validation at that entry number. An upgraded vault without a chain is treated as valid and seeds the chain on first verification.'
$body += Bullet -BoldPrefix 'History statuses' -Text ' — VERIFY (clean), VERIFY-FAIL (errors), DRILL (restore drill passed), DRILL-FAIL, RESTORE and RESTORE-WARN (restore results) appear in the history list and report with a Details column.'

$body += H2 'Restore Drill'
$body += Body 'The guided Restore Drill selects up to 5 evenly spaced files from the current manifest, copies them from Backup_Current to a temporary folder, verifies each copied file''s SHA-256 hash against the manifest, then deletes the temporary folder. A pass confirms both readability and content integrity; the result (files checked/verified and duration) is recorded as DRILL or DRILL-FAIL.'

$body += H2 'Vault Repair (Self-Healing)'
$body += Body 'Repair Vault restores the offline .vhd from a known-good copy when the vault file is damaged or a scrub fails. The vault must be locked and detached. Candidate sources are the configured secondary copy (matching .vhd file name, skipped if it resolves to the same path as the target) and VSS shadow copies of the drive hosting the vault. Before replacing, the chosen candidate is checked for a valid VHD footer signature (ASCII "conectix" in the last 512 bytes). The existing damaged .vhd is preserved beside it as <name>.vhd.damaged_<yyyyMMdd_HHmmss>, the replacement is copied in with read-only restored. After repair, open the vault and run Verify Vault / Restore Drill.'

$body += H2 'Canary Files'
$body += Body 'Hidden sentinel files named _canary_securevault.txt are planted in each source directory after every successful backup. Before the vault is mounted or unlocked, SecureVault verifies the existence and content of the canary in every source covered by a previous backup baseline (brand-new sources are not flagged). Ransomware that encrypts, deletes, or alters files in a source directory will damage the canary and trigger a pre-open alert before any encrypted data can reach the vault. In the GUI you can abort while the vault stays closed; auto-backup aborts with exit code 2 without mounting the vault.'
$body += Code '_canary_securevault.txt content: "SecureVault canary — DO NOT DELETE OR MODIFY"'

$body += H2 'Pre-Open Source Change Check'
$body += Body 'After each successful backup SecureVault stores a metadata baseline of every non-excluded source file (size and LastWriteTimeUtc) at %APPDATA%\SecureVaultTool\source_baseline.json (or source_baseline_<profile>.json for named profiles). Before the vault is mounted or unlocked, both GUI OPEN+BACKUP and auto-backup compare the current source files against this baseline. If 40% or more of the previously backed-up files (and at least 5 files) were modified or deleted since the last backup, a Source Change Alert warns of possible ransomware activity while the vault is still closed. New files and newly added source folders are normal additions and do not count toward the threshold; moved/renamed files that keep the same size and LastWriteTimeUtc signature are paired and counted as moves, not changes; source roots removed from the configuration are ignored. In the GUI, Click YES to ABORT the backup now (recommended) leaves the vault closed and Click NO continues anyway (RISKY); auto-backup aborts with exit code 4 and never opens the vault. Files excluded by current global or per-source rules are ignored, and the baseline is refreshed only after a successful backup.'

$body += H2 'Continuous Ransomware Monitoring (ADV-03)'
$body += Body 'While SecureVault is open, the continuous ransomware monitor watches every configured source folder with a background FileSystemWatcher (events buffered in a thread-safe C# queue) and rechecks hidden canary files on canary events and at least every 2 seconds. Global and per-source exclude rules are applied, repeated events for one file count once, and a Burst alert fires when at least 20 distinct non-excluded files change, are deleted or are renamed within 10 seconds (configurable via MonitorBurstThreshold and MonitorBurstWindowSeconds). Created events (new files, copied files and newly added folders) are recorded in the event breakdown but do not count toward the burst threshold, so adding a new folder is not treated as ransomware.'
$body += Bullet -BoldPrefix 'Alerts' -Text ': canary tampered/missing, mass activity burst, watcher buffer overflow/error, or an optional allowed-process policy violation. Each alert is logged in red, recorded in history as ALERT (with kind/details), written to Event Log, sent through the severity/quiet-hours dispatcher to the configured webhook/email channel (ADV-11), shown as a tray balloon and, in interactive mode, shown in a warning dialog. Alerts use a 60-second cooldown per kind/message.'
$body += Bullet -BoldPrefix 'Optional Defender quick scan' -Text ': the Protection Layers checkbox "Trigger Windows Defender quick scan on detection" runs Start-MpScan -ScanType QuickScan in a hidden background PowerShell process when Defender is available.'
$body += Bullet -BoldPrefix 'Optional allowed-process policy' -Text ': while the vault is open, processes whose executable is inside the vault drive or whose command line references the vault drive letter are compared against the allowed process list (default explorer.exe, powershell.exe, pwsh.exe; names with or without .exe or full paths accepted). The running SecureVault PowerShell process and system PIDs are ignored; unauthorized processes raise a ProcessPolicy alert.'
$body += Bullet -BoldPrefix 'Backup pause' -Text ': during an active backup, alerts are non-blocking and set a pause flag; Start-VaultBackup stops at the next checkpoint (start, before/after each source mirror, before/after manifest generation, before completion), throws, and the GUI reports that the backup was paused. AutoBackup starts the monitor with the profile settings, applies the same checkpoints, locks the vault and exits with code 5.'
$body += Body 'Settings are persisted per profile in the DPAPI-encrypted config: MonitorEnabled (default true), MonitorDefenderScan (default false), MonitorProcessPolicy (default false), MonitorAllowedProcesses (default explorer.exe, powershell.exe, pwsh.exe), MonitorBurstThreshold (default 20) and MonitorBurstWindowSeconds (default 10). Older configs without these fields load with those defaults. The monitor restarts when sources, global/per-source excludes, the active profile or the enable checkbox change, and its watchers/timer are disposed on FormClosed.'

$body += H2 'Notifications & Reporting (ADV-11)'
$body += Body 'The Notifications & Reporting panel (Section 8, $pnlNotify) configures webhook/email notification behavior and report defaults. Settings are stored per profile/vault in the DPAPI-encrypted config and older configs load with defaults (AlertMinSeverity Info, quiet hours off 22:00-07:00, email off with SMTP port 587 and SSL on, dead-man''s-switch off with 3 days, ReportFormat HTML, ReportIncludeTrendSummary true).'
$body += Bullet -BoldPrefix 'Templates' -Text ': EmailSubjectTemplate, EmailBodyTemplate, SlackTemplate, TeamsTemplate and DiscordTemplate are edited in the Notification Templates dialog (Restore Defaults resets them). Supported tokens are {Severity}, {Title}, {Message}, {Timestamp}, {Date}, {Time}, {Profile}, {Vault} and {Tool}; Expand-NotificationTemplate/New-NotificationTokens perform the replacement.'
$body += Bullet -BoldPrefix 'Webhook channels' -Text ': the WebhookUrl from Scheduled Auto-Backup is classified by Get-WebhookChannel (hooks.slack.com -> Slack; discord.com/discordapp.com -> Discord; Teams/Outlook/Office/Logic Apps webhook hosts -> Teams; anything else -> Generic). New-WebhookPayload sends channel-specific JSON: Slack { "text": ... }, Discord { "content": ..., "username": "SecureVault" }, Teams MessageCard with summary/title/text and severity themeColor (green/amber/red), Generic text/content/title/severity. Send-WebhookAlert posts with a 15-second timeout and logs success/failure.'
$body += Bullet -BoldPrefix 'SMTP email' -Text ': Email alerts use System.Net.Mail.SmtpClient with EmailSmtpServer, EmailSmtpPort (1-65535, default 587), EmailUseSsl (default true), EmailFrom, EmailTo (multiple addresses separated by commas or semicolons), optional EmailUsername and EmailPassword (stored only in the DPAPI-encrypted config). Send-EmailAlert validates From/To, disposes the message/client, and logs failures; Send Test Email uses the same path.'
$body += Bullet -BoldPrefix 'Severity and quiet hours' -Text ': Normalize-AlertSeverity maps Info/Warning/Critical. Send-SecureVaultAlert suppresses alerts below AlertMinSeverity and suppresses non-Critical webhook/email delivery during QuietHoursStart..QuietHoursEnd when QuietHoursEnabled is on (overnight ranges are supported and equal start/end disables the window). Critical alerts (including dead-man''s-switch) bypass quiet hours. Suppressions are logged.'
$body += Bullet -BoldPrefix 'Dead-man''s-switch' -Text ': when DeadManSwitchEnabled is on, Test-DeadMansSwitch/Invoke-DeadMansSwitchCheck check the latest successful (OK) backup against DeadManSwitchDays (1-365, default 3). Checks run at GUI startup (Invoke-StartupDeadManSwitchCheck), on a 15-minute WinForms timer and after auto-backup success/failure. An overdue result raises a Critical alert (log, Windows Event Log, audit Alert, ALERT history row, tray balloon, webhook/email through the dispatcher). Per-vault state in deadman_alert*.json records LastAlertAt and a compact yyyyMMddHHmmss LastAlertFor key to deduplicate; the state file is removed when backups are healthy again.'
$body += Bullet -BoldPrefix 'Trend summaries and reports' -Text ': Get-BackupTrendSummary aggregates the last 25 history rows (total runs, successful backups, warnings/errors, average/latest duration, changed files and size MB when recorded, oldest/latest date and a summary line). New-BackupReport -Format HTML|PDF|Both -IncludeTrend includes the Backup Trend Summary (ADV-11) table in HTML and the equivalent trend lines in PDF; PDF output uses the dependency-free multi-page writer New-SimplePdf (Helvetica text, ASCII-safe conversion, line wrapping). The HTML/PDF Report dialog offers format and trend options plus destination folder and writes HTML and/or PDF files with the same timestamped base name.'
$body += Bullet -BoldPrefix 'Storage' -Text ': config keys are AlertMinSeverity, QuietHoursEnabled, QuietHoursStart, QuietHoursEnd, EmailEnabled, EmailSmtpServer, EmailSmtpPort, EmailUseSsl, EmailFrom, EmailTo, EmailUsername, EmailPassword, EmailSubjectTemplate, EmailBodyTemplate, SlackTemplate, TeamsTemplate, DiscordTemplate, DeadManSwitchEnabled, DeadManSwitchDays, ReportFormat, ReportIncludeTrendSummary and WebhookUrl. Dead-man''s-switch dedupe state lives beside the vault history as deadman_alert*.json; report files are written only to the folder chosen in the export dialog.'

$body += H2 'Recovery Key'
$body += Body 'During vault creation, the recovery key export dialog is shown in a forced loop. The user cannot advance past this step without either exporting the key or explicitly clicking "Cancel" to accept the risk of permanent data loss. The key is a plain text file recommended to be stored on an offline USB drive kept separately from the PC. Immediately after export, SecureVault runs Test-VaultRecoveryKey to verify that a readable RecoveryPassword protector with a valid 48-digit key exists and logs the outcome (warning on failure). The Verify Recovery Key button in Protection Layers repeats the test while the vault is open and offers to add a missing protector.'

$body += H2 'Config Encryption'
$body += Body 'All settings are saved encrypted with DPAPI. Legacy plain-text config.json files from older versions are automatically detected, re-encrypted with DPAPI, and written back on first launch — the unencrypted copy is replaced immediately.'
$body += Code '%APPDATA%\SecureVaultTool\config.json   — DPAPI-encrypted'
$body += Code '%APPDATA%\SecureVaultTool\vaultpwd.dat  — DPAPI-encrypted'
$body += Code '%APPDATA%\SecureVaultTool\vault_hash.dat — DPAPI-encrypted'

# ══════════════════════════════════════════════════════════════════════════════
#  SECTION 6 — SCHEDULED / AUTO-BACKUP MODE
# ══════════════════════════════════════════════════════════════════════════════
$body += PageBreak
$body += H1 '6. Scheduled / Auto-Backup Mode'
$body += Body 'SecureVault supports multiple independent backup schedules via Windows Task Scheduler. Each schedule registers a separate task named SecureVaultAutoBackup_N. The task remembers the profile it was created under and invokes the script with -AutoBackup -ProfileName "<profile>", so each schedule loads its own DPAPI-encrypted config and saved password. Once a profile has multiple vaults or a non-primary vault is selected, the task is also pinned with -VaultName "<name>" -VaultId "<id>" (resolved id-first, then name; legacy tasks without vault arguments bind the primary vault). All auto-backup runs are completely silent — no GUI is shown.'
$body += Body 'The schedule list displays Profile and Vault columns showing which profile/vault each task will use (removed vaults show as Unknown vault).'

$body += H2 'Scheduler Configuration'
$sCols  = @('2268','6804')
$sRows  = TableHeaderRow -Headers @('Setting','Details') -Widths $sCols
$sRows += TableDataRow -Cells @('Intervals','Daily, every 2 days, every 3 days, Weekly') -Widths $sCols -Alt $false
$sRows += TableDataRow -Cells @('Run Time','Any time (e.g. 10:00, 20:00)') -Widths $sCols -Alt $true
$sRows += TableDataRow -Cells @('Multiple Schedules','Yes — unlimited (e.g. 10 am AND 8 pm)') -Widths $sCols -Alt $false
$sRows += TableDataRow -Cells @('StartWhenAvailable','Yes — Controlled by catch-up setting (default on): runs at next opportunity if PC was off via Task Scheduler StartWhenAvailable; disabled when catch-up is off') -Widths $sCols -Alt $true
$sRows += TableDataRow -Cells @('Execution Time Limit','2 hours') -Widths $sCols -Alt $false
$sRows += TableDataRow -Cells @('Multiple Instances','IgnoreNew — prevents overlapping runs') -Widths $sCols -Alt $true
$sRows += TableDataRow -Cells @('Run Level','Highest (Administrator)') -Widths $sCols -Alt $false
$sRows += TableDataRow -Cells @('Logon Type','Interactive (uses saved DPAPI password)') -Widths $sCols -Alt $true
$sRows += TableDataRow -Cells @('Post-backup verification','Optional "Verify after backup (SHA-256)" checkbox (VerifyAfterBackup, default off) — runs the full vault scrub after each scheduled backup') -Widths $sCols -Alt $false
$sRows += TableDataRow -Cells @('Ransomware monitor (ADV-03)','Runs during auto-backup with the profile monitor settings (canary watch, burst detection, optional allowed-process policy and Defender quick scan); pause checkpoints abort with exit code 5 and still lock the vault') -Widths $sCols -Alt $true
$sRows += TableDataRow -Cells @('Offsite copies (ADV-06)','After locking, uploads a retained offsite copy using the vault''s offsite settings (rotated folder/USB, S3 Object Lock or Azure immutable blob); skipped when post-backup verification failed or the provider is Disabled; failures become lock warnings') -Widths $sCols -Alt $false
$sRows += TableDataRow -Cells @('Audit trail (ADV-07)','Writes hash-chained audit events for scheduled open, backup, lock and verify outcomes plus aborts/failures (missing config/vault, canary/source-change/hash alerts, monitor pause, unlock failures, insufficient space, no sources and unexpected errors)') -Widths $sCols -Alt $true
$sRows += TableDataRow -Cells @('Vault scoping (ADV-04)','Pinned with -VaultName/-VaultId for multi-vault or non-primary vaults; resolves id first then name; missing pinned vault aborts with exit code 1 before mounting') -Widths $sCols -Alt $false
$sRows += TableDataRow -Cells @('GFS retention (ADV-10)','Per-vault GfsEnabled (default false), GfsDaily 7, GfsWeekly 4, GfsMonthly 12, GfsYearly 3; keeps the union of the newest KeepCount snapshots (1-20) and the latest snapshot in each daily/weekly (Monday-start)/monthly/yearly bucket; 0 disables a bucket; unrecognized snapshot folder names are always kept and reported') -Widths $sCols -Alt $true
$sRows += TableDataRow -Cells @('Missed-backup catch-up (ADV-10)','Per-vault CatchUpMissedBackups (default true). Tasks use Task Scheduler StartWhenAvailable. GUI startup checks missed runs (15-minute grace, NextRunTime/StartDate anchoring, CreatedAt suppression for new tasks), filters to the current profile/vault with catch-up enabled and runtime conditions met, and triggers catch-up; schedule_catchup.json prevents duplicate triggers for the same expected run. Not run in AutoBackup/SilentMode') -Widths $sCols -Alt $false
$sRows += TableDataRow -Cells @('AC power / network conditions (ADV-10)','Per-vault RunOnACPowerOnly (default false) and RequireNetwork (default false); applied when adding a schedule or via Apply Conditions; Task Scheduler battery settings and RunOnlyIfNetworkAvailable; AutoBackup rechecks at runtime even for manual/catch-up starts, logs Auto-backup skipped, records WARN audit and exits 0 when unmet') -Widths $sCols -Alt $true
$sRows += TableDataRow -Cells @('Bandwidth throttling (ADV-10)','Per-vault BandwidthLimitKBps (default 0 = unlimited, up to 1,048,576). Robocopy /IPG for the mirror (64 KB packet approximation, 1..60,000 ms); throttled stream/file copies preserve timestamps and read-only source attributes and clear read-only destinations before overwrite; applies to snapshots, single-file copies, secondary copies, rotated-folder offsite copies and S3/Azure HTTP uploads') -Widths $sCols -Alt $false
$sRows += TableDataRow -Cells @('Schedule warnings (ADV-10)','The schedule panel lists missed-backup warnings and conflict/overlap warnings across the next 14 days with a 30-minute overlap window: same-vault same-time = Conflict; same-vault or other-vault within the window = Overlap. Warnings also appear after adding a schedule and in the Protection Health Schedule layer/flag') -Widths $sCols -Alt $true
$sRows += TableDataRow -Cells @('Notifications & reports (ADV-11)','Webhook URL is classified as Slack/Discord/Teams/Generic with channel-specific JSON; EmailEnabled/SMTP fields send alerts through Send-SecureVaultAlert respecting AlertMinSeverity and QuietHours (Critical bypasses). DeadManSwitchEnabled/DeadManSwitchDays checks run at GUI startup, on a 15-minute timer and after auto-backup success/failure; ReportFormat/ReportIncludeTrendSummary are defaults for HTML/PDF/Both export') -Widths $sCols -Alt $false
$body  += Table -Rows $sRows -TotalWidth 9072
$body  += Spacer

$body += H2 'Advanced Scheduling & Retention (ADV-10)'
$body += Body 'The Scheduled Auto-Backup section includes an Advanced Retention & Scheduling block whose settings are stored per vault in the DPAPI-encrypted profile config. Defaults keep existing behavior: GFS off, missed-backup catch-up on, AC-only off, network-required off and no bandwidth limit.'
$body += Bullet -BoldPrefix 'Grandfather-Father-Son retention' -Text ': enable GFS and set Daily (0-365), Weekly (0-104), Monthly (0-120) and Yearly (0-50) counts. Get-VersionSnapshotRetention parses snapshot names vYYYYMMDD_HHMMSS and keeps the union of the newest KeepCount snapshots (clamped 1..20) plus the newest snapshot per day, per Monday-start week, per month and per year. Only snapshots absent from every bucket are pruned; unrecognized folder names are always preserved and reported. The retention policy summary, kept count and pruned count are written to the log.'
$body += Bullet -BoldPrefix 'Missed-backup detection and catch-up after boot' -Text ': new schedules use Task Scheduler StartWhenAvailable when CatchUpMissedBackups is enabled. On GUI startup Invoke-StartupMissedBackupCatchUp examines enabled schedules for the current profile (not in AutoBackup/SilentMode), detects misses from Task Scheduler missed counts or the expected run time anchored from NextRunTime, trigger StartDate or clock time with a 15-minute grace period, ignores runs predating a task CreatedAt/trigger StartDate, checks the vault catch-up setting and runtime AC/network conditions, and triggers one catch-up per missed expected run. schedule_catchup.json records task -> expected run timestamps; delete it to reset dedupe state. Get-MissedBackupReport exposes the same analysis for the UI and health layer.'
$body += Bullet -BoldPrefix 'AC-power and network conditions' -Text ': RunOnACPowerOnly prevents task starts on battery (Task Scheduler AllowStartIfOnBatteries/DontStopIfGoingOnBatteries left at default) and RequireNetwork sets RunOnlyIfNetworkAvailable. Register-BackupTask applies them to new tasks and Apply Conditions calls Update-BackupTaskConditions on all existing SecureVault schedules (through the helper ScheduleRegister UpdateExisting path when privilege separation is active). AutoBackup calls Test-RuntimeBackupConditions at runtime even for manual/Run Now/catch-up starts; when unmet it logs Auto-backup skipped: <reason>, writes a WARN Backup audit event and exits 0 without opening the vault.'
$body += Bullet -BoldPrefix 'Bandwidth throttling' -Text ': BandwidthLimitKBps (0..1,048,576, 0 = unlimited) is applied to the mirror with Robocopy /IPG:<ms> derived from a 64 KB packet assumption and to the version snapshot, single-file, secondary-copy, rotated-folder offsite and S3/Azure HTTP upload streams through Copy-StreamWithThrottle/Copy-FileWithThrottle. Throttled file copies preserve source timestamps and read-only attributes and clear read-only destination attributes before overwrite. The LOCK VAULT, auto-lock, FormClosing and scheduled auto-backup lock paths pass the limit into Lock-VaultVHD and offsite copies.'
$body += Bullet -BoldPrefix 'Schedule warnings' -Text ': Get-ScheduleOverlapWarnings projects enabled schedules across a 14-day horizon with a 30-minute overlap window: the same vault at the same time is a Conflict; the same vault or other tasks within the window are Overlap warnings. Get-MissedBackupReport adds missed-run warnings. Update-ScheduleList renders these in the schedule panel warning label, the Add Schedule result dialog includes them, and the Protection Health Schedule layer/flag surfaces missed runs and overlap/conflict warnings.'

$body += H2 'Auto-Backup Execution Sequence'
$body += Numbered -Text 'Load the DPAPI-encrypted config for the scheduled profile and resolve the pinned vault (-VaultId, then -VaultName, else primary) — abort with exit code 1 if the vault is missing'
$body += Numbered -Text 'Check RunOnACPowerOnly / RequireNetwork runtime conditions (ADV-10) - skip with a WARN log/audit entry and exit code 0 if unmet'
$body += Numbered -Text 'Verify canary files in all source directories — abort before mounting if a tracked canary is missing or tampered (exit code 2)'
$body += Numbered -Text 'Compare current source files against the saved baseline — abort before mounting if >=40% (minimum 5 files) of previously backed-up files were modified or deleted; new files/new source folders are additions (exit code 4)'
$body += Numbered -Text 'Start the continuous ransomware monitor with saved settings (canary watch, burst detection, optional allowed-process policy and Defender quick scan); backup pause checkpoints abort with exit code 5 and still lock the vault'
$body += Numbered -Text 'Compute SHA-256 hash of .vhd file and verify against stored baseline — abort if mismatch'
$body += Numbered -Text 'Mount VHD using diskpart scripting'
$body += Numbered -Text 'Unlock BitLocker using DPAPI-saved password (no user interaction required)'
$body += Numbered -Text 'Temporarily lift WORM deny-delete so the backup mirror can update'
$body += Numbered -Text 'Check available vault space against total source size — abort (and re-arm WORM on lock) if insufficient'
$body += Numbered -Text 'Run optional pre-backup PowerShell/batch script'
$body += Numbered -Text 'Execute Start-VaultBackup: snapshot -> Robocopy mirror (with /IPG when bandwidth-limited) -> SHA-256 manifest -> anomaly check -> prune using last-N or GFS retention'
$body += Numbered -Text 'Run optional post-backup PowerShell/batch script'
$body += Numbered -Text 'Replant canary files in source directories and refresh the source change baseline'
$body += Numbered -Text 'If "Verify after backup (SHA-256)" is enabled, run full vault verification (manifest + hash chain), record VERIFY or VERIFY-FAIL, and on failure send Event Log/webhook/email alerts (through the severity/quiet-hours dispatcher) and leave the existing secondary copy untouched'
$body += Numbered -Text 'Re-arm WORM deny-delete, lock BitLocker, and dismount VHD via the shared Lock-VaultVHD helper'
$body += Numbered -Text 'Verify Read-Only attribute was actually set on the .vhd file (Layer 2)'
$body += Numbered -Text 'Create VSS snapshot (Layer 3)'
$body += Numbered -Text 'Copy locked .vhd to secondary destination (Layer 5)'
$body += Numbered -Text 'Run the configured immutable offsite copy (ADV-06: rotated folder/USB, S3 Object Lock or Azure immutable blob) with retention; skipped when post-backup verification failed or the provider is Disabled; failures are reported as lock warnings'
$body += Numbered -Text 'Report any protection-layer warnings in the log, event log, and webhook message'
$body += Numbered -Text 'Append tamper-evident audit events for open, backup, lock and verification outcomes (and any abort/failure) to the hash-chained JSONL log and update its head anchor (ADV-07)'
$body += Numbered -Text 'Write result to Windows Event Log (Source: SecureVaultBackup, EventId: 1001)'
$body += Numbered -Text 'Send completion/failure alert through Send-SecureVaultAlert (webhook Slack/Teams/Discord/Generic and/or SMTP email, subject to minimum severity and quiet hours; Critical bypasses quiet hours)'
$body += Numbered -Text 'Run the dead-man''s-switch check when enabled (after success or failure), raising a Critical alert with dedupe state if no successful backup is recent enough'
$body += Numbered -Text 'Prune auto-backup log files older than 30 days'
$body += Body 'Exit codes: 0 success (including a runtime AC/network condition skip recorded as WARN), 1 error, 2 canary alert, 3 insufficient space, 4 source change alert, 5 ransomware monitor paused the run (vault locked), 6 integrity verification failed (vault still locked, secondary copy preserved).'
$body += Body 'Missed-backup catch-up after boot is a GUI-startup action (ADV-10), not an AutoBackup task: when the GUI starts, enabled schedules for the current profile are checked and missed runs whose vault has CatchUpMissedBackups enabled and runtime AC/network conditions met are triggered through Task Scheduler, deduplicated by schedule_catchup.json.'

$body += H2 'Auto-Backup Log Files'
$body += Body 'Each auto-backup run writes a timestamped log file:'
$body += Code '%APPDATA%\SecureVaultTool\AutoBackup_yyyyMMdd_HHmmss.log'
$body += Body 'Logs older than 30 days are automatically deleted on the next run to prevent unbounded disk usage.'

# ══════════════════════════════════════════════════════════════════════════════
#  SECTION 7 — RESTORE SYSTEM
# ══════════════════════════════════════════════════════════════════════════════
$body += PageBreak
$body += H1 '7. Restore System'
$body += Body 'SecureVault includes a full point-in-time file restore dialog, accessible while the vault is open.'

$body += H2 'Available Restore Points'
$body += Bullet -BoldPrefix 'Latest (Backup_Current)' -Text ' — The most recent full mirror of all protected files. Always up to date.'
$body += Bullet -BoldPrefix 'Version Snapshots' -Text ' — Timestamped delta snapshots listed newest-first. Each snapshot contains only the files that were changed or deleted in that run — the "old" versions before they were overwritten.'

$body += H2 'Restore Dialog Features (Restore 2.0)'
$body += Bullet -BoldPrefix 'Point selector:' -Text ' dropdown for Latest (Backup_Current) and version snapshots, newest first, labelled with date/time.'
$body += Bullet -BoldPrefix 'Search:' -Text ' filters the tree by file name, folder name, or relative path (case-insensitive) and shows "Matches: N of M files"; checked selections are preserved while searching.'
$body += Bullet -BoldPrefix 'Tree and preview:' -Text ' full recursive tree with per-file/per-folder checkboxes. Selecting a file shows its size, modified time and manifest SHA-256; common text/config/code types are previewed (up to 512 KB, first 12,000 characters) and common image types (PNG/JPG/BMP/GIF/ICO/TIF, up to 10 MB) are rendered in a thumbnail box. Folder selections show file count and total size.'
$body += Bullet -BoldPrefix 'Compare Points tab:' -Text ' choose any two restore points and click Compare to list Added, Removed and Changed files (with size in point A and B) plus an Added/Removed/Changed/Unchanged summary. Point states come from _manifest_before.json / _backup_manifest_sha256.json, with legacy snapshots reconstructed from _manifest_after.json plus stored old files.'
$body += Bullet -BoldPrefix 'Destination:' -Text ' restore to a chosen folder while preserving each file''s path relative to the backup root; empty folders are recreated too.'
$body += Bullet -BoldPrefix 'Original location:' -Text ' tick "Restore to original location (uses stored source path metadata)". _backup_sources.json written with each backup maps flattened source names back to their real paths on D:\, E:\ or any drive. Unmapped paths and .. traversal are rejected and logged; older restore points without metadata fail clearly for original-location restore and should be restored to a folder instead.'
$body += Bullet -BoldPrefix 'Conflict policy:' -Text ' If file exists offers Ask each time (Yes overwrite / No skip / Cancel abort), Overwrite all, Skip existing, or Keep both (rename) which writes "name (restored).ext", "name (restored 2).ext", etc.'
$body += Bullet -BoldPrefix 'Post-restore verification:' -Text ' "Verify after restore (SHA-256)" is on by default; each copied file is checked against the restore-point manifest hash (or source/destination hash if no manifest entry) and mismatches are logged and counted.'
$body += Bullet -BoldPrefix 'History and report:' -Text ' restores are logged as RESTORE or RESTORE-WARN with restored/skipped/failed/verified counts and duration, shown in the history list and HTML report.'
$body += Bullet -BoldPrefix 'Activity log:' -Text ' real-time restore log panel showing each file restored, skipped, failed or verified, plus a final summary.'

# ══════════════════════════════════════════════════════════════════════════════
#  SECTION 8 — ADDITIONAL FEATURES
# ══════════════════════════════════════════════════════════════════════════════
$body += PageBreak
$body += H1 '8. Additional Features'

$body += H2 'Multi-Profile Support'
$body += Body 'Multiple named vault profiles can be created (e.g. Work, Personal, ProjectX). Each profile maintains its own DPAPI-encrypted config file and saved password; the Default profile keeps the original config.json / vaultpwd.dat files. Switching profiles in the header dropdown saves the current profile first, then loads the new one. New profiles start from clean defaults instead of inheriting the current profile, the last active profile is restored on next launch, and re-entering an existing name in + simply switches to it.'
$body += Code 'Config per profile: %APPDATA%\SecureVaultTool\config_<ProfileName>.json'

$body += H2 'Multiple Vaults per Profile (ADV-04)'
$body += Body 'Each profile can hold a list of vaults. Every vault entry stores a stable id (primary vault = primary; added vaults = v_<8hex>), a unique name (1-60 characters using letters, numbers, spaces and _ . - ( ) + @ #), its .vhd path, mount letter and a complete settings snapshot (sources, global/per-source excludes, protection layers, scripts, webhook, monitor, verify-after-backup, WORM, authentication settings). The compact Vault dropdown and + / Rename / Remove buttons sit beside the Profile selector in Section 1.'
$body += Bullet -BoldPrefix 'Selecting a vault' -Text ': saves the current vault, applies the selected vault''s settings to the UI, and refreshes vault-scoped history, dashboard, schedules and 3-2-1 status (restarting the ransomware monitor if active).'
$body += Bullet -BoldPrefix 'Adding / renaming / removing' -Text ': adding creates an entry with defaults and an unused mount letter (naming the untouched first placeholder instead if present); renaming keeps the stable id so schedules keep working; removing deletes only the profile entry while the .vhd, history, hash, saved password and baseline remain on disk. At least one vault remains, and switching/adding/renaming/removing is blocked while a vault is open or a backup/lock is running.'
$body += Bullet -BoldPrefix 'Backward compatibility and storage scoping' -Text ': legacy single-vault configs load as primary / Main Vault and upgrade on first save. History, VHD hash, saved password and source baseline are scoped per vault (non-primary files append _<vaultId>); primary keeps the existing profile-scoped/legacy names. Schedules pin multi-vault tasks with -VaultName and -VaultId; the dashboard shows selected-vault position and tooltip, and the HTML report includes a Profile Vaults table with each vault''s name, path, letter, status, last backup and size.'

$body += H2 'USB Auto-Detection'
$body += Body 'A WMI event watcher (Win32_VolumeChangeEvent, EventType=2) monitors for newly inserted USB drives in the background. On USB insertion:'
$body += Bullet -Text 'If the secondary path field is empty, it is auto-filled with the USB drive letter'
$body += Bullet -Text 'If the vault is currently locked, a dialog offers to copy the vault to the USB as a secondary backup'

$body += H2 'Vault Health Check'
$body += Body 'Runs chkdsk /scan on the mounted vault drive via cmd to detect NTFS filesystem errors. Available from the tools menu while the vault is open. Reports pass/fail with recommendations.'

$body += H2 'Secure File Delete'
$body += Body 'Individual files are overwritten with zeros in 3 passes (DoD-style wipe) before deletion. The file stream is wrapped in a try/finally block to guarantee the handle is always closed even if an exception occurs during the wipe passes. For directories, cipher /w is used to wipe free space on the drive.'

$body += H2 'HTML/PDF Backup Report (ADV-11)'
$body += Body 'The HTML/PDF Report action opens an export dialog where you choose HTML, PDF or HTML + PDF (Both), tick or clear Include backup trend summary, and pick a destination folder; New-BackupReport writes the selected files with a shared timestamped base name. HTML output is a fully styled report and PDF output is generated by the dependency-free New-SimplePdf writer. The report covers:'
$body += Bullet -Text 'Optional Backup Trend Summary (ADV-11) table: summary, successful backups, warnings/errors, average/latest duration, average/latest changed files, average/latest size MB, history window'
$body += Bullet -Text 'Last 25 runs (backups, restores, verifications, restore drills, monitor ALERT rows) with status, file count, duration, destination and Details'
$body += Bullet -Text 'Latest verification, restore-drill, ransomware monitor alert, manifest-chain, tamper-evident audit log and protection health summaries (overall health, live state/encryption, last backup/verification/drill, flags, audit verification/event counts/last event/log and head paths)'
$body += Bullet -Text 'Active protection layer status (BitLocker, Read-Only, VSS, CFA, Secondary Copy, Offsite, Hash, Canary, Continuous Monitor, Tamper-evident audit log, Protection Health Layers table with exact reasons)'
$body += Bullet -Text 'Profile Vaults table with each vault''s name, VHD path, mount letter, status, last backup and size (plus selected-vault badges)'
$body += Bullet -Text 'Vault file path and current schedule status'
$body += Body 'The PDF report contains the generated time, vault/profile/format summary, trend summary, last 25 runs and protection/health sections as ASCII-safe Helvetica text across multiple pages. HTML output opens in the default browser after export; PDF files are saved to the selected folder only and the dialog shows the exported paths.'

$body += H2 'Pre/Post Backup Scripts'
$body += Body 'Custom PowerShell or batch scripts can be configured to run immediately before and after each backup in both GUI mode and auto-backup mode. Useful for:'
$body += Bullet -Text 'Stopping/starting database services before backup'
$body += Bullet -Text 'Flushing application caches'
$body += Bullet -Text 'Sending custom notifications to internal systems'
$body += Bullet -Text 'Triggering post-backup integrity checks'

$body += H2 'Webhook & Email Alerts (ADV-11)'
$body += Body 'A webhook URL and/or SMTP email settings receive real-time backup, failure, ransomware-monitor and dead-man''s-switch notifications. The webhook channel is auto-detected from the URL and sent channel-specific JSON: Slack uses { "text": ... }, Discord uses { "content": ..., "username": "SecureVault" }, Teams uses a MessageCard with summary/title/text and a severity themeColor, and generic endpoints receive text/content/title/severity. Email uses System.Net.Mail.SmtpClient with configurable server, port, SSL, From, To (multiple recipients) and credentials (password stored only in the DPAPI-encrypted config). Send-SecureVaultAlert applies the configured minimum severity (Info/Warning/Critical) and quiet hours (Critical bypasses quiet hours) before delivering; suppressed deliveries are logged.'
$body += Body 'The Notifications & Reporting panel in Section 8 contains the severity, quiet-hours From/To, email/SMTP, dead-man''s-switch and report-format controls, plus Notification Templates... (configurable templates/tokens for email subject/body, Slack, Teams and Discord) and Send Test Email. Templates support {Severity}, {Title}, {Message}, {Timestamp}, {Date}, {Time}, {Profile}, {Vault} and {Tool}.'
$body += Bullet -BoldPrefix 'Dead-man''s-switch' -Text ': when enabled, checks the latest successful backup against DeadManSwitchDays at GUI startup, on a 15-minute timer and after auto-backup success/failure. An overdue result raises a Critical alert (log, Event Log, audit Alert, ALERT history row, tray balloon, webhook/email) deduplicated per vault in deadman_alert*.json using a compact yyyyMMddHHmmss key; the state file is removed when a new successful backup arrives.'
$body += Bullet -BoldPrefix 'Reports' -Text ': HTML/PDF/Both export via New-BackupReport and the HTML/PDF Report dialog, with optional backup trend summary (Get-BackupTrendSummary aggregates the last 25 history rows: successful backups, warnings/errors, average/latest duration, changed files, size MB, history window). PDF output is dependency-free (New-SimplePdf) and ASCII-safe.'
$body += Code 'Slack:   { "text": "..." }'
$body += Code 'Discord: { "content": "...", "username": "SecureVault" }'
$body += Code 'Teams:   { "@type": "MessageCard", "themeColor": "...", "summary": "...", "title": "...", "text": "..." }'
$body += Code 'Generic: { "text": "...", "content": "...", "title": "...", "severity": "..." }'

$body += H2 'Vault Size Suggestion'
$body += Body 'Scans all configured source paths, totals their size, and recommends a vault size of 2.5× the total source data. This accommodates the live mirror (1×) plus multiple version snapshots with room to grow.'

$body += H2 'System Tray Integration'
$body += Body 'The tool minimises to the system tray when the window is closed. A balloon tip notifies the user. The tray tooltip shows a compact health line (overall status, live state, last backup and flag count, trimmed to 63 characters). The right-click menu provides Show SecureVault, Show Protection Health, Refresh Health, a live protection header/summary with visible flags, a Layer details submenu listing every layer/status/reason, quick actions (Open + Backup, Open Vault, Lock Vault Now, Verify Vault, Restore Files, Restore Drill, Export Recovery Key), About and Exit. The menu refreshes whenever it opens and disables actions that require an open/locked vault or conflict with a running backup.'

$body += H2 'Immutable Offsite Copies (ADV-06)'
$body += Body 'The Immutable Offsite Copies panel in Section 4 copies the locked encrypted vault offsite after each lock with retention, so the third 3-2-1 copy survives ransomware or disaster on the primary machine. Choose Disabled, Rotated USB / folder, S3-compatible Object Lock or Azure immutable blob. Save Settings stores the values per vault in the DPAPI-encrypted profile config, Validate Config checks them without uploading, and Copy Locked Vault Now performs an immediate copy while the vault is locked.'
$body += Bullet -BoldPrefix 'Rotated copies' -Text ' are read-only files named <Vault>_Offsite_0001_<yyyyMMdd_HHmmss>.vhd with monotonic copy numbers recovered from existing files if the status file is lost.'
$body += Bullet -BoldPrefix 'S3 Object Lock' -Text ' signs PutObject with AWS Signature V4 and sends x-amz-object-lock-mode (COMPLIANCE/GOVERNANCE) and x-amz-object-lock-retain-until-date.'
$body += Bullet -BoldPrefix 'Azure immutable blob' -Text ' uses Put Blob with x-ms-immutability-policy-mode: locked and x-ms-immutability-policy-until-date against a container SAS URL.'
$body += Bullet -BoldPrefix 'Retention and status' -Text ': Retention days sets the cloud lock duration and the minimum folder-copy age before pruning; Keep last always protects the newest N copies (older copies are pruned only when both beyond N and older than Retention days; 0 days prunes by count only). Offsite status, policy and target appear in the offsite panel, the 3-2-1 panel and the HTML report.'

$body += H2 'Tamper-Evident Audit Log (ADV-07)'
$body += Body 'The Tamper-Evident Audit Log panel in Section 8 shows the selected vault''s audit status line (verification state, entry count, last event, event counts) with a tooltip containing the full verification message plus log and head-anchor paths. Verify Audit Log recomputes the hash chain and head anchor; Export Audit Log saves CSV, JSON or JSONL through a Save dialog. The status refreshes after every audit write, when switching vaults or profiles, and on startup.'
$body += Bullet -BoldPrefix 'What is recorded' -Text ': Create, Open, Backup, Lock, Restore, Alert, Verify and Repair results (OK/WARN/FAIL/ABORT/ALERT), including failures and aborts in GUI actions and scheduled auto-backup. A failed audit write never blocks a vault action; it is logged as a warning.'
$body += Bullet -BoldPrefix 'How tampering is detected' -Text ': each JSONL entry stores Seq, Timestamp, Event, Result, Profile, VaultId, VaultName, Actor, Machine, Details, PrevHash and Hash (SHA-256 over the canonical fields). The first entry links to GENESIS and the sidecar .head.json anchor records the latest count/sequence/hash. Verification catches edits, reorders, middle deletions, tail truncation/deletion, missing log/head, corrupt anchors, malformed JSON and empty logs; new writes are refused while an existing log/head fails verification.'
$body += Bullet -BoldPrefix 'Export and report' -Text ': CSV has one header row plus entry rows; JSON wraps ExportedAt, LogPath, Verification, EntryCount and Entries; JSONL writes raw entries. Tampered logs export with an explicit warning and invalid verification block. Details are redacted (URL query strings and key=value secrets) before storage. The HTML report adds a Protection Layers audit row and an Audit Log (ADV-07) table.'
$body += Bullet -BoldPrefix 'Storage' -Text ': %APPDATA%\SecureVaultTool\audit_log.jsonl (Default primary), audit_log_<profile>.jsonl (named profiles) and audit_log_<profile>_<vaultId>.jsonl for non-primary vaults; head anchors use .head.json. Legacy one-vault files migrate to the profile-scoped primary names on first save.'

$body += H2 'Protection Health Dashboard (ADV-08)'
$body += Body 'The PROTECTION HEALTH card at the top of the scrollable area shows the selected vault''s overall status (PROTECTED, ATTENTION or AT RISK with OK/warning/error counts), live vault state and encryption status, last backup/verification/restore drill timeline, flags and a 13-layer table with exact failure reasons. Click Refresh to recompute it immediately; the panel, tray summary and layer list also refresh after backup, open, lock, verify, restore, restore drill, recovery-key export, on startup and when the tray menu opens.'
$body += Bullet -BoldPrefix 'Flags and thresholds' -Text ': backups older than 7 days or with no successful backup are stale; the latest failed backup attempt is shown with its error detail; a missing RecoveryPassword protector while open or no recorded recovery-key export raises Missing recovery key; failed/missed/disabled scheduled tasks and non-success last-run results (with hex code) raise Schedule failed.'
$body += Bullet -BoldPrefix 'Tray actions and reporting' -Text ': the tray menu shows the live status header, summary, visible flags, Layer details submenu and quick actions Open + Backup, Open Vault, Lock Vault Now, Verify Vault, Restore Files, Restore Drill and Export Recovery Key. The HTML report adds Protection Health (ADV-08) and Protection Health Layers tables. RecoveryKeyExportedAt and RecoveryKeyVerifiedAt are stored per vault in the DPAPI profile config.'

$body += H2 'Signed Installer, Updates & Privilege Separation (ADV-09)'
$body += Body 'Version 2.0.0 is shown in the window title, the header version label, the startup activity log and the About SecureVault Backup dialog (click the version label or tray menu). The dialog shows the version, build date, publisher, developer, current privilege mode, helper status, release notes and the signed Check for Updates / Download Update actions.'
$body += Bullet -BoldPrefix 'Installer build (Build-Installer.ps1):' -Text ' packages SecureVaultBackup.ps1, SecureVault.Helper.ps1, Launch_SecureVault.bat, installer/uninstaller scripts, docs and the compiled InstallerStub.cs bootstrapper into SecureVaultBackup-Setup-<version>.exe plus a .sha256.txt sidecar. Supports -PfxPath/-PfxPassword, -CertificateThumbprint, -TimestampServer, -RequireSignature and -SkipSign (local unsigned tests only).'
$body += Bullet -BoldPrefix 'Install and uninstall:' -Text ' the setup EXE accepts /silent, /allusers, /uninstall and /dir=<path>. Install-SecureVault.ps1 installs per-user under %LOCALAPPDATA%\SecureVaultBackup by default (HKCU Uninstall\SecureVaultBackup entry, Start Menu and Desktop shortcuts, install-manifest.json) and supports -AllUsers (Administrator, %ProgramFiles%\SecureVaultBackup, HKLM/common shortcuts). Uninstall_SecureVault.ps1 removes shortcuts, the registry entry and program files while preserving %APPDATA%\SecureVaultTool and %LOCALAPPDATA%\SecureVaultTool user data unless -RemoveUserData is passed.'
$body += Bullet -BoldPrefix 'Signed update manifest:' -Text ' New-SignedUpdateManifest.ps1 creates latest.json (Version, Channel, Url, Sha256, Size, Published, Notes) and RSA-SHA256 signs the canonical field text with a private-key XML, PFX or certificate thumbprint, optionally exporting the public key XML. The app pins its public key in $script:UpdatePublicKeyXml and its feed in $script:UpdateFeedUrl (placeholder by default).'
$body += Bullet -BoldPrefix 'Update check:' -Text ' Check for Updates fetches the manifest over HTTPS (HTTP is allowed only for loopback localhost/127.0.0.1/::1 testing), rejects responses over 256 KB, verifies the RSA signature against the pinned key, validates version, URL scheme/host, SHA-256, size and field lengths, and compares versions numerically.'
$body += Bullet -BoldPrefix 'Verified download:' -Text ' Download Update only runs for a newer valid manifest. It downloads to %LOCALAPPDATA%\SecureVaultTool\updates with max-size enforcement, checks actual byte length and SHA-256, requires Authenticode status Valid (plus optional pinned signer thumbprint), moves the installer into place only after all checks pass (failed .part files are deleted), and Start-UpdateInstaller launches it after confirmation.'
$body += Bullet -BoldPrefix 'Least-privilege GUI and narrow helper:' -Text ' Launch_SecureVault.bat and installed shortcuts pass -PrivilegeSeparation (or set SECUREVAULT_PRIVILEGE_SEPARATION=1), so the GUI runs as the signed-in user. Privileged disk, BitLocker, VSS, read-only, WORM, CFA and Task Scheduler operations are sent through Invoke-PrivilegedHelper to SecureVault.Helper.ps1. On the first privileged operation the non-elevated GUI starts the helper once with UAC in persistent session mode (-Persistent, -SessionId <32hex>, -ParentProcessId <gui-pid>, -BaseDir <helper-dir>) and reuses that elevated process for the rest of the GUI session, so normal actions such as Open/Close vault show one UAC confirmation instead of one per privileged call. The session helper stops on a stop sentinel at GUI close, exits automatically when the parent GUI process ends, and is restarted only if it dies unexpectedly. The already-elevated GUI uses the one-shot helper path without any session. The helper accepts only 18 named operations (Ping, Diskpart, ReadOnly, BitLockerStatus, BitLockerEnable, BitLockerUnlock, BitLockerLock, BitLockerRecoveryKey, BitLockerChangePassword, BitLockerSmartcardAdd, BitLockerSmartcardRemove, ShadowCopy, CfaEnable, CfaAllowAttrib, WormSet, ScheduleRegister, ScheduleUnregister, ScheduleStart) via SecureVaultHelper/1 JSON files in %LOCALAPPDATA%\SecureVaultTool\helper. One-shot files use strict req_<32hex>.json / resp_<32hex>.json names; session files use req_<session32hex>_<32hex>.json / resp_<session32hex>_<32hex>.json with matching ids, a 64 KB limit and validated drive letters, paths, diskpart scripts and task fields. Responses are written atomically; arbitrary commands are rejected and passwords are never echoed. Launch_SecureVault.bat --elevated starts the whole GUI as Administrator; missing helper/disabled separation falls back to the legacy elevated path and is shown as a warning in the header and About dialog.'
$body += Bullet -BoldPrefix 'Impact on other features:' -Text ' smartcard protector listing/removal and health-dashboard BitLocker queries also use the reused helper session when privilege separation is active; the helper is optional when the whole GUI is run elevated.'

$body += H2 'Resize an Existing Vault (Offline)'
$body += Body 'SecureVault vaults are fixed-size .vhd files, so they do not auto-grow. The Resize Vault... button (shown in Attach Existing Vault mode only) opens Show-ResizeVaultDialog and grows an existing locked/offline vault in place without losing backup data. The dialog provides quick 5/6/8/10/12/15/20 GB preset buttons that write the equivalent MB value into an editable New total size (MB) box, so users can either pick a preset or adjust the MB value before continuing. Presets at or below the current size are disabled, and a live preview shows the new size in MB/GB plus the extra disk space needed (growth + 256 MB safety buffer). The target must be larger than the current VHD file size and cannot exceed 2,097,152 MB (2 TB).'
$body += Bullet -BoldPrefix 'Pre-flight validation:' -Text ' Test-VaultResizeRequest validates the .vhd path (existing file, .vhd extension, no quotes/CR/LF), target range and growth, computes the size delta and requires that much free space plus a 256 MB safety buffer on the vault drive. The UI blocks resize while the vault is open/mounted, a backup/lock is running or the selected Mount Letter is already in use. Resize-VaultVHD also rejects an attached disk and holds an exclusive read probe on the file so an open handle blocks the operation before attributes change.'
$body += Bullet -BoldPrefix 'Resize sequence:' -Text ' preserve the original READ-ONLY state and clear it, run detached diskpart (select vdisk file=... / expand vdisk maximum=<MB>), verify the file grew, attach via Mount-VaultVHD on the selected temporary letter, call Unlock-VaultBitLocker when encrypted, wait for the drive path, run diskpart on partition 1 (select partition 1 / extend), and dismount/re-lock with Dismount-VaultVHD -SkipHashUpdate so the hash is refreshed once after the new geometry is final.'
$body += Bullet -BoldPrefix 'Cleanup and integrity:' -Text ' on failure SecureVault attempts to lock/detach the vault (falling back to a raw detach vdisk when needed), restores the original READ-ONLY attribute, refreshes the VHD SHA-256 baseline when the file was touched, and reports the error. A READ-ONLY restore failure on success is returned as a warning. If unlock fails after expand, the message explains the VHD is expanded but partition 1 is not yet extended and suggests retrying with a slightly larger target (for example current + 1 MB) or extending in Disk Management.'
$body += Bullet -BoldPrefix 'UI, config and audit:' -Text ' on success the vault entry''s stored SizeMB is updated, the Size (MB) field is refreshed, config is saved, vault-related views/dashboard refresh, and a Resize audit event is written (OK, WARN for read-only restore warning, or FAIL). Audit summaries count Resize events alongside the other event types.'
$body += Bullet -BoldPrefix 'Privilege helper allowlist:' -Text ' the existing 18-operation helper set is unchanged. SecureVault.Helper.ps1 Test-HelperDiskpartScript now accepts expand vdisk maximum=<n> with a safe numeric range of 1..2097152 (length + int64 TryParse checks), extend and extend filesystem, in addition to the existing select/attach/create/format/assign/attributes commands; unknown or malformed commands are still rejected.'

$body += H2 'Built-in User Guide (README Reader)'
$body += Body 'The header User Guide button opens a read-only, resizable dark-themed reader for README.md located next to SecureVaultBackup.ps1. ConvertFrom-ReadmeMarkdown parses headings, paragraphs, bullets, numbered steps, blockquotes, tables, code fences and rules (joining wrapped lines and indented list continuations), and Add-ReadmeBlocks renders them into a RichTextBox with theme fonts, colours, inline bold/code formatting and bullet/table styling.'
$body += Bullet -BoldPrefix 'Jump to section' -Text ': a dropdown lists every README heading with indentation; selecting one scrolls the reader to that heading.'
$body += Bullet -BoldPrefix 'Find / Find Next' -Text ': search is case-insensitive and supports Enter, the Find Next button and F3, wrapping from the end back to the top and reporting no matches in the status line.'
$body += Bullet -BoldPrefix 'Top / Open in Notepad' -Text ': Top jumps back to the start of the guide; Open in Notepad opens README.md externally for copying or printing.'
$body += Bullet -BoldPrefix 'Missing or unreadable README' -Text ': the dialog shows a clear message explaining that README.md must stay in the application folder instead of showing an empty window.'

$body += H2 'Auto-Lock on Close'
$body += Body 'If the vault is mounted (open) when the application window is closed, a Yes/No/Cancel dialog prompts to lock and dismount the vault first — preventing accidental exposure.'
$body += Body 'Separately, the optional Stronger Authentication auto-lock timeout (AutoLockMinutes) locks an open vault after it has stayed open for the configured number of minutes (see Section 5).'

# ══════════════════════════════════════════════════════════════════════════════
#  SECTION 9 — REQUIREMENTS & SETUP
# ══════════════════════════════════════════════════════════════════════════════
$body += PageBreak
$body += H1 '9. Requirements & Setup'

$body += H2 'System Requirements'
$rCols  = @('2500','6572')
$rRows  = TableHeaderRow -Headers @('Requirement','Details') -Widths $rCols
$rRows += TableDataRow -Cells @('Operating System','Windows 10 or Windows 11') -Widths $rCols -Alt $false
$rRows += TableDataRow -Cells @('PowerShell','5.1 or later (pre-installed on all modern Windows)') -Widths $rCols -Alt $true
$rRows += TableDataRow -Cells @('Privileges','Least privilege by default; Administrator account required for diskpart, BitLocker, VSS, CFA via a helper session with one UAC prompt per GUI run') -Widths $rCols -Alt $false
$rRows += TableDataRow -Cells @('BitLocker','Windows Pro, Enterprise, or Education (Home can run without encryption)') -Widths $rCols -Alt $true
$rRows += TableDataRow -Cells @('VHD Support','Built-in on all Windows 10/11 editions') -Widths $rCols -Alt $false
$rRows += TableDataRow -Cells @('Windows Defender','Required for Controlled Folder Access (Layer 4)') -Widths $rCols -Alt $true
$rRows += TableDataRow -Cells @('External Dependencies','None — pure PowerShell + built-in Windows tools') -Widths $rCols -Alt $false
$body  += Table -Rows $rRows -TotalWidth 9072
$body  += Spacer

$body += H2 'How to Run'
$body += Body 'Option A (recommended - least privilege):'
$body += Code 'Double-click Launch_SecureVault.bat (or the installed Start Menu / Desktop shortcut)'
$body += Body 'This runs the GUI as the signed-in user (-PrivilegeSeparation) and routes privileged disk/BitLocker/VSS/CFA/WORM/schedule operations through the narrow allowlisted SecureVault.Helper.ps1. The first privileged action prompts for UAC once and the elevated helper is reused for the rest of the GUI session. Run Launch_SecureVault.bat --elevated to start the whole GUI as Administrator instead.'
$body += Spacer
$body += Body 'Option B (PowerShell direct):'
$body += Code 'powershell -ExecutionPolicy Bypass -File SecureVaultBackup.ps1'
$body += Spacer
$body += Body 'Option C (auto-backup / Task Scheduler mode):'
$body += Code 'powershell -ExecutionPolicy Bypass -WindowStyle Hidden -NonInteractive -File SecureVaultBackup.ps1 -AutoBackup [-ProfileName "Work"] [-VaultName "Archive" -VaultId "v_1a2b3c4d"]'
$body += Body 'If -ProfileName is omitted (for example in a legacy scheduled task), the Default profile is used. Auto-backup resolves -VaultId first (rename-safe), then -VaultName, and falls back to the primary vault for legacy tasks without vault arguments. A task pinned to a missing vault aborts with exit code 1 before opening the vault.'

$body += H2 'Install, Update and Uninstall (ADV-09)'
$body += Body 'Build a release setup executable with:'
$body += Code 'powershell -ExecutionPolicy Bypass -File Build-Installer.ps1 [-PfxPath cert.pfx -PfxPassword <pwd> | -CertificateThumbprint <thumb>] [-TimestampServer <url>] [-RequireSignature]'
$body += Body 'Output is SecureVaultBackup-Setup-<version>.exe plus a .sha256.txt sidecar. Install silently with SecureVaultBackup-Setup-<version>.exe /silent (add /allusers for an all-users install or /dir=<path> for a custom folder); uninstall from Windows Apps / Control Panel or run the setup EXE with /uninstall. Generate a signed update manifest for your HTTPS feed with New-SignedUpdateManifest.ps1 and replace the placeholder $script:UpdateFeedUrl and pinned $script:UpdatePublicKeyXml in SecureVaultBackup.ps1 before publishing.'
$body += Spacer

$body += H2 'First-Time Setup Workflow'
$body += Numbered -Text 'Select "Create New Vault" — choose a .vhd path, size (MB), drive letter, and vault label'
$body += Numbered -Text 'Enable BitLocker encryption and set a strong password meeting all requirements'
$body += Numbered -Text 'Export the recovery key to an offline USB drive (mandatory prompt); setup then verifies the recovery-key protector automatically'
$body += Numbered -Text 'Add source folders/files in Section (3) — supports drag-and-drop from Explorer'
$body += Numbered -Text 'Configure protection layers in Section (4) (read-only, VSS, CFA, secondary copy path), optionally the Immutable Offsite Copies panel (provider, target, retention days, keep last) and the Stronger Authentication block (rotation days, Windows Hello, auto-lock)'
$body += Numbered -Text 'Click OPEN + BACKUP to run the first full backup'
$body += Numbered -Text 'Click LOCK VAULT when done — all protection layers are applied automatically'
$body += Numbered -Text '(Optional) Set up a schedule in Section (5) for fully automatic unattended backups'

$body += H2 'File Locations'
$fCols  = @('3500','5572')
$fRows  = TableHeaderRow -Headers @('File','Purpose') -Widths $fCols
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\config.json','Default profile settings including Vaults (per-vault paths, excluded patterns, monitor, authentication and recovery-key export/verification timestamp fields, advanced scheduling/retention fields GfsEnabled/GfsDaily/GfsWeekly/GfsMonthly/GfsYearly/CatchUpMissedBackups/RunOnACPowerOnly/RequireNetwork/BandwidthLimitKBps, and notification/reporting fields AlertMinSeverity/QuietHours*/Email*/SlackTemplate/TeamsTemplate/DiscordTemplate/DeadManSwitchEnabled/DeadManSwitchDays/ReportFormat/ReportIncludeTrendSummary/WebhookUrl) - DPAPI-encrypted') -Widths $fCols -Alt $false
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\config_<profile>.json','Named profile settings, same vault-list format — DPAPI-encrypted') -Widths $fCols -Alt $true
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\vaultpwd.dat','Saved password for the primary vault (Default/named profile keeps vaultpwd_<profile>.dat) — DPAPI-encrypted') -Widths $fCols -Alt $false
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\vaultpwd_<profile>_<vaultId>.dat','Saved password for a non-primary vault — DPAPI-encrypted') -Widths $fCols -Alt $true
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\backup_history*.json','Per-vault last 25 run records (backup, restore, verify, restore drill, ALERT) with status and details; non-primary files append _<vaultId>') -Widths $fCols -Alt $false
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\vault_hash*.dat','Per-vault VHD integrity hash baseline — DPAPI-encrypted') -Widths $fCols -Alt $true
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\source_baseline*.json','Per-vault pre-open source change baseline (size + LastWriteTimeUtc)') -Widths $fCols -Alt $false
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\profiles.json','Saved profile names and last active profile') -Widths $fCols -Alt $false
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\offsite_status*.json','Per-vault offsite status (next/last copy number, last success/error, target, retain-until, copy history); SAS query strings stripped') -Widths $fCols -Alt $true
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\audit_log*.jsonl','Per-vault append-only JSONL audit log (Seq, Timestamp, Event, Result, Profile, VaultId, VaultName, Actor, Machine, Details, PrevHash, Hash); legacy one-vault configs use audit_log.jsonl') -Widths $fCols -Alt $false
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\audit_log*.head.json','Audit head anchor (Count, LastSeq, LastHash, UpdatedAt) used to detect tail truncation/deletion and missing/corrupt anchors') -Widths $fCols -Alt $true
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\schedule_catchup.json','Missed-backup catch-up dedupe state: task name mapped to the last expected run timestamp triggered (delete to reset)') -Widths $fCols -Alt $false
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\deadman_alert*.json','Per-vault dead-man''s-switch dedupe state (LastAlertAt, compact LastAlertFor key); created on a Critical alert and removed when backups are healthy again') -Widths $fCols -Alt $true
$fRows += TableDataRow -Cells @('%LOCALAPPDATA%\SecureVaultTool\helper\','Privileged helper request/response JSON files (req_/resp_<32hex>.json) with matching ids, deleted after each request') -Widths $fCols -Alt $false
$fRows += TableDataRow -Cells @('%LOCALAPPDATA%\SecureVaultTool\updates\','Verified update installer downloads and temporary .part files (failed downloads deleted)') -Widths $fCols -Alt $true
$fRows += TableDataRow -Cells @('%LOCALAPPDATA%\SecureVaultBackup\ or %ProgramFiles%\SecureVaultBackup\','Installed application files, launcher, helper and install-manifest.json (per-user or -AllUsers); shortcuts start with -PrivilegeSeparation') -Widths $fCols -Alt $false
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\AutoBackup_*.log','Per-run auto-backup logs (30-day retention)') -Widths $fCols -Alt $true
$fRows += TableDataRow -Cells @('Vault:\Backup_Current\_backup_sources.json','Original source path metadata for correct original-location restore') -Widths $fCols -Alt $false
$fRows += TableDataRow -Cells @('Vault:\Backup_Current\_backup_manifest_sha256.json','SHA-256 manifest of every backed-up file') -Widths $fCols -Alt $true
$fRows += TableDataRow -Cells @('Vault:\Backup_Integrity\manifest_chain.json','Hash-chained manifest history (backup and verification entries)') -Widths $fCols -Alt $false
$body  += Table -Rows $fRows -TotalWidth 9072

# ══════════════════════════════════════════════════════════════════════════════
#  SECTION 10 — TECHNICAL REFERENCE
# ══════════════════════════════════════════════════════════════════════════════
$body += PageBreak
$body += H1 '10. Technical Reference'

$body += H2 'Core Functions'
$fnCols  = @('2800','6272')
$fnRows  = TableHeaderRow -Headers @('Function','Description') -Widths $fnCols

$functions = @(
    @('Invoke-DiskpartScript',     'Runs diskpart with a unique temp script file and cleans it up in finally; returns exit code and output'),
    @('Test-VaultDiskAttached',    'Checks whether a specific .vhd is currently attached using Get-Disk location'),
    @('Test-DriveLetterInUse',     'Prechecks whether a drive letter is already assigned before create/mount'),
    @('Test-VaultVolumeAssigned', 'Checks whether a drive letter is assigned to the specified vault even while the BitLocker volume is still locked (partition-to-disk location check)'),
    @('Wait-VaultDrivePath',      'Waits for the unlocked drive filesystem path (e.g. W:\) to become accessible after BitLocker unlock or before backup'),
    @('New-VaultVHD',             'Validates path/letter, creates fixed VHD via diskpart, verifies the new drive letter and volume label, cleans up only this attempt on failure'),
    @('Mount-VaultVHD',           'Idempotently attaches an existing VHD, clears read-only attribute, skips already-done attach/assign, accepts a locked BitLocker volume with its letter assigned, and reports a clear error if the vault is attached on another letter'),
    @('Dismount-VaultVHD',        'Locks BitLocker (skips if unencrypted), detaches VHD, verifies detach and throws if still attached; safe when already offline; -SkipHashUpdate defers the hash refresh to the caller (used by Resize-VaultVHD)'),
    @('Get-VaultVHDCurrentSizeMB', 'Returns the current .vhd file size in whole MB (floor) for resize planning'),
    @('Test-VaultResizeRequest',  'Validates a resize request: .vhd path/existence/quotes, target > current size, target <= 2,097,152 MB (2 TB), computes delta and checks free space + 256 MB buffer; returns plan or error'),
    @('Resize-VaultVHD',          'Offline fixed-VHD grow: rejects attached/open/in-use vault and in-use letter, preserves/clears READ-ONLY, expands detached VHD via diskpart, mounts/unlocks BitLocker, extends partition 1, re-locks/detaches, restores READ-ONLY, refreshes VHD hash once, audits Resize OK/WARN/FAIL and cleans up on failure'),
    @('Show-ResizeVaultDialog',   'Resize target-size dialog: quick 5/6/8/10/12/15/20 GB preset buttons fill the editable MB text box, live MB/GB + extra-space preview, disables presets at/below current size, validates numeric/range on Continue and returns the chosen MB or null on cancel'),
    @('Enable-VaultBitLocker',    'Enables BitLocker XtsAes256 with password protector; returns $true/$false so create can warn instead of claiming clean success'),
    @('Start-VaultBackup',        'Full backup pipeline: throttled version snapshot -> Robocopy /MIR (with global + per-source /XF /XD excludes, optional /IPG bandwidth limit) -> _backup_sources.json metadata -> SHA-256 manifest + manifest-chain append -> anomaly check -> prune using last-N or GFS retention (ADV-10)'),
    @('Enable-VaultBitLocker',    'Formats the mounted VHD with BitLocker AES-256, sets password and recovery key protectors'),
    @('Unlock-VaultBitLocker',    'Shows styled password dialog (up to 3 attempts), supports DPAPI pre-fill of saved password'),
    @('Save-VaultPassword',       'DPAPI-encrypts the vault password and writes to vaultpwd.dat'),
    @('Load-VaultPassword',       'DPAPI-decrypts and returns the saved vault password'),
    @('Save-Config',              'Serialises all UI settings to JSON, DPAPI-encrypts, writes to config.json'),
    @('Load-Config',              'Reads config.json (DPAPI or legacy plain JSON), populates UI controls, auto-migrates plain JSON to DPAPI'),
    @('Save-VhdHash',             'Computes SHA-256 of the .vhd file, DPAPI-encrypts with timestamp, stores in vault_hash.dat'),
    @('Test-VhdHash',             'Reads stored hash, recomputes current hash, returns $true if match, $false on mismatch'),
    @('Test-BackupAnomaly',       'Compares current SHA-256 manifest against previous; warns if >40% of previously backed-up files were modified/deleted; new additions are ignored and hashes that reappear under new paths are paired as moves'),
    @('Get-StringSha256',         'Returns uppercase SHA-256 hash of a UTF-8 string (used for manifest-chain links)'),
    @('Get-ManifestChainPath',    'Returns <Drive>:\Backup_Integrity\manifest_chain.json'),
    @('Add-ManifestChainEntry',   'Appends a hash-chained entry (PrevHash, Seq, Timestamp, ManifestSha256, Note, ChainHash) for a manifest file'),
    @('Test-ManifestChain',       'Recomputes every manifest-chain link and reports valid/broken entry; missing chain is treated as valid and not yet existing'),
    @('Test-FolderIntegrity',     'Compares actual files under a folder against a manifest map; returns Total, Missing, Modified and Extra'),
    @('Test-VaultIntegrity',      'Full scrub of Backup_Current: folder manifest comparison plus manifest-chain validation and latest-hash binding'),
    @('Invoke-VaultVerification', 'Runs Test-VaultIntegrity, appends a verify chain entry, records VERIFY/VERIFY-FAIL history and logs details'),
    @('Invoke-RestoreDrillFiles', 'Copies sampled manifest files to a work folder and verifies each SHA-256 against the manifest'),
    @('Start-RestoreDrill',       'Guided restore drill (up to 5 sample files) in a temp folder with cleanup; records DRILL/DRILL-FAIL history'),
    @('Test-VhdFileSignature',    'Checks a candidate .vhd ends with the ASCII VHD footer signature "conectix"'),
    @('Get-VaultRepairCandidates','Lists repair sources: secondary-copy .vhd (if different path) and VSS snapshots of the vault drive'),
    @('Restore-VaultFromCandidate','Validates candidate .vhd, preserves damaged vault as *.damaged_<timestamp>, copies replacement and restores read-only'),
    @('Test-IsVaultMetadataName', 'True for vault metadata names excluded from manifests, scans, trees and restore copies'),
    @('Get-BackupSourceName',     'Flattens a source path to its backup folder/file name'),
    @('Get-BackupSourceMap',      'Reads _backup_sources.json into a name -> original path hashtable'),
    @('Resolve-OriginalRestorePath','Maps a backup-relative path to its original source location; rejects unmapped paths and .. traversal'),
    @('Get-NonConflictingPath',   'Returns a non-existing "name (restored).ext" / "name (restored N).ext" path'),
    @('Test-RestoredFile',        'Verifies a restored copy matches its source (size + SHA-256)'),
    @('Get-BackupFiles',          'Enumerates non-metadata files under a backup point, including hidden files'),
    @('Get-BackupPointManifest',  'Returns rel -> SHA-256 map for a point using direct manifest, legacy _manifest_after reconstruction, or file scan'),
    @('Compare-BackupPoints',     'Compares two restore points and returns Added/Removed/Changed/Unchanged rows with sizes and hashes'),
    @('Test-CanaryFiles',         'Pre-open check of source canary files (presence for tracked sources and content integrity) before mounting the vault'),
    @('Protect-CanaryFiles',      'Plants hidden _canary_securevault.txt sentinel files in source directories'),
    @('Get-SourceBaselinePath',   'Returns the per-profile source baseline path next to the config file (source_baseline.json / source_baseline_<profile>.json)'),
    @('Get-SourceStateMap',       'Walks non-excluded source files and records size + LastWriteTimeUtc metadata per source'),
    @('Save-SourceBaseline',      'Persists the source metadata baseline after a successful backup'),
    @('Test-SourceChangeAnomaly', 'Pre-open comparison of live source metadata against the baseline; alerts at >=40% and >=5 previously backed-up files modified/deleted; ignores excluded files, additions/new source roots, removed sources, and pairs same size+LastWriteTimeUtc signatures as moves'),
    @('Initialize-MonitorEventType', 'Compiles the C# SecureVaultMonitorBuffer (thread-safe ConcurrentQueue) that receives FileSystemWatcher events off the UI thread'),
    @('Start-RansomwareMonitor', 'Starts per-source FileSystemWatcher watchers, resets monitor state/cooldowns and attaches the UI drain timer'),
    @('Restart-RansomwareMonitor', 'Rebuilds monitor watchers from the current source list, global/per-source exclude rules and current options'),
    @('Stop-RansomwareMonitor', 'Disposes watchers and timer and clears monitor buffers/state on exit or when monitoring is disabled'),
    @('Invoke-RansomwareMonitorTick', 'Drains buffered file events, applies excludes, prunes old events, runs the canary check, burst detection and optional process-policy check'),
    @('Test-MonitorBurstAnomaly', 'Counts distinct non-excluded event paths within the burst window (ignoring Created events for new files/folders) and builds a mass file activity burst alert at or above threshold'),
    @('Find-UnauthorizedVaultProcesses', 'Flags processes with executables in or command lines referencing the open vault drive unless allowed by name/full path; skips system PIDs and current PID'),
    @('Start-DefenderQuickScan', 'Launches Start-MpScan -ScanType QuickScan in a hidden background PowerShell process when Defender cmdlets exist; supports -DryRun'),
    @('Invoke-RansomwareAlert', 'Cooldown-aware alert pipeline: log, ALERT history row, Event Log, webhook, tray balloon, status bar, optional Defender scan and interactive dialog; sets backup pause flag during backup'),
    @('Test-MonitorBackupPausePoint', 'Runs a forced monitor tick at backup checkpoints and throws when the monitor has paused the backup'),
    @('Update-RansomwareMonitorOptions', 'Refreshes monitor options and status label from the Protection Layers controls'),
    @('Update-MonitorStatusLabel', 'Displays ACTIVE/disabled monitor status, watched source count, burst threshold/window and optional policy states'),
    @('Test-VaultSpace',          'Compares total source file size against available vault space; returns pass/fail'),
    @('Set-VaultReadOnly',        'Sets/clears read-only attribute, verifies actual IsReadOnly, retries with back-off, allowlists attrib.exe through CFA if blocked, returns $true/$false'),
    @('Enable-ShadowCopy',        'Creates VSS snapshot via Win32_ShadowCopy WMI, configures 10% shadow storage; returns $true/$false'),
    @('Grant-CFAHostAccess',      'Adds attrib.exe (only) to the Controlled Folder Access allowed-applications list when CFA is enabled'),
    @('Enable-CFA',               'Enables Windows Defender CFA, adds the vault directory to protected folders, and allowlists attrib.exe'),
    @('Copy-VaultToSecondary',    'Copies locked .vhd file to configured secondary destination with optional bandwidth throttling (ADV-10); returns $true/$false'),
    @('Invoke-OffsiteCopy',       'Runs an offsite copy for the selected provider (Off skip, Folder rotated copy, S3 Object Lock upload, Azure immutable blob upload) with optional LimitKBps throttling (ADV-10) and updates per-vault offsite status JSON'),
    @('Get-OffsiteOptionsFromSettings', 'Normalises per-vault offsite settings (provider Off/Folder/S3/Azure, retention days 0-36500, keep copies 1-100, S3/Azure fields) from UI or config objects'),
    @('Test-OffsiteOptions',      'Validates offsite configuration (folder path, http(s) S3 endpoint/region/bucket/keys/mode, Azure container SAS URL) and returns Valid/Message'),
    @('Get-OffsiteRetentionPolicyText', 'Builds human-readable retention policy text for the selected provider, keep-last count and retention days'),
    @('Get-OffsiteStatusSummary', 'Builds status, policy, target/detail and level values from offsite options and status JSON for the UI, 3-2-1 panel and HTML report'),
    @('Copy-VaultToOffsiteFolder','Copies locked .vhd (optionally throttled, ADV-10) to a rotated read-only <Vault>_Offsite_NNNN_timestamp.vhd and prunes old copies per Keep last / Retention days'),
    @('Get-OffsiteS3SignatureHeaders', 'Signs S3-compatible requests with AWS Signature V4 (canonical request, signed headers, string-to-sign, signing key)'),
    @('Invoke-OffsiteS3Upload',   'Streams the locked .vhd (optionally throttled, ADV-10) to an S3-compatible bucket with SigV4 and x-amz-object-lock-mode / x-amz-object-lock-retain-until-date headers'),
    @('Invoke-OffsiteAzureUpload','Streams the locked .vhd (optionally throttled, ADV-10) with Put Blob and x-ms-immutability-policy-mode: locked / until-date (RFC 1123); strips SAS query strings from displayed targets'),
    @('Get-AuditLogPathValue',   'Resolves the audit log path argument, script AuditLogPath or default %APPDATA%\SecureVaultTool\audit_log.jsonl'),
    @('Get-AuditHeadPathValue',  'Resolves the head anchor path argument or derives <logbase>.head.json from the audit log path'),
    @('Get-AuditStringHash',     'Returns uppercase SHA-256 hex of a UTF-8 string for audit hash-chain links'),
    @('ConvertTo-AuditLogDetails','Redacts URL query strings and key=value secrets, flattens newlines/tabs, trims and caps details at 2,000 characters before truncation ellipsis'),
    @('ConvertFrom-AuditJson',   'Parses audit/head JSON with ConvertFrom-Json -DateKind String on PowerShell 7.5+ so ISO timestamps remain strings and hashes stay stable'),
    @('Get-AuditEntryField',     'Reads a named audit entry/head property as a string with a default for missing/null values'),
    @('Get-AuditEntryHash',      'Computes the SHA-256 entry hash over Seq, Timestamp, Event, Result, Profile, VaultId, VaultName, Actor, Machine, Details and PrevHash'),
    @('Format-AuditLogTime',     'Formats an audit ISO timestamp as local yyyy-MM-dd HH:mm:ss for status/report display'),
    @('Add-AuditLogEntry',       'Verifies any existing log/head anchor, refuses to append when invalid, appends a hash-chained JSONL entry and atomically updates the .head.json anchor'),
    @('Write-AuditEvent',        'Safe audit append wrapper: writes an event, logs a warning if refused/failed, refreshes Update-AuditStatus and returns $true/$false'),
    @('Update-AuditStatus',      'Updates the audit panel status label colour/text from Get-AuditLogSummary and attaches the verification/path tooltip'),
    @('Get-AuditLogEntries',     'Reads non-empty JSONL audit lines into objects (malformed lines skipped)'),
    @('Test-AuditLog',           'Verifies head anchor, file presence, JSON parsing, sequence/PrevHash/hash chain and anchor match; reports Valid, Exists, EntryCount, BrokenAt, AnchorMismatch and Error'),
    @('Get-AuditLogSummary',     'Combines Test-AuditLog with event counts, failed/warning count, last event and up to 10 recent entries for UI and HTML report'),
    @('Export-AuditLog',         'Writes audit entries as CSV, JSON (with ExportedAt/LogPath/Verification/Entries) or JSONL; supports folder destinations, creates parent folders and warns on invalid verification'),
    @('Get-HealthProperty',      'Safely reads a named property/IDictionary key from health inputs with a default for missing/null values'),
    @('ConvertTo-HealthDate',    'Parses history/status timestamps invariantly for health timeline and staleness calculations'),
    @('Format-HealthDateValue',  'Formats health timestamps as local yyyy-MM-dd HH:mm while preserving unparseable text'),
    @('New-HealthLayer',         'Creates a health layer row object (Key, Name, Status, Level, Detail, Reason)'),
    @('Get-HealthTaskRecords',   'Collects profile/vault-scoped scheduled-task metadata: state, last result, last/next run, missed runs, IntervalDays, RunTime, StartDate and CreatedAt (used by ADV-10 warnings)'),
    @('Get-HealthLastLockInfo',  'Reads the latest Lock audit event to recover lock warnings for read-only/VSS/WORM/secondary health rows'),
    @('Get-ProtectionHealthReport','Computes overall status, live vault/BitLocker state, backup/verify/drill timeline, 13 layer rows, flags, tray text and HTML health values for the selected vault'),
    @('Set-VaultRecoveryKeyState','Records RecoveryKeyExportedAt/RecoveryKeyVerifiedAt on the matching vault entry and saves the profile config when changed'),
    @('Update-HealthDashboard',  'Renders the health report into the top panel, layer ListView tooltips, tray tooltip/menu summary/details and quick-action enabled states'),
    @('Show-HealthDashboard',    'Shows the main window, scrolls to the top Protection Health card and refreshes the dashboard'),
    @('Get-AppVersionInfo',      'Returns app name, version (2.0.0), build date (2027-01-01), publisher and developer for UI/About'),
    @('Get-ReleaseNotes',        'Returns structured release notes for the About dialog; Get-ReleaseNotesText formats them as plain text'),
    @('Compare-AppVersion',      'Numerically compares major.minor.build.revision version strings (newer/older/equal)'),
    @('Get-UpdateManifestCanonicalText', 'Builds the canonical field text signed by New-SignedUpdateManifest.ps1'),
    @('Test-UpdateUrlSafe',      'Validates update manifest/package URLs: HTTPS required except loopback localhost/127.0.0.1/::1 HTTP for local testing'),
    @('Test-UpdateManifestSignature', 'Verifies the RSA-SHA256 manifest signature against the pinned public key XML'),
    @('Test-UpdateManifest',     'Parses and validates a latest.json manifest (version, channel, URL, SHA-256, size, field lengths, timestamp, signature)'),
    @('Invoke-UpdateHttpGet',    'Fetches the update manifest with a 256 KB cap and timeout; Invoke-UpdateFileDownload downloads installer data with max-size enforcement'),
    @('Check-ForUpdates',        'Fetches and verifies the signed manifest and compares its version with the running app'),
    @('Invoke-SignedUpdateDownload', 'Downloads a newer verified manifest package, checks size/SHA-256/Authenticode Valid and optional pinned signer thumbprint, deletes failed .part files'),
    @('Start-UpdateInstaller',   'Launches a verified installer after user confirmation'),
    @('Get-AboutText',           'Builds the About dialog text: version, build, publisher, developer, privilege mode, helper status and release notes'),
    @('Show-AboutDialog',        'Shows the About SecureVault Backup dialog with release notes and signed Check for Updates / Download Update actions'),
    @('Get-PrivilegeHelperPath', 'Locates SecureVault.Helper.ps1 next to the app; Test-PrivilegeHelperAvailable checks it exists'),
    @('Test-UsePrivilegeHelper', 'Determines whether -PrivilegeSeparation / SECUREVAULT_PRIVILEGE_SEPARATION=1 routes operations through the helper'),
    @('Get-HelperAllowedOperations', 'Returns the 18 allowlisted helper operations'),
    @('Invoke-HelperProcess',    'Runs SecureVault.Helper.ps1 in one-shot request/response mode (no UAC when the GUI is already elevated)'),
    @('Start-PrivilegeHelperSession', 'Launches one elevated persistent helper (single UAC prompt) with a random session id and parent GUI process id'),
    @('Wait-PrivilegeHelperSessionResponse', 'Waits for the session helper response file while detecting helper exit/timeout'),
    @('Stop-PrivilegeHelperSession', 'Signals the session helper to stop, waits briefly, and cleans session request/response/stop files'),
    @('Invoke-PrivilegedHelper', 'Sends a validated SecureVaultHelper/1 JSON request to the reused persistent helper session (or one-shot helper when already elevated) and returns its response; used by disk/BitLocker/VSS/read-only/WORM/CFA/schedule/smartcard/health paths'),
    @('Test-WormDenyAce',         'Identifies the SecureVault Everyone deny-delete ACE while preserving unrelated deny rules'),
    @('Set-WormMode',             'Adds/removes deny-delete ACL for Everyone SID idempotently; scoped removal preserves unrelated deny ACEs; returns $true/$false'),
    @('Set-VaultWormProtection',  'Applies or lifts WORM deny-delete across all Backup_* folders on a mounted vault drive'),
    @('Lock-VaultVHD',            'Shared lock sequence: WORM before detach, BitLocker lock, verified dismount, read-only, VSS, throttled secondary copy and optional throttled immutable offsite copy (ADV-06/ADV-10; -OffsiteOptions/-OffsiteStatusPath/-BandwidthLimitKBps); returns Warnings[] and OffsiteResult'),
    @('Remove-SecureFile',        '3-pass zero-overwrite with try/finally stream close, then Remove-Item; cipher /w for directories'),
    @('Change-VaultPassword',     'Validated change-password UI with strength meter; delegates BitLocker change to Invoke-BitLockerPasswordChange'),
    @('Invoke-BitLockerPasswordChange', 'Updates the existing BitLocker Password protector in place via Win32_EncryptableVolume.ChangePassphrase (avoids 0x80310031 only-one-protector error), confirms the returned protector id, adds one only when no Password protector exists'),
    @('Show-RestoreDialog',       'Restore 2.0 UI: point selector, search, preview, Compare Points tab, conflict policy, original-path/relative-folder restore, optional SHA-256 verify and RESTORE/RESTORE-WARN history'),
    @('Show-ReadmeDialog',        'Header User Guide dialog: resizable dark README reader with Jump to section, Find / Find Next (Enter/F3 wrap-around), Top, Open in Notepad and missing-file handling'),
    @('ConvertFrom-ReadmeMarkdown','Parses README.md into heading, paragraph, bullet, numbered, quote, table, code and rule blocks (joins wrapped lines and list continuations)'),
    @('Add-ReadmeBlocks',         'Renders parsed README blocks into a RichTextBox with theme fonts/colours, bullet/table styling, inline bold/code and returns heading offsets for section jumps'),
    @('Get-VersionSnapshotTimestamp', 'Parses a vYYYYMMDD_HHMMSS snapshot folder name into a local DateTime (returns $null for unrecognized names)'),
    @('Get-VersionSnapshotRetention', 'Computes last-N or GFS retention (union of newest KeepCount plus newest daily/Monday-week/month/year snapshots); preserves and reports unknown folder names (ADV-10)'),
    @('Get-GfsRetentionSummary',  'Builds a human-readable retention policy summary for logs and UI'),
    @('Get-RobocopyIpgMilliseconds', 'Converts a KB/s bandwidth limit to Robocopy /IPG milliseconds using the 64 KB packet model (clamped 1..60000)'),
    @('Copy-StreamWithThrottle',  'Copies a stream with byte-rate pacing (CopyTo when unlimited); used for throttled file copies and cloud HTTP uploads'),
    @('Copy-FileWithThrottle',    'Copies a file through throttled streams, preserving timestamps and read-only source attributes and clearing read-only destination attributes before overwrite'),
    @('Get-BandwidthLimitFromConfig', 'Reads and normalizes BandwidthLimitKBps (0..1048576) from a config object or hashtable'),
    @('Get-BandwidthLimitFromUI', 'Returns the bandwidth limit from the schedule checkbox/numeric control (0 when disabled)'),
    @('Update-AdvancedScheduleOptionsUI', 'Enables/disables GFS bucket counts and bandwidth numeric controls from their checkboxes'),
    @('Test-RuntimeBackupConditions', 'Evaluates AC power (SystemInformation with Win32_Battery fallback) and network availability; returns Met/Reason/OnBattery/NetworkAvailable'),
    @('Get-ScheduleOverlapWarnings', 'Projects enabled schedules over a 14-day horizon and reports same-vault same-time Conflicts and within-30-minute Overlaps'),
    @('Get-MissedBackupReport',   'Detects missed scheduled runs from Task Scheduler missed counts, NextRunTime/StartDate/clock anchoring, 15-minute grace and CreatedAt/StartDate suppression for new schedules'),
    @('Invoke-MissedBackupCatchUp', 'Triggers catch-up for missed runs, deduplicates by expected run timestamp in schedule_catchup.json, and supports -WhatIf and CatchUpEnabled=$false'),
    @('Invoke-StartupMissedBackupCatchUp', 'GUI-startup caught-up check: filters tasks to the current profile/vault catch-up setting and runtime AC/network conditions, then triggers missed runs'),
    @('New-ScheduledTaskConditionSettings', 'Builds Task Scheduler settings from CatchUp (StartWhenAvailable), ACOnly (battery flags) and RequireNetwork (RunOnlyIfNetworkAvailable)'),
    @('Update-BackupTaskConditions', 'Updates catch-up/AC/network settings on an existing backup task locally or through helper ScheduleRegister UpdateExisting'),
    @('Register-BackupTask',      'Creates a Windows Scheduled Task with StartWhenAvailable/catch-up, AC-power/network conditions, 2h limit and IgnoreNew policy (ADV-10)'),
    @('Get-AllBackupTasks',       'Returns all SecureVaultAutoBackup_* tasks from Task Scheduler'),
    @('Remove-BackupTask',        'Unregisters a specific scheduled task by name'),
    @('Get-BackupTaskStatus',     'Returns formatted status string for all schedules including next/last run times'),
    @('Get-DefaultNotificationTemplates', 'Returns built-in email subject/body, Slack, Teams and Discord notification templates'),
    @('Normalize-AlertSeverity',  'Maps severity aliases to Info, Warning or Critical'),
    @('Get-AlertSeverityRank',    'Returns numeric severity rank used by the notification policy (Info 1, Warning 2, Critical 3)'),
    @('Test-QuietTimeValue',      'Validates HH:mm values for quiet-hours From/To fields'),
    @('Test-QuietHours',          'Tests whether a time falls inside quiet hours, supporting same-day and overnight ranges (equal start/end disables)'),
    @('Get-NotificationSettings', 'Normalizes notification/reporting settings from config or UI with defaults and validated ranges'),
    @('Expand-NotificationTemplate', 'Replaces {Severity} {Title} {Message} {Timestamp} {Date} {Time} {Profile} {Vault} {Tool} tokens in templates'),
    @('New-NotificationTokens',   'Builds the token table for a notification from title/message/severity/time/profile/vault'),
    @('Get-WebhookChannel',       'Detects Slack, Discord, Teams or Generic from the webhook URL'),
    @('New-WebhookPayload',       'Builds channel-specific JSON payloads (Slack text, Discord content/username, Teams MessageCard, Generic text/content/title/severity)'),
    @('Send-WebhookAlert',        'HTTP POST with channel-specific JSON payload to configured Slack/Teams/Discord/custom endpoint (15 s timeout)'),
    @('Send-EmailAlert',          'SMTP via System.Net.Mail.SmtpClient with configurable port/SSL/credentials; accepts To, From, Subject, Body'),
    @('Send-SecureVaultAlert',    'Central dispatcher applying AlertMinSeverity and quiet hours (Critical bypasses) then delivering to webhook and/or SMTP email'),
    @('Get-BackupTrendSummary',   'Aggregates the last 25 history rows: successful backups, warnings/errors, average/latest duration, changed files, size MB and history window'),
    @('Get-DeadManSwitchStatePath', 'Returns the per-vault deadman_alert*.json state path next to the history file'),
    @('Test-DeadMansSwitch',      'Checks latest successful backup age against DeadManSwitchDays and returns Overdue/LastBackup/AgeDays/Message'),
    @('Invoke-DeadMansSwitchCheck', 'Raises a Critical dead-man''s-switch alert (log/Event Log/audit/history/balloon/webhook/email) with per-vault dedupe state and health reset'),
    @('Invoke-StartupDeadManSwitchCheck', 'Runs the dead-man''s-switch check at GUI startup when enabled (skipped in silent mode)'),
    @('ConvertTo-PdfSafeText',    'Escapes text for the minimal PDF writer and replaces non-ASCII/control characters with ?'),
    @('New-SimplePdf',            'Writes a dependency-free multi-page PDF report (Helvetica regular/bold, wrapped lines, ASCII-safe)'),
    @('New-BackupReport',         'Generates HTML, PDF or Both reports (optional trend summary) of last 25 runs with Details, verification/drill/alert summaries, protection layers, offsite rows, protection health summary/13 layers, per-vault status and HTML-encoded audit status/counts/last event/paths'),
    @('Update-NotifyPanelState',  'Enables/disables notification panel controls from the quiet-hours, email, dead-man''s-switch and report-trend checkboxes'),
    @('Test-PasswordStrength',    'Returns list of unmet requirements; empty list = strong password'),
    @('Test-VaultRecoveryKey',    'Checks readable RecoveryPassword protector and 48-digit recovery key; optionally adds protector when unlocked'),
    @('Wait-WinRtOperation',      'Await helper for WinRT IAsyncOperation on PowerShell 5.1'),
    @('Test-WindowsHelloSupport', 'Probes UserConsentVerifier availability for Windows Hello (PIN/fingerprint/face)'),
    @('Request-WindowsHelloVerification', 'Prompts Windows Hello verification and reports Verified/Canceled/Message'),
    @('Test-VaultWindowsHelloConfigured', 'Reads UseWindowsHelloUnlock from the UI checkbox or selected vault config'),
    @('Invoke-ManageBde',         'Runs manage-bde.exe with captured output/exit code for certificate protector operations'),
    @('Get-VaultSmartcardCertificates', 'Lists current, valid CurrentUser\\My certificates with private keys and PIV/YubiKey kind'),
    @('Add-VaultSmartcardProtector', 'Adds a BitLocker PublicKey certificate protector via manage-bde and confirms it via Get-BitLockerVolume'),
    @('Remove-VaultSmartcardProtector', 'Removes only a PublicKey protector and refuses if no Password protector would remain'),
    @('Show-SmartcardDialog',     'Dialog for inspecting certificates and adding/removing BitLocker PublicKey protectors'),
    @('Get-PasswordAgeInfo',      'Computes password age/remaining days/overdue state from PasswordChangedAt and rotation days'),
    @('Set-VaultPasswordChangedAt','Records PasswordChangedAt for the selected/matching vault and refreshes age display'),
    @('Update-PasswordAgeStatus', 'Updates the password age status label and colour'),
    @('Show-PasswordRotationReminder', 'Shows once-per-session overdue password rotation reminder'),
    @('Start-AutoLockTimer',      'Arms the 15-second auto-lock timer with the current open timestamp'),
    @('Stop-AutoLockTimer',       'Stops the auto-lock timer and clears the open timestamp'),
    @('Invoke-VaultAutoLock',     'Locks the open vault via Lock-VaultVHD on auto-lock timeout, updates dashboard and notifies'),
    @('Get-NormalizedVaultList',  'Loads/migrates profile vault list entries and ensures stable ids/names'),
    @('Sync-CurrentVaultEntry',   'Writes current UI settings into the selected vault entry in ProfileVaults'),
    @('Apply-VaultSettingsToUI',  'Applies a vault entry/config to sections, controls and vault selector'),
    @('Update-VaultStoragePaths', 'Switches password, history, hash and baseline file paths to the selected vault'),
    @('Update-VaultSelector',     'Refreshes the Vault dropdown and selected vault index'),
    @('Get-VaultSizeSuggestion',  'Scans source paths, returns recommended vault size at 2.5× total source data'),
    @('Register-UsbWatcher',      'Starts WMI event watcher for Win32_VolumeChangeEvent type 2 (drive arrival)'),
    @('Test-VaultHealth',         'Runs chkdsk /scan on mounted vault drive, parses output for error keywords'),
    @('Add-HistoryEntryItems',    'Recursively flattens legacy nested {"value":[...]} history rows and filters malformed/blank entries'),
    @('ConvertTo-HistoryEntryList', 'Converts parsed history JSON into a clean list of valid rows'),
    @('Read-BackupHistoryFile',   'Reads and normalizes a backup history file so every consumer sees the same clean list'),
    @('Get-BackupHistory',        'Returns normalized backup history (newest first) for history list, dashboard, trend summary and dead-man''s-switch'),
    @('Add-BackupHistory',        'Prepends run record to backup_history.json with optional Details (normalizes legacy rows; capped at 25 entries; statuses include OK/WARN/ERR/ALERT/VERIFY/VERIFY-FAIL/DRILL/DRILL-FAIL/RESTORE/RESTORE-WARN)'),
    @('Write-EventNotification',  'Writes to Windows Application Event Log (Source: SecureVaultBackup, EventId: 1001)')
)

$alt = $false
foreach ($fn in $functions) {
    $fnRows += TableDataRow -Cells @($fn[0], $fn[1]) -Widths $fnCols -Alt $alt -CodeCols @($true, $false)
    $alt = -not $alt
}
$body += Table -Rows $fnRows -TotalWidth 9072
$body += Spacer

$body += H2 'Robocopy Arguments Reference'
$raCols  = @('1800','7272')
$raRows  = TableHeaderRow -Headers @('Argument','Purpose') -Widths $raCols
$raArgs = @(
    @('/MIR',         'Mirror: adds new files, updates changed files in-place, removes files deleted from source'),
    @('/COPY:DAT',    'Copies file data, attributes and timestamps without requiring admin/auditing privileges (least-privilege safe)'),
    @('/R:2',         'Retry count — retry failed file copies up to 2 times before logging as skipped'),
    @('/W:3',         'Wait seconds — wait 3 seconds between retry attempts'),
    @('/NP',          'No progress — suppresses percentage progress output for cleaner log files'),
    @('/NFL',         'No file list — suppresses listing of individual file names in output'),
    @('/NDL',         'No directory list — suppresses listing of directory names in output'),
    @('/XF [pattern]','Exclude files matching a name/wildcard (e.g. *.tmp, *.log, Thumbs.db) or source-relative path (e.g. src\main.cs)'),
    @('/XD [pattern]','Exclude directories matching a name/wildcard (e.g. node_modules, .bin, dist) or source-relative path (e.g. src\generated)'),
    @('/IPG:<ms>','Inter-packet gap added when a bandwidth limit is set (ADV-10); derived from KB/s assuming 64 KB packets, clamped 1..60000 ms')
)
$alt = $false
foreach ($arg in $raArgs) {
    $raRows += TableDataRow -Cells @($arg[0], $arg[1]) -Widths $raCols -Alt $alt -CodeCols @($true, $false)
    $alt = -not $alt
}
$body += Table -Rows $raRows -TotalWidth 9072

# ══════════════════════════════════════════════════════════════════════════════
#  SECTION 11 — KNOWN LIMITATIONS
# ══════════════════════════════════════════════════════════════════════════════
$body += PageBreak
$body += H1 '11. Known Limitations'

$body += Bullet -BoldPrefix 'Restore-to-original metadata:' -Text ' Original-location restore requires _backup_sources.json written by a current backup. Older restore points without this metadata fail clearly for original-location restore and must be restored to a folder. Unmapped paths and .. traversal are always rejected.'
$body += Bullet -BoldPrefix 'Restore drill sampling:' -Text ' The restore drill verifies up to 5 evenly spaced sample files; use Verify Vault for a full scrub of every file in Backup_Current.'
$body += Bullet -BoldPrefix 'Repair sources:' -Text ' Repair Vault requires the vault to be locked and offline and needs an existing secondary copy or VSS snapshot of a valid VHD. Damaged files are preserved beside the vault as *.damaged_<timestamp>.'
$body += Bullet -BoldPrefix 'VHD location:' -Text ' The vault .vhd file must reside on a local NTFS drive. Network paths (UNC or mapped drives) are not supported as the VHD host location.'
$body += Bullet -BoldPrefix 'BitLocker edition:' -Text ' Requires Windows Pro, Enterprise, or Education. Windows Home edition users can still use the tool by unchecking the BitLocker option — the vault will be unencrypted.'
$body += Bullet -BoldPrefix 'Administrator required:' -Text ' All operations require elevated privileges. Non-elevated usage is detected and displayed as a persistent warning in the UI header.'
$body += Bullet -BoldPrefix 'VSS disk space:' -Text ' Shadow Copy creation requires available disk space on the host drive. The tool reserves up to 10% automatically via vssadmin, but this may fail on near-full drives.'
$body += Bullet -BoldPrefix 'Multiple vaults:' -Text ' Each profile supports multiple vaults with unique names and stable ids. Removing a vault removes only its profile entry; the .vhd and its history, hash, saved password and baseline files remain on disk. Vault switching/adding/renaming/removing is blocked while a vault is open or a backup/lock is running.'
$body += Bullet -BoldPrefix 'Windows Hello unlock:' -Text ' Requires Windows Hello support (a configured PIN/fingerprint/face device) and an existing saved DPAPI password for the vault; it is a GUI unlock convenience gate, and the normal password dialog is always the fallback. Auto-backup never prompts for Windows Hello.'
$body += Bullet -BoldPrefix 'Smartcard / YubiKey protectors:' -Text ' Adding/removing certificate protectors requires an elevated session, an unlocked vault and a compatible PIV smartcard/YubiKey certificate with a private key in CurrentUser\\My. BitLocker certificate protector support depends on Windows/BitLocker capabilities; the last Password protector is never removed.'
$body += Bullet -BoldPrefix 'Auto-lock timer scope:' -Text ' Auto-lock runs in the GUI session while SecureVault is open and defers during backup/lock operations; scheduled auto-backup always locks at the end of its run regardless of AutoLockMinutes.'
$body += Bullet -BoldPrefix 'Signed installer and update feed (ADV-09):' -Text ' Build-Installer.ps1 -SkipSign produces an unsigned local-test installer; release builds require a real code-signing certificate/PFX (or certificate thumbprint) and optionally a timestamp server for Authenticode Valid status. The default $script:UpdateFeedUrl is a placeholder (securevault.example.invalid) and the pinned $script:UpdatePublicKeyXml must be replaced with the public key from your signing key. Live signed updates require an HTTPS feed, a manifest signed by that key and an installer signed by a trusted certificate matching the manifest size/SHA-256 (and optional signer thumbprint).'
$body += Bullet -BoldPrefix 'Privilege separation & UAC (ADV-09):' -Text ' By default the GUI runs as the signed-in user; the first privileged operation prompts for UAC once and the elevated SecureVault.Helper.ps1 session is reused for the rest of the GUI run (it stops on app exit or parent-process exit). Launch_SecureVault.bat --elevated runs the whole GUI elevated and uses the one-shot helper path without a session. If the helper script is missing or privilege separation is disabled, the app falls back to the legacy elevated path and shows a persistent warning; scheduled AutoBackup tasks run elevated as scheduled tasks. The helper accepts only its 18 allowlisted operations and validates all request paths/fields; it is not a general-purpose command runner.'
$body += Bullet -BoldPrefix 'Continuous monitoring scope:' -Text ' Live canary watching and burst detection run on the SecureVault UI timer while the app is open or for the duration of a scheduled auto-backup run; SecureVault does not install a Windows service. Allowed-process checks use CIM process data every 5 seconds while the vault is open. A FileSystemWatcher buffer overflow raises a MonitorError alert rather than silently missing activity.'
$body += Bullet -BoldPrefix 'Cloud offsite endpoints (ADV-06):' -Text ' S3-compatible Object Lock and Azure immutable blob uploads are tested against local HTTP mock servers (including AWS SigV4 test vectors and header/signature checks) and require live credentials plus a bucket/container with Object Lock or version-level immutability enabled. S3 requests use path-style URLs and must reach the configured endpoint; Azure uses the container SAS URL as supplied.'
$body += Bullet -BoldPrefix 'Offsite copy timing:' -Text ' offsite copies run only from a locked/closed vault (after LOCK VAULT, auto-lock, FormClosing or scheduled auto-backup, or from Copy Locked Vault Now). Auto-backup skips the offsite copy when post-backup verification fails. Offsite failures are warnings on the lock flow and preserve the last error in offsite status; they never prevent the local lock/dismount.'
$body += Bullet -BoldPrefix 'Offsite size limits:' -Text ' S3 PutObject and Azure Put Blob are single-request uploads limited to about 5 GiB per copy; larger vaults should use the rotated folder/USB backend (or future multipart support).'
$body += Bullet -BoldPrefix 'Audit log scope:' -Text ' The audit log is an append-only local file pair (audit_log*.jsonl + .head.json) under %APPDATA%\SecureVaultTool, not an OS-enforced WORM store. Verification detects edits/reordering/deletions/truncation relative to the chain and head anchor, but an attacker with admin rights who deletes or rewrites both files together cannot be detected from the files alone. Keep exported audit logs off-machine for independent comparison; the panel and HTML report always reflect the selected profile/vault audit scope.'
$body += Bullet -BoldPrefix 'Vault resize scope:' -Text ' Resize Vault only grows existing fixed-size .vhd files (never shrinks or creates a new vault), requires the vault to be locked/offline and the chosen Mount Letter to be free, and needs free disk space for the growth amount plus a 256 MB safety buffer. It temporarily unlocks an encrypted vault with the normal BitLocker password/recovery-key prompt; an interrupted unlock after expansion leaves the VHD expanded but partition 1 unextended until retried with a slightly larger target or completed in Disk Management. Live diskpart/BitLocker resize execution requires an elevated Windows session; automated verification here used mocked diskpart/BitLocker operations and did not modify a real vault.'
$body += Bullet -BoldPrefix 'Protection health scope:' -Text ' The health dashboard is a live diagnostic summary for the selected profile/vault, derived from config settings, backup history, offsite status, scheduled-task metadata, the latest Lock audit event and live BitLocker/WMI checks available to the current session. A locked vault can only report BitLocker as configured (live encryption is verified while open), and the recovery-key row treats a recorded export as a prior export rather than re-reading offline media. The stale-backup threshold is 7 days by default; a health refresh never mounts, unlocks or changes the vault.'
$body += Bullet -BoldPrefix 'Advanced scheduling & bandwidth scope (ADV-10):' -Text ' Robocopy throttling uses /IPG with an approximate 64 KB packet model; other copies and S3/Azure uploads pace a single stream, so concurrent operations/sources are not pooled under one global cap. Missed-run detection uses Task Scheduler metadata and a 15-minute grace window; catch-up runs only at GUI startup (not in -AutoBackup/SilentMode), dedupes by local schedule_catchup.json, and only for the current profile. Runtime AC/network checks use Windows power/network status, and Task Scheduler conditions remain the primary gate. Schedule conflict/overlap warnings cover a 14-day horizon with a 30-minute window and do not alter task times.'
$body += Bullet -BoldPrefix 'Notifications & reporting scope (ADV-11):' -Text ' Webhook and SMTP delivery require network access and valid endpoints/credentials; local harness tests use mocked SMTP and local HTTP endpoints, so a live delivery test needs real provider URLs/accounts. Quiet hours suppress only non-Critical webhook/email deliveries (alerts are still logged/recorded); Critical alerts and dead-man''s-switch bypass quiet hours. Minimum severity suppresses lower-severity deliveries but does not suppress local logging/history. The dead-man''s-switch runs in the GUI at startup, on a 15-minute timer and after auto-backup runs; it is not a Windows service, so a machine that is off or an app that never runs will not send a reminder until the next check. PDF export uses a minimal dependency-free ASCII writer (no images, tables or embedded fonts; non-ASCII characters render as ?); HTML export is the full styled report.'

# -------------------------------------------------------------------------------
#  SECTION 12 - AUTOMATED TEST SUITE & CI
# -------------------------------------------------------------------------------
$body += PageBreak
$body += H1 '12. Automated Test Suite & CI (ADV-12)'
$body += Body 'SecureVault includes a repeatable, non-destructive automated test suite and release pipeline. Tests load function definitions from SecureVaultBackup.ps1 and SecureVault.Helper.ps1 through the PowerShell AST into an isolated dynamic module, never launch the WinForms GUI, loop back privileged operations through stubs, redirect APPDATA/LOCALAPPDATA to temporary sandboxes and remove their temporary files when finished.'
$body += H2 'Test Harness, Runner and Coverage'
$body += Bullet -BoldPrefix 'Shared harness (Tests\TestHarness.ps1):' -Text ' AST-loads all 317 main functions and 16 helper functions without executing top-level GUI code; provides Pester 3.4 and 5.x compatible Assert-* helpers, module-scoped Set-SecureVaultTestStub/Restore-SecureVaultTestStubs function and cmdlet stubs, temp directory cleanup, isolated APPDATA/LOCALAPPDATA path redirection and Reset-SecureVaultTestHost state reset.'
$body += Bullet -BoldPrefix 'Cross-version runner (Tests\Run-Tests.ps1):' -Text ' runs every *.Tests.ps1 file with Pester 3.4+ on Windows PowerShell 5.1 or Pester 5.x on PowerShell 7, supports an explicit -PesterModule path, reports passed/failed/total counts and exits non-zero on failures or when zero tests run.'
$body += Bullet -BoldPrefix 'Vault lifecycle (Tests\VaultLifecycle.Tests.ps1):' -Text ' New-VaultVHD input validation, diskpart create/attach/format/label flow, sanitized/truncated labels, partial-vault cleanup and failure reporting; Mount-VaultVHD already-attached/drive-letter/diskpart/volume-assignment failures and idempotent paths; Dismount-VaultVHD helper BitLocker lock, detach retries, hash update and lock-failure warnings; Lock-VaultVHD WORM-before-dismount ordering, layer warnings, offsite result and stop-on-dismount-failure.'
$body += Bullet -BoldPrefix 'Protection and restore (Tests\ProtectionRestore.Tests.ps1):' -Text ' CFA grant/local/helper paths and error handling, real read-only attribute toggling plus helper routing and five-attempt retry failure, Enable-CFA helper/local failure paths, WORM deny-delete ACE matching and real folder add/remove, missing-drive/empty-folder protection handling; restore path resolution and traversal blocking, non-conflicting candidate numbering, restored-file hash comparison, manifest reading, backup-point comparison (Added/Changed/Removed/Unchanged), restore drill sampling/hash failures/success and missing-manifest history/audit, vault repair candidate listing/secondary/VSS skip and Restore-VaultFromCandidate validation/success.'
$body += Bullet -BoldPrefix 'Config, profiles and migration (Tests\ConfigProfile.Tests.ps1):' -Text ' profile path/storage token scoping for Default/named profiles and primary/non-primary vaults, legacy history/hash/audit file migration, profile listing/de-duplication/corrupt tolerance, vault entry normalization/defaults/IDs/names/mount letters, config merge/flatten, vault selection and name validation, new vault drive-letter assignment, DPAPI config save/load round-trip, legacy plain-JSON re-encryption and legacy single-vault migration, missing-config reset and write-failure logging.'
$body += Bullet -BoldPrefix 'Scheduling (Tests\Schedule.Tests.ps1):' -Text ' runtime AC/battery and network conditions, quiet-time HH:mm validation, schedule conflict/overlap warnings over the 14-day horizon and StartDate anchoring, missed-run detection from missed counts/stale last-run/stale backup/grace period, catch-up one-time dedupe state and WhatIf/disabled/failure handling, task metadata parsing, condition settings mapping, task registration suffix/primary-vault/helper routing, Update-BackupTaskConditions, Remove-BackupTask and Get-BackupTaskStatus/empty/error output.'
$body += Bullet -BoldPrefix 'Helper protocol (Tests\HelperProtocol.Tests.ps1):' -Text ' unchanged 18-operation allowlist and helper version 1.0.0, drive-letter normalization, helper path extension/existence checks (including rejection of Windows-invalid filename characters), strict SecureVaultTool\helper message file naming and session ids, diskpart create/select/attach/format/assign/expand validation, atomic compact UTF-8 JSON responses and request size/format/allowlist/Ping validation.'
$body += H2 'CI Workflow, Smoke Test and Release Checklist'
$body += Bullet -BoldPrefix 'GitHub Actions (.github/workflows/ci.yml):' -Text ' runs static parse and encoding checks under Windows PowerShell 5.1 and PowerShell 7, runs the Pester suite under both shells, regenerates SecureVault_Documentation.docx, runs the smoke checks (documentation package and unsigned test installer built into dist/) and uploads the documentation and unsigned test installer/SHA-256 sidecar artifacts.'
$body += Bullet -BoldPrefix 'Release smoke test (Tests\Invoke-SmokeTest.ps1):' -Text ' checks required repository files, AppVersion 2.0.0/AppBuildDate 2027-01-01, HelperVersion 1.0.0 and the 18-operation allowlist; parses every PowerShell file; enforces BOM+CRLF for SecureVaultBackup.ps1/build_doc.ps1 and no-BOM+CRLF for SecureVault.Helper.ps1/README.md/PROJECT_SUMMARY.md/TODO.md; validates the .docx ZIP/XML structure and ADV-12 markers; optionally regenerates docs and runs the Pester suite; builds an unsigned installer with Build-Installer.ps1 -SkipSign in a temporary folder (or -PackageOutputDir) and verifies its SHA-256 sidecar, cleaning temporary output afterwards.'
$body += Bullet -BoldPrefix 'Release checklist (RELEASE_CHECKLIST.md):' -Text ' documents source/version/diff review, local and CI parse/test/doc commands, BOM/CRLF and whitespace checks, signed installer build and Authenticode verification, signed update manifest generation, disposable-profile install/uninstall validation, disposable-vault smoke checks and manual environment-dependent checks for SMTP, webhooks, S3/Azure, BitLocker and hardware.'
$body += H2 'Scope and External Validation'
$body += Body 'Automated tests are repeatable and safe: they do not open or modify a real vault, recovery-key files, desktop user data, Defender/CFA/WORM state or Task Scheduler entries. Live signed-installer/update validation still requires a real code-signing certificate/PFX and trusted Authenticode status; live SMTP/webhook/S3/Azure delivery requires real endpoints and credentials; live BitLocker/diskpart/hardware checks require an elevated Windows test environment. The release checklist records these manual checks separately.'

# -------------------------------------------------------------------------------
#  SECTION 13 - CHANGELOG
# -------------------------------------------------------------------------------

$body += PageBreak
$body += H1 '13. Changelog'

$body += H2 'December 2026 — Latest Release'

$chCols  = @('2268','6804')
$chRows  = TableHeaderRow -Headers @('Component','Fix Description') -Widths $chCols
$changes = @(
    @('Load-Config (migration)',     'Legacy plain-text config.json was read but never re-encrypted. The catch block now immediately re-encrypts the raw JSON bytes with DPAPI and writes them back, replacing the plain-text file on first launch.'),
    @('Set-VaultReadOnly (retry)',   'Graduated back-off sleep ran before the first attempt, adding a guaranteed 2-second delay even on success. Sleep now occurs only between failed attempts — first try is immediate.'),
    @('Change-VaultPassword (GUID / 0x80310031)', 'Old BitLocker protectors were identified by sorting all password protectors by KeyProtectorId (a GUID — not chronological); later builds tried to add a second Password protector before removing the old one, which BitLocker rejects with 0x80310031 (only one Password protector allowed). Fixed with Invoke-BitLockerPasswordChange, which updates the existing protector in place via Win32_EncryptableVolume.ChangePassphrase, confirms the returned protector id, and only adds a protector when none exists.'),
    @('Remove-SecureFile (stream)',  'FileStream opened for the 3-pass zero-wipe was not closed when an exception occurred during the write loop. Wrapped in try/finally — stream is now always closed before Remove-Item is called.'),
    @('Set-WormMode OFF (ACL)',      'All Deny ACEs on the folder were removed, not just the one SecureVault added. Fixed to filter specifically on the Everyone (S-1-1-0) deny-delete rule, leaving unrelated deny entries untouched.'),
    @('Lock vault hardening',        'LOCK VAULT now uses one shared Lock-VaultVHD sequence. WORM is applied before BitLocker lock and detach, dismount failure throws instead of claiming success, read-only is verified and can use CFA-allowlisted attrib.exe, and layer failures are shown as warnings rather than a clean success dialog.'),
    @('Create vault hardening',      'CREATE VAULT validates drive-letter input, existing files and in-use letters before diskpart, verifies the new drive and label, cleans up only its own partial VHD on failure, and warns clearly when BitLocker encryption fails.'),
    @('Pre-open source checks',      'GUI OPEN+BACKUP and AutoBackup now verify canary files and compare source metadata against a per-profile baseline (source_baseline.json) before mounting/unlocking the vault. A Source Change Alert (>=40% and at least 5 previously backed-up files modified or deleted) lets the GUI abort with the vault still closed; AutoBackup aborts with exit code 4. Excluded files and removed sources are ignored, additions/new source folders do not count as changes, brand-new sources no longer raise a missing-canary false alarm, and the baseline is refreshed after each successful backup.'),
    @('Auto-backup log pruning',     'AutoBackup_*.log files accumulated indefinitely (730+ files/year at twice-daily). A pruning step now runs at the start of each auto-backup and removes logs older than 30 days.'),
    @('Restore Experience 2.0 (ADV-01)', 'Restore dialog now offers file/folder search with match count, text/image preview with metadata and manifest SHA-256, a Compare Points tab (Added/Removed/Changed/Unchanged), conflict policies (Ask/Overwrite/Skip/KeepBoth) with "(restored)" naming, restore-to-original using _backup_sources.json metadata for D:\ E:\ and other drives, relative-path folder restore, optional post-restore SHA-256 verification against the point manifest, and RESTORE/RESTORE-WARN history.'),
    @('Integrity verification & manifest chain (ADV-02)', 'Every backup appends to a hash-chained history at Backup_Integrity\manifest_chain.json. Verify Vault runs a full scrub of Backup_Current against _backup_manifest_sha256.json (missing/modified/extra files), validates every chain link and binds the current manifest to the latest chain entry. Replaceable metadata names and hidden files are handled consistently.'),
    @('Restore drill & one-click repair (ADV-02)', 'Restore Drill copies up to 5 sample files to a temp folder, verifies SHA-256 against the manifest, cleans up and records DRILL/DRILL-FAIL. Repair Vault lists secondary-copy and VSS-snapshot candidates (skipping a secondary path identical to the target), validates the VHD "conectix" signature, preserves the damaged vault as *.damaged_<timestamp>, replaces it and restores read-only.'),
    @('Scheduled verify, history & report (ADV-02)', 'Section 5 adds a persisted "Verify after backup (SHA-256)" checkbox (VerifyAfterBackup, default false). Scheduled runs verify after backup, alert via log/Event Log/webhook on failure, exit with code 6, keep the last good secondary copy untouched, and still lock the vault. History list and HTML report show VERIFY/VERIFY-FAIL/DRILL/DRILL-FAIL/RESTORE/RESTORE-WARN statuses, a Details column and latest verification/drill summaries.'),
    @('Mount/attach hardening (2026-12-28)', 'Fixed "Vault was attached but drive X: did not appear" when reopening a vault whose VHD was already attached and BitLocker-locked: Mount-VaultVHD is idempotent (skips already-done attach/assign), accepts a locked volume through partition-to-VHD letter verification (Test-VaultVolumeAssigned), reports a clear error if the vault is attached on a different letter, and Unlock/AutoBackup wait for the filesystem path (Wait-VaultDrivePath). OPEN+BACKUP/OPEN ONLY/AutoBackup skip the offline hash check while the disk is attached; AutoBackup verifies drive accessibility before copying.'),
    @('Continuous ransomware monitoring (ADV-03)', 'Protection Layers now includes monitor enable, optional Defender quick scan on detection, and optional allowed-process policy with editable allowlist. A C# FileSystemWatcher queue plus UI timer continuously rechecks canaries and detects mass change/rename/delete bursts (default 20 distinct non-excluded files / 10 s), honoring global and per-source excludes. Alerts (canary, burst, process policy, watcher error) are recorded as ALERT history rows and sent to log, Event Log, webhook and tray balloon with 60-second cooldown; active backups pause at checkpoints in Start-VaultBackup and the GUI reports the pause. AutoBackup starts the monitor with saved settings, pauses at checkpoints, locks the vault and exits with code 5. Settings persist per profile (MonitorEnabled, MonitorDefenderScan, MonitorProcessPolicy, MonitorAllowedProcesses, MonitorBurstThreshold, MonitorBurstWindowSeconds) with backward-compatible defaults; watchers restart on source/exclude/profile changes and stop on FormClosed.'),
    @('Password change hardening & in-place fix (2026-12-30)', 'Change-VaultPassword validates inside the dialog, requires case-sensitive confirmation, and delegates to Invoke-BitLockerPasswordChange, which uses Win32_EncryptableVolume.ChangePassphrase on the existing BitLocker Password protector (fixes 0x80310031 only-one-key-protector error), confirms the returned NewProtectorID through Get-BitLockerVolume, refuses inconsistent multiple-password state, and reports raw HRESULT hex plus Windows message on failure. It reports DPAPI saved-password update failures, logs/dialogs outcomes, and Save-VaultPassword returns $true/$false. The documented password requirement was corrected to 12+ characters with uppercase, lowercase, digit and special character. Verified 30/30 mocked checks and a live temporary-VHD BitLocker test.'),
    @('Multiple vaults per profile (ADV-04)', 'Profiles now store a Vaults list with stable ids, names, VHD paths, mount letters and complete settings snapshots. Section 1 adds a Vault selector and +/Rename/Remove actions (blocked while open or busy); selecting switches settings/history/dashboard/schedules/3-2-1/monitor context. Schedules, history, VHD hash, saved password and source baseline are scoped per vault; primary keeps legacy names and legacy one-vault configs upgrade transparently. Dashboard and HTML report show per-vault status.'),
    @('Stronger authentication (ADV-05)', 'Protection Layers adds a Stronger Authentication block: password rotation days with age/overdue status and once-per-session overdue reminder (PasswordChangedAt, PasswordRotationDays default 90, 0=off); optional Windows Hello verification gate for GUI unlock using the saved DPAPI password with automatic password-dialog fallback (UseWindowsHelloUnlock, requires Hello support and a saved password); smartcard/YubiKey BitLocker PublicKey protector dialog using CurrentUser\\My certificates and manage-bde -Certificate -ct (confirming via Get-BitLockerVolume, refusing to remove the last password path); recovery-key verification during encrypted-vault setup and via Verify Recovery Key (Test-VaultRecoveryKey checks readable 48-digit RecoveryPassword protector, offers to add if missing while unlocked); optional auto-lock timeout using Lock-VaultVHD with the selected protection layers (AutoLockMinutes default 0=off, defers during backup/lock, refreshes after backup, notifies and updates dashboard).'),
    @('Built-in user guide / README reader (2026-12-30)', 'Header User Guide button opens Show-ReadmeDialog, a read-only dark-themed reader for README.md next to SecureVaultBackup.ps1. ConvertFrom-ReadmeMarkdown parses headings, paragraphs, bullets, numbered steps, quotes, tables, code fences and rules (joining wrapped lines and indented list continuations); Add-ReadmeBlocks renders them into a RichTextBox with theme fonts/colours, bullet/table styling and inline bold/code. The dialog provides Jump to section, Find / Find Next (Enter/F3 with wrap-around and no-match status), Top, Open in Notepad and a clear missing/unreadable README message. Verified 54/54 checks in PowerShell 5.1 and pwsh including parser/renderer tests and a live dialog smoke test.'),
    @('Immutable offsite copies (ADV-06)', 'Section 4 adds the Immutable Offsite Copies panel (provider Off/Rotated USB-folder/S3-compatible Object Lock/Azure immutable blob, retention days, keep last, provider fields, status line, Save Settings, Validate Config, Copy Locked Vault Now). Rotated folder copies are read-only <Vault>_Offsite_0001_<yyyyMMdd_HHmmss>.vhd with recovered numbering and retention pruning; S3 uploads use AWS SigV4 plus x-amz-object-lock-mode and x-amz-object-lock-retain-until-date; Azure uploads use Put Blob with x-ms-immutability-policy-mode: locked and x-ms-immutability-policy-until-date (RFC 1123). Per-vault status JSON (offsite_status*.json) drives the panel, 3-2-1 Copy 3/status detail and HTML report rows. Lock-VaultVHD wires -OffsiteOptions/-OffsiteStatusPath into LOCK VAULT, auto-lock, FormClosing and auto-backup (skipped when post-backup verification fails); failures become lock warnings. Verified 239/239 checks in PowerShell 5.1 and pwsh including local HTTP S3/Azure success and error paths, SigV4 vector/recomputation, folder retention/numbering, UI/config and report wiring.'),
    @('Tamper-evident audit log (ADV-07)', 'Section 8 adds the Tamper-Evident Audit Log panel with a verification/counts/last-event status line, tooltip and Verify Audit Log / Export Audit Log buttons. Create, Open, Backup, Lock, Restore, Alert, Verify and Repair events (including failure/abort paths and scheduled auto-backup aborts) append hash-chained JSONL entries (Seq, Timestamp, Event, Result, Profile, VaultId, VaultName, Actor, Machine, redacted Details, PrevHash, SHA-256 Hash) to per-vault audit_log*.jsonl files with a .head.json anchor. Test-AuditLog detects edits, reorders, middle deletions, tail truncation/deletion, missing/corrupt anchors, malformed JSON and empty logs; Add-AuditLogEntry refuses to append to an invalid log. ConvertFrom-AuditJson uses -DateKind String on PowerShell 7.5+ for stable hashing across PS 5.1/pwsh. Export-AuditLog writes CSV/JSON/JSONL and warns when verification fails; the HTML report adds an Audit Log (ADV-07) section and Protection Layers row. Verified 290/290 checks in PowerShell 5.1 and pwsh including tamper cases, append refusal, redaction, exports, UI handlers, report escaping and source wiring.'),
    @('Protection Health Dashboard (ADV-08)', 'A PROTECTION HEALTH card now sits first at the top of the scroll area (existing sections shifted down 310 px) with Refresh and rows for overall status (PROTECTED/ATTENTION/AT RISK with counts), live vault state and BitLocker encryption status, last backup/verification/restore-drill timeline, flags and a 13-layer ListView (Layer, Status, Detail / exact failure reason) with tooltips. Get-ProtectionHealthReport evaluates Not configured/missing VHD/locked/attached/open-locked/open-unlocked/inaccessible/unknown states, live BitLocker method/protection/volume status, recovery-key protector/export tracking (RecoveryKeyExportedAt, RecoveryKeyVerifiedAt saved per vault), read-only/VSS/WORM/CFA/secondary/offsite status, 7-day backup staleness and latest failed backup attempts, verification/restore-drill results, and disabled/failed/missed schedules (last result plus hex code). Flags surface stale backups, missing recovery keys, failed schedules and other layer errors. The tray tooltip (63 chars) and menu show live status, summary, flags, Layer details submenu and quick actions (Open + Backup, Open Vault, Lock Vault Now, Verify Vault, Restore Files, Restore Drill, Export Recovery Key), refreshed when the menu opens and after key actions. The HTML report adds Protection Health (ADV-08) and Protection Health Layers tables with HTML-encoded values. Verified 169/169 checks in PowerShell 5.1 and pwsh covering live/encryption states, all 13 layers and exact failure reasons, recovery-key tracking, staleness/last failure, schedule failures/missed runs, flags, tray tooltip/menu/quick-action state, report escaping, layout/card border and refresh/event wiring.'),
    @('Signed installer, updates & privilege separation (ADV-09)', 'Version 2.0.0 is shown in the title bar, header version label, startup log and About SecureVault Backup dialog (release notes, build date/publisher/developer, privilege mode, helper status) with signed Check for Updates / Download Update actions. New-SignedUpdateManifest.ps1 writes latest.json and signs canonical fields with RSA-SHA256 (private-key XML/PFX/thumbprint); Check-ForUpdates enforces HTTPS (loopback HTTP only for local tests), 256 KB cap, pinned-key signature, version/URL/SHA-256/size/field validation; Invoke-SignedUpdateDownload enforces max size, byte length, SHA-256, Authenticode Valid and optional pinned signer thumbprint, deleting failed .part files before Start-UpdateInstaller can launch a verified installer. Launch_SecureVault.bat and installed shortcuts run the GUI with -PrivilegeSeparation, routing disk/BitLocker/VSS/read-only/WORM/CFA/schedule operations through the allowlisted 18-operation SecureVault.Helper.ps1 protocol (strict message paths/ids, 64 KB limit, validated paths/drive letters/diskpart scripts/task fields, arbitrary-command rejection, password non-echo) with a single-UAC persistent helper session (one UAC prompt per GUI run) and --elevated whole-app fallback; smartcard removal/listing and health BitLocker queries also use the helper. Build-Installer.ps1 produces a self-extracting EXE with .sha256 sidecar (supports -PfxPath/-CertificateThumbprint/-TimestampServer/-RequireSignature/-SkipSign) and Install-SecureVault.ps1/Uninstall_SecureVault.ps1 handle per-user or -AllUsers install, Start Menu/Desktop shortcuts, uninstall registry entry and data-preserving removal. Verified 575/575 checks in PowerShell 5.1 and pwsh plus unsigned build, signed manifest generation and silent temp-dir install/uninstall smoke test.'),
    @('Offline vault resize (user-requested)', 'Attach Existing Vault mode adds Resize Vault... for growing an existing fixed-size .vhd (up to 2,097,152 MB / 2 TB) without losing backup data. Test-VaultResizeRequest validates path/target/free space (growth + 256 MB buffer); Resize-VaultVHD rejects attached/open/in-use vaults and in-use mount letters, preserves/clears READ-ONLY, expands the detached VHD via diskpart, attaches/unlocks BitLocker on the temporary letter, extends partition 1, re-locks/detaches with -SkipHashUpdate, restores READ-ONLY, refreshes the VHD SHA-256 baseline, updates stored SizeMB/config/views and writes Resize audit events (OK/WARN/FAIL). Failures attempt cleanup/detach, restore READ-ONLY, refresh hash when touched and audit FAIL. Helper Diskpart validation now accepts expand vdisk maximum=<n> (1..2097152 numeric range), extend and extend filesystem without changing the 18-operation allowlist. Resize target-size dialog (Show-ResizeVaultDialog) provides quick 5/6/8/10/12/15/20 GB preset buttons that auto-fill the editable MB box with live MB/GB and extra-space preview, disabling presets at/below current size. Verified 102/102 resize checks plus 11/11 live dialog smoke checks (preset click fills MB, disabled low preset, custom typing, invalid Continue stays open, Cancel returns null) in PowerShell 5.1 and pwsh covering validation, mocked diskpart/BitLocker flow, attached/open-handle/in-use-letter blocks, READ-ONLY restoration, failure cleanup/audit, UI wiring, parse/BOM/CRLF checks; live elevated diskpart/BitLocker resize validation remains pending and the real vault was not touched.'),
    @('Advanced scheduling & retention (ADV-10)', 'Scheduled Auto-Backup adds GFS snapshot retention (per-vault GfsEnabled/GfsDaily/GfsWeekly/GfsMonthly/GfsYearly; union of newest KeepCount plus latest daily/Monday-week/month/year snapshots, 0 disables a bucket, unrecognized folder names preserved/reported), missed-backup catch-up (Task Scheduler StartWhenAvailable plus GUI-startup Get-MissedBackupReport/Invoke-MissedBackupCatchUp/Invoke-StartupMissedBackupCatchUp with 15-minute grace, NextRunTime/StartDate anchoring, CreatedAt/StartDate gating and schedule_catchup.json dedupe), AC-power/network conditions (RunOnACPowerOnly/RequireNetwork applied when adding or via Apply Conditions, encoded in Task Scheduler settings and enforced at AutoBackup runtime with a WARN audit event + exit 0), bandwidth throttling (BandwidthLimitKBps: Robocopy /IPG plus throttled stream/file copies for snapshots/secondary/rotated-folder offsite and S3/Azure HTTP uploads, preserving timestamps/read-only attributes), and schedule conflict/overlap/missed warnings (30-minute window, 14-day horizon) in the schedule panel, Add Schedule result and Protection Health Schedule layer. Helper ScheduleRegister supports UpdateExisting and condition fields without changing the 18-operation allowlist. Verified 66/66 checks in PowerShell 5.1 and pwsh plus parse/BOM/CRLF checks.'),
    @('New-folder ransomware false positive & least-privilege mirror (2027-01-01)', 'Adding new folders or files to an existing vault no longer triggers a ransomware Source Change Alert or post-backup anomaly warning. Test-SourceChangeAnomaly and Test-BackupAnomaly now evaluate only previously baselined files (size/timestamp or hash modifications and deletions, including rename detection), log additions separately, ignore source roots removed from the configuration, and still alert on genuine mass encryption/deletion/rename. Backup mirroring now uses Robocopy /COPY:DAT instead of /COPYALL so non-elevated (least-privilege) GUI backups do not fail with Robocopy exit 16 (missing Manage Auditing privilege) and skip every new folder; exit codes >=8 are logged as warnings. Verified with a dedicated regression harness in PowerShell 5.1 and pwsh.'),
    @('Single UAC prompt per GUI session (2027-01-01)', 'Opening/closing a vault and other privileged actions no longer trigger repeated Windows UAC prompts. The least-privilege GUI now starts SecureVault.Helper.ps1 once in persistent session mode (-Persistent -SessionId <32hex> -ParentProcessId <pid> -BaseDir <helper-dir>) and reuses that elevated process for all later allowlisted operations; the helper stops on a stop sentinel at GUI close, exits automatically when the parent GUI process ends, and is restarted only if it dies. Session messages use strict req_/resp_<session32hex>_<32hex>.json names, matching ids, the 18-operation allowlist, path/field validation and atomic response writes; the classic one-shot req_/resp_<32hex>.json protocol remains for already-elevated runs and compatibility. Verified 56/56 checks in PowerShell 5.1 and pwsh (one helper launch across repeated calls, one-shot compatibility, disallowed operations, session isolation, stop/parent-exit cleanup, UAC cancel, crash recovery, admin one-shot path, parse/BOM/CRLF).'),
    @('Notifications & Reporting (ADV-11)', 'Section 8 adds the Notifications & Reporting panel ($pnlNotify) with minimum alert severity (Info/Warning/Critical), quiet hours (overnight ranges supported; Critical bypasses), SMTP email alerts (server/port/SSL/from/to/user/password stored in DPAPI config) and Send Test Email, dead-man''s-switch enable/days, Notification Templates... (email subject/body, Slack, Teams, Discord with {Severity} {Title} {Message} {Timestamp} {Date} {Time} {Profile} {Vault} {Tool} tokens and Restore Defaults), report trend checkbox and format combo. Send-SecureVaultAlert centralizes policy and delivery; Get-WebhookChannel/New-WebhookPayload auto-detect Slack/Discord/Teams/Generic and send channel-specific JSON (Slack text, Discord content+username, Teams MessageCard with severity themeColor, generic text/content/title/severity). Get-BackupTrendSummary aggregates the last 25 history rows (successful backups, warnings/errors, duration, changed files, size MB, history window). Dead-man''s-switch (Test-DeadMansSwitch/Invoke-DeadMansSwitchCheck/Invoke-StartupDeadManSwitchCheck) runs at GUI startup, on a 15-minute timer and after auto-backup success/failure, raises a Critical alert and deduplicates per vault in deadman_alert*.json using a compact yyyyMMddHHmmss LastAlertFor key; state is removed when backups are healthy. New-BackupReport supports HTML, PDF and Both with optional trend summary; New-SimplePdf writes a dependency-free multi-page PDF; the HTML/PDF Report dialog selects format/trend/folder. Verified 181/181 checks in PowerShell 5.1 and pwsh plus parse/BOM/CRLF checks; live SMTP/webhook delivery still needs real credentials/endpoints.'),
    @('Move-aware anomaly/burst handling, prompt wording and history normalization (2027-01-02)', 'Test-MonitorBurstAnomaly ignores Created events (new files, copied files and newly added folders) while still detecting Changed/Deleted/Renamed bursts. Test-SourceChangeAnomaly pairs removed baseline entries with added entries sharing the same length|LastWriteTimeUtcTicks signature and Test-BackupAnomaly pairs missing previous-manifest hashes with added latest-manifest hashes, counting moves rather than changes; genuine modifications/deletions still alert. Security prompts state actions explicitly: pre-open canary/source-change YES=ABORT (recommended)/NO=continue (RISKY); VHD hash YES=CONTINUE anyway (RISKY)/NO=ABORT and keep the vault closed; insufficient space YES=continue/NO=abort. Add-HistoryEntryItems/ConvertTo-HistoryEntryList/Read-BackupHistoryFile flatten legacy nested {"value":[...]} history rows (Windows PowerShell ConvertFrom-Json pipeline quirk) and filter malformed rows for Get-BackupHistory, Add-BackupHistory, Get-VaultStatusInfo and the dashboard; history is rewritten cleanly on the next add. Real state confirmed latest valid backup 2026-12-29 13:07:03 and legacy malformed row at index 3 handled. Verified 13/13 regression checks in PowerShell 5.1 and pwsh.'),
    @('Automated test suite & CI (ADV-12)', 'Added Tests\TestHarness.ps1 (AST loads all 317 main and 16 helper functions into an isolated dynamic module without launching the GUI; Pester 3.4/5.x-compatible Assert-* helpers, module-scoped function/cmdlet stubs, isolated APPDATA/LOCALAPPDATA sandbox and temp cleanup), six Pester suite files (85 tests) and Tests\Run-Tests.ps1 (Pester 3.4+ on Windows PowerShell 5.1 and Pester 5.x on PowerShell 7, non-zero exit on failures or zero tests). Coverage: vault create/mount/dismount/lock failures and cleanup; CFA/read-only retry/WORM/restore path safety/manifest compare/restore drill/repair candidates; profile storage migration and DPAPI/plain config migration; runtime conditions/quiet time/schedule overlap/missed-run catch-up/task lifecycle; helper allowlist/protocol/path/diskpart/atomic responses. Test-HelperPath now also rejects Windows-invalid filename characters (< > | ? *). Added .github/workflows/ci.yml (parse and Pester tests on PS 5.1 and pwsh, doc generation, smoke/unsigned package checks and artifact upload), Tests\Invoke-SmokeTest.ps1 (required files/version/18-operation allowlist, parse, BOM/CRLF, docx structure/markers, full suite, temp unsigned installer plus SHA-256 sidecar) and RELEASE_CHECKLIST.md (source/CI/signing/install/uninstall/disposable-vault/manual external checks). Verified 85/85 on PowerShell 5.1/Pester 3.4.0 and PowerShell 7.7.1/Pester 5.7.1; parse 0 errors; BOM/CRLF preserved. Live signed-build/SMTP/webhook/S3/Azure/hardware checks remain manual.')
)
$alt = $false
foreach ($ch in $changes) {
    $chRows += TableDataRow -Cells @($ch[0], $ch[1]) -Widths $chCols -Alt $alt
    $alt = -not $alt
}
$body += Table -Rows $chRows -TotalWidth 9072

# ══════════════════════════════════════════════════════════════════════════════
#  ASSEMBLE FULL document.xml
# ══════════════════════════════════════════════════════════════════════════════

$docXml = @"
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document
  xmlns:wpc="http://schemas.microsoft.com/office/word/2010/wordprocessingCanvas"
  xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"
  xmlns:o="urn:schemas-microsoft-com:office:office"
  xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
  xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math"
  xmlns:v="urn:schemas-microsoft-com:vml"
  xmlns:wp14="http://schemas.microsoft.com/office/word/2010/wordprocessingDrawing"
  xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
  xmlns:w10="urn:schemas-microsoft-com:office:word"
  xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
  xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml"
  xmlns:wpg="http://schemas.microsoft.com/office/word/2010/wordprocessingGroup"
  xmlns:wpi="http://schemas.microsoft.com/office/word/2010/wordprocessingInk"
  xmlns:wne="http://schemas.microsoft.com/office/word/2006/wordml"
  xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape"
  mc:Ignorable="w14 wp14">
  <w:body>
    $body
    <w:sectPr>
      <w:footerReference w:type="default" r:id="rId2"/>
      <w:pgSz w:w="12240" w:h="15840"/>
      <w:pgMar w:top="1080" w:right="1080" w:bottom="1080" w:left="1080" w:header="720" w:footer="720" w:gutter="0"/>
    </w:sectPr>
  </w:body>
</w:document>
"@

# ══════════════════════════════════════════════════════════════════════════════
#  STYLES  (Heading1, Heading2, Heading3, Normal, code, footer etc.)
# ══════════════════════════════════════════════════════════════════════════════
$stylesXml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
          xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <w:docDefaults>
    <w:rPrDefault>
      <w:rPr>
        <w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:cs="Calibri"/>
        <w:sz w:val="22"/><w:szCs w:val="22"/>
        <w:color w:val="404040"/>
        <w:lang w:val="en-US"/>
      </w:rPr>
    </w:rPrDefault>
    <w:pPrDefault>
      <w:pPr>
        <w:spacing w:after="160" w:line="276" w:lineRule="auto"/>
      </w:pPr>
    </w:pPrDefault>
  </w:docDefaults>
  <w:style w:type="paragraph" w:styleId="Normal">
    <w:name w:val="Normal"/>
    <w:pPr><w:spacing w:after="160"/></w:pPr>
    <w:rPr>
      <w:rFonts w:ascii="Calibri" w:hAnsi="Calibri"/>
      <w:sz w:val="22"/><w:szCs w:val="22"/>
      <w:color w:val="404040"/>
    </w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Heading1">
    <w:name w:val="Heading 1"/>
    <w:basedOn w:val="Normal"/>
    <w:pPr>
      <w:keepNext/>
      <w:spacing w:before="320" w:after="120"/>
      <w:outlineLvl w:val="0"/>
      <w:pBdr>
        <w:bottom w:val="single" w:sz="6" w:space="4" w:color="1F3864"/>
      </w:pBdr>
    </w:pPr>
    <w:rPr>
      <w:b/><w:bCs/>
      <w:rFonts w:ascii="Calibri" w:hAnsi="Calibri"/>
      <w:sz w:val="32"/><w:szCs w:val="32"/>
      <w:color w:val="1F3864"/>
    </w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Heading2">
    <w:name w:val="Heading 2"/>
    <w:basedOn w:val="Normal"/>
    <w:pPr>
      <w:keepNext/>
      <w:spacing w:before="240" w:after="80"/>
      <w:outlineLvl w:val="1"/>
    </w:pPr>
    <w:rPr>
      <w:b/><w:bCs/>
      <w:rFonts w:ascii="Calibri" w:hAnsi="Calibri"/>
      <w:sz w:val="26"/><w:szCs w:val="26"/>
      <w:color w:val="2E75B6"/>
    </w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Heading3">
    <w:name w:val="Heading 3"/>
    <w:basedOn w:val="Normal"/>
    <w:pPr>
      <w:keepNext/>
      <w:spacing w:before="160" w:after="60"/>
      <w:outlineLvl w:val="2"/>
    </w:pPr>
    <w:rPr>
      <w:b/><w:bCs/>
      <w:rFonts w:ascii="Calibri" w:hAnsi="Calibri"/>
      <w:sz w:val="22"/><w:szCs w:val="22"/>
      <w:color w:val="00A896"/>
    </w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Footer">
    <w:name w:val="footer"/>
    <w:basedOn w:val="Normal"/>
    <w:pPr>
      <w:jc w:val="center"/>
      <w:spacing w:before="0" w:after="0"/>
    </w:pPr>
    <w:rPr>
      <w:sz w:val="18"/><w:szCs w:val="18"/>
      <w:color w:val="808080"/>
    </w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Header">
    <w:name w:val="header"/>
    <w:basedOn w:val="Normal"/>
    <w:pPr><w:jc w:val="right"/><w:spacing w:before="0" w:after="0"/></w:pPr>
    <w:rPr><w:sz w:val="18"/><w:color w:val="808080"/></w:rPr>
  </w:style>
  <w:style w:type="character" w:styleId="Hyperlink">
    <w:name w:val="Hyperlink"/>
    <w:rPr><w:color w:val="0563C1"/><w:u w:val="single"/></w:rPr>
  </w:style>
</w:styles>
'@

# ══════════════════════════════════════════════════════════════════════════════
#  NUMBERING (bullet=1, numbered=2)
# ══════════════════════════════════════════════════════════════════════════════
$numberingXml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:abstractNum w:abstractNumId="0">
    <w:multiLevelType w:val="hybridMultilevel"/>
    <w:lvl w:ilvl="0">
      <w:start w:val="1"/>
      <w:numFmt w:val="bullet"/>
      <w:lvlText w:val="&#x2022;"/>
      <w:lvlJc w:val="left"/>
      <w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr>
      <w:rPr><w:rFonts w:ascii="Symbol" w:hAnsi="Symbol" w:hint="default"/><w:color w:val="2E75B6"/><w:sz w:val="22"/></w:rPr>
    </w:lvl>
  </w:abstractNum>
  <w:abstractNum w:abstractNumId="1">
    <w:multiLevelType w:val="hybridMultilevel"/>
    <w:lvl w:ilvl="0">
      <w:start w:val="1"/>
      <w:numFmt w:val="decimal"/>
      <w:lvlText w:val="%1."/>
      <w:lvlJc w:val="left"/>
      <w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr>
      <w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri"/><w:color w:val="1F3864"/><w:b/><w:sz w:val="22"/></w:rPr>
    </w:lvl>
  </w:abstractNum>
  <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
  <w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num>
</w:numbering>
'@

# ══════════════════════════════════════════════════════════════════════════════
#  FOOTER (page numbers)
# ══════════════════════════════════════════════════════════════════════════════
$footerXml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:p>
    <w:pPr>
      <w:pStyle w:val="Footer"/>
      <w:jc w:val="center"/>
      <w:spacing w:before="0" w:after="0"/>
    </w:pPr>
    <w:r><w:rPr><w:sz w:val="18"/><w:color w:val="808080"/></w:rPr><w:t xml:space="preserve">SecureVault Backup Tool — Complex To Easy    |    Developed by Aarif Rashid    |    Page </w:t></w:r>
    <w:r><w:rPr><w:sz w:val="18"/><w:color w:val="808080"/></w:rPr><w:fldChar w:fldCharType="begin"/></w:r>
    <w:r><w:rPr><w:sz w:val="18"/><w:color w:val="808080"/></w:rPr><w:instrText xml:space="preserve"> PAGE </w:instrText></w:r>
    <w:r><w:rPr><w:sz w:val="18"/><w:color w:val="808080"/></w:rPr><w:fldChar w:fldCharType="separate"/></w:r>
    <w:r><w:rPr><w:sz w:val="18"/><w:color w:val="808080"/></w:rPr><w:t>1</w:t></w:r>
    <w:r><w:rPr><w:sz w:val="18"/><w:color w:val="808080"/></w:rPr><w:fldChar w:fldCharType="end"/></w:r>
    <w:r><w:rPr><w:sz w:val="18"/><w:color w:val="808080"/></w:rPr><w:t xml:space="preserve"> of </w:t></w:r>
    <w:r><w:rPr><w:sz w:val="18"/><w:color w:val="808080"/></w:rPr><w:fldChar w:fldCharType="begin"/></w:r>
    <w:r><w:rPr><w:sz w:val="18"/><w:color w:val="808080"/></w:rPr><w:instrText xml:space="preserve"> NUMPAGES </w:instrText></w:r>
    <w:r><w:rPr><w:sz w:val="18"/><w:color w:val="808080"/></w:rPr><w:fldChar w:fldCharType="separate"/></w:r>
    <w:r><w:rPr><w:sz w:val="18"/><w:color w:val="808080"/></w:rPr><w:t>1</w:t></w:r>
    <w:r><w:rPr><w:sz w:val="18"/><w:color w:val="808080"/></w:rPr><w:fldChar w:fldCharType="end"/></w:r>
  </w:p>
</w:ftr>
'@

# ══════════════════════════════════════════════════════════════════════════════
#  SETTINGS
# ══════════════════════════════════════════════════════════════════════════════
$settingsXml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:settings xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:zoom w:percent="100"/>
  <w:defaultTabStop w:val="720"/>
  <w:compat>
    <w:compatSetting w:name="compatibilityMode" w:uri="http://schemas.microsoft.com/office/word" w:val="15"/>
  </w:compat>
</w:settings>
'@

# ══════════════════════════════════════════════════════════════════════════════
#  FONT TABLE
# ══════════════════════════════════════════════════════════════════════════════
$fontTableXml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:fonts xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:font w:name="Calibri"><w:panose1 w:val="020F0502020204030204"/><w:charset w:val="00"/><w:family w:val="swiss"/><w:pitch w:val="variable"/></w:font>
  <w:font w:name="Courier New"><w:panose1 w:val="02070309020205020404"/><w:charset w:val="00"/><w:family w:val="modern"/><w:pitch w:val="fixed"/></w:font>
  <w:font w:name="Symbol"><w:panose1 w:val="05050102010706020507"/><w:charset w:val="02"/><w:family w:val="roman"/><w:pitch w:val="variable"/></w:font>
</w:fonts>
'@

# ══════════════════════════════════════════════════════════════════════════════
#  RELATIONSHIPS
# ══════════════════════════════════════════════════════════════════════════════
$relsXml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>
  <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/>
</Relationships>
'@

$wordRelsXml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles"      Target="styles.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer"      Target="footer1.xml"/>
  <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings"    Target="settings.xml"/>
  <Relationship Id="rId4" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/fontTable"   Target="fontTable.xml"/>
  <Relationship Id="rId5" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering"   Target="numbering.xml"/>
</Relationships>
'@

$contentTypesXml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml"  ContentType="application/xml"/>
  <Override PartName="/word/document.xml"  ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
  <Override PartName="/word/styles.xml"    ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
  <Override PartName="/word/settings.xml"  ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml"/>
  <Override PartName="/word/fontTable.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.fontTable+xml"/>
  <Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/>
  <Override PartName="/word/footer1.xml"   ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/>
  <Override PartName="/docProps/core.xml"  ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>
  <Override PartName="/docProps/app.xml"   ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>
</Types>
'@

$coreXml = @"
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties"
  xmlns:dc="http://purl.org/dc/elements/1.1/"
  xmlns:dcterms="http://purl.org/dc/terms/"
  xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
  <dc:title>SecureVault Backup Tool — Developer Documentation</dc:title>
  <dc:subject>5-Layer Anti-Ransomware Encrypted Offline Backup for Windows</dc:subject>
  <dc:creator>Aarif Rashid</dc:creator>
  <cp:lastModifiedBy>Aarif Rashid</cp:lastModifiedBy>
  <cp:keywords>PowerShell, Backup, BitLocker, Ransomware, VHD, Windows, Security</cp:keywords>
  <dc:description>Complete developer reference for the SecureVault Backup Tool PowerShell application.</dc:description>
  <dcterms:created xsi:type="dcterms:W3CDTF">$(Get-Date -Format 'yyyy-MM-ddTHH:mm:ssZ')</dcterms:created>
  <dcterms:modified xsi:type="dcterms:W3CDTF">$(Get-Date -Format 'yyyy-MM-ddTHH:mm:ssZ')</dcterms:modified>
</cp:coreProperties>
"@

$appXml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties">
  <Application>SecureVault DocGen / Microsoft Office Word</Application>
  <Pages>1</Pages>
  <Words>1</Words>
  <Characters>1</Characters>
  <Company>Complex To Easy</Company>
</Properties>
'@

# ══════════════════════════════════════════════════════════════════════════════
#  PACKAGE INTO .docx (ZIP)
# ══════════════════════════════════════════════════════════════════════════════

Write-Host "Building SecureVault_Documentation.docx ..."

# Remove old file if exists
if (Test-Path $OutPath) { Remove-Item $OutPath -Force }

# Create ZIP stream
$ms = New-Object System.IO.MemoryStream
$zip = New-Object System.IO.Compression.ZipArchive($ms, [System.IO.Compression.ZipArchiveMode]::Create, $true)

function AddEntry {
    param([System.IO.Compression.ZipArchive]$Archive, [string]$EntryName, [string]$Content)
    $entry  = $Archive.CreateEntry($EntryName, [System.IO.Compression.CompressionLevel]::Optimal)
    $writer = New-Object System.IO.StreamWriter($entry.Open(), [System.Text.Encoding]::UTF8)
    $writer.Write($Content)
    $writer.Close()
}

AddEntry $zip '[Content_Types].xml'               $contentTypesXml
AddEntry $zip '_rels/.rels'                        $relsXml
AddEntry $zip 'word/document.xml'                  $docXml
AddEntry $zip 'word/_rels/document.xml.rels'       $wordRelsXml
AddEntry $zip 'word/styles.xml'                    $stylesXml
AddEntry $zip 'word/numbering.xml'                 $numberingXml
AddEntry $zip 'word/settings.xml'                  $settingsXml
AddEntry $zip 'word/fontTable.xml'                 $fontTableXml
AddEntry $zip 'word/footer1.xml'                   $footerXml
AddEntry $zip 'docProps/core.xml'                  $coreXml
AddEntry $zip 'docProps/app.xml'                   $appXml

$zip.Dispose()

# Write to disk
$fileBytes = $ms.ToArray()
$ms.Dispose()
[System.IO.File]::WriteAllBytes($OutPath, $fileBytes)

$size = [Math]::Round((Get-Item $OutPath).Length / 1KB, 1)
Write-Host "Done! Saved to: $OutPath  ($size KB)"
Write-Host "Sections: 13  |  Tables: 9  |  Pages: ~19"
