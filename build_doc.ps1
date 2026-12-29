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
$kwRows += TableDataRow -Cells @('Privileges Required','Administrator') -Widths $kwCols -Alt $true
$kwRows += TableDataRow -Cells @('GUI Framework','Windows Forms (no external dependencies)') -Widths $kwCols -Alt $false
$kwRows += TableDataRow -Cells @('Backup Engine','Robocopy /MIR (built-in Windows)') -Widths $kwCols -Alt $true
$kwRows += TableDataRow -Cells @('Script File','SecureVaultBackup.ps1') -Widths $kwCols -Alt $false
$kwRows += TableDataRow -Cells @('Version','December 2026') -Widths $kwCols -Alt $true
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
$body += Bullet -BoldPrefix '/COPYALL' -Text ' — Copies all attributes, timestamps, and security descriptors'
$body += Bullet -BoldPrefix '/R:2 /W:3' -Text ' — Retry up to 2 times, waiting 3 seconds between attempts'
$body += Bullet -BoldPrefix '/NP /NFL /NDL' -Text ' — Suppresses verbose output for cleaner logs'
$body += Bullet -BoldPrefix '/XF /XD' -Text ' — Applies each source''s effective exclude rules (global plus per-source) to matching files and folders at any depth, or to source-relative paths'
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
$body += Body 'The new manifest is compared against the previous run. If more than 40% of files changed their hash in a single run, a ransomware warning alert is triggered in the GUI and logged to the Windows Event Log in auto-backup mode. The threshold is configurable.'

$body += H3 'Step 5 — Version Snapshot Pruning'
$body += Body 'Old version snapshots are automatically pruned to keep only the last N versions (default: 5, configurable between 1 and 20). The oldest directories in Backup_Versions\ are removed first.'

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
$body += Numbered -Text 'User sets password at vault creation (strength-validated in real time)'
$body += Numbered -Text 'Password is encrypted with DPAPI (ProtectedData.Protect, CurrentUser scope) and stored at %APPDATA%\SecureVaultTool\vaultpwd.dat'
$body += Numbered -Text 'On every unlock, the password dialog is always shown — the saved password is only used to pre-fill the field, not to silently unlock'
$body += Numbered -Text 'Exception: auto-backup mode (Task Scheduler, no GUI) uses the saved password silently — this is the only silent path'
$body += Numbered -Text 'After 3 incorrect attempts the dialog closes and displays recovery key guidance'

$body += H2 'VHD Integrity Verification'
$body += Body 'Before every mount, a SHA-256 hash of the entire .vhd file is computed and compared against a DPAPI-encrypted baseline stored at %APPDATA%\SecureVaultTool\vault_hash.dat. A mismatch indicates the vault was modified while offline (e.g. by ransomware targeting backup files directly).'
$body += Bullet -Text 'GUI mode: user is warned and can proceed at their own risk'
$body += Bullet -Text 'Auto-backup mode: backup is aborted, event is logged to Windows Event Log, webhook alert is sent'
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
$body += Body 'After each successful backup SecureVault stores a metadata baseline of every non-excluded source file (size and LastWriteTimeUtc) at %APPDATA%\SecureVaultTool\source_baseline.json (or source_baseline_<profile>.json for named profiles). Before the vault is mounted or unlocked, both GUI OPEN+BACKUP and auto-backup compare the current source files against this baseline. If 40% or more of the files (and at least 5 files) changed since the last backup, a Source Change Alert warns of possible ransomware activity while the vault is still closed. In the GUI, Yes aborts (recommended) and No continues at your own risk; auto-backup aborts with exit code 4 and never opens the vault. Files excluded by current global or per-source rules are ignored, and the baseline is refreshed only after a successful backup.'

$body += H2 'Continuous Ransomware Monitoring (ADV-03)'
$body += Body 'While SecureVault is open, the continuous ransomware monitor watches every configured source folder with a background FileSystemWatcher (events buffered in a thread-safe C# queue) and rechecks hidden canary files on canary events and at least every 2 seconds. Global and per-source exclude rules are applied, repeated events for one file count once, and a Burst alert fires when at least 20 distinct non-excluded files change, are created, deleted or renamed within 10 seconds (configurable via MonitorBurstThreshold and MonitorBurstWindowSeconds).'
$body += Bullet -BoldPrefix 'Alerts' -Text ': canary tampered/missing, mass activity burst, watcher buffer overflow/error, or an optional allowed-process policy violation. Each alert is logged in red, recorded in history as ALERT (with kind/details), written to Event Log, sent to the configured webhook, shown as a tray balloon and, in interactive mode, shown in a warning dialog. Alerts use a 60-second cooldown per kind/message.'
$body += Bullet -BoldPrefix 'Optional Defender quick scan' -Text ': the Protection Layers checkbox "Trigger Windows Defender quick scan on detection" runs Start-MpScan -ScanType QuickScan in a hidden background PowerShell process when Defender is available.'
$body += Bullet -BoldPrefix 'Optional allowed-process policy' -Text ': while the vault is open, processes whose executable is inside the vault drive or whose command line references the vault drive letter are compared against the allowed process list (default explorer.exe, powershell.exe, pwsh.exe; names with or without .exe or full paths accepted). The running SecureVault PowerShell process and system PIDs are ignored; unauthorized processes raise a ProcessPolicy alert.'
$body += Bullet -BoldPrefix 'Backup pause' -Text ': during an active backup, alerts are non-blocking and set a pause flag; Start-VaultBackup stops at the next checkpoint (start, before/after each source mirror, before/after manifest generation, before completion), throws, and the GUI reports that the backup was paused. AutoBackup starts the monitor with the profile settings, applies the same checkpoints, locks the vault and exits with code 5.'
$body += Body 'Settings are persisted per profile in the DPAPI-encrypted config: MonitorEnabled (default true), MonitorDefenderScan (default false), MonitorProcessPolicy (default false), MonitorAllowedProcesses (default explorer.exe, powershell.exe, pwsh.exe), MonitorBurstThreshold (default 20) and MonitorBurstWindowSeconds (default 10). Older configs without these fields load with those defaults. The monitor restarts when sources, global/per-source excludes, the active profile or the enable checkbox change, and its watchers/timer are disposed on FormClosed.'

$body += H2 'Recovery Key'
$body += Body 'During vault creation, the recovery key export dialog is shown in a forced loop. The user cannot advance past this step without either exporting the key or explicitly clicking "Cancel" to accept the risk of permanent data loss. The key is a plain text file recommended to be stored on an offline USB drive kept separately from the PC.'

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
$body += Body 'SecureVault supports multiple independent backup schedules via Windows Task Scheduler. Each schedule registers a separate task named SecureVaultAutoBackup_N. The task remembers the profile it was created under and invokes the script with -AutoBackup -ProfileName "<profile>", so each schedule loads its own DPAPI-encrypted config and saved password. All auto-backup runs are completely silent — no GUI is shown.'
$body += Body 'The schedule list displays a Profile column showing which profile each task will use.'

$body += H2 'Scheduler Configuration'
$sCols  = @('2268','6804')
$sRows  = TableHeaderRow -Headers @('Setting','Details') -Widths $sCols
$sRows += TableDataRow -Cells @('Intervals','Daily, every 2 days, every 3 days, Weekly') -Widths $sCols -Alt $false
$sRows += TableDataRow -Cells @('Run Time','Any time (e.g. 10:00, 20:00)') -Widths $sCols -Alt $true
$sRows += TableDataRow -Cells @('Multiple Schedules','Yes — unlimited (e.g. 10 am AND 8 pm)') -Widths $sCols -Alt $false
$sRows += TableDataRow -Cells @('StartWhenAvailable','Yes — runs at next opportunity if PC was off') -Widths $sCols -Alt $true
$sRows += TableDataRow -Cells @('Execution Time Limit','2 hours') -Widths $sCols -Alt $false
$sRows += TableDataRow -Cells @('Multiple Instances','IgnoreNew — prevents overlapping runs') -Widths $sCols -Alt $true
$sRows += TableDataRow -Cells @('Run Level','Highest (Administrator)') -Widths $sCols -Alt $false
$sRows += TableDataRow -Cells @('Logon Type','Interactive (uses saved DPAPI password)') -Widths $sCols -Alt $true
$sRows += TableDataRow -Cells @('Post-backup verification','Optional "Verify after backup (SHA-256)" checkbox (VerifyAfterBackup, default off) — runs the full vault scrub after each scheduled backup') -Widths $sCols -Alt $false
$sRows += TableDataRow -Cells @('Ransomware monitor (ADV-03)','Runs during auto-backup with the profile monitor settings (canary watch, burst detection, optional allowed-process policy and Defender quick scan); pause checkpoints abort with exit code 5 and still lock the vault') -Widths $sCols -Alt $true
$body  += Table -Rows $sRows -TotalWidth 9072
$body  += Spacer

$body += H2 'Auto-Backup Execution Sequence'
$body += Numbered -Text 'Load DPAPI-encrypted config for the scheduled profile from disk'
$body += Numbered -Text 'Verify canary files in all source directories — abort before mounting if a tracked canary is missing or tampered (exit code 2)'
$body += Numbered -Text 'Compare current source files against the saved baseline — abort before mounting if >=40% (minimum 5 files) changed (exit code 4)'
$body += Numbered -Text 'Start the continuous ransomware monitor with saved settings (canary watch, burst detection, optional allowed-process policy and Defender quick scan); backup pause checkpoints abort with exit code 5 and still lock the vault'
$body += Numbered -Text 'Compute SHA-256 hash of .vhd file and verify against stored baseline — abort if mismatch'
$body += Numbered -Text 'Mount VHD using diskpart scripting'
$body += Numbered -Text 'Unlock BitLocker using DPAPI-saved password (no user interaction required)'
$body += Numbered -Text 'Temporarily lift WORM deny-delete so the backup mirror can update'
$body += Numbered -Text 'Check available vault space against total source size — abort (and re-arm WORM on lock) if insufficient'
$body += Numbered -Text 'Run optional pre-backup PowerShell/batch script'
$body += Numbered -Text 'Execute Start-VaultBackup: snapshot -> Robocopy mirror -> SHA-256 manifest -> anomaly check -> prune'
$body += Numbered -Text 'Run optional post-backup PowerShell/batch script'
$body += Numbered -Text 'Replant canary files in source directories and refresh the source change baseline'
$body += Numbered -Text 'If "Verify after backup (SHA-256)" is enabled, run full vault verification (manifest + hash chain), record VERIFY or VERIFY-FAIL, and on failure send Event Log/webhook alerts and leave the existing secondary copy untouched'
$body += Numbered -Text 'Re-arm WORM deny-delete, lock BitLocker, and dismount VHD via the shared Lock-VaultVHD helper'
$body += Numbered -Text 'Verify Read-Only attribute was actually set on the .vhd file (Layer 2)'
$body += Numbered -Text 'Create VSS snapshot (Layer 3)'
$body += Numbered -Text 'Copy locked .vhd to secondary destination (Layer 5)'
$body += Numbered -Text 'Report any protection-layer warnings in the log, event log, and webhook message'
$body += Numbered -Text 'Write result to Windows Event Log (Source: SecureVaultBackup, EventId: 1001)'
$body += Numbered -Text 'Send webhook alert (Slack, Teams, Discord, or custom HTTP endpoint)'
$body += Numbered -Text 'Prune auto-backup log files older than 30 days'
$body += Body 'Exit codes: 0 success, 1 error, 2 canary alert, 3 insufficient space, 4 source change alert, 5 ransomware monitor paused the run (vault locked), 6 integrity verification failed (vault still locked, secondary copy preserved).'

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

$body += H2 'USB Auto-Detection'
$body += Body 'A WMI event watcher (Win32_VolumeChangeEvent, EventType=2) monitors for newly inserted USB drives in the background. On USB insertion:'
$body += Bullet -Text 'If the secondary path field is empty, it is auto-filled with the USB drive letter'
$body += Bullet -Text 'If the vault is currently locked, a dialog offers to copy the vault to the USB as a secondary backup'

$body += H2 'Vault Health Check'
$body += Body 'Runs chkdsk /scan on the mounted vault drive via cmd to detect NTFS filesystem errors. Available from the tools menu while the vault is open. Reports pass/fail with recommendations.'

$body += H2 'Secure File Delete'
$body += Body 'Individual files are overwritten with zeros in 3 passes (DoD-style wipe) before deletion. The file stream is wrapped in a try/finally block to guarantee the handle is always closed even if an exception occurs during the wipe passes. For directories, cipher /w is used to wipe free space on the drive.'

$body += H2 'HTML Backup Report'
$body += Body 'Generates a fully styled HTML report covering:'
$body += Bullet -Text 'Last 25 runs (backups, restores, verifications, restore drills, monitor ALERT rows) with status, file count, duration, destination and Details'
$body += Bullet -Text 'Latest verification, restore-drill and ransomware monitor alert summaries and manifest-chain protection status'
$body += Bullet -Text 'Active protection layer status (BitLocker, Read-Only, VSS, CFA, Secondary Copy, Hash, Canary, Continuous Monitor)'
$body += Bullet -Text 'Vault file path and current schedule status'
$body += Body 'The report auto-opens in the default browser on generation.'

$body += H2 'Pre/Post Backup Scripts'
$body += Body 'Custom PowerShell or batch scripts can be configured to run immediately before and after each backup in both GUI mode and auto-backup mode. Useful for:'
$body += Bullet -Text 'Stopping/starting database services before backup'
$body += Bullet -Text 'Flushing application caches'
$body += Bullet -Text 'Sending custom notifications to internal systems'
$body += Bullet -Text 'Triggering post-backup integrity checks'

$body += H2 'Webhook Alerts'
$body += Body 'A webhook URL can be configured to receive real-time backup success and failure notifications via HTTP POST. The JSON payload includes a text/content field compatible with Slack, Microsoft Teams, Discord, and generic HTTP endpoints.'
$body += Code 'Payload: { "text": "...", "content": "..." }'

$body += H2 'Vault Size Suggestion'
$body += Body 'Scans all configured source paths, totals their size, and recommends a vault size of 2.5× the total source data. This accommodates the live mirror (1×) plus multiple version snapshots with room to grow.'

$body += H2 'System Tray Integration'
$body += Body 'The tool minimises to the system tray when the window is closed. A balloon tip notifies the user. The tray right-click menu provides: Show SecureVault, Lock Vault Now, and Exit.'

$body += H2 'Auto-Lock on Close'
$body += Body 'If the vault is mounted (open) when the application window is closed, a Yes/No/Cancel dialog prompts to lock and dismount the vault first — preventing accidental exposure.'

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
$rRows += TableDataRow -Cells @('Privileges','Administrator (required for diskpart, BitLocker, VSS, CFA)') -Widths $rCols -Alt $false
$rRows += TableDataRow -Cells @('BitLocker','Windows Pro, Enterprise, or Education (Home can run without encryption)') -Widths $rCols -Alt $true
$rRows += TableDataRow -Cells @('VHD Support','Built-in on all Windows 10/11 editions') -Widths $rCols -Alt $false
$rRows += TableDataRow -Cells @('Windows Defender','Required for Controlled Folder Access (Layer 4)') -Widths $rCols -Alt $true
$rRows += TableDataRow -Cells @('External Dependencies','None — pure PowerShell + built-in Windows tools') -Widths $rCols -Alt $false
$body  += Table -Rows $rRows -TotalWidth 9072
$body  += Spacer

$body += H2 'How to Run'
$body += Body 'Option A (recommended):'
$body += Code 'Right-click Launch_SecureVault.bat -> Run as Administrator'
$body += Spacer
$body += Body 'Option B (PowerShell direct):'
$body += Code 'powershell -ExecutionPolicy Bypass -File SecureVaultBackup.ps1'
$body += Spacer
$body += Body 'Option C (auto-backup / Task Scheduler mode):'
$body += Code 'powershell -ExecutionPolicy Bypass -WindowStyle Hidden -NonInteractive -File SecureVaultBackup.ps1 -AutoBackup [-ProfileName "Work"]'
$body += Body 'If -ProfileName is omitted (for example in a legacy scheduled task), the Default profile is used.'

$body += H2 'First-Time Setup Workflow'
$body += Numbered -Text 'Select "Create New Vault" — choose a .vhd path, size (MB), drive letter, and vault label'
$body += Numbered -Text 'Enable BitLocker encryption and set a strong password meeting all requirements'
$body += Numbered -Text 'Export the recovery key to an offline USB drive (mandatory prompt)'
$body += Numbered -Text 'Add source folders/files in Section (3) — supports drag-and-drop from Explorer'
$body += Numbered -Text 'Configure protection layers in Section (4) (read-only, VSS, CFA, secondary copy path)'
$body += Numbered -Text 'Click OPEN + BACKUP to run the first full backup'
$body += Numbered -Text 'Click LOCK VAULT when done — all protection layers are applied automatically'
$body += Numbered -Text '(Optional) Set up a schedule in Section (5) for fully automatic unattended backups'

$body += H2 'File Locations'
$fCols  = @('3500','5572')
$fRows  = TableHeaderRow -Headers @('File','Purpose') -Widths $fCols
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\config.json','Default profile settings — DPAPI-encrypted') -Widths $fCols -Alt $false
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\config_<profile>.json','Named profile settings — DPAPI-encrypted') -Widths $fCols -Alt $true
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\vaultpwd.dat','Saved vault password (Default profile) — DPAPI-encrypted') -Widths $fCols -Alt $false
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\vaultpwd_<profile>.dat','Saved vault password (named profile) — DPAPI-encrypted') -Widths $fCols -Alt $true
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\backup_history.json','Last 25 run records (backup, restore, verify, restore drill) with status and details') -Widths $fCols -Alt $false
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\vault_hash.dat','VHD integrity hash baseline — DPAPI-encrypted') -Widths $fCols -Alt $true
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\source_baseline.json','Default profile pre-open source change baseline (size + LastWriteTimeUtc)') -Widths $fCols -Alt $false
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\source_baseline_<profile>.json','Named profile pre-open source change baseline') -Widths $fCols -Alt $true
$fRows += TableDataRow -Cells @('%APPDATA%\SecureVaultTool\profiles.json','Saved profile names and last active profile') -Widths $fCols -Alt $false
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
    @('Dismount-VaultVHD',        'Locks BitLocker (skips if unencrypted), detaches VHD, verifies detach and throws if still attached; safe when already offline'),
    @('Enable-VaultBitLocker',    'Enables BitLocker XtsAes256 with password protector; returns $true/$false so create can warn instead of claiming clean success'),
    @('Start-VaultBackup',        'Full backup pipeline: version snapshot -> Robocopy /MIR (with global + per-source /XF /XD excludes) -> _backup_sources.json metadata -> SHA-256 manifest + manifest-chain append -> anomaly check -> prune'),
    @('Enable-VaultBitLocker',    'Formats the mounted VHD with BitLocker AES-256, sets password and recovery key protectors'),
    @('Unlock-VaultBitLocker',    'Shows styled password dialog (up to 3 attempts), supports DPAPI pre-fill of saved password'),
    @('Save-VaultPassword',       'DPAPI-encrypts the vault password and writes to vaultpwd.dat'),
    @('Load-VaultPassword',       'DPAPI-decrypts and returns the saved vault password'),
    @('Save-Config',              'Serialises all UI settings to JSON, DPAPI-encrypts, writes to config.json'),
    @('Load-Config',              'Reads config.json (DPAPI or legacy plain JSON), populates UI controls, auto-migrates plain JSON to DPAPI'),
    @('Save-VhdHash',             'Computes SHA-256 of the .vhd file, DPAPI-encrypts with timestamp, stores in vault_hash.dat'),
    @('Test-VhdHash',             'Reads stored hash, recomputes current hash, returns $true if match, $false on mismatch'),
    @('Test-BackupAnomaly',       'Compares current SHA-256 manifest against previous; warns if >40% of files changed (configurable)'),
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
    @('Test-SourceChangeAnomaly', 'Pre-open comparison of live source metadata against the baseline; alerts at >=40% and >=5 changed files; ignores currently excluded files'),
    @('Initialize-MonitorEventType', 'Compiles the C# SecureVaultMonitorBuffer (thread-safe ConcurrentQueue) that receives FileSystemWatcher events off the UI thread'),
    @('Start-RansomwareMonitor', 'Starts per-source FileSystemWatcher watchers, resets monitor state/cooldowns and attaches the UI drain timer'),
    @('Restart-RansomwareMonitor', 'Rebuilds monitor watchers from the current source list, global/per-source exclude rules and current options'),
    @('Stop-RansomwareMonitor', 'Disposes watchers and timer and clears monitor buffers/state on exit or when monitoring is disabled'),
    @('Invoke-RansomwareMonitorTick', 'Drains buffered file events, applies excludes, prunes old events, runs the canary check, burst detection and optional process-policy check'),
    @('Test-MonitorBurstAnomaly', 'Counts distinct non-excluded event paths within the burst window and builds a mass file activity burst alert at or above threshold'),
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
    @('Copy-VaultToSecondary',    'Copies locked .vhd file to configured secondary destination; returns $true/$false'),
    @('Test-WormDenyAce',         'Identifies the SecureVault Everyone deny-delete ACE while preserving unrelated deny rules'),
    @('Set-WormMode',             'Adds/removes deny-delete ACL for Everyone SID idempotently; scoped removal preserves unrelated deny ACEs; returns $true/$false'),
    @('Set-VaultWormProtection',  'Applies or lifts WORM deny-delete across all Backup_* folders on a mounted vault drive'),
    @('Lock-VaultVHD',            'Shared lock sequence: WORM before detach, BitLocker lock, verified dismount, read-only, VSS, secondary copy; returns Warnings[]'),
    @('Remove-SecureFile',        '3-pass zero-overwrite with try/finally stream close, then Remove-Item; cipher /w for directories'),
    @('Change-VaultPassword',     'Snapshots existing protector IDs before adding new, removes only pre-existing ones — no GUID sort'),
    @('Show-RestoreDialog',       'Restore 2.0 UI: point selector, search, preview, Compare Points tab, conflict policy, original-path/relative-folder restore, optional SHA-256 verify and RESTORE/RESTORE-WARN history'),
    @('Register-BackupTask',      'Creates Windows Scheduled Task with StartWhenAvailable, 2h limit, IgnoreNew policy'),
    @('Get-AllBackupTasks',       'Returns all SecureVaultAutoBackup_* tasks from Task Scheduler'),
    @('Remove-BackupTask',        'Unregisters a specific scheduled task by name'),
    @('Get-BackupTaskStatus',     'Returns formatted status string for all schedules including next/last run times'),
    @('Send-WebhookAlert',        'HTTP POST with JSON payload to configured Slack/Teams/Discord/custom endpoint'),
    @('Send-EmailAlert',          'SMTP over TLS port 587 with credential-based auth; accepts To, From, Subject, Body'),
    @('New-BackupReport',         'Generates styled HTML report of last 25 runs (with Details), latest verification/drill summaries and protection layer status'),
    @('Test-PasswordStrength',    'Returns list of unmet requirements; empty list = strong password'),
    @('Get-VaultSizeSuggestion',  'Scans source paths, returns recommended vault size at 2.5× total source data'),
    @('Register-UsbWatcher',      'Starts WMI event watcher for Win32_VolumeChangeEvent type 2 (drive arrival)'),
    @('Test-VaultHealth',         'Runs chkdsk /scan on mounted vault drive, parses output for error keywords'),
    @('Add-BackupHistory',        'Prepends run record to backup_history.json with optional Details (capped at 25 entries; statuses include OK/WARN/ERR/ALERT/VERIFY/VERIFY-FAIL/DRILL/DRILL-FAIL/RESTORE/RESTORE-WARN)'),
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
    @('/COPYALL',     'Copies all file info: data, attributes, timestamps, NTFS security, owner, auditing info'),
    @('/R:2',         'Retry count — retry failed file copies up to 2 times before logging as skipped'),
    @('/W:3',         'Wait seconds — wait 3 seconds between retry attempts'),
    @('/NP',          'No progress — suppresses percentage progress output for cleaner log files'),
    @('/NFL',         'No file list — suppresses listing of individual file names in output'),
    @('/NDL',         'No directory list — suppresses listing of directory names in output'),
    @('/XF [pattern]','Exclude files matching a name/wildcard (e.g. *.tmp, *.log, Thumbs.db) or source-relative path (e.g. src\main.cs)'),
    @('/XD [pattern]','Exclude directories matching a name/wildcard (e.g. node_modules, .bin, dist) or source-relative path (e.g. src\generated)')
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
$body += Bullet -BoldPrefix 'Single vault per profile:' -Text ' Each profile supports one VHD vault. Multiple vaults require multiple profiles.'
$body += Bullet -BoldPrefix 'Continuous monitoring scope:' -Text ' Live canary watching and burst detection run on the SecureVault UI timer while the app is open or for the duration of a scheduled auto-backup run; SecureVault does not install a Windows service. Allowed-process checks use CIM process data every 5 seconds while the vault is open. A FileSystemWatcher buffer overflow raises a MonitorError alert rather than silently missing activity.'

# ══════════════════════════════════════════════════════════════════════════════
#  SECTION 12 — CHANGELOG
# ══════════════════════════════════════════════════════════════════════════════
$body += PageBreak
$body += H1 '12. Changelog'

$body += H2 'December 2026 — Latest Release'

$chCols  = @('2268','6804')
$chRows  = TableHeaderRow -Headers @('Component','Fix Description') -Widths $chCols
$changes = @(
    @('Load-Config (migration)',     'Legacy plain-text config.json was read but never re-encrypted. The catch block now immediately re-encrypts the raw JSON bytes with DPAPI and writes them back, replacing the plain-text file on first launch.'),
    @('Set-VaultReadOnly (retry)',   'Graduated back-off sleep ran before the first attempt, adding a guaranteed 2-second delay even on success. Sleep now occurs only between failed attempts — first try is immediate.'),
    @('Change-VaultPassword (GUID)', 'Old BitLocker protectors were identified by sorting all password protectors by KeyProtectorId (a GUID — not chronological). Fixed by snapshotting existing protector IDs before adding the new one, then removing only those pre-captured IDs.'),
    @('Remove-SecureFile (stream)',  'FileStream opened for the 3-pass zero-wipe was not closed when an exception occurred during the write loop. Wrapped in try/finally — stream is now always closed before Remove-Item is called.'),
    @('Set-WormMode OFF (ACL)',      'All Deny ACEs on the folder were removed, not just the one SecureVault added. Fixed to filter specifically on the Everyone (S-1-1-0) deny-delete rule, leaving unrelated deny entries untouched.'),
    @('Lock vault hardening',        'LOCK VAULT now uses one shared Lock-VaultVHD sequence. WORM is applied before BitLocker lock and detach, dismount failure throws instead of claiming success, read-only is verified and can use CFA-allowlisted attrib.exe, and layer failures are shown as warnings rather than a clean success dialog.'),
    @('Create vault hardening',      'CREATE VAULT validates drive-letter input, existing files and in-use letters before diskpart, verifies the new drive and label, cleans up only its own partial VHD on failure, and warns clearly when BitLocker encryption fails.'),
    @('Pre-open source checks',      'GUI OPEN+BACKUP and AutoBackup now verify canary files and compare source metadata against a per-profile baseline (source_baseline.json) before mounting/unlocking the vault. A Source Change Alert (>=40% and at least 5 files changed) lets the GUI abort with the vault still closed; AutoBackup aborts with exit code 4. Excluded files are ignored, brand-new sources no longer raise a missing-canary false alarm, and the baseline is refreshed after each successful backup.'),
    @('Auto-backup log pruning',     'AutoBackup_*.log files accumulated indefinitely (730+ files/year at twice-daily). A pruning step now runs at the start of each auto-backup and removes logs older than 30 days.'),
    @('Restore Experience 2.0 (ADV-01)', 'Restore dialog now offers file/folder search with match count, text/image preview with metadata and manifest SHA-256, a Compare Points tab (Added/Removed/Changed/Unchanged), conflict policies (Ask/Overwrite/Skip/KeepBoth) with "(restored)" naming, restore-to-original using _backup_sources.json metadata for D:\ E:\ and other drives, relative-path folder restore, optional post-restore SHA-256 verification against the point manifest, and RESTORE/RESTORE-WARN history.'),
    @('Integrity verification & manifest chain (ADV-02)', 'Every backup appends to a hash-chained history at Backup_Integrity\manifest_chain.json. Verify Vault runs a full scrub of Backup_Current against _backup_manifest_sha256.json (missing/modified/extra files), validates every chain link and binds the current manifest to the latest chain entry. Replaceable metadata names and hidden files are handled consistently.'),
    @('Restore drill & one-click repair (ADV-02)', 'Restore Drill copies up to 5 sample files to a temp folder, verifies SHA-256 against the manifest, cleans up and records DRILL/DRILL-FAIL. Repair Vault lists secondary-copy and VSS-snapshot candidates (skipping a secondary path identical to the target), validates the VHD "conectix" signature, preserves the damaged vault as *.damaged_<timestamp>, replaces it and restores read-only.'),
    @('Scheduled verify, history & report (ADV-02)', 'Section 5 adds a persisted "Verify after backup (SHA-256)" checkbox (VerifyAfterBackup, default false). Scheduled runs verify after backup, alert via log/Event Log/webhook on failure, exit with code 6, keep the last good secondary copy untouched, and still lock the vault. History list and HTML report show VERIFY/VERIFY-FAIL/DRILL/DRILL-FAIL/RESTORE/RESTORE-WARN statuses, a Details column and latest verification/drill summaries.'),
    @('Mount/attach hardening (2026-12-28)', 'Fixed "Vault was attached but drive X: did not appear" when reopening a vault whose VHD was already attached and BitLocker-locked: Mount-VaultVHD is idempotent (skips already-done attach/assign), accepts a locked volume through partition-to-VHD letter verification (Test-VaultVolumeAssigned), reports a clear error if the vault is attached on a different letter, and Unlock/AutoBackup wait for the filesystem path (Wait-VaultDrivePath). OPEN+BACKUP/OPEN ONLY/AutoBackup skip the offline hash check while the disk is attached; AutoBackup verifies drive accessibility before copying.'),
    @('Continuous ransomware monitoring (ADV-03)', 'Protection Layers now includes monitor enable, optional Defender quick scan on detection, and optional allowed-process policy with editable allowlist. A C# FileSystemWatcher queue plus UI timer continuously rechecks canaries and detects mass change/rename/delete bursts (default 20 distinct non-excluded files / 10 s), honoring global and per-source excludes. Alerts (canary, burst, process policy, watcher error) are recorded as ALERT history rows and sent to log, Event Log, webhook and tray balloon with 60-second cooldown; active backups pause at checkpoints in Start-VaultBackup and the GUI reports the pause. AutoBackup starts the monitor with saved settings, pauses at checkpoints, locks the vault and exits with code 5. Settings persist per profile (MonitorEnabled, MonitorDefenderScan, MonitorProcessPolicy, MonitorAllowedProcesses, MonitorBurstThreshold, MonitorBurstWindowSeconds) with backward-compatible defaults; watchers restart on source/exclude/profile changes and stop on FormClosed.')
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
Write-Host "Sections: 12  |  Tables: 9  |  Pages: ~18"
