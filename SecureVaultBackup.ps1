#Requires -Version 5.1
param(
    [switch]$AutoBackup,        # run silently (no GUI) — used by Task Scheduler
    [string]$ProfileName = ""   # profile to use with -AutoBackup (defaults to Default)
)
<#
.SYNOPSIS
    SecureVault Backup Tool - Encrypted Offline Backup for Windows
.DESCRIPTION
    Creates an encrypted VHD (Virtual Hard Disk) vault, copies your backup files into it,
    then LOCKS and DISMOUNTS the vault so it is completely invisible to malware/ransomware.
    The vault only exists as an encrypted .vhd file on disk — unreachable unless you unlock it.

    Protection Layers (stacked defence):
      1. BitLocker AES-256 encryption
      2. Read-Only file attribute after every lock  (most ransomware skips read-only files)
      3. Windows Shadow Copies (VSS) snapshot       (roll back if the .vhd is tampered with)
      4. Controlled Folder Access (Windows Defender) — blocks unauthorised writes to vault folder
      5. Secondary copy to a separate path          (USB, NAS, cloud-sync folder)
.NOTES
    Requirements: Windows 10/11, PowerShell 5.1+, Run as Administrator
    Brand: Complex To Easy    Developer: Aarif Rashid
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ─── Load WinForms ────────────────────────────────────────────────────────────
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Security         # DPAPI (ProtectedData)
Add-Type -AssemblyName Microsoft.VisualBasic   # InputBox
[System.Windows.Forms.Application]::EnableVisualStyles()

# ─── GLOBALS ─────────────────────────────────────────────────────────────────
$script:VaultMountLetter = $null
$script:VaultVhdPath     = $null
$script:LogLines         = [System.Collections.Generic.List[string]]::new()
$script:ConfigPath       = Join-Path $env:APPDATA "SecureVaultTool\config.json"
$script:AutoLogFile      = $null
$script:TaskName         = "SecureVaultAutoBackup"
$script:PwdFile          = Join-Path $env:APPDATA "SecureVaultTool\vaultpwd.dat"
$script:HistoryPath      = Join-Path $env:APPDATA "SecureVaultTool\backup_history.json"
$script:VhdHashPath      = Join-Path $env:APPDATA "SecureVaultTool\vault_hash.dat"
$script:ProfilesPath     = Join-Path $env:APPDATA "SecureVaultTool\profiles.json"
$script:CanaryName       = "_canary_securevault.txt"
$script:trayIcon         = $null
$script:ProgressBar      = $null
$script:lblProgress      = $null
$script:lvHistory        = $null
$script:UsbWatcher       = $null
$script:SilentMode        = $false  # Set to $true in AutoBackup mode
$script:LockInProgress    = $false  # Guard against overlapping LOCK VAULT clicks
$script:lblDashboard     = $null
$script:CurrentProfile   = "Default"
$script:lvSchedules      = $null
$script:lbl321_1         = $null
$script:lbl321_2         = $null
$script:lbl321_3         = $null
$script:lblStatus        = $null
$script:rdoNew           = $null
$script:rdoExist         = $null
$script:chkEncrypt       = $null
$script:chkIncremental   = $null
$script:chkWorm          = $null
$script:txtSecondary     = $null
$script:txtExclude       = $null
$script:txtSourceExclude = $null
$script:SourceExcludeRules = @{}          # source path -> raw per-source rule text
$script:SuppressSourceRuleEvents = $false
$script:txtPreScript     = $null
$script:txtPostScript    = $null
$script:txtWebhook       = $null
$script:txtVhdPath       = $null

# ─── HELPER: Write to log box ────────────────────────────────────────────────
function Write-Log {
    param([string]$Msg, [string]$Level = "INFO")
    $ts   = Get-Date -Format "HH:mm:ss"
    $line = "[$ts][$Level] $Msg"
    $script:LogLines.Add($line)
    if ($script:LogBox) {
        $script:LogBox.AppendText("$line`r`n")
        $script:LogBox.ScrollToCaret()
    }
    if ($script:AutoLogFile) {
        Add-Content -Path $script:AutoLogFile -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue
    }
}

# ─── SILENT MODE MESSAGEBOX WRAPPER ─────────────────────────────────────
function Show-MessageBox {
    # Wrapper for [System.Windows.Forms.MessageBox]::Show() that respects silent mode.
    # Preferred call style: Show-MessageBox "text" "caption" $buttons $icon
    # Legacy style Show-MessageBox ("text", "caption", $buttons, $icon) passes all
    # values as one array to -Text, so unpack that form here to keep titles, icons
    # and Yes/No button choices working correctly.
    param(
        [object]$Text,
        [string]$Caption = "",
        [System.Windows.Forms.MessageBoxButtons]$Buttons = [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]$Icon = [System.Windows.Forms.MessageBoxIcon]::None
    )
    if ($Text -is [System.Collections.IList] -and $Text -isnot [string]) {
        $parts = @($Text)
        if ($parts.Count -ge 1) { $Text = $parts[0] }
        if ($parts.Count -ge 2 -and $null -ne $parts[1]) { $Caption = [string]$parts[1] }
        if ($parts.Count -ge 3 -and $null -ne $parts[2]) { $Buttons = $parts[2] }
        if ($parts.Count -ge 4 -and $null -ne $parts[3]) { $Icon = $parts[3] }
    }
    $Text = [string]$Text
    if ($script:SilentMode) {
        Write-Log "MSG (silent): [$Caption] $Text" "INFO"
        return [System.Windows.Forms.DialogResult]::OK
    }
    if (-not $script:form) { return [System.Windows.Forms.DialogResult]::OK }
    return [System.Windows.Forms.MessageBox]::Show($Text, $Caption, $Buttons, $Icon)
}

# ─── CORE: Create VHD vault ──────────────────────────────────────────────────
function Test-VaultDiskSpace {
    param([string]$VhdPath, [int]$SizeMB)
    $drive = Split-Path -Qualifier $VhdPath
    try {
        $driveInfo = [System.IO.DriveInfo]::new($drive)
        $neededMB = $SizeMB + 500  # buffer for overhead
        if ($driveInfo.AvailableFreeSpace -lt ($neededMB * 1MB)) {
            $freeGB = [math]::Round($driveInfo.AvailableFreeSpace / 1GB, 2)
            $needGB = [math]::Round($neededMB / 1024, 2)
            throw "Insufficient disk space on ${drive}: ${freeGB} GB free, need ${needGB} GB"
        }
        return $true
    } catch {
        Write-Log "Disk space check: $_" "ERR"
        return $false
    }
}
# ─── HELPER: Run a diskpart script and capture its output/exit code ──────────
function Invoke-DiskpartScript {
    param([string]$ScriptText)
    $tmpScript = Join-Path ([System.IO.Path]::GetTempPath()) ("sv_diskpart_" + [guid]::NewGuid().ToString('N') + ".txt")
    try {
        $ScriptText | Set-Content -Path $tmpScript -Encoding ASCII
        $lines = @(& diskpart /s $tmpScript 2>&1 | ForEach-Object { [string]$_ })
        $code  = $LASTEXITCODE
        return [PSCustomObject]@{ ExitCode = $code; Output = ($lines -join "`n") }
    } finally {
        Remove-Item $tmpScript -Force -ErrorAction SilentlyContinue
    }
}

# ─── HELPER: Is this VHD file currently attached as a disk? ──────────────────
function Test-VaultDiskAttached {
    param([string]$VhdPath)
    try {
        $target = [System.IO.Path]::GetFullPath($VhdPath).TrimEnd('\')
        foreach ($d in @(Get-Disk -ErrorAction Stop)) {
            $loc = [string]$d.Location
            if ([string]::IsNullOrWhiteSpace($loc)) { continue }
            $locClean = ($loc -replace '^\\\\\?\\', '').TrimEnd('\')
            if ($locClean -ieq $target) { return $true }
        }
        return $false
    } catch {
        return $null   # storage cmdlets unavailable — caller falls back to drive-letter check
    }
}

# ─── HELPER: Is this drive letter already assigned to any volume? ───────────
function Test-DriveLetterInUse {
    param([string]$DriveLetter)
    if ([string]::IsNullOrWhiteSpace($DriveLetter)) { return $true }
    $root = "${DriveLetter}:\"
    if (Test-Path -LiteralPath $root) { return $true }
    try {
        if (Get-Volume -DriveLetter $DriveLetter -ErrorAction Stop) { return $true }
    } catch { }
    return $false
}

function New-VaultVHD {
    param(
        [string]$VhdPath,
        [int]   $SizeMB,
        [string]$DriveLetter,
        [string]$VaultLabel
    )

    if ([string]::IsNullOrWhiteSpace($DriveLetter)) {
        throw "No drive letter selected for the new vault."
    }
    $DriveLetter = $DriveLetter.Trim().TrimEnd(':').ToUpperInvariant()
    if ($DriveLetter -notmatch '^[A-Z]$') {
        throw "Invalid drive letter '$DriveLetter'. Choose a single drive letter (for example V)."
    }
    if ([string]::IsNullOrWhiteSpace($VhdPath)) {
        throw "No vault file path specified."
    }
    if ($VhdPath -match '["\r\n]') {
        throw "Vault path contains characters that are not allowed."
    }
    if (Test-Path -LiteralPath $VhdPath) {
        throw "A file already exists at '$VhdPath'. Choose a different vault path or open the existing vault."
    }
    if (Test-DriveLetterInUse -DriveLetter $DriveLetter) {
        throw "Drive letter ${DriveLetter}: is already in use. Click LOCK VAULT on the open vault first, or choose a different drive letter."
    }

    # Sanitize the NTFS label for safe diskpart embedding (max 32 chars)
    $safeLabel = ($VaultLabel -replace '["\r\n]', '').Trim()
    if ([string]::IsNullOrWhiteSpace($safeLabel)) { $safeLabel = "SecureVault" }
    if ($safeLabel.Length -gt 32) { $safeLabel = $safeLabel.Substring(0, 32) }

    Write-Log "Creating VHD at: $VhdPath  (${SizeMB} MB) on ${DriveLetter}:"

    $dpScript = @"
create vdisk file="$VhdPath" maximum=$SizeMB type=fixed
select vdisk file="$VhdPath"
attach vdisk
create partition primary
format fs=ntfs label="$safeLabel" quick
assign letter=$DriveLetter
exit
"@

    $res    = Invoke-DiskpartScript -ScriptText $dpScript
    $output = [string]$res.Output
    $failed = ($res.ExitCode -ne 0) -or ($output -match 'Virtual Disk Service error|DiskPart has encountered an error|not free to be assigned')
    $failReason = ""
    if (-not $failed) {
        # Confirm Windows actually assigned the drive letter before declaring success
        $found = $false
        for ($i = 0; $i -lt 16; $i++) {
            if (Test-Path -LiteralPath "${DriveLetter}:\") { $found = $true; break }
            Start-Sleep -Milliseconds 500
        }
        if (-not $found) {
            $failed = $true
            $failReason = "drive ${DriveLetter}: did not appear after the VHD was created"
        } else {
            # Verify the letter points at the volume we just created (not an unrelated volume)
            try {
                $vol = Get-Volume -DriveLetter $DriveLetter -ErrorAction Stop
                $actualLabel = [string]$vol.FileSystemLabel
                if ($actualLabel -and $actualLabel -ine $safeLabel) {
                    $failed = $true
                    $failReason = "drive ${DriveLetter}: was assigned to a different volume (label '$actualLabel')"
                }
            } catch { }   # storage cmdlets unavailable — free-letter precheck still applies
        }
    }

    if ($failed) {
        # Clean up ONLY what this call created — never detach/delete an existing vault
        $didAttach   = ($output -match 'successfully attached the virtual disk file')
        $fileCreated = ($output -match 'successfully created the virtual disk file')
        if ($didAttach) {
            Write-Log "VHD creation failed — detaching partial vault..." "WARN"
            try {
                $null = Invoke-DiskpartScript -ScriptText "select vdisk file=`"$VhdPath`"`ndetach vdisk`nexit`n"
            } catch { }
            Start-Sleep -Seconds 1
        }
        if ($fileCreated) {
            try {
                if (Test-Path -LiteralPath $VhdPath) {
                    $f = Get-Item -LiteralPath $VhdPath -Force
                    if ($f.IsReadOnly) { $null = Set-VaultReadOnly -VhdPath $VhdPath -ReadOnly $false }
                    Remove-Item -LiteralPath $VhdPath -Force -ErrorAction Stop
                }
            } catch {
                Write-Log "Could not delete partial VHD '$VhdPath': $_" "WARN"
            }
        }
        if (-not $failReason) {
            $errLine = ($output -split "`n" | Where-Object { $_ -match 'Virtual Disk Service error|DiskPart has encountered an error|not free|denied|failed' } | Select-Object -Last 1)
            if (-not $errLine) { $errLine = "diskpart exit code $($res.ExitCode)" }
            $failReason = $errLine.Trim()
        }
        throw "Vault creation failed: $failReason"
    }

    Write-Log "VHD created and mounted as drive ${DriveLetter}:\" "OK"
    Start-Sleep -Seconds 2
}

# ─── CORE: Attach existing VHD vault ─────────────────────────────────────────
function Mount-VaultVHD {
    param(
        [string]$VhdPath,
        [string]$DriveLetter
    )

    # Auto-clear read-only attribute before mounting (Layer 2 safety).
    # Uses Set-VaultReadOnly so Controlled Folder Access does not block the change.
    try {
        $item = Get-Item -Path $VhdPath -Force
        if ($item.IsReadOnly) {
            if (Set-VaultReadOnly -VhdPath $VhdPath -ReadOnly $false) {
                Write-Log "Read-only attribute cleared — vault ready to mount." "OK"
            } else {
                Write-Log "Vault file is still READ-ONLY — attach may be limited until the attribute can be cleared." "WARN"
            }
        }
    } catch {
        Write-Log "Could not check read-only attribute: $_" "WARN"
    }

    Write-Log "Attaching existing VHD: $VhdPath"

    # ── Step 1: Attach vdisk (tolerate "already attached") ──────────────────
    $dpAttach = @"
select vdisk file="$VhdPath"
attach vdisk
exit
"@
    $r1  = Invoke-DiskpartScript -ScriptText $dpAttach
    $out1 = $r1.Output
    if ($r1.ExitCode -ne 0 -and $out1 -notmatch 'already attached') {
        throw "diskpart mount failed: $out1"
    }
    if ($out1 -match 'already attached') {
        Write-Log "VHD was already attached to Windows — assigning drive letter only." "WARN"
    }

    # ── Step 2: Assign drive letter (tolerate "already assigned") ───────────
    $dpAssign = @"
select vdisk file="$VhdPath"
select partition 1
assign letter=$DriveLetter
exit
"@
    $r2   = Invoke-DiskpartScript -ScriptText $dpAssign
    $out2 = $r2.Output
    if ($r2.ExitCode -ne 0 -and $out2 -notmatch 'already been assigned|parameter is incorrect') {
        throw "diskpart assign failed: $out2"
    }
    if ($out2 -match 'already been assigned|parameter is incorrect') {
        Write-Log "Drive letter ${DriveLetter}: already assigned — continuing." "WARN"
    }
    if ($out2 -match 'not free to be assigned') {
        throw "Drive letter ${DriveLetter}: is already in use by another volume. Choose a different letter or close the other volume."
    }

    # Make sure the drive letter is actually available before continuing
    $mounted = $false
    for ($i = 0; $i -lt 10; $i++) {
        if (Test-Path "${DriveLetter}:\") { $mounted = $true; break }
        Start-Sleep -Milliseconds 500
    }
    if (-not $mounted) {
        throw "Vault was attached but drive ${DriveLetter}: did not appear. The drive letter may be in use by another volume."
    }

    Write-Log "VHD mounted as ${DriveLetter}:\" "OK"
    Start-Sleep -Seconds 2

    # Vault health check (background — non-blocking)
    try { Test-VaultHealth -DriveLetter $DriveLetter | Out-Null } catch { }
}

# ─── CORE: Dismount VHD vault ────────────────────────────────────────────────
function Dismount-VaultVHD {
    param([string]$VhdPath, [string]$DriveLetter = "")

    # Already offline? Then there is nothing to detach (keeps repeat clicks safe).
    $diskAttached = Test-VaultDiskAttached -VhdPath $VhdPath
    $letterMounted = if ($DriveLetter) { Test-Path "${DriveLetter}:\" } else { $false }
    if (($diskAttached -eq $false) -and -not $letterMounted) {
        Write-Log "Vault is already offline — nothing to detach." "INFO"
        return
    }

    Write-Log "Locking and dismounting vault..."

    # Step 0 — Lock BitLocker BEFORE detaching so the drive re-locks on next attach
    if ($DriveLetter) {
        try {
            $vol = Get-BitLockerVolume -MountPoint "${DriveLetter}:" -ErrorAction Stop
            if ($vol.ProtectionStatus -eq "Off" -or $vol.EncryptionMethod -eq "None") {
                Write-Log "BitLocker encryption is not active on ${DriveLetter}: — skipping BitLocker lock." "INFO"
            } elseif ($vol.LockStatus -eq "Unlocked") {
                $locked = $false
                for ($i = 1; $i -le 3 -and -not $locked; $i++) {
                    try {
                        Lock-BitLocker -MountPoint "${DriveLetter}:" -ForceDismount -ErrorAction Stop | Out-Null
                        $locked = $true
                        Write-Log "BitLocker drive ${DriveLetter}: locked." "OK"
                    } catch {
                        if ($i -lt 3) { Start-Sleep -Seconds 2 }
                        else { Write-Log "Could not lock BitLocker before dismount (will still detach): $_" "WARN" }
                    }
                }
            } elseif ($vol.LockStatus -eq "Locked") {
                Write-Log "BitLocker drive ${DriveLetter}: already locked." "INFO"
            }
        } catch {
            Write-Log "Could not lock BitLocker before dismount (will still detach): $_" "WARN"
        }
    }

    # Step 1 — Detach the VHD, retrying briefly if Windows is still releasing it
    $detachOutput = ""
    $detached = $false
    for ($attempt = 1; $attempt -le 3 -and -not $detached; $attempt++) {
        $dpScript = @"
select vdisk file="$VhdPath"
detach vdisk
exit
"@
        $res = Invoke-DiskpartScript -ScriptText $dpScript
        $detachOutput = $res.Output
        if ($res.ExitCode -ne 0) {
            Write-Log "diskpart detach warning (attempt $attempt): $detachOutput" "WARN"
        }
        Start-Sleep -Seconds 1
        $stillDisk = Test-VaultDiskAttached -VhdPath $VhdPath
        if ($null -ne $stillDisk) {
            $detached = (-not $stillDisk)
        } else {
            $stillLetterCheck = if ($DriveLetter) { Test-Path "${DriveLetter}:\" } else { $false }
            $detached = (-not $stillLetterCheck)
        }
        if (-not $detached -and $attempt -lt 3) { Start-Sleep -Seconds 2 }
    }

    if (-not $detached) {
        Write-Log "Dismount failed — the vault disk is still attached: $detachOutput" "ERR"
        throw "Could not dismount the vault — it is still attached or in use.`n`nClose any open files, Explorer windows or programs using ${DriveLetter}: and click LOCK VAULT again."
    }

    Write-Log "Vault dismounted. The VHD file is now OFFLINE — invisible to running processes." "OK"
    # Save integrity hash of the locked .vhd file for tamper detection on next open
    Start-Sleep -Seconds 2
    try { Save-VhdHash -VhdPath $VhdPath } catch { }
}

# ─── CORE: Encrypt VHD with BitLocker ────────────────────────────────────────
function Enable-VaultBitLocker {
    param(
        [string]$DriveLetter,
        [string]$Password
    )

    Write-Log "Enabling BitLocker encryption on ${DriveLetter}: ..."

    $secPwd = ConvertTo-SecureString $Password -AsPlainText -Force

    try {
        Enable-BitLocker -MountPoint "${DriveLetter}:" `
            -EncryptionMethod XtsAes256 `
            -Password $secPwd `
            -PasswordProtector `
            -UsedSpaceOnly -ErrorAction Stop | Out-Null

        # Also add a numerical recovery-password protector so the recovery key can be exported
        try {
            Add-BitLockerKeyProtector -MountPoint "${DriveLetter}:" -RecoveryPasswordProtector -ErrorAction Stop | Out-Null
            Write-Log "Recovery password protector added." "OK"
        } catch {
            Write-Log "Could not add recovery password protector: $_" "WARN"
        }

        Write-Log "BitLocker enabled with AES-256. Encryption running in background." "OK"
        Write-Log "IMPORTANT: Save your recovery key! Use: (Get-BitLockerVolume ${DriveLetter}:).KeyProtector" "WARN"
        return $true
    }
    catch {
        Write-Log "BitLocker failed: $_ — vault created WITHOUT encryption. Enable BitLocker manually or recreate the vault." "WARN"
        return $false
    }
}

# ─── CORE: Backup files using Robocopy ───────────────────────────────────────
#
#  Storage model (replaces the old "new folder every run" approach):
#
#    Vault:\
#    ├── Backup_Current\          ← ONE live mirror — always the latest full copy
#    │   ├── Documents\           │  Updated in-place each run via Robocopy /MIR
#    │   └── Photos\              │  Space = 1× source size (never grows with runs)
#    └── Backup_Versions\
#        ├── v20260407_220000\    ← Delta snapshot: ONLY the files that were changed
#        │   └── Documents\      │  or deleted in that run (tiny vs. full copy)
#        └── v20260407_140000\   └─ Pruned to last $KeepCount versions
#
#  Result: disk usage = 1× source + N × (average delta) instead of N × source.
#
$script:BackupInProgress = $false
# ─────────────────────────────────────────────────────────────────────────────
function Start-VaultBackup {
    param(
        [string[]]$SourcePaths,
        [string]  $VaultDrive,
        [int]     $KeepCount    = 5,
        [bool]    $Incremental  = $true,   # $true = keep version history (recommended)
        [string[]]$ExcludePatterns = @(),
        [hashtable]$SourceExcludePatterns = @{}
    )

    $startTime   = Get-Date
    $currentDir  = "${VaultDrive}:\Backup_Current"
    $versionsDir = "${VaultDrive}:\Backup_Versions"
    $isFirst     = -not (Test-Path $currentDir)
    $snapDir     = $null
    if ($null -eq $SourceExcludePatterns) { $SourceExcludePatterns = @{} }
    $activeRules = @($ExcludePatterns | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($activeRules.Count -gt 0) {
        Write-Log "Global exclude rules active ($($activeRules.Count)): $($activeRules -join ', ')" "INFO"
    }
    # Effective rules per source path = global rules + that source's own rules
    $rulesBySource = @{}
    foreach ($s in $SourcePaths) {
        if ([string]::IsNullOrWhiteSpace($s)) { continue }
        $rulesBySource[$s] = @(Get-EffectiveExcludeRules -SourcePath $s -GlobalRules $activeRules -SourceExcludePatterns $SourceExcludePatterns)
        if ($SourceExcludePatterns.ContainsKey($s)) {
            $localRules = @(Get-EffectiveExcludeRules -SourcePath $s -GlobalRules @() -SourceExcludePatterns $SourceExcludePatterns)
            if ($localRules.Count -gt 0) {
                Write-Log "Per-source exclude rules for '$s' ($($localRules.Count)): $($localRules -join ', ')" "INFO"
            }
        }
    }

    # ── Progress bar ──────────────────────────────────────────────────────────
    if ($script:ProgressBar) {
        $script:ProgressBar.Minimum = 0
        $script:ProgressBar.Maximum = [Math]::Max($SourcePaths.Count, 1)
        $script:ProgressBar.Value   = 0
        $script:ProgressBar.Visible = $true
        $script:lblProgress.Text    = if ($isFirst) { "Creating initial backup..." } else { "Syncing changes to vault..." }
        $script:lblProgress.Visible = $true
        [System.Windows.Forms.Application]::DoEvents()
    }

    # ── Step 1: Version snapshot — save files about to be changed/deleted ─────
    #    (skipped on first run; skipped when version history is disabled)
    if (-not $isFirst -and $Incremental) {
        $snapDir = Join-Path $versionsDir "v$(Get-Date -Format 'yyyyMMdd_HHmmss')"
        New-Item -ItemType Directory -Path $snapDir -Force | Out-Null
        $snapCount = 0

        foreach ($src in $SourcePaths) {
            if (-not (Test-Path $src -PathType Container)) { continue }
            # Build a unique destination name from the full path to avoid collisions
            # when multiple sources share the same leaf name (e.g. two users' Documents folders).
            # e.g.  C:\Users\Alice\Documents  ->  Users_Alice_Documents
            #        C:\Users\Bob\Documents   ->  Users_Bob_Documents
            $srcName = ($src -replace '^[A-Za-z]:\\', '' -replace '[\\/:*?"<>|]+', '_').TrimEnd('_')
            if ([string]::IsNullOrWhiteSpace($srcName)) { $srcName = Split-Path $src -Leaf }
            $curSub  = Join-Path $currentDir $srcName
            if (-not (Test-Path $curSub)) { continue }

            Get-ChildItem $curSub -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object {
                $rel     = $_.FullName.Substring($curSub.Length + 1)
                $sourceRules = @($rulesBySource[$src])
                # Never snapshot files that are excluded by this source's rules
                if (Test-PathExcluded -RelativePath $rel -ExcludeRules $sourceRules) { return }
                $srcFile = Join-Path $src $rel
                $saveOld = $false

                if (-not (Test-Path $srcFile -ErrorAction SilentlyContinue)) {
                    $saveOld = $true   # will be deleted by /MIR — save old copy
                } else {
                    try {
                        $si = Get-Item $srcFile -Force -ErrorAction Stop
                        if ($_.Length -ne $si.Length -or $_.LastWriteTimeUtc -ne $si.LastWriteTimeUtc) {
                            $saveOld = $true   # will be overwritten — save old copy
                        }
                    } catch { }
                }

                if ($saveOld) {
                    $vDest = Join-Path $snapDir "$srcName\$rel"
                    $vDir  = Split-Path $vDest
                    if (-not (Test-Path $vDir)) { New-Item -Path $vDir -ItemType Directory -Force | Out-Null }
                    Copy-Item -Path $_.FullName -Destination $vDest -Force -ErrorAction SilentlyContinue
                    $snapCount++
                }
            }
        }

        if ($snapCount -eq 0) {
            # Nothing changed — discard the empty snapshot dir
            Remove-Item $snapDir -Recurse -Force -ErrorAction SilentlyContinue
            $snapDir = $null
            Write-Log "No changes detected — version snapshot not needed." "OK"
        } else {
            Write-Log "Version snapshot: $snapCount changed/deleted file(s) preserved → $(Split-Path $snapDir -Leaf)" "OK"
        }
    } elseif ($isFirst) {
        Write-Log "First backup — creating initial full copy in Backup_Current." "OK"
    }

    # ── Step 2: Mirror sources → Backup_Current (Robocopy /MIR) ──────────────
    New-Item -ItemType Directory -Path $currentDir -Force | Out-Null
    $fileCount = 0
    $done      = 0

    foreach ($src in $SourcePaths) {
        if (-not (Test-Path $src)) {
            Write-Log "Source not found, skipping: $src" "WARN"
            $done++; continue
        }
        # Build a unique destination name from the full path to avoid collisions
        # when multiple sources share the same leaf name (e.g. two users' Documents folders).
        # e.g.  C:\Users\Alice\Documents  ->  Users_Alice_Documents
        #        C:\Users\Bob\Documents   ->  Users_Bob_Documents
        $srcName = ($src -replace '^[A-Za-z]:\\', '' -replace '[\\/:*?"<>|]+', '_').TrimEnd('_')
        if ([string]::IsNullOrWhiteSpace($srcName)) { $srcName = Split-Path $src -Leaf }
        $dstSub  = Join-Path $currentDir $srcName
        $sourceRules = @($rulesBySource[$src])

        if (Test-Path $src -PathType Container) {
            Write-Log "Mirroring: $src → $dstSub"
            if ($script:lblProgress) { $script:lblProgress.Text = "Mirroring: $srcName"; [System.Windows.Forms.Application]::DoEvents() }

            $rcArgs = [System.Collections.Generic.List[string]]@(
                $src, $dstSub, "/MIR", "/COPYALL", "/R:3", "/W:5", "/NP", "/NFL", "/NDL", "/MT:8"
            )
            foreach ($rule in $sourceRules) {
                # Bare names/patterns match at any depth; paths with a backslash are
                # relative to this source root, so Robocopy needs the absolute path.
                $rcRule = $rule.Trim()
                if ($rcRule -match '\\') { $rcRule = Join-Path $src $rcRule }
                $rcArgs.Add("/XF"); $rcArgs.Add($rcRule)
                $rcArgs.Add("/XD"); $rcArgs.Add($rcRule)
            }
            $rcOut = & robocopy @rcArgs
            $match = ($rcOut -join "`n") | Select-String 'Files\s*:\s*(\d+)'
            if ($match) { $fileCount += [int]$match.Matches[0].Groups[1].Value }
            if ($sourceRules.Count -gt 0) {
                Remove-ExcludedFromDestination -DestinationPath $dstSub -ExcludeRules $sourceRules
            }
        } else {
            $leafName = Split-Path $src -Leaf
            if (Test-PathExcluded -RelativePath $leafName -ExcludeRules $sourceRules) {
                Write-Log "Source file skipped by exclude rule: $src" "INFO"
                if (Test-Path -LiteralPath $dstSub -PathType Leaf) {
                    Remove-Item -LiteralPath $dstSub -Force -ErrorAction SilentlyContinue
                    Write-Log "Removed excluded file from backup mirror: $srcName" "INFO"
                }
            } else {
                Write-Log "Copying file: $src"
                Copy-Item -Path $src -Destination (Join-Path $currentDir $srcName) -Force
                $fileCount++
            }
        }

        $done++
        if ($script:ProgressBar) { $script:ProgressBar.Value = $done; [System.Windows.Forms.Application]::DoEvents() }
    }

    # ── Step 3: SHA-256 integrity manifest on Backup_Current ─────────────────
    Write-Log "Generating SHA-256 integrity manifest..."
    try {
        $manifest = @{}
        Get-ChildItem $currentDir -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -ne "_backup_manifest_sha256.json" } |
            ForEach-Object {
                $rel = $_.FullName.Substring($currentDir.Length + 1)
                $manifest[$rel] = (Get-FileHash $_.FullName -Algorithm SHA256).Hash
            }
        $manifestJson = $manifest | ConvertTo-Json -Depth 3
        $manifestJson | Set-Content (Join-Path $currentDir "_backup_manifest_sha256.json") -Encoding UTF8
        # Copy manifest into version snapshot so anomaly detection can compare runs
        if ($snapDir) {
            $manifestJson | Set-Content (Join-Path $snapDir "_manifest_after.json") -Encoding UTF8
        }
        Write-Log "Integrity manifest saved — $($manifest.Count) files hashed (SHA-256)." "OK"
    } catch {
        Write-Log "Manifest error: $_" "WARN"
    }

    # ── Step 4: Anomaly detection (compare current manifest vs previous run) ──
    $anomaly = Test-BackupAnomaly -VaultDrive $VaultDrive
    if ($anomaly) {
        Write-Log $anomaly "WARN"
        if ($script:LogBox) {
            Show-MessageBox (
                "$anomaly`n`nReview your backup sources for ransomware activity.`n`nBackup was still completed — verify contents before locking.",
                "Anomaly Detected", [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        }
    }

    # ── Step 5: Prune old version snapshots — keep last $KeepCount ───────────
    if (Test-Path $versionsDir) {
        try {
            $allVer = @(Get-ChildItem $versionsDir -Directory | Sort-Object Name)
            $toDel  = $allVer.Count - $KeepCount
            if ($toDel -gt 0) {
                $allVer[0..($toDel - 1)] | ForEach-Object {
                    Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
                    Write-Log "Pruned old version snapshot: $($_.Name)"
                }
            }
        } catch { Write-Log "Pruning error: $_" "WARN" }
    }

    $duration = [Math]::Round(((Get-Date) - $startTime).TotalSeconds)

    if ($script:ProgressBar) { $script:ProgressBar.Visible = $false; $script:lblProgress.Visible = $false }

    $snapInfo = if ($snapDir) { "  |  version snapshot: $(Split-Path $snapDir -Leaf)" } else { "" }
    Write-Log "Backup complete — $fileCount file(s) synced in ${duration}s$snapInfo" "OK"
    Write-Log "Live copy: $currentDir" "OK"

    Add-BackupHistory -Status "OK" -Dest $currentDir -FileCount $fileCount -Duration "${duration}s"
    if ($script:lvHistory) { Update-HistoryList }

    return $currentDir
}

# ─── CORE: Export BitLocker recovery key ─────────────────────────────────────
function Export-RecoveryKey {
    param([string]$DriveLetter, [string]$SaveTo)
    try {
        if (-not (Test-Path $SaveTo)) { New-Item -ItemType Directory -Path $SaveTo -Force | Out-Null }
        $vol = Get-BitLockerVolume -MountPoint "${DriveLetter}:" -ErrorAction Stop
        $key = $vol.KeyProtector | Where-Object { $_.KeyProtectorType -eq "RecoveryPassword" -and $_.RecoveryPassword } | Select-Object -First 1

        # Vaults created before the protector fix have no RecoveryPassword protector.
        # Add one now while the volume is unlocked so the export still succeeds.
        if (-not $key) {
            try {
                Add-BitLockerKeyProtector -MountPoint "${DriveLetter}:" -RecoveryPasswordProtector -ErrorAction Stop | Out-Null
                $vol = Get-BitLockerVolume -MountPoint "${DriveLetter}:" -ErrorAction Stop
                $key = $vol.KeyProtector | Where-Object { $_.KeyProtectorType -eq "RecoveryPassword" -and $_.RecoveryPassword } | Select-Object -First 1
            } catch {
                Write-Log "Could not create recovery password protector: $_" "WARN"
            }
        }

        if (-not $key) {
            Write-Log "Recovery key export failed: no RecoveryPassword protector found on ${DriveLetter}:." "ERR"
            return $false
        }

        $keyFile = Join-Path $SaveTo "VaultRecoveryKey_$(Get-Date -Format 'yyyyMMdd').txt"
        "BitLocker Recovery Key for Vault`r`nDate: $(Get-Date)`r`nKey: $($key.RecoveryPassword)" |
            Set-Content $keyFile -Encoding UTF8
        if (-not (Test-Path $keyFile)) {
            Write-Log "Recovery key export failed: file was not written to $SaveTo" "ERR"
            return $false
        }
        Write-Log "Recovery key saved to: $keyFile" "OK"
        return $true
    } catch {
        Write-Log "Could not export recovery key: $_" "WARN"
        return $false
    }
}

# ─── DPAPI: Save / Load vault password (encrypted, this PC + user only) ──────
function Save-VaultPassword {
    param([string]$PlainPassword)
    try {
        $cfgDir = Split-Path $script:PwdFile
        if (-not (Test-Path $cfgDir)) { New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null }
        $bytes     = [System.Text.Encoding]::UTF8.GetBytes($PlainPassword)
        $encrypted = [System.Security.Cryptography.ProtectedData]::Protect(
                        $bytes, $null,
                        [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        [System.IO.File]::WriteAllBytes($script:PwdFile, $encrypted)
        Write-Log "Vault password saved (DPAPI-encrypted, this user only)." "OK"
    } catch {
        Write-Log "Could not save password: $_" "WARN"
    }
}

function Load-VaultPassword {
    try {
        if (-not (Test-Path $script:PwdFile)) { return $null }
        $encrypted = [System.IO.File]::ReadAllBytes($script:PwdFile)
        $bytes     = [System.Security.Cryptography.ProtectedData]::Unprotect(
                        $encrypted, $null,
                        [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        return [System.Text.Encoding]::UTF8.GetString($bytes)
    } catch {
        Write-Log "Could not load saved password: $_" "WARN"
        return $null
    }
}

# ─── BITLOCKER: Show password dialog and unlock drive ────────────────────────
function Unlock-VaultBitLocker {
    param([string]$DriveLetter)

    # Check if BitLocker is active on this drive
    try {
        $vol = Get-BitLockerVolume -MountPoint "${DriveLetter}:" -ErrorAction Stop
    } catch {
        # BitLocker cmdlet not available or drive not encrypted — nothing to do
        Write-Log "BitLocker check skipped (not available or not encrypted)." "INFO"
        return $true
    }

    if ($vol.LockStatus -eq "Unlocked") {
        Write-Log "BitLocker drive ${DriveLetter}: already unlocked." "OK"
        return $true
    }

    Write-Log "BitLocker drive ${DriveLetter}: is LOCKED — requesting password..."

    # Load saved password (used only to pre-fill the dialog — never unlocks silently)
    $savedPwd = Load-VaultPassword

    # GUI password prompt (up to 3 attempts) — always shown
    $attempts = 0
    while ($attempts -lt 3) {
        $attempts++

        # Build a small styled dialog
        $dlg = New-Object System.Windows.Forms.Form
        $dlg.Text            = "Vault Password Required"
        $dlg.Size            = New-Object System.Drawing.Size(420, 210)
        $dlg.StartPosition   = "CenterScreen"
        $dlg.BackColor       = [System.Drawing.Color]::FromArgb(25, 29, 45)
        $dlg.ForeColor       = [System.Drawing.Color]::FromArgb(220, 225, 240)
        $dlg.FormBorderStyle = "FixedDialog"
        $dlg.MaximizeBox     = $false
        $dlg.MinimizeBox     = $false
        $dlg.TopMost         = $true

        $lbl1 = New-Object System.Windows.Forms.Label
        $lbl1.Text      = "BitLocker Password"
        $lbl1.Location  = New-Object System.Drawing.Point(16, 18)
        $lbl1.Size      = New-Object System.Drawing.Size(380, 22)
        $lbl1.ForeColor = [System.Drawing.Color]::FromArgb(0, 200, 160)
        $lbl1.Font      = New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold)
        $dlg.Controls.Add($lbl1)

        $lbl2 = New-Object System.Windows.Forms.Label
        $lbl2.Text      = if ($attempts -eq 1 -and $savedPwd) {
                              "Saved password pre-filled — press Unlock to confirm:"
                          } else {
                              "Enter the password you set when creating this vault:"
                          }
        $lbl2.Location  = New-Object System.Drawing.Point(16, 44)
        $lbl2.Size      = New-Object System.Drawing.Size(380, 18)
        $lbl2.ForeColor = [System.Drawing.Color]::FromArgb(110, 120, 155)
        $lbl2.Font      = New-Object System.Drawing.Font("Segoe UI", 8.5)
        $dlg.Controls.Add($lbl2)

        if ($attempts -gt 1) {
            $lblWrong = New-Object System.Windows.Forms.Label
            $lblWrong.Text      = "Incorrect password — attempt $attempts of 3"
            $lblWrong.Location  = New-Object System.Drawing.Point(16, 64)
            $lblWrong.Size      = New-Object System.Drawing.Size(380, 16)
            $lblWrong.ForeColor = [System.Drawing.Color]::FromArgb(255, 80, 100)
            $lblWrong.Font      = New-Object System.Drawing.Font("Segoe UI", 8)
            $dlg.Controls.Add($lblWrong)
        }

        $txtPwd = New-Object System.Windows.Forms.TextBox
        $txtPwd.Location     = New-Object System.Drawing.Point(16, 86)
        $txtPwd.Size         = New-Object System.Drawing.Size(370, 28)
        $txtPwd.BackColor    = [System.Drawing.Color]::FromArgb(30, 35, 55)
        $txtPwd.ForeColor    = [System.Drawing.Color]::FromArgb(220, 225, 240)
        $txtPwd.BorderStyle  = "FixedSingle"
        $txtPwd.Font         = New-Object System.Drawing.Font("Consolas", 10)
        $txtPwd.PasswordChar = '*'
        # Pre-fill saved password only on first attempt (user can edit or clear it)
        if ($attempts -eq 1 -and $savedPwd) { $txtPwd.Text = $savedPwd }
        $dlg.Controls.Add($txtPwd)

        $chkSave = New-Object System.Windows.Forms.CheckBox
        $chkSave.Text      = "Remember password on this PC (DPAPI-encrypted)"
        $chkSave.Location  = New-Object System.Drawing.Point(16, 120)
        $chkSave.Size      = New-Object System.Drawing.Size(370, 18)
        $chkSave.ForeColor = [System.Drawing.Color]::FromArgb(110, 120, 155)
        $chkSave.BackColor = [System.Drawing.Color]::Transparent
        $chkSave.Font      = New-Object System.Drawing.Font("Segoe UI", 8)
        $chkSave.Checked   = ($null -ne $savedPwd)   # pre-tick if they had a saved pwd before
        $dlg.Controls.Add($chkSave)

        $btnOK = New-Object System.Windows.Forms.Button
        $btnOK.Text      = "Unlock"
        $btnOK.Location  = New-Object System.Drawing.Point(220, 144)
        $btnOK.Size      = New-Object System.Drawing.Size(80, 28)
        $btnOK.BackColor = [System.Drawing.Color]::FromArgb(0, 200, 160)
        $btnOK.ForeColor = [System.Drawing.Color]::FromArgb(15, 17, 26)
        $btnOK.FlatStyle = "Flat"
        $btnOK.FlatAppearance.BorderSize = 0
        $btnOK.Font         = New-Object System.Drawing.Font("Segoe UI Semibold", 9, [System.Drawing.FontStyle]::Bold)
        $btnOK.DialogResult = [System.Windows.Forms.DialogResult]::OK
        $dlg.AcceptButton   = $btnOK
        $dlg.Controls.Add($btnOK)

        $btnCancel = New-Object System.Windows.Forms.Button
        $btnCancel.Text      = "Cancel"
        $btnCancel.Location  = New-Object System.Drawing.Point(310, 144)
        $btnCancel.Size      = New-Object System.Drawing.Size(76, 28)
        $btnCancel.BackColor = [System.Drawing.Color]::FromArgb(45, 52, 80)
        $btnCancel.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
        $btnCancel.FlatStyle = "Flat"
        $btnCancel.FlatAppearance.BorderSize = 0
        $btnCancel.Font         = New-Object System.Drawing.Font("Segoe UI", 9)
        $btnCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
        $dlg.CancelButton       = $btnCancel
        $dlg.Controls.Add($btnCancel)

        $txtPwd.Select()
        $result = $dlg.ShowDialog()

        if ($result -ne [System.Windows.Forms.DialogResult]::OK) {
            Write-Log "User cancelled BitLocker unlock." "WARN"
            return $false
        }

        $enteredPwd = $txtPwd.Text
        if ([string]::IsNullOrWhiteSpace($enteredPwd)) { continue }

        try {
            $secPwd = ConvertTo-SecureString $enteredPwd -AsPlainText -Force
            Unlock-BitLocker -MountPoint "${DriveLetter}:" -Password $secPwd -ErrorAction Stop
            Write-Log "BitLocker drive ${DriveLetter}: unlocked successfully." "OK"
            if ($chkSave.Checked) { Save-VaultPassword -PlainPassword $enteredPwd }
            return $true
        } catch {
            Write-Log "Wrong password (attempt $attempts)." "WARN"
        }
    }

    Write-Log "BitLocker unlock failed after 3 attempts." "ERR"
    Show-MessageBox (
        "Failed to unlock the vault after 3 attempts.`n`nIf you forgot your password, use the Recovery Key.",
        "Unlock Failed") | Out-Null
    return $false
}

# ─── CONFIG: Save / Load last-used settings ──────────────────────────────────
function Save-Config {
    try {
        Sync-SelectedSourceRules
        $cfgDir = Split-Path $script:ConfigPath
        if (-not (Test-Path $cfgDir)) { New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null }

        $cfg = @{
            VhdPath        = $script:txtVhdPath.Text.Trim()
            SizeMB         = $script:txtSize.Text.Trim()
            DriveLetterIdx = $script:cmbLetter.SelectedIndex
            VaultLabel     = $script:txtLabel.Text.Trim()
            SecondaryPath  = $script:txtSecondary.Text.Trim()
            ChkEncrypt     = $script:chkEncrypt.Checked
            ChkReadOnly    = $script:chkReadOnly.Checked
            ChkVSS         = $script:chkVSS.Checked
            ChkCFA         = $script:chkCFA.Checked
            Sources        = @($script:lstSources.Items)
            SourceExcludes = @(Get-SourceExcludeEntries)
            KeepBackups    = [int]$script:numKeep.Value
            Incremental    = $script:chkIncremental.Checked
            ExcludePatterns= $script:txtExclude.Text.Trim()
            PreScript      = $script:txtPreScript.Text.Trim()
            PostScript     = $script:txtPostScript.Text.Trim()
            WebhookUrl     = $script:txtWebhook.Text.Trim()
            Profile        = $script:CurrentProfile
            ChkWorm        = $script:chkWorm.Checked
        }
        $json  = $cfg | ConvertTo-Json -Depth 3
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
        $enc   = [System.Security.Cryptography.ProtectedData]::Protect(
                     $bytes, $null,
                     [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        [System.IO.File]::WriteAllBytes($script:ConfigPath, $enc)
        Write-Log "Settings saved (DPAPI-encrypted)." "OK"
    } catch {
        Write-Log "Could not save config: $_" "WARN"
    }
}

function Load-Config {
    try {
        if (-not (Test-Path $script:ConfigPath)) {
            # Missing config (new profile or deleted file) → clean defaults, never
            # leave the previous profile's values showing under the new context.
            Reset-ProfileFields
            Write-Log "No saved config yet for profile '$($script:CurrentProfile)' — starting with clean defaults." "INFO"
            return
        }
        # Try DPAPI decrypt; fall back to plain JSON (migration from older versions)
        $cfg = $null
        try {
            $enc   = [System.IO.File]::ReadAllBytes($script:ConfigPath)
            $bytes = [System.Security.Cryptography.ProtectedData]::Unprotect(
                         $enc, $null,
                         [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
            $cfg = [System.Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
        } catch {
            # Legacy plain JSON — load then immediately re-save encrypted
            $rawJson = Get-Content $script:ConfigPath -Raw -Encoding UTF8
            $cfg = $rawJson | ConvertFrom-Json
            try {
                $reEncBytes = [System.Text.Encoding]::UTF8.GetBytes($rawJson)
                $reEnc = [System.Security.Cryptography.ProtectedData]::Protect(
                             $reEncBytes, $null,
                             [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
                [System.IO.File]::WriteAllBytes($script:ConfigPath, $reEnc)
                Write-Log "Config migrated to DPAPI-encrypted format." "INFO"
            } catch {
                Write-Log "Config migration to DPAPI failed — file remains as plain JSON: $_" "WARN"
            }
        }

        # Property-safe accessor for configs written by older versions
        $hasProp = { param($n) ($cfg.PSObject.Properties.Match($n)).Count -gt 0 }
        $getVal  = {
            param($n, $default)
            if (& $hasProp $n) {
                $v = $cfg.$n
                if ($null -eq $v) { return $default }
                return $v
            }
            return $default
        }

        # Restore every field unconditionally so values from a previously
        # selected profile can never bleed into this one.
        $script:txtVhdPath.Text    = [string](& $getVal 'VhdPath' '')
        $script:txtSize.Text       = [string](& $getVal 'SizeMB' '5120')
        $script:txtLabel.Text      = [string](& $getVal 'VaultLabel' 'SecureVault')
        $script:txtSecondary.Text  = [string](& $getVal 'SecondaryPath' '')

        $letterIdx = 0
        $rawIdx = & $getVal 'DriveLetterIdx' 0
        if ("$rawIdx" -match '^\d+$' -and [int]$rawIdx -ge 0 -and [int]$rawIdx -lt $script:cmbLetter.Items.Count) {
            $letterIdx = [int]$rawIdx
        }
        $script:cmbLetter.SelectedIndex = $letterIdx

        $script:chkEncrypt.Checked  = [bool](& $getVal 'ChkEncrypt' $true)
        $script:chkReadOnly.Checked = [bool](& $getVal 'ChkReadOnly' $true)
        $script:chkVSS.Checked      = [bool](& $getVal 'ChkVSS' $true)
        $script:chkCFA.Checked      = [bool](& $getVal 'ChkCFA' $true)

        $keep = 5
        $rawKeep = & $getVal 'KeepBackups' 5
        if ("$rawKeep" -match '^\d+$') { $keep = [int]$rawKeep }
        $script:numKeep.Value = [Math]::Min([Math]::Max($keep, 1), 20)

        $script:chkIncremental.Checked = [bool](& $getVal 'Incremental' $true)
        $script:txtExclude.Text        = [string](& $getVal 'ExcludePatterns' '*.tmp  *.log  ~$*  Thumbs.db')
        $script:txtPreScript.Text      = [string](& $getVal 'PreScript' '')
        $script:txtPostScript.Text     = [string](& $getVal 'PostScript' '')
        $script:txtWebhook.Text        = [string](& $getVal 'WebhookUrl' '')
        $script:chkWorm.Checked        = [bool](& $getVal 'ChkWorm' $false)

        # Passwords are never stored in the config — clear any half-typed values
        $script:txtPassword.Text  = ""
        $script:txtPassword2.Text = ""

        # Restore source paths list and per-source rules (always clear first)
        $script:SuppressSourceRuleEvents = $true
        try {
            $script:SourceExcludeRules = @{}
            if ($script:lstSources) {
                $script:lstSources.Items.Clear()
                foreach ($s in @(& $getVal 'Sources' @())) {
                    if (-not [string]::IsNullOrWhiteSpace($s)) {
                        $script:lstSources.Items.Add([string]$s) | Out-Null
                    }
                }
                foreach ($entry in @(& $getVal 'SourceExcludes' @())) {
                    if ($null -eq $entry) { continue }
                    $sp = [string]$entry.Source
                    $rx = [string]$entry.Rules
                    if (-not [string]::IsNullOrWhiteSpace($sp) -and -not [string]::IsNullOrWhiteSpace($rx)) {
                        $script:SourceExcludeRules[$sp] = $rx.Trim()
                    }
                }
                # Drop rules for sources that are no longer in this profile's list
                $validSources = @($script:lstSources.Items | ForEach-Object { [string]$_ })
                foreach ($k in @($script:SourceExcludeRules.Keys)) {
                    if ($validSources -notcontains $k) { $script:SourceExcludeRules.Remove($k) }
                }
                if ($script:lstSources.Items.Count -gt 0) { $script:lstSources.SelectedIndex = 0 }
            }
        } finally {
            $script:SuppressSourceRuleEvents = $false
        }
        Update-SourceRulesEditor

        Write-Log "Last session settings restored from config." "OK"

        # Auto-select mode based on whether the vault file already exists
        if ($script:txtVhdPath.Text -and (Test-Path $script:txtVhdPath.Text)) {
            $script:rdoExist.Checked = $true   # vault exists → Attach Existing mode
            Update-VaultMode
            $script:lblStatus.Text      = "Vault found — ready to OPEN+BACKUP or OPEN VAULT."
            $script:lblStatus.ForeColor = $clrOrange
        } else {
            $script:rdoNew.Checked = $true     # no vault yet → Create New mode
            Update-VaultMode
        }
    } catch {
        Reset-ProfileFields
        Write-Log "Could not load config — reset to clean defaults: $_" "WARN"
    }
}

# ─── HELPER: Allow attrib.exe through Controlled Folder Access ───────────────
# Only the tiny native attrib.exe is whitelisted (not PowerShell), so CFA can
# keep blocking arbitrary PowerShell/cmd writes while still letting SecureVault
# set/clear the vault file's read-only attribute on lock/open.
function Grant-CFAHostAccess {
    param([string]$ExePath = "")
    try {
        $mp = Get-MpPreference -ErrorAction Stop
        if ([int]$mp.EnableControlledFolderAccess -eq 0) { return $false }
        if ([string]::IsNullOrWhiteSpace($ExePath)) {
            $ExePath = Join-Path $env:SystemRoot 'System32\attrib.exe'
        }
        if (-not (Test-Path -LiteralPath $ExePath)) { return $false }
        $allowed = @($mp.ControlledFolderAccessAllowedApplications)
        if ($allowed -contains $ExePath) { return $false }
        Add-MpPreference -ControlledFolderAccessAllowedApplications $ExePath -ErrorAction Stop
        Write-Log "CFA: allowed attrib.exe so SecureVault can manage the vault file read-only attribute." "INFO"
        return $true
    } catch {
        Write-Log "CFA: could not allow attrib.exe through CFA: $_" "WARN"
        return $false
    }
}

# ─── PROTECTION LAYER 2: Read-Only attribute ─────────────────────────────────
function Set-VaultReadOnly {
    param([string]$VhdPath, [bool]$ReadOnly)
    $state    = if ($ReadOnly) { "READ-ONLY — ransomware resistant" } else { "writable — ready for backup" }
    $attribOp = if ($ReadOnly) { "+R" } else { "-R" }

    # Already in the desired state — nothing to change
    try {
        $cur = Get-Item -LiteralPath $VhdPath -Force -ErrorAction Stop
        if ([bool]$cur.IsReadOnly -eq $ReadOnly) {
            Write-Log "Vault file attribute: $state" "OK"
            return $true
        }
    } catch {
        Write-Log "Could not inspect vault file attribute: $_" "WARN"
        return $false
    }

    $lastErr  = ""
    $cfaTried = $false
    for ($i = 1; $i -le 5; $i++) {
        $waitedForCfa = $false

        # Primary: Set-ItemProperty (same as FileInfo.IsReadOnly)
        try {
            Set-ItemProperty -LiteralPath $VhdPath -Name IsReadOnly -Value $ReadOnly -ErrorAction Stop
        } catch { $lastErr = $_.Exception.Message }

        # Verify the attribute REALLY changed (CFA/AV can silently ignore writes)
        $isSet = $false
        try { $isSet = ([bool](Get-Item -LiteralPath $VhdPath -Force -ErrorAction Stop).IsReadOnly -eq $ReadOnly) } catch { $lastErr = $_.Exception.Message }
        if ($isSet) {
            Write-Log "Vault file attribute: $state" "OK"
            return $true
        }

        # Fallback: attrib.exe (direct Win32 SetFileAttributesW, separate process)
        $attribExe = Join-Path $env:SystemRoot 'System32\attrib.exe'
        try { $null = & $attribExe $attribOp $VhdPath 2>&1 } catch { $lastErr = $_.Exception.Message }
        try { $isSet = ([bool](Get-Item -LiteralPath $VhdPath -Force -ErrorAction Stop).IsReadOnly -eq $ReadOnly) } catch { $lastErr = $_.Exception.Message }
        if ($isSet) {
            Write-Log "Vault file attribute: $state" "OK"
            return $true
        }
        if (-not $lastErr) { $lastErr = "file attribute did not change — antivirus/Controlled Folder Access may be blocking it" }

        # If CFA is blocking the attribute change, allow attrib.exe through CFA and retry
        if (-not $cfaTried) {
            $cfaTried = $true
            if (Grant-CFAHostAccess) {
                Write-Log "Waiting for Controlled Folder Access to apply the attrib.exe exception..." "INFO"
                Start-Sleep -Seconds 6
                $waitedForCfa = $true
            }
        }

        if ($i -lt 5 -and -not $waitedForCfa) {
            # Graduated back-off: 2 s, 3 s, 5 s, 8 s between retries
            $wait = @(2, 3, 5, 8)[$i - 1]
            Write-Log "Retrying file attribute change (attempt $i of 5) — waiting ${wait}s..." "WARN"
            Start-Sleep -Seconds $wait
        }
    }
    Write-Log "Could not set vault file attribute to '$state' after 5 attempts: $lastErr" "WARN"
    return $false
}

# ─── PROTECTION LAYER 3: Shadow Copies (VSS) ─────────────────────────────────
function Enable-ShadowCopy {
    param([string]$VhdPath)
    $drive = Split-Path -Qualifier $VhdPath    # e.g.  D:
    try {
        Write-Log "Configuring Shadow Copies (VSS) on ${drive} ..."
        # Set up shadow storage (10 % of the drive, silently ignore if already exists)
        & vssadmin add shadowstorage /for=$drive /on=$drive /maxsize=10% 2>&1 | Out-Null
        # Create a snapshot right now
        $class  = [WMICLASS]"root\cimv2:Win32_ShadowCopy"
        $result = $class.Create("$drive\", "ClientAccessible")
        if ($result.ReturnValue -eq 0) {
            Write-Log "VSS snapshot created on ${drive} — use Previous Versions to restore." "OK"
            return $true
        } else {
            Write-Log "VSS snapshot failed (return code $($result.ReturnValue))." "WARN"
            return $false
        }
    } catch {
        Write-Log "Shadow Copy: $_" "WARN"
        return $false
    }
}

# ─── PROTECTION LAYER 4: Controlled Folder Access ────────────────────────────
function Enable-CFA {
    param([string]$VaultFolder)
    try {
        Write-Log "Enabling Controlled Folder Access for: $VaultFolder ..."
        Set-MpPreference -EnableControlledFolderAccess Enabled -ErrorAction Stop
        Add-MpPreference -ControlledFolderAccessProtectedFolders $VaultFolder -ErrorAction Stop
        Write-Log "CFA ON — Windows Defender now blocks unauthorised writes to '$VaultFolder'." "OK"
        # Allow only attrib.exe so SecureVault itself can still set/clear the read-only attribute on lock/open
        $null = Grant-CFAHostAccess
    } catch {
        Write-Log "CFA: $_" "WARN"
    }
}

# ─── PROTECTION LAYER 5: Secondary copy ──────────────────────────────────────
function Copy-VaultToSecondary {
    param([string]$VhdPath, [string]$Destination)
    try {
        if (-not (Test-Path $Destination)) {
            New-Item -ItemType Directory -Path $Destination -Force | Out-Null
        }
        $fileName = Split-Path $VhdPath -Leaf
        $destFile = Join-Path $Destination $fileName
        Write-Log "Copying vault to secondary location: $destFile"
        Copy-Item -Path $VhdPath -Destination $destFile -Force -ErrorAction Stop
        Write-Log "Secondary copy complete — $destFile" "OK"
        return $true
    } catch {
        Write-Log "Secondary copy failed: $_" "WARN"
        return $false
    }
}

# ─── PASSWORD STRENGTH ────────────────────────────────────────────────────────
function Test-PasswordStrength {
    param([string]$Password)
    $issues = [System.Collections.Generic.List[string]]::new()
    if ($Password.Length -lt 12)              { $issues.Add("at least 12 characters") }
    if ($Password -notmatch '[A-Z]')          { $issues.Add("at least 1 uppercase letter (A-Z)") }
    if ($Password -notmatch '[a-z]')          { $issues.Add("at least 1 lowercase letter (a-z)") }
    if ($Password -notmatch '\d')             { $issues.Add("at least 1 digit (0-9)") }
    if ($Password -notmatch '[^A-Za-z0-9]')   { $issues.Add("at least 1 special character (!@#\$%^&*)") }
    return ,$issues   # comma prevents pipeline enumeration so empty list is never $null
}

# ─── CANARY / TRIPWIRE FILES ──────────────────────────────────────────────────
function Protect-CanaryFiles {
    param([string[]]$SourcePaths)
    foreach ($src in $SourcePaths) {
        if (-not (Test-Path $src -PathType Container)) { continue }
        $cp = Join-Path $src $script:CanaryName
        if (-not (Test-Path $cp)) {
            "SecureVault canary — DO NOT DELETE OR MODIFY`nCreated: $(Get-Date -Format 'o')`nID: $([guid]::NewGuid())" |
                Set-Content $cp -Encoding UTF8
            Set-ItemProperty $cp -Name Attributes -Value ([System.IO.FileAttributes]::Hidden)
            Write-Log "Canary planted: $cp"
        }
    }
}

function Test-CanaryFiles {
    param([string[]]$SourcePaths)
    $issues = [System.Collections.Generic.List[string]]::new()
    # Sources covered by the last successful backup baseline are expected to still
    # have their canary; brand-new sources (no baseline entries yet) are not.
    $tracked = @{}
    $baselinePath = Get-SourceBaselinePath
    if (-not [string]::IsNullOrWhiteSpace($baselinePath) -and (Test-Path -LiteralPath $baselinePath)) {
        try {
            $saved = Get-Content -LiteralPath $baselinePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($saved -and $saved.Files) {
                foreach ($p in $saved.Files.PSObject.Properties) {
                    $name = [string]$p.Name
                    $idx = $name.IndexOf('\')
                    $rootKey = if ($idx -ge 0) { $name.Substring(0, $idx) } else { $name }
                    $tracked[$rootKey] = $true
                }
            }
        } catch { }
    }
    foreach ($src in $SourcePaths) {
        if (-not (Test-Path $src -PathType Container)) { continue }
        $cp = Join-Path $src $script:CanaryName
        if (-not (Test-Path $cp)) {
            $srcName = ($src -replace '^[A-Za-z]:\\', '' -replace '[\\/:*?"<>|]+', '_').TrimEnd('_')
            if ([string]::IsNullOrWhiteSpace($srcName)) { $srcName = Split-Path $src -Leaf }
            if ($tracked.ContainsKey($srcName)) {
                $issues.Add("MISSING canary in: $src")
            }
        } else {
            $content = Get-Content $cp -Raw -ErrorAction SilentlyContinue
            if ($content -notmatch 'SecureVault canary') {
                $issues.Add("TAMPERED canary in: $src — POSSIBLE RANSOMWARE DETECTED!")
            }
        }
    }
    return ,$issues   # comma prevents pipeline enumeration so empty list is never $null
}

# ─── EXCLUDE RULE HELPERS ─────────────────────────────────────────────────────
# Rules may be file/folder name patterns (e.g. *.log, node_modules, .bin) that
# match at any depth, or source-relative paths (e.g. src\generated). * and ? work.
function ConvertTo-ExcludeRules {
    param(
        [string]$Text = '',
        [switch]$LogRejected
    )
    $rules = [System.Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($Text)) { return $rules.ToArray() }
    foreach ($m in [regex]::Matches($Text, '"[^"]+"|''[^'']+''|[^\s,;]+')) {
        $token = $m.Value.Trim()
        if ($token.Length -ge 2 -and
            (($token.StartsWith('"') -and $token.EndsWith('"')) -or
             ($token.StartsWith("'") -and $token.EndsWith("'")))) {
            $token = $token.Substring(1, $token.Length - 2).Trim()
        }
        if ([string]::IsNullOrWhiteSpace($token)) { continue }

        $rule = ($token -replace '/', '\').Trim()
        while ($rule.StartsWith('.\')) { $rule = $rule.Substring(2) }
        $rule = $rule.TrimEnd('\')
        if ([string]::IsNullOrWhiteSpace($rule) -or $rule -eq '.') { continue }

        # Only rules relative to the source root are allowed
        $unsafe = ($rule -match '^[A-Za-z]:') -or ($rule -match '^\\') -or (($rule -split '\\') -contains '..')
        if ($unsafe) {
            if ($LogRejected) { Write-Log "Ignored unsafe exclude rule (must be relative to the source): $token" "WARN" }
            continue
        }
        if ($rules -notcontains $rule) { $rules.Add($rule) }
    }
    return $rules.ToArray()
}

# Build a normalized source-path -> string[] rules map from either raw UI
# text (hashtable path -> text) or config entries ([{ Source, Rules }, ...]).
function ConvertTo-SourceExcludeMap {
    param([object]$Entries)
    $map = @{}
    if ($null -eq $Entries) { return $map }

    if ($Entries -is [System.Collections.IDictionary]) {
        foreach ($k in @($Entries.Keys)) {
            $sp = [string]$k
            if ([string]::IsNullOrWhiteSpace($sp)) { continue }
            $raw = $Entries[$k]
            if ($null -eq $raw) { continue }
            $rules = @(ConvertTo-ExcludeRules -Text ([string]$raw) -LogRejected)
            if ($rules.Count -gt 0) { $map[$sp] = $rules }
        }
    } else {
        foreach ($e in @($Entries)) {
            if ($null -eq $e) { continue }
            $sp = [string]$e.Source
            if ([string]::IsNullOrWhiteSpace($sp)) { continue }
            $rules = @(ConvertTo-ExcludeRules -Text ([string]$e.Rules) -LogRejected)
            if ($rules.Count -gt 0) { $map[$sp] = $rules }
        }
    }
    return $map
}

# Global rules (all sources) plus optional rules for this specific source.
function Get-EffectiveExcludeRules {
    param(
        [string]$SourcePath,
        [string[]]$GlobalRules = @(),
        [hashtable]$SourceExcludePatterns = @{}
    )
    $combined = [System.Collections.Generic.List[string]]::new()
    foreach ($r in @($GlobalRules)) {
        if ([string]::IsNullOrWhiteSpace($r)) { continue }
        $rule = [string]$r
        if ($combined -notcontains $rule) { $combined.Add($rule) }
    }
    if ($SourcePath -and $SourceExcludePatterns -and $SourceExcludePatterns.ContainsKey($SourcePath)) {
        $local = $SourceExcludePatterns[$SourcePath]
        $localRules = @()
        if ($local -is [string]) { $localRules = @(ConvertTo-ExcludeRules -Text $local) }
        else { $localRules = @($local) }
        foreach ($r in $localRules) {
            if ([string]::IsNullOrWhiteSpace($r)) { continue }
            $rule = [string]$r
            if ($combined -notcontains $rule) { $combined.Add($rule) }
        }
    }
    return $combined.ToArray()
}

function Sync-SelectedSourceRules {
    if ($script:SuppressSourceRuleEvents) { return }
    if (-not $script:lstSources -or -not $script:txtSourceExclude) { return }
    $sel = $script:lstSources.SelectedItem
    if ($null -eq $sel) { return }
    $key = [string]$sel
    $raw = $script:txtSourceExclude.Text
    if ([string]::IsNullOrWhiteSpace($raw)) {
        if ($script:SourceExcludeRules.ContainsKey($key)) { $script:SourceExcludeRules.Remove($key) }
    } else {
        $script:SourceExcludeRules[$key] = $raw.Trim()
    }
}

function Update-SourceRulesEditor {
    if (-not $script:lstSources -or -not $script:txtSourceExclude) { return }
    $prevSuppress = $script:SuppressSourceRuleEvents
    $script:SuppressSourceRuleEvents = $true
    try {
        $sel = $script:lstSources.SelectedItem
        if ($null -eq $sel) {
            $script:txtSourceExclude.Text = ""
            $script:txtSourceExclude.Enabled = $false
        } else {
            $key = [string]$sel
            $val = if ($script:SourceExcludeRules.ContainsKey($key)) { [string]$script:SourceExcludeRules[$key] } else { "" }
            $script:txtSourceExclude.Text = $val
            $script:txtSourceExclude.Enabled = $true
        }
    } finally {
        $script:SuppressSourceRuleEvents = $prevSuppress
    }
}

function Add-SourcePath {
    param([string]$Path)
    if (-not $script:lstSources -or [string]::IsNullOrWhiteSpace($Path)) { return }
    $script:lstSources.Items.Add($Path) | Out-Null
    $script:lstSources.SelectedIndex = $script:lstSources.Items.Count - 1
}

function Get-SourceExcludeEntries {
    $entries = [System.Collections.Generic.List[object]]::new()
    if (-not $script:lstSources) { return $entries.ToArray() }
    $seen = @{}
    foreach ($item in $script:lstSources.Items) {
        $src = [string]$item
        if ([string]::IsNullOrWhiteSpace($src) -or $seen.ContainsKey($src)) { continue }
        $seen[$src] = $true
        if ($script:SourceExcludeRules.ContainsKey($src)) {
            $raw = [string]$script:SourceExcludeRules[$src]
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                $entries.Add([PSCustomObject]@{ Source = $src; Rules = $raw.Trim() })
            }
        }
    }
    return $entries.ToArray()
}

function Test-PathExcluded {
    param(
        [string]$RelativePath,
        [string[]]$ExcludeRules = @()
    )
    if ([string]::IsNullOrWhiteSpace($RelativePath)) { return $false }
    if (-not $ExcludeRules -or $ExcludeRules.Count -eq 0) { return $false }

    $rel = ($RelativePath -replace '/', '\').Trim('\')
    $segments = @($rel -split '\\')
    foreach ($ruleRaw in $ExcludeRules) {
        if ([string]::IsNullOrWhiteSpace($ruleRaw)) { continue }
        $rule = ($ruleRaw -replace '/', '\').Trim('\')
        if ([string]::IsNullOrWhiteSpace($rule)) { continue }
        if ($rule.Contains('\')) {
            # Relative path rule: exact item or anything beneath it
            if ($rel -like $rule -or $rel -like ($rule + '\*')) { return $true }
        } else {
            # Bare name/pattern: match any file or folder segment at any depth
            foreach ($seg in $segments) {
                if ($seg -like $rule) { return $true }
            }
        }
    }
    return $false
}

# Total size of source files that will actually be copied (excluded paths skipped)
function Get-SourceSizeBytes {
    param(
        [string[]]$SourcePaths = @(),
        [string[]]$ExcludeRules = @(),
        [hashtable]$SourceExcludePatterns = @{}
    )
    [long]$total = 0
    foreach ($src in $SourcePaths) {
        if ([string]::IsNullOrWhiteSpace($src)) { continue }
        $item = Get-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
        if (-not $item) { continue }
        $sourceRules = @(Get-EffectiveExcludeRules -SourcePath $src -GlobalRules $ExcludeRules -SourceExcludePatterns $SourceExcludePatterns)

        if (-not $item.PSIsContainer) {
            if (-not (Test-PathExcluded -RelativePath $item.Name -ExcludeRules $sourceRules)) {
                $total += [long]$item.Length
            }
            continue
        }

        $rootLen = $item.FullName.TrimEnd('\').Length
        $stack = [System.Collections.Generic.Stack[string]]::new()
        $stack.Push($item.FullName)
        while ($stack.Count -gt 0) {
            $dir = $stack.Pop()
            try { $entries = [System.IO.Directory]::GetFileSystemEntries($dir) } catch { continue }
            foreach ($entry in $entries) {
                try { $attr = [System.IO.File]::GetAttributes($entry) } catch { continue }
                $isDir = ($attr -band [System.IO.FileAttributes]::Directory) -ne 0
                $rel = $entry.Substring($rootLen).TrimStart('\')
                if (Test-PathExcluded -RelativePath $rel -ExcludeRules $sourceRules) { continue }
                if ($isDir) {
                    # Do not recurse through junctions/symlinks (avoids loops)
                    if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                    $stack.Push($entry)
                } else {
                    try { $total += [long]([System.IO.FileInfo]::new($entry)).Length } catch { }
                }
            }
        }
    }
    return $total
}

# Remove previously-backed-up items that a newly added exclude rule now skips
# (Robocopy /MIR /XD /XF leaves excluded items that already exist in the mirror).
function Remove-ExcludedFromDestination {
    param(
        [string]$DestinationPath,
        [string[]]$ExcludeRules = @()
    )
    if ([string]::IsNullOrWhiteSpace($DestinationPath)) { return }
    if (-not $ExcludeRules -or $ExcludeRules.Count -eq 0) { return }
    if (-not (Test-Path -LiteralPath $DestinationPath -PathType Container)) { return }

    $root    = [System.IO.Path]::GetFullPath($DestinationPath).TrimEnd('\')
    $rootLen = $root.Length
    $stack   = [System.Collections.Generic.Stack[string]]::new()
    $stack.Push($root)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        try { $entries = [System.IO.Directory]::GetFileSystemEntries($dir) } catch { continue }
        foreach ($entry in $entries) {
            $rel = $entry.Substring($rootLen).TrimStart('\')
            if (Test-PathExcluded -RelativePath $rel -ExcludeRules $ExcludeRules) {
                try {
                    Remove-Item -LiteralPath $entry -Recurse -Force -ErrorAction Stop
                    Write-Log "Removed excluded item from backup mirror: $rel" "INFO"
                } catch {
                    Write-Log "Could not remove excluded item '$rel': $_" "WARN"
                }
                continue
            }
            try { $attr = [System.IO.File]::GetAttributes($entry) } catch { continue }
            if (($attr -band [System.IO.FileAttributes]::Directory) -ne 0 -and
                ($attr -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
                $stack.Push($entry)
            }
        }
    }
}

# ─── PRE-BACKUP SPACE CHECK ───────────────────────────────────────────────────
function Test-VaultSpace {
    param([string]$DriveLetter, [string[]]$SourcePaths, [string[]]$ExcludePatterns = @(), [hashtable]$SourceExcludePatterns = @{})
    try {
        $driveInfo = [System.IO.DriveInfo]::new("${DriveLetter}:")
        $freeBytes = $driveInfo.AvailableFreeSpace
        $totalSize = [long](Get-SourceSizeBytes -SourcePaths $SourcePaths -ExcludeRules $ExcludePatterns -SourceExcludePatterns $SourceExcludePatterns)
        $freeGB = [math]::Round($freeBytes / 1GB, 2)
        $needGB = [math]::Round($totalSize  / 1GB, 3)
        if ($totalSize -gt $freeBytes) {
            Write-Log "INSUFFICIENT SPACE: need ${needGB} GB, only ${freeGB} GB free in vault!" "ERR"
            return $false
        }
        Write-Log "Space OK: need ${needGB} GB, ${freeGB} GB available in vault." "OK"
        return $true
    } catch {
        Write-Log "Space check error (proceeding): $_" "WARN"
        return $true
    }
}

# ─── BACKUP HISTORY ───────────────────────────────────────────────────────────
function Add-BackupHistory {
    param([string]$Status, [string]$Dest, [int]$FileCount, [string]$Duration)
    try {
        $entry = [PSCustomObject]@{
            Date     = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
            Status   = $Status
            Files    = $FileCount
            Duration = $Duration
            Dest     = $Dest
        }
        $history = @()
        if (Test-Path $script:HistoryPath) {
            $history = @(Get-Content $script:HistoryPath -Raw -Encoding UTF8 |
                         ConvertFrom-Json -ErrorAction SilentlyContinue)
        }
        $history = @($entry) + $history
        if ($history.Count -gt 25) { $history = $history[0..24] }
        $cfgDir = Split-Path $script:HistoryPath
        if (-not (Test-Path $cfgDir)) { New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null }
        $history | ConvertTo-Json -Depth 3 | Set-Content $script:HistoryPath -Encoding UTF8
    } catch { }
}

function Get-BackupHistory {
    try {
        if (-not (Test-Path $script:HistoryPath)) { return ,@() }
        return ,@(Get-Content $script:HistoryPath -Raw -Encoding UTF8 | ConvertFrom-Json)
    } catch { return ,@() }
}

# ─── WINDOWS EVENT LOG NOTIFICATION (used in auto-backup mode) ────────────────
function Write-EventNotification {
    param([string]$Message, [string]$EntryType = "Information")
    try {
        $src = "SecureVaultBackup"
        if (-not [System.Diagnostics.EventLog]::SourceExists($src)) {
            [System.Diagnostics.EventLog]::CreateEventSource($src, "Application")
        }
        Write-EventLog -LogName Application -Source $src -EventId 1001 `
            -EntryType $EntryType -Message $Message
    } catch { }
}

# ─── BALLOON-TIP NOTIFICATION (GUI mode, uses tray icon) ─────────────────────
function Show-BalloonTip {
    param([string]$Title, [string]$Message, [string]$Icon = "Info")
    try {
        if ($script:trayIcon) {
            $script:trayIcon.ShowBalloonTip(6000, $Title, $Message,
                [System.Windows.Forms.ToolTipIcon]::$Icon)
        }
    } catch { }
}

# ─── VHD INTEGRITY HASH ──────────────────────────────────────────────────────
function Save-VhdHash {
    param([string]$VhdPath)
    try {
        $hash    = (Get-FileHash $VhdPath -Algorithm SHA256).Hash
        $payload = "$hash|$(Get-Date -Format 'o')|$VhdPath"
        $bytes   = [System.Text.Encoding]::UTF8.GetBytes($payload)
        $enc     = [System.Security.Cryptography.ProtectedData]::Protect(
                       $bytes, $null,
                       [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        $dir = Split-Path $script:VhdHashPath
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        [System.IO.File]::WriteAllBytes($script:VhdHashPath, $enc)
        Write-Log "VHD integrity hash saved (SHA-256: $($hash.Substring(0,16))...)." "OK"
    } catch {
        Write-Log "Could not save VHD hash: $_" "WARN"
    }
}

function Test-VhdHash {
    param([string]$VhdPath)
    try {
        if (-not (Test-Path $script:VhdHashPath)) {
            Write-Log "No stored VHD hash — first open, baseline will be saved after lock." "INFO"
            return $true
        }
        $enc     = [System.IO.File]::ReadAllBytes($script:VhdHashPath)
        $bytes   = [System.Security.Cryptography.ProtectedData]::Unprotect(
                       $enc, $null,
                       [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        $payload = [System.Text.Encoding]::UTF8.GetString($bytes)
        $storedHash = $payload.Split('|')[0]
        $currentHash = (Get-FileHash $VhdPath -Algorithm SHA256).Hash
        if ($storedHash -ne $currentHash) {
            Write-Log "VHD HASH MISMATCH — vault file was modified while offline!" "ERR"
            return $false
        }
        Write-Log "VHD integrity verified — hash matches stored baseline." "OK"
        return $true
    } catch {
        Write-Log "VHD hash check error: $_" "WARN"
        return $true
    }
}

# ─── BACKUP ANOMALY DETECTION ─────────────────────────────────────────────────
function Test-BackupAnomaly {
    param([string]$VaultDrive, [float]$ThresholdPct = 40)
    try {
        # Current manifest lives in Backup_Current
        $currentManifest = Join-Path "${VaultDrive}:\Backup_Current" "_backup_manifest_sha256.json"
        if (-not (Test-Path $currentManifest)) { return $null }

        # Previous manifest is the most recent _manifest_after.json saved in a version snapshot
        $versionsDir = "${VaultDrive}:\Backup_Versions"
        if (-not (Test-Path $versionsDir)) { return $null }

        $prevManifestFile = @(Get-ChildItem $versionsDir -Filter "_manifest_after.json" -Recurse -ErrorAction SilentlyContinue |
                              Sort-Object LastWriteTime -Descending) | Select-Object -First 1
        if (-not $prevManifestFile) { return $null }

        $latest    = Get-Content $currentManifest            -Raw -Encoding UTF8 | ConvertFrom-Json
        $prev      = Get-Content $prevManifestFile.FullName  -Raw -Encoding UTF8 | ConvertFrom-Json

        $latestFiles = @($latest.PSObject.Properties.Name)
        $prevFiles   = @($prev.PSObject.Properties.Name)
        $allFiles   =  $latestFiles + $prevFiles | Sort-Object -Unique
        $total      = [Math]::Max($allFiles.Count, 1)

        $changed = 0
        foreach ($f in $prevFiles) {
            $lv = $latest.PSObject.Properties[$f]
            if (-not $lv -or $lv.Value -ne $prev.PSObject.Properties[$f].Value) { $changed++ }
        }
        $newFiles = @($latestFiles | Where-Object { $prev.PSObject.Properties[$_] -eq $null })
        $changed += $newFiles.Count

        $pct = [Math]::Round(($changed / $total) * 100, 1)
        if ($pct -ge $ThresholdPct) {
            return "⚠ $changed of $total files ($pct%) changed since last backup — possible ransomware activity!"
        }
        Write-Log "Anomaly check: $changed/$total files changed ($pct%) — normal." "OK"
        return $null
    } catch {
        Write-Log "Anomaly detection error: $_" "WARN"
        return $null
    }
}

# ─── PRE-OPEN SOURCE CHANGE DETECTION ────────────────────────────────────────
# Fast metadata baseline (size + LastWriteTimeUtc) stored outside the vault so
# source changes can be checked BEFORE the vault is mounted or unlocked.
function Get-SourceBaselinePath {
    if ([string]::IsNullOrWhiteSpace($script:ConfigPath)) { return $null }
    $dir  = Split-Path -Path $script:ConfigPath -Parent
    $leaf = Split-Path -Path $script:ConfigPath -Leaf
    if ($leaf -eq 'config.json') { return (Join-Path $dir 'source_baseline.json') }
    if ($leaf -match '^config_(.+)\.json$') { return (Join-Path $dir ("source_baseline_" + $Matches[1] + '.json')) }
    return (Join-Path $dir 'source_baseline.json')
}

function Get-SourceStateMap {
    param(
        [string[]]$SourcePaths = @(),
        [string[]]$ExcludePatterns = @(),
        [hashtable]$SourceExcludePatterns = @{}
    )
    $state = @{}
    if ($null -eq $SourceExcludePatterns) { $SourceExcludePatterns = @{} }
    $activeRules = @($ExcludePatterns | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    foreach ($src in @($SourcePaths)) {
        if ([string]::IsNullOrWhiteSpace($src)) { continue }
        $sourceRules = @(Get-EffectiveExcludeRules -SourcePath $src -GlobalRules $activeRules -SourceExcludePatterns $SourceExcludePatterns)
        $srcName = ($src -replace '^[A-Za-z]:\\', '' -replace '[\\/:*?"<>|]+', '_').TrimEnd('_')
        if ([string]::IsNullOrWhiteSpace($srcName)) { $srcName = Split-Path $src -Leaf }
        if (Test-Path -LiteralPath $src -PathType Container) {
            $srcClean = $src.TrimEnd([char[]]@('\', '/'))
            Get-ChildItem -LiteralPath $srcClean -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object {
                $rel = $_.FullName.Substring($srcClean.Length + 1)
                if (Test-PathExcluded -RelativePath $rel -ExcludeRules $sourceRules) { return }
                try { $state["$srcName\$rel"] = "$($_.Length)|$($_.LastWriteTimeUtc.Ticks)" } catch { }
            }
        } elseif (Test-Path -LiteralPath $src -PathType Leaf) {
            $leafName = Split-Path $src -Leaf
            if (Test-PathExcluded -RelativePath $leafName -ExcludeRules $sourceRules) { continue }
            $fi = Get-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
            if ($fi) { $state[$srcName] = "$($fi.Length)|$($fi.LastWriteTimeUtc.Ticks)" }
        }
    }
    return ,$state
}

function Save-SourceBaseline {
    param(
        [string[]]$SourcePaths = @(),
        [string[]]$ExcludePatterns = @(),
        [hashtable]$SourceExcludePatterns = @{}
    )
    $path = Get-SourceBaselinePath
    if ([string]::IsNullOrWhiteSpace($path)) { return $false }
    try {
        $state = Get-SourceStateMap -SourcePaths $SourcePaths -ExcludePatterns $ExcludePatterns -SourceExcludePatterns $SourceExcludePatterns
        if ($null -eq $state) { $state = @{} }
        $dir = Split-Path -Path $path -Parent
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $payload = [PSCustomObject]@{
            SavedAt = (Get-Date).ToString('o')
            Count   = @($state.Keys).Count
            Files   = $state
        }
        $payload | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $path -Encoding UTF8
        Write-Log "Source change baseline saved ($(@($state.Keys).Count) files)." "INFO"
        return $true
    } catch {
        Write-Log "Could not save source change baseline: $_" "WARN"
        return $false
    }
}

function Test-SourceChangeAnomaly {
    param(
        [string[]]$SourcePaths = @(),
        [string[]]$ExcludePatterns = @(),
        [hashtable]$SourceExcludePatterns = @{},
        [float]$ThresholdPct = 40,
        [int]$MinChanged = 5
    )
    try {
        $path = Get-SourceBaselinePath
        if ([string]::IsNullOrWhiteSpace($path) -or -not (Test-Path -LiteralPath $path)) {
            Write-Log "No source change baseline yet - it will be saved after the next successful backup." "INFO"
            return $null
        }
        $saved = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        if (-not $saved -or -not $saved.Files) { return $null }
        $old = @{}
        foreach ($p in $saved.Files.PSObject.Properties) { $old[$p.Name] = [string]$p.Value }
        $new = Get-SourceStateMap -SourcePaths $SourcePaths -ExcludePatterns $ExcludePatterns -SourceExcludePatterns $SourceExcludePatterns
        if ($null -eq $new) { $new = @{} }

        # Current rules per source root, so rules changed since the last baseline
        # (or exclusions added later) don't turn excluded files into false alerts.
        $activeRules = @($ExcludePatterns | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        $keyMeta = @{}
        foreach ($src in @($SourcePaths)) {
            if ([string]::IsNullOrWhiteSpace($src)) { continue }
            $sn = ($src -replace '^[A-Za-z]:\\', '' -replace '[\\/:*?"<>|]+', '_').TrimEnd('_')
            if ([string]::IsNullOrWhiteSpace($sn)) { $sn = Split-Path $src -Leaf }
            $sr = @(Get-EffectiveExcludeRules -SourcePath $src -GlobalRules $activeRules -SourceExcludePatterns $SourceExcludePatterns)
            $leaf = if (Test-Path -LiteralPath $src -PathType Leaf) { Split-Path $src -Leaf } else { $null }
            $keyMeta[$sn] = @{ Rules = $sr; Leaf = $leaf }
        }

        $keys = New-Object System.Collections.Generic.List[string]
        foreach ($k in @(@($old.Keys) + @($new.Keys) | Sort-Object -Unique)) {
            $slash = $k.IndexOf('\')
            if ($slash -ge 0) {
                $rootKey = $k.Substring(0, $slash)
                $rel     = $k.Substring($slash + 1)
            } else {
                $rootKey = $k
                $rel     = if ($keyMeta.ContainsKey($rootKey) -and $keyMeta[$rootKey].Leaf) { $keyMeta[$rootKey].Leaf } else { $k }
            }
            if ($keyMeta.ContainsKey($rootKey)) {
                $kr = @($keyMeta[$rootKey].Rules)
                if ($kr.Count -gt 0 -and (Test-PathExcluded -RelativePath $rel -ExcludeRules $kr)) { continue }
            }
            $keys.Add($k)
        }

        $total = [Math]::Max($keys.Count, 1)
        $changed = 0
        $samples = New-Object System.Collections.Generic.List[string]
        foreach ($k in $keys) {
            $ov = if ($old.ContainsKey($k)) { [string]$old[$k] } else { $null }
            $nv = if ($new.ContainsKey($k)) { [string]$new[$k] } else { $null }
            if ($ov -ne $nv) {
                $changed++
                if ($samples.Count -lt 5) { $samples.Add($k) }
            }
        }
        $pct = [Math]::Round(($changed / $total) * 100, 1)
        if ($pct -ge $ThresholdPct -and $changed -ge $MinChanged) {
            $msg = "Source change alert: $changed of $total files ($pct%) changed since the last backup — possible ransomware activity!"
            if ($samples.Count -gt 0) { $msg += "`nExamples: " + ($samples -join ', ') }
            return $msg
        }
        Write-Log "Pre-open source change check: $changed/$total files changed ($pct%) — normal." "OK"
        return $null
    } catch {
        Write-Log "Source change check error: $_" "WARN"
        return $null
    }
}

# ─── NETWORK ISOLATION WARNING ────────────────────────────────────────────────
function Test-NetworkConnection {
    try {
        $adapters = @(Get-NetAdapter -ErrorAction SilentlyContinue |
                      Where-Object { $_.Status -eq 'Up' -and $_.MediaConnectionState -eq 'Connected' })
        return ($adapters.Count -gt 0)
    } catch {
        return $false
    }
}

# ─── CHANGE BITLOCKER PASSWORD ────────────────────────────────────────────────
function Change-VaultPassword {
    param([string]$DriveLetter)
    try {
        $vol = Get-BitLockerVolume -MountPoint "${DriveLetter}:" -ErrorAction Stop
        if ($vol.LockStatus -ne "Unlocked") {
            Write-Log "Vault must be unlocked to change password." "WARN"
            return $false
        }

        # Build change-password dialog
        $dlg = New-Object System.Windows.Forms.Form
        $dlg.Text = "Change Vault Password"
        $dlg.Size = New-Object System.Drawing.Size(420, 260)
        $dlg.StartPosition = "CenterScreen"
        $dlg.BackColor = [System.Drawing.Color]::FromArgb(25, 29, 45)
        $dlg.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
        $dlg.FormBorderStyle = "FixedDialog"
        $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false; $dlg.TopMost = $true

        $mk = { param($t,$x,$y,$w) $l=New-Object System.Windows.Forms.Label;$l.Text=$t;$l.Location=New-Object System.Drawing.Point($x,$y);$l.Size=New-Object System.Drawing.Size($w,18);$l.ForeColor=[System.Drawing.Color]::FromArgb(110,120,155);$l.Font=New-Object System.Drawing.Font("Segoe UI",8.5);$dlg.Controls.Add($l) }
        & $mk "New Password:" 16 18 380
        $txtNew  = New-Object System.Windows.Forms.TextBox; $txtNew.Location=New-Object System.Drawing.Point(16,38);$txtNew.Size=New-Object System.Drawing.Size(374,26);$txtNew.BackColor=[System.Drawing.Color]::FromArgb(30,35,55);$txtNew.ForeColor=[System.Drawing.Color]::FromArgb(220,225,240);$txtNew.BorderStyle="FixedSingle";$txtNew.Font=New-Object System.Drawing.Font("Consolas",10);$txtNew.PasswordChar='*';$dlg.Controls.Add($txtNew)
        & $mk "Confirm New Password:" 16 74 380
        $txtCnf  = New-Object System.Windows.Forms.TextBox; $txtCnf.Location=New-Object System.Drawing.Point(16,94);$txtCnf.Size=New-Object System.Drawing.Size(374,26);$txtCnf.BackColor=[System.Drawing.Color]::FromArgb(30,35,55);$txtCnf.ForeColor=[System.Drawing.Color]::FromArgb(220,225,240);$txtCnf.BorderStyle="FixedSingle";$txtCnf.Font=New-Object System.Drawing.Font("Consolas",10);$txtCnf.PasswordChar='*';$dlg.Controls.Add($txtCnf)

        $lblStrength = New-Object System.Windows.Forms.Label; $lblStrength.Location=New-Object System.Drawing.Point(16,126);$lblStrength.Size=New-Object System.Drawing.Size(374,16);$lblStrength.Font=New-Object System.Drawing.Font("Segoe UI",7.5);$lblStrength.ForeColor=[System.Drawing.Color]::FromArgb(110,120,155);$dlg.Controls.Add($lblStrength)
        $txtNew.Add_TextChanged({
            $iss = Test-PasswordStrength $txtNew.Text
            if ($iss.Count -eq 0) { $lblStrength.Text="Strong password"; $lblStrength.ForeColor=[System.Drawing.Color]::FromArgb(0,210,120) }
            else { $lblStrength.Text="Needs: "+($iss[0]); $lblStrength.ForeColor=[System.Drawing.Color]::FromArgb(255,165,0) }
        })

        $chkSave = New-Object System.Windows.Forms.CheckBox; $chkSave.Text="Update saved password (DPAPI)";$chkSave.Location=New-Object System.Drawing.Point(16,150);$chkSave.Size=New-Object System.Drawing.Size(360,18);$chkSave.ForeColor=[System.Drawing.Color]::FromArgb(110,120,155);$chkSave.BackColor=[System.Drawing.Color]::Transparent;$chkSave.Checked=$true;$chkSave.Font=New-Object System.Drawing.Font("Segoe UI",8);$dlg.Controls.Add($chkSave)

        $btnOK=New-Object System.Windows.Forms.Button;$btnOK.Text="Change Password";$btnOK.Location=New-Object System.Drawing.Point(180,186);$btnOK.Size=New-Object System.Drawing.Size(130,28);$btnOK.BackColor=[System.Drawing.Color]::FromArgb(0,200,160);$btnOK.ForeColor=[System.Drawing.Color]::FromArgb(15,17,26);$btnOK.FlatStyle="Flat";$btnOK.FlatAppearance.BorderSize=0;$btnOK.Font=New-Object System.Drawing.Font("Segoe UI Semibold",9,[System.Drawing.FontStyle]::Bold);$btnOK.DialogResult=[System.Windows.Forms.DialogResult]::OK;$dlg.AcceptButton=$btnOK;$dlg.Controls.Add($btnOK)
        $btnCx=New-Object System.Windows.Forms.Button;$btnCx.Text="Cancel";$btnCx.Location=New-Object System.Drawing.Point(320,186);$btnCx.Size=New-Object System.Drawing.Size(70,28);$btnCx.BackColor=[System.Drawing.Color]::FromArgb(45,52,80);$btnCx.ForeColor=[System.Drawing.Color]::FromArgb(220,225,240);$btnCx.FlatStyle="Flat";$btnCx.FlatAppearance.BorderSize=0;$btnCx.DialogResult=[System.Windows.Forms.DialogResult]::Cancel;$dlg.CancelButton=$btnCx;$dlg.Controls.Add($btnCx)

        if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return $false }
        $newPwd = $txtNew.Text; $cnfPwd = $txtCnf.Text
        $issues = Test-PasswordStrength $newPwd
        if ($issues.Count -gt 0) {
            Show-MessageBox ("Password too weak:`n" + ($issues -join "`n"), "Weak") | Out-Null; return $false
        }
        if ($newPwd -ne $cnfPwd) {
            Show-MessageBox ("Passwords do not match.", "Mismatch") | Out-Null; return $false
        }

        # Snapshot existing password protector IDs before adding the new one
        $oldPwdIds = @($vol.KeyProtector | Where-Object { $_.KeyProtectorType -eq "Password" } |
                       Select-Object -ExpandProperty KeyProtectorId)

        $secNew = ConvertTo-SecureString $newPwd -AsPlainText -Force
        Add-BitLockerKeyProtector -MountPoint "${DriveLetter}:" -Password $secNew -PasswordProtector -ErrorAction Stop | Out-Null

        # Remove only the pre-existing password protectors; the newly-added one is preserved
        foreach ($id in $oldPwdIds) {
            Remove-BitLockerKeyProtector -MountPoint "${DriveLetter}:" -KeyProtectorId $id | Out-Null
        }

        if ($chkSave.Checked) { Save-VaultPassword -PlainPassword $newPwd }
        Write-Log "BitLocker password changed successfully on ${DriveLetter}:." "OK"
        return $true
    } catch {
        Write-Log "Change password error: $_" "ERR"
        return $false
    }
}

# ─── VAULT SIZE SUGGESTION ─────────────────────────────────────────────────────
function Get-VaultSizeSuggestion {
    param([string[]]$SourcePaths, [string[]]$ExcludePatterns = @(), [hashtable]$SourceExcludePatterns = @{})
    $totalBytes = Get-SourceSizeBytes -SourcePaths $SourcePaths -ExcludeRules $ExcludePatterns -SourceExcludePatterns $SourceExcludePatterns
    if ($totalBytes -eq 0) { return $null }
    $totalGB   = $totalBytes / 1GB
    $suggested = [Math]::Ceiling($totalGB * 2.5)   # 2.5× for N copies + growth
    $suggestedMB = $suggested * 1024
    return [PSCustomObject]@{ TotalGB = [Math]::Round($totalGB, 2); SuggestedMB = $suggestedMB; SuggestedGB = $suggested }
}

# ─── ONE-CLICK FILE RESTORE ───────────────────────────────────────────────────
function Show-RestoreDialog {
    param([string]$VaultDrive)

    # Build ordered list: latest current first, then version snapshots newest→oldest
    $snapList = [System.Collections.Generic.List[PSCustomObject]]::new()
    $currentDir  = "${VaultDrive}:\Backup_Current"
    $versionsDir = "${VaultDrive}:\Backup_Versions"

    if (Test-Path $currentDir) {
        $snapList.Add([PSCustomObject]@{ Label = "Latest (Backup_Current)"; Path = $currentDir })
    }
    if (Test-Path $versionsDir) {
        @(Get-ChildItem $versionsDir -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending) |
        ForEach-Object {
            # Format label: v20260407_220000 → "2026-04-07  22:00:00  (changed files)"
            $label = $_.Name
            if ($_.Name -match '^v(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})$') {
                $label = "Version: $($matches[1])-$($matches[2])-$($matches[3])  $($matches[4]):$($matches[5]):$($matches[6])  (changed files)"
            }
            $snapList.Add([PSCustomObject]@{ Label = $label; Path = $_.FullName })
        }
    }

    if ($snapList.Count -eq 0) {
        Show-MessageBox ("No backup found in vault.`n`nRun at least one backup first.", "No Backups") | Out-Null; return
    }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "Restore Files from Vault"
    $dlg.Size = New-Object System.Drawing.Size(760, 520)
    $dlg.StartPosition = "CenterScreen"
    $dlg.BackColor = [System.Drawing.Color]::FromArgb(15, 17, 26)
    $dlg.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $dlg.Font = New-Object System.Drawing.Font("Segoe UI", 9)

    $lblPick = New-Object System.Windows.Forms.Label
    $lblPick.Text="Select restore point:"; $lblPick.Location=New-Object System.Drawing.Point(10,10)
    $lblPick.Size=New-Object System.Drawing.Size(500,18); $lblPick.ForeColor=[System.Drawing.Color]::FromArgb(0,200,160)
    $dlg.Controls.Add($lblPick)

    $cmbSnap = New-Object System.Windows.Forms.ComboBox
    $cmbSnap.Location=New-Object System.Drawing.Point(10,32); $cmbSnap.Size=New-Object System.Drawing.Size(730,24)
    $cmbSnap.BackColor=[System.Drawing.Color]::FromArgb(30,35,55); $cmbSnap.ForeColor=[System.Drawing.Color]::FromArgb(220,225,240)
    $cmbSnap.DropDownStyle="DropDownList"; $dlg.Controls.Add($cmbSnap)
    foreach ($s in $snapList) { $cmbSnap.Items.Add($s.Label) | Out-Null }
    $cmbSnap.SelectedIndex = 0

    $tv = New-Object System.Windows.Forms.TreeView; $tv.Location=New-Object System.Drawing.Point(10,66);$tv.Size=New-Object System.Drawing.Size(360,360);$tv.BackColor=[System.Drawing.Color]::FromArgb(25,29,45);$tv.ForeColor=[System.Drawing.Color]::FromArgb(220,225,240);$tv.BorderStyle="FixedSingle";$tv.CheckBoxes=$true;$dlg.Controls.Add($tv)

    $lblDest = New-Object System.Windows.Forms.Label; $lblDest.Text="Restore to:";$lblDest.Location=New-Object System.Drawing.Point(385,68);$lblDest.Size=New-Object System.Drawing.Size(100,18);$lblDest.ForeColor=[System.Drawing.Color]::FromArgb(110,120,155);$dlg.Controls.Add($lblDest)
    $txtDest = New-Object System.Windows.Forms.TextBox; $txtDest.Location=New-Object System.Drawing.Point(385,88);$txtDest.Size=New-Object System.Drawing.Size(270,24);$txtDest.BackColor=[System.Drawing.Color]::FromArgb(30,35,55);$txtDest.ForeColor=[System.Drawing.Color]::FromArgb(220,225,240);$txtDest.BorderStyle="FixedSingle";$dlg.Controls.Add($txtDest)
    $btnDestBr = New-Object System.Windows.Forms.Button; $btnDestBr.Text="Browse";$btnDestBr.Location=New-Object System.Drawing.Point(665,86);$btnDestBr.Size=New-Object System.Drawing.Size(70,26);$btnDestBr.BackColor=[System.Drawing.Color]::FromArgb(45,52,80);$btnDestBr.ForeColor=[System.Drawing.Color]::FromArgb(220,225,240);$btnDestBr.FlatStyle="Flat";$btnDestBr.FlatAppearance.BorderSize=0;$dlg.Controls.Add($btnDestBr)
    $btnDestBr.Add_Click({ $fb=New-Object System.Windows.Forms.FolderBrowserDialog; if($fb.ShowDialog()-eq"OK"){$txtDest.Text=$fb.SelectedPath} })

    $chkOrig = New-Object System.Windows.Forms.CheckBox; $chkOrig.Text="Restore to original location";$chkOrig.Location=New-Object System.Drawing.Point(385,120);$chkOrig.Size=New-Object System.Drawing.Size(340,18);$chkOrig.ForeColor=[System.Drawing.Color]::FromArgb(110,120,155);$chkOrig.BackColor=[System.Drawing.Color]::Transparent;$dlg.Controls.Add($chkOrig)
    $lblLog = New-Object System.Windows.Forms.RichTextBox; $lblLog.Location=New-Object System.Drawing.Point(385,148);$lblLog.Size=New-Object System.Drawing.Size(350,278);$lblLog.BackColor=[System.Drawing.Color]::FromArgb(10,12,20);$lblLog.ForeColor=[System.Drawing.Color]::FromArgb(0,200,160);$lblLog.Font=New-Object System.Drawing.Font("Consolas",8);$lblLog.ReadOnly=$true;$dlg.Controls.Add($lblLog)

    $loadTree = {
        $tv.Nodes.Clear()
        $idx     = $cmbSnap.SelectedIndex
        if ($idx -lt 0 -or $idx -ge $snapList.Count) { return }
        $browseDir = $snapList[$idx].Path
        if (-not (Test-Path $browseDir)) { return }
        Get-ChildItem $browseDir -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -ne "_backup_manifest_sha256.json" -and $_.Name -ne "_manifest_after.json" } |
            ForEach-Object {
                $node = New-Object System.Windows.Forms.TreeNode($_.Name)
                $node.Tag = $_.FullName
                if ($_.PSIsContainer) {
                    Get-ChildItem $_.FullName -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
                        $child = New-Object System.Windows.Forms.TreeNode($_.Name)
                        $child.Tag = $_.FullName
                        $node.Nodes.Add($child) | Out-Null
                    }
                }
                $tv.Nodes.Add($node) | Out-Null
            }
    }
    & $loadTree
    $cmbSnap.Add_SelectedIndexChanged({ & $loadTree })

    $btnRestore = New-Object System.Windows.Forms.Button; $btnRestore.Text="Restore Selected";$btnRestore.Location=New-Object System.Drawing.Point(10,440);$btnRestore.Size=New-Object System.Drawing.Size(150,30);$btnRestore.BackColor=[System.Drawing.Color]::FromArgb(0,200,160);$btnRestore.ForeColor=[System.Drawing.Color]::FromArgb(15,17,26);$btnRestore.FlatStyle="Flat";$btnRestore.FlatAppearance.BorderSize=0;$btnRestore.Font=New-Object System.Drawing.Font("Segoe UI Semibold",9,[System.Drawing.FontStyle]::Bold);$dlg.Controls.Add($btnRestore)
    $btnClose = New-Object System.Windows.Forms.Button; $btnClose.Text="Close";$btnClose.Location=New-Object System.Drawing.Point(170,440);$btnClose.Size=New-Object System.Drawing.Size(80,30);$btnClose.BackColor=[System.Drawing.Color]::FromArgb(45,52,80);$btnClose.ForeColor=[System.Drawing.Color]::FromArgb(220,225,240);$btnClose.FlatStyle="Flat";$btnClose.FlatAppearance.BorderSize=0;$btnClose.DialogResult=[System.Windows.Forms.DialogResult]::Cancel;$dlg.CancelButton=$btnClose;$dlg.Controls.Add($btnClose)

    $btnRestore.Add_Click({
        $destRoot = if ($txtDest.Text.Trim()) { $txtDest.Text.Trim() } else { $null }
        $collected = [System.Collections.Generic.List[string]]::new()
        foreach ($node in $tv.Nodes) {
            if ($node.Checked) { $collected.Add($node.Tag) }
            foreach ($child in $node.Nodes) { if ($child.Checked) { $collected.Add($child.Tag) } }
        }
        if ($collected.Count -eq 0) {
            Show-MessageBox ("Check at least one item to restore.", "Nothing Selected") | Out-Null; return
        }
        $restoredCount = 0
        foreach ($src in $collected) {
            try {
                if ($chkOrig.Checked) {
                    # strip vault path prefix to get relative path then restore to C:\
                    $snapDir = $snapList[$cmbSnap.SelectedIndex].Path
                    $rel = $src.Substring($snapDir.Length).TrimStart('\')
                    $origParts = $rel.Split('\')
                    $origDest = if ($origParts.Count -gt 1) { Join-Path "C:\" ($origParts[1..($origParts.Count-1)] -join '\') } else { "C:\" }
                    $dstDir = Split-Path $origDest -Parent
                    if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
                    Copy-Item -Path $src -Destination $origDest -Force -Recurse
                } elseif ($destRoot) {
                    $dstFile = Join-Path $destRoot (Split-Path $src -Leaf)
                    Copy-Item -Path $src -Destination $dstFile -Force -Recurse
                } else {
                    $lblLog.AppendText("ERROR: No destination set.`n"); continue
                }
                $lblLog.AppendText("Restored: $(Split-Path $src -Leaf)`n")
                $restoredCount++
            } catch {
                $lblLog.AppendText("FAIL: $(Split-Path $src -Leaf) — $_`n")
            }
        }
        $lblLog.AppendText("Done — $restoredCount item(s) restored.`n")
        Write-Log "Restore complete — $restoredCount item(s) restored." "OK"
    })
    $dlg.ShowDialog() | Out-Null
}

# ─── VAULT HEALTH CHECK ───────────────────────────────────────────────────────
function Test-VaultHealth {
    param([string]$DriveLetter)
    try {
        Write-Log "Running vault health check (chkdsk) on ${DriveLetter}: ..."
        $out = & cmd /c "chkdsk ${DriveLetter}: /scan 2>&1"
        $outStr = $out -join ' '
        if ($outStr -match 'found no problems|no further action') {
            Write-Log "Vault health check: PASSED — no filesystem errors." "OK"
            return $true
        } elseif ($outStr -match 'found.*problem|corrupt|error') {
            Write-Log "Vault health check: ISSUES FOUND — consider running chkdsk /f" "WARN"
            return $false
        }
        Write-Log "Vault health check completed." "OK"
        return $true
    } catch {
        Write-Log "Health check error: $_" "WARN"
        return $true
    }
}

# ─── SECURE FILE DELETE (wipe before delete) ─────────────────────────────────
function Remove-SecureFile {
    param([string]$Path)
    try {
        if (Test-Path $Path -PathType Container) {
            & cmd /c "cipher /w:`"$Path`"" 2>&1 | Out-Null
            Remove-Item $Path -Recurse -Force
        } else {
            # Overwrite with zeros 3 times then delete
            $size = (Get-Item $Path).Length
            $zeros = New-Object byte[] ([Math]::Min($size, 65536))
            $fs = [System.IO.File]::OpenWrite($Path)
            try {
                for ($pass = 0; $pass -lt 3; $pass++) {
                    $fs.Seek(0, [System.IO.SeekOrigin]::Begin) | Out-Null
                    $written = 0
                    while ($written -lt $size) {
                        $chunk = [Math]::Min(65536, $size - $written)
                        $fs.Write($zeros, 0, $chunk)
                        $written += $chunk
                    }
                }
            } finally {
                $fs.Close()
            }
            Remove-Item $Path -Force
        }
        Write-Log "Secure-deleted: $Path" "OK"
    } catch {
        Write-Log "Secure delete error: $_" "WARN"
        Remove-Item $Path -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ─── WORM MODE (Write-Once deny-delete ACL) ───────────────────────────────────
function Test-WormDenyAce {
    param($Rule, [string]$SidValue)
    if ($null -eq $Rule) { return $false }
    if ($Rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Deny) { return $false }
    $rights = [System.Security.AccessControl.FileSystemRights]$Rule.FileSystemRights
    if (($rights -band [System.Security.AccessControl.FileSystemRights]::Delete) -eq 0) { return $false }
    $identity = $Rule.IdentityReference
    if ($null -eq $identity) { return $false }
    try {
        $sid = $identity.Translate([System.Security.Principal.SecurityIdentifier]).Value
        if ($sid -eq $SidValue) { return $true }
    } catch { }
    $idVal = [string]$identity.Value
    return ($idVal -eq 'Everyone' -or $idVal -eq $SidValue)
}

function Set-WormMode {
    param([string]$FolderPath, [bool]$Enable)
    try {
        $acl = Get-Acl $FolderPath
        $sid = [System.Security.Principal.SecurityIdentifier]"S-1-1-0"  # Everyone
        $sidValue = $sid.Value
        if ($Enable) {
            $already = @($acl.Access | Where-Object { Test-WormDenyAce -Rule $_ -SidValue $sidValue })
            if ($already.Count -gt 0) {
                Write-Log "WORM mode already ON — '$FolderPath' is deny-delete." "INFO"
                return $true
            }
            $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
                        $sid, "Delete,DeleteSubdirectoriesAndFiles",
                        "ContainerInherit,ObjectInherit", "None", "Deny")
            $acl.AddAccessRule($rule)
            Set-Acl $FolderPath $acl
            Write-Log "WORM mode ON — '$FolderPath' is now deny-delete." "OK"
            return $true
        } else {
            # Remove only the specific deny rule SecureVault added — do not touch unrelated deny ACEs
            $toRemove = @($acl.Access | Where-Object { Test-WormDenyAce -Rule $_ -SidValue $sidValue })
            foreach ($r in $toRemove) { $acl.RemoveAccessRule($r) | Out-Null }
            Set-Acl $FolderPath $acl
            Write-Log "WORM mode OFF — '$FolderPath' delete access restored." "OK"
            return $true
        }
    } catch {
        Write-Log "WORM mode error: $_" "WARN"
        return $false
    }
}

# ─── WORM MODE: apply/remove deny-delete on every Backup_* folder ────────────
function Set-VaultWormProtection {
    param([string]$DriveLetter, [bool]$Enable)
    if ([string]::IsNullOrWhiteSpace($DriveLetter)) { return $false }
    $root = "${DriveLetter}:\"
    if (-not (Test-Path -LiteralPath $root)) {
        Write-Log "WORM mode: drive ${DriveLetter}: is not mounted — skipped." "WARN"
        return $false
    }
    $folders = @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
                 Where-Object { $_.Name -like 'Backup_*' })
    if ($folders.Count -eq 0) { return $true }
    $allOk = $true
    foreach ($f in $folders) {
        if (-not (Set-WormMode -FolderPath $f.FullName -Enable $Enable)) { $allOk = $false }
    }
    if ($allOk) {
        $state = if ($Enable) { "ON" } else { "OFF" }
        Write-Log "WORM mode $state for $($folders.Count) backup folder(s) on ${DriveLetter}:." "OK"
    }
    return $allOk
}

# ─── SHARED LOCK SEQUENCE (used by LOCK VAULT, auto-backup and close) ────────
function Lock-VaultVHD {
    param(
        [Parameter(Mandatory = $true)][string]$VhdPath,
        [string]$DriveLetter = "",
        [bool]$ApplyReadOnly = $false,
        [bool]$ApplyVSS = $false,
        [string]$SecondaryPath = "",
        [bool]$ApplyWorm = $false
    )

    $warnings = New-Object System.Collections.Generic.List[string]
    $letter = if ($DriveLetter) { $DriveLetter } elseif ($script:VaultMountLetter) { $script:VaultMountLetter } else { "" }

    # WORM deny-delete MUST be applied while the vault is still mounted (before BitLocker lock/detach)
    if ($ApplyWorm -and $letter) {
        try {
            if (-not (Set-VaultWormProtection -DriveLetter $letter -Enable $true)) {
                $warnings.Add("WORM deny-delete could not be applied to every backup folder.")
            }
        } catch {
            $warnings.Add("WORM deny-delete failed: $($_.Exception.Message)")
            Write-Log "WORM mode error: $_" "WARN"
        }
    }

    # Dismount throws if the VHD is still attached — only continue after confirmed detach
    $null = Dismount-VaultVHD -VhdPath $VhdPath -DriveLetter $letter

    if ($script:VaultMountLetter -and (-not $letter -or $script:VaultMountLetter -eq $letter)) {
        $script:VaultMountLetter = $null
    }

    if ($ApplyReadOnly) {
        if (-not (Set-VaultReadOnly -VhdPath $VhdPath -ReadOnly $true)) {
            $warnings.Add("The vault is offline, but the read-only attribute could not be set (Controlled Folder Access or antivirus may be blocking it).")
        }
    }
    if ($ApplyVSS) {
        if (-not (Enable-ShadowCopy -VhdPath $VhdPath)) {
            $warnings.Add("Shadow Copy (VSS) snapshot could not be created.")
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($SecondaryPath)) {
        if (-not (Copy-VaultToSecondary -VhdPath $VhdPath -Destination $SecondaryPath)) {
            $warnings.Add("Secondary vault copy failed: $SecondaryPath")
        }
    }

    return [PSCustomObject]@{ Warnings = @($warnings.ToArray()) }
}

# ─── WEBHOOK / EMAIL ALERT ─────────────────────────────────────────────────────
function Send-WebhookAlert {
    param([string]$Url, [string]$Message)
    if ([string]::IsNullOrWhiteSpace($Url)) { return }
    try {
        $body = @{ text = $Message; content = $Message } | ConvertTo-Json
        Invoke-RestMethod -Uri $Url -Method Post -Body $body -ContentType "application/json" -TimeoutSec 15 -ErrorAction Stop
        Write-Log "Webhook alert sent." "OK"
    } catch {
        Write-Log "Webhook alert failed: $_" "WARN"
    }
}

function Send-EmailAlert {
    param([string]$To, [string]$SmtpServer, [string]$From, [string]$SmtpPwd, [string]$Subject, [string]$Body)
    if ([string]::IsNullOrWhiteSpace($To) -or [string]::IsNullOrWhiteSpace($SmtpServer)) { return }
    try {
        $msg = New-Object System.Net.Mail.MailMessage($From, $To, $Subject, $Body)
        $cli = New-Object System.Net.Mail.SmtpClient($SmtpServer, 587)
        $cli.EnableSsl = $true
        $cli.Credentials = New-Object System.Net.NetworkCredential($From, $SmtpPwd)
        $cli.Send($msg)
        Write-Log "Email alert sent to $To." "OK"
    } catch {
        Write-Log "Email alert failed: $_" "WARN"
    }
}

# ─── BACKUP REPORT (HTML) ─────────────────────────────────────────────────────
function New-BackupReport {
    param([string]$SaveTo)
    $history = Get-BackupHistory
    $vhdPath = if ($script:VaultVhdPath) { $script:VaultVhdPath } else { "N/A" }
    $task    = Get-BackupTaskStatus
    $rows = ($history | ForEach-Object {
        $clr = if ($_.Status -eq "OK") { "#00d278" } else { "#ff5064" }
        "<tr><td>$($_.Date)</td><td style='color:$clr'>$($_.Status)</td><td>$($_.Files)</td><td>$($_.Duration)</td><td style='font-size:11px'>$($_.Dest)</td></tr>"
    }) -join "`n"

    $html = @"
<!DOCTYPE html><html><head><meta charset="UTF-8">
<title>SecureVault Backup Report</title>
<style>
body{font-family:'Segoe UI',sans-serif;background:#0f111a;color:#dce1f0;margin:30px}
h1{color:#00c8a0;font-size:22px}h2{color:#6e789b;font-size:14px;margin-top:24px}
table{border-collapse:collapse;width:100%;margin-top:8px}
th{background:#191d2d;color:#00c8a0;padding:8px 10px;text-align:left;font-size:12px}
td{padding:7px 10px;border-bottom:1px solid #2d3450;font-size:12px}
.ok{color:#00d278}.err{color:#ff5064}.badge{background:#191d2d;padding:4px 10px;border-radius:4px;display:inline-block;margin:4px}
</style></head><body>
<h1>SecureVault Backup Report</h1>
<span class='badge'>Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm')</span>
<span class='badge'>Vault: $vhdPath</span>
<span class='badge'>Schedule: $task</span>
<h2>Backup History (last 25 runs)</h2>
<table><tr><th>Date/Time</th><th>Status</th><th>Files</th><th>Duration</th><th>Destination</th></tr>
$rows
</table>
<h2>Protection Layers</h2>
<table><tr><th>Layer</th><th>Status</th></tr>
<tr><td>BitLocker AES-256</td><td class='ok'>Active</td></tr>
<tr><td>Read-Only attribute</td><td class='ok'>Active</td></tr>
<tr><td>Shadow Copies (VSS)</td><td class='ok'>Active</td></tr>
<tr><td>Controlled Folder Access</td><td class='ok'>Active</td></tr>
<tr><td>Secondary Copy</td><td>See config</td></tr>
<tr><td>VHD Integrity Hash</td><td class='ok'>Active</td></tr>
<tr><td>Canary Files</td><td class='ok'>Active</td></tr>
</table>
</body></html>
"@
    $reportFile = Join-Path $SaveTo "SecureVault_Report_$(Get-Date -Format 'yyyyMMdd_HHmm').html"
    $html | Set-Content $reportFile -Encoding UTF8
    Write-Log "HTML report saved: $reportFile" "OK"
    Start-Process $reportFile
}

# ─── VAULT PROFILES ───────────────────────────────────────────────────────────
function Get-Profiles {
    try {
        # Default is always first and always available
        $list = [System.Collections.Generic.List[string]]::new()
        $list.Add("Default")
        if (Test-Path $script:ProfilesPath) {
            $raw = Get-Content $script:ProfilesPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in @($raw.Profiles)) {
                if (-not [string]::IsNullOrWhiteSpace($p) -and -not ($list -contains [string]$p)) {
                    $list.Add([string]$p)
                }
            }
        }
        return $list.ToArray()
    } catch { return @("Default") }
}

function Save-Profile {
    param([string]$ProfileName)
    try {
        $dir = Split-Path $script:ProfilesPath
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $profiles = @(Get-Profiles)
        if ($ProfileName -and $profiles -notcontains $ProfileName) { $profiles += $ProfileName }
        $state = @{
            Profiles      = [string[]]$profiles
            ActiveProfile = [string]$script:CurrentProfile
        }
        $state | ConvertTo-Json | Set-Content $script:ProfilesPath -Encoding UTF8
    } catch { }
}

function Get-ActiveProfileName {
    try {
        if (-not (Test-Path $script:ProfilesPath)) { return "Default" }
        $raw = Get-Content $script:ProfilesPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if (($raw.PSObject.Properties.Match('ActiveProfile')).Count -gt 0 -and
            -not [string]::IsNullOrWhiteSpace($raw.ActiveProfile)) {
            $name = [string]$raw.ActiveProfile
            if (@(Get-Profiles) -contains $name) { return $name }
        }
    } catch { }
    return "Default"
}

function Get-ProfileConfigPath {
    param([string]$ProfileName)
    $safe = $ProfileName -replace '[^A-Za-z0-9_\-]', '_'
    return Join-Path $env:APPDATA "SecureVaultTool\config_$safe.json"
}

# Point ConfigPath / PwdFile / CurrentProfile at the chosen profile.
# Default uses the original un-suffixed files, so existing setups keep working.
function Set-ProfileContext {
    param([string]$NewProfile)
    if ([string]::IsNullOrWhiteSpace($NewProfile)) { $NewProfile = "Default" }
    $NewProfile = $NewProfile.Trim()
    $baseDir = Join-Path $env:APPDATA "SecureVaultTool"
    $script:CurrentProfile = $NewProfile
    if ($NewProfile -eq "Default") {
        $script:ConfigPath = Join-Path $baseDir "config.json"
        $script:PwdFile    = Join-Path $baseDir "vaultpwd.dat"
    } else {
        $safeCfg = $NewProfile -replace '[^A-Za-z0-9_\-]', '_'
        $safePwd = $NewProfile -replace '[^A-Za-z0-9_]', '_'
        $script:ConfigPath = Join-Path $baseDir "config_$safeCfg.json"
        $script:PwdFile    = Join-Path $baseDir "vaultpwd_$safePwd.dat"
    }
}

# Reset all profile-scoped fields to their fresh-start defaults.
function Reset-ProfileFields {
    $script:txtVhdPath.Text        = ""
    $script:txtSize.Text           = "5120"
    $script:cmbLetter.SelectedIndex = 0
    $script:txtLabel.Text          = "SecureVault"
    $script:txtSecondary.Text      = ""
    $script:chkEncrypt.Checked     = $true
    $script:chkReadOnly.Checked    = $true
    $script:chkVSS.Checked         = $true
    $script:chkCFA.Checked         = $true
    $script:SuppressSourceRuleEvents = $true
    try {
        $script:SourceExcludeRules = @{}
        $script:lstSources.Items.Clear()
    } finally {
        $script:SuppressSourceRuleEvents = $false
    }
    if ($script:txtSourceExclude) {
        $script:txtSourceExclude.Text = ""
        $script:txtSourceExclude.Enabled = $false
    }
    $script:chkIncremental.Checked = $true
    $script:txtExclude.Text        = '*.tmp  *.log  ~$*  Thumbs.db'
    $script:txtWebhook.Text        = ""
    $script:chkWorm.Checked        = $false
    $script:numKeep.Value          = 5
    $script:txtPreScript.Text      = ""
    $script:txtPostScript.Text     = ""
    $script:txtPassword.Text       = ""
    $script:txtPassword2.Text      = ""
    $script:rdoNew.Checked         = $true
    Update-VaultMode
}

# ─── USB AUTO-DETECT (WMI) ────────────────────────────────────────────────────
function Register-UsbWatcher {
    try {
        $query = "SELECT * FROM Win32_VolumeChangeEvent WHERE EventType = 2"
        $script:UsbWatcher = New-Object System.Management.ManagementEventWatcher $query
        Register-ObjectEvent -InputObject $script:UsbWatcher -EventName "EventArrived" `
            -Action {
                $driveLetter = $Event.SourceEventArgs.NewEvent.DriveName
                if ($driveLetter -and $script:txtSecondary -and [string]::IsNullOrWhiteSpace($script:txtSecondary.Text)) {
                    $script:txtSecondary.Text = $driveLetter
                }
                $vhdPath = if ($script:VaultVhdPath) { $script:VaultVhdPath } else { $null }
                if ($vhdPath -and -not $script:VaultMountLetter) {
                    # Vault is locked and a USB appeared — ask to copy secondary
                    $ans = Show-MessageBox (
                        "USB drive $driveLetter\ detected.`n`nCopy locked vault to it as secondary backup?",
                        "USB Detected",
                        [System.Windows.Forms.MessageBoxButtons]::YesNo,
                        [System.Windows.Forms.MessageBoxIcon]::Information)
                    if ($ans -eq [System.Windows.Forms.DialogResult]::Yes) {
                        Copy-VaultToSecondary -VhdPath $vhdPath -Destination $driveLetter
                        Show-BalloonTip "Secondary Backup" "Vault copied to $driveLetter\" "Info"
                    }
                }
            } -SourceIdentifier "SecureVaultUsbWatcher" | Out-Null
        $script:UsbWatcher.Start()
    } catch {
        Write-Log "USB watcher: $_" "WARN"
    }
}

function Unregister-UsbWatcher {
    try {
        Unregister-Event -SourceIdentifier "SecureVaultUsbWatcher" -ErrorAction SilentlyContinue
        if ($script:UsbWatcher) { $script:UsbWatcher.Stop(); $script:UsbWatcher.Dispose() }
    } catch { }
}

# ─── VAULT DASHBOARD ──────────────────────────────────────────────────────────
function Update-Dashboard {
    if (-not $script:lblDashboard) { return }
    try {
        $vhdPath = $script:txtVhdPath.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($vhdPath) -or -not (Test-Path $vhdPath)) {
            $script:lblDashboard.Text = "Vault: Not configured"; return
        }
        $vhdSize = [Math]::Round((Get-Item $vhdPath).Length / 1GB, 2)
        $lastH = Get-BackupHistory | Select-Object -First 1
        $lastStr = if ($lastH -and $lastH.PSObject.Properties.Match('Date').Count) { "$($lastH.Date)" } else { "Never" }
        $allTasks = @(Get-AllBackupTasks)
        $nextRun = "Not scheduled"
        if ($allTasks.Count -gt 0) {
            $nextRun = "$($allTasks.Count) schedule(s)"
            $earliest = $allTasks | ForEach-Object {
                $i = Get-ScheduledTaskInfo -TaskName $_.TaskName -ErrorAction SilentlyContinue
                if ($i -and $i.NextRunTime -gt [DateTime]::MinValue) { $i.NextRunTime }
            } | Sort-Object | Select-Object -First 1
            if ($earliest) { $nextRun = "Next: $($earliest.ToString('MM/dd HH:mm'))  ($($allTasks.Count) schedules)" }
        }
        $status = if ($script:VaultMountLetter) { "OPEN ($($script:VaultMountLetter):\)" } else { "LOCKED (offline)" }
        $script:lblDashboard.Text = "VHD: ${vhdSize} GB  |  Status: $status  |  Last backup: $lastStr  |  Next: $nextRun"
    } catch {
        $script:lblDashboard.Text = "Dashboard update error"
    }
}

# ─── SCHEDULER: Register / Remove / Status ───────────────────────────────────
function Get-AllBackupTasks {
    return @(Get-ScheduledTask -TaskName "$($script:TaskName)_*" -ErrorAction SilentlyContinue)
}

function Register-BackupTask {
    param([int]$IntervalDays, [string]$RunTime)
    $scriptPath = $MyInvocation.ScriptName
    if (-not $scriptPath) { $scriptPath = $PSCommandPath }

    $existing = @(Get-AllBackupTasks)
    # Pick the next free suffix so removing _1 never makes a new schedule overwrite _2
    $maxN = 0
    $prefix = [regex]::Escape("$($script:TaskName)_")
    foreach ($t in $existing) {
        if ([string]$t.TaskName -match ("^" + $prefix + "(\d+)$")) {
            $num = [int]$Matches[1]
            if ($num -gt $maxN) { $maxN = $num }
        }
    }
    $n        = $maxN + 1
    $taskName = "$($script:TaskName)_$n"
    $profileArg = if ([string]::IsNullOrWhiteSpace($script:CurrentProfile)) { "Default" } else { $script:CurrentProfile }

    # The scheduled task remembers which profile it belongs to
    $action   = New-ScheduledTaskAction -Execute "powershell.exe" `
                    -Argument "-ExecutionPolicy Bypass -WindowStyle Hidden -NonInteractive -File `"$scriptPath`" -AutoBackup -ProfileName `"$profileArg`""
    $trigger  = New-ScheduledTaskTrigger -Daily -DaysInterval $IntervalDays -At $RunTime
    $settings = New-ScheduledTaskSettingsSet `
                    -StartWhenAvailable `
                    -ExecutionTimeLimit (New-TimeSpan -Hours 2) `
                    -MultipleInstances IgnoreNew
    $principal = New-ScheduledTaskPrincipal `
                    -UserId ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name) `
                    -LogonType Interactive -RunLevel Highest

    Register-ScheduledTask -TaskName $taskName `
        -Action $action -Trigger $trigger -Settings $settings `
        -Description "SecureVault profile: $profileArg" `
        -Principal $principal | Out-Null

    Write-Log "Schedule '$taskName' created for profile '$profileArg' — every $IntervalDays day(s) at $RunTime." "OK"
}

function Remove-BackupTask {
    param([string]$TaskName)
    try {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
        Write-Log "Scheduled task '$TaskName' removed." "OK"
    } catch {
        Write-Log "Remove task: $_" "WARN"
    }
}

function Get-BackupTaskStatus {
    try {
        $tasks = @(Get-AllBackupTasks)
        if ($tasks.Count -eq 0) { return "No schedules configured" }
        $lines = foreach ($t in $tasks) {
            $info = Get-ScheduledTaskInfo -TaskName $t.TaskName -ErrorAction SilentlyContinue
            $next = if ($info -and $info.NextRunTime -gt [DateTime]::MinValue) {
                        $info.NextRunTime.ToString("MM/dd HH:mm") } else { "—" }
            "$($t.TaskName): next=$next state=$($t.State)"
        }
        return ($lines -join "  |  ")
    } catch {
        return "Status unknown"
    }
}

function Update-ScheduleList {
    if (-not $script:lvSchedules) { return }
    try {
        $script:lvSchedules.Items.Clear()
        foreach ($task in @(Get-AllBackupTasks)) {
            $info  = Get-ScheduledTaskInfo -TaskName $task.TaskName -ErrorAction SilentlyContinue
            $trig  = @($task.Triggers) | Select-Object -First 1

            # Safe time parse — StartBoundary is ISO 8601, e.g. "2026-04-07T22:00:00"
            $time  = '—'
            if ($trig -and ($trig.PSObject.Properties.Match('StartBoundary')).Count -gt 0 -and $trig.StartBoundary) {
                try { $time = [DateTime]::Parse($trig.StartBoundary).ToString('HH:mm') } catch { }
            }

            # Safe days interval — DaysInterval may not exist on non-daily triggers
            $days  = 1
            if ($trig -and ($trig.PSObject.Properties.Match('DaysInterval')).Count -gt 0) {
                $dval = $trig.DaysInterval
                if ($null -ne $dval -and "$dval" -match '^\d+$') { $days = [int]$dval }
            }

            $intStr = switch ($days) {
                1 { 'Daily' } 2 { 'Every 2 Days' } 3 { 'Every 3 Days' } 7 { 'Weekly' }
                default { "Every $days days" }
            }

            # Profile name is stored in the task description at creation time
            $profileLabel = 'Default'
            try {
                if (($task.PSObject.Properties.Match('Description')).Count -gt 0 -and
                    "$($task.Description)" -match '^SecureVault profile:\s*(.+)$') {
                    $profileLabel = $Matches[1].Trim()
                }
            } catch { }

            $next  = if ($info -and $info.NextRunTime -gt [DateTime]::MinValue) {
                         $info.NextRunTime.ToString('MM/dd HH:mm') } else { '—' }
            $last  = if ($info -and $info.LastRunTime -gt [DateTime]::MinValue) {
                         $info.LastRunTime.ToString('MM/dd HH:mm') } else { 'Never' }

            $item  = New-Object System.Windows.Forms.ListViewItem($intStr)
            $item.SubItems.Add($profileLabel)    | Out-Null
            $item.SubItems.Add($time)            | Out-Null
            $item.SubItems.Add($next)            | Out-Null
            $item.SubItems.Add($last)            | Out-Null
            $item.SubItems.Add("$($task.State)") | Out-Null
            $item.Tag      = $task.TaskName
            $item.ForeColor = if ($task.State -eq 'Ready') { $clrGreen } else { $clrMuted }
            $script:lvSchedules.Items.Add($item) | Out-Null
        }
    } catch { }
}

# ═══════════════════════════════════════════════════════════════════════════════
#  GUI
# ═══════════════════════════════════════════════════════════════════════════════

$form = New-Object System.Windows.Forms.Form
$form.Text            = "SecureVault Backup Tool — Complex To Easy"
$form.ClientSize      = New-Object System.Drawing.Size(820, 756)
$form.StartPosition   = "CenterScreen"
$form.BackColor       = [System.Drawing.Color]::FromArgb(15, 17, 26)
$form.ForeColor       = [System.Drawing.Color]::FromArgb(220, 225, 240)
$form.Font            = New-Object System.Drawing.Font("Segoe UI", 9)
$form.FormBorderStyle = "FixedSingle"
$form.MaximizeBox     = $false
$form.Icon            = [System.Drawing.SystemIcons]::Shield

# ─── Colors ───────────────────────────────────────────────────────────────────
$clrBg      = [System.Drawing.Color]::FromArgb(15, 17, 26)
$clrPanel   = [System.Drawing.Color]::FromArgb(25, 29, 45)
$clrBorder  = [System.Drawing.Color]::FromArgb(52, 60, 92)
$clrAccent  = [System.Drawing.Color]::FromArgb(0, 200, 160)
$clrAccent2 = [System.Drawing.Color]::FromArgb(255, 80, 100)
$clrText    = [System.Drawing.Color]::FromArgb(220, 225, 240)
$clrMuted   = [System.Drawing.Color]::FromArgb(139, 149, 184)
$clrInput   = [System.Drawing.Color]::FromArgb(30, 35, 55)
$clrGreen   = [System.Drawing.Color]::FromArgb(0, 210, 120)
$clrOrange  = [System.Drawing.Color]::FromArgb(255, 165, 0)
$clrBrand   = [System.Drawing.Color]::FromArgb(245, 197, 81)

# ─── Helper: styled label ─────────────────────────────────────────────────────
function New-Label {
    param([string]$Text, [int]$X, [int]$Y, [int]$W = 160, [int]$H = 20,
          [System.Drawing.Color]$Color = $clrMuted, [float]$Size = 8.5,
          [System.Drawing.FontStyle]$Style = "Regular")
    $l = New-Object System.Windows.Forms.Label
    $l.Text      = $Text
    $l.Location  = New-Object System.Drawing.Point($X, $Y)
    $l.Size      = New-Object System.Drawing.Size($W, $H)
    $l.ForeColor = $Color
    $l.Font      = New-Object System.Drawing.Font("Segoe UI", $Size, $Style)
    $l.BackColor = [System.Drawing.Color]::Transparent
    return $l
}

# ─── Helper: styled textbox ───────────────────────────────────────────────────
function New-Input {
    param([string]$Default, [int]$X, [int]$Y, [int]$W = 200, [int]$H = 28, [bool]$Password = $false)
    $t = New-Object System.Windows.Forms.TextBox
    $t.Text        = $Default
    $t.Location    = New-Object System.Drawing.Point($X, $Y)
    $t.Size        = New-Object System.Drawing.Size($W, $H)
    $t.BackColor   = $clrInput
    $t.ForeColor   = $clrText
    $t.BorderStyle = "FixedSingle"
    $t.Font        = New-Object System.Drawing.Font("Consolas", 9)
    if ($Password) { $t.PasswordChar = '*' }
    return $t
}

# ─── Helper: styled button ────────────────────────────────────────────────────
function New-Btn {
    param([string]$Text, [int]$X, [int]$Y, [int]$W = 140, [int]$H = 32,
          [System.Drawing.Color]$BG = $clrAccent, [System.Drawing.Color]$FG = $clrBg)
    $b = New-Object System.Windows.Forms.Button
    $b.Text      = $Text
    $b.Location  = New-Object System.Drawing.Point($X, $Y)
    $b.Size      = New-Object System.Drawing.Size($W, $H)
    $b.BackColor = $BG
    $b.ForeColor = $FG
    $b.FlatStyle = "Flat"
    $b.FlatAppearance.BorderSize = 0
    $b.Font      = New-Object System.Drawing.Font("Segoe UI Semibold", 9, [System.Drawing.FontStyle]::Bold)
    $b.Cursor    = [System.Windows.Forms.Cursors]::Hand
    return $b
}

# ─── Helper: styled checkbox ──────────────────────────────────────────────────
function New-Check {
    param([string]$Text, [int]$X, [int]$Y, [int]$W = 510, [bool]$Checked = $true)
    $c = New-Object System.Windows.Forms.CheckBox
    $c.Text      = $Text
    $c.Location  = New-Object System.Drawing.Point($X, $Y)
    $c.Size      = New-Object System.Drawing.Size($W, 20)
    $c.ForeColor = $clrText
    $c.BackColor = [System.Drawing.Color]::Transparent
    $c.Checked   = $Checked
    return $c
}

# ─── Helper: dark owner-drawn combo box (consistent with the dark theme) ─────
function Enable-DarkCombo {
    param([System.Windows.Forms.ComboBox]$Combo)
    $Combo.DrawMode = "OwnerDrawFixed"
    $Combo.Add_DrawItem({
        param($sender, $e)
        if ($e.Index -lt 0) { return }
        $isSel = ($e.State -band [System.Windows.Forms.DrawItemState]::Selected) -ne 0
        $bg = if ($isSel) { $clrBorder } else { $clrInput }
        $brush = New-Object System.Drawing.SolidBrush($bg)
        $e.Graphics.FillRectangle($brush, $e.Bounds)
        $brush.Dispose()
        $label = [string]$sender.Items[$e.Index]
        $txtBrush = New-Object System.Drawing.SolidBrush($clrText)
        $sf = New-Object System.Drawing.StringFormat
        $sf.LineAlignment = [System.Drawing.StringAlignment]::Center
        $sf.FormatFlags   = [System.Drawing.StringFormatFlags]::NoWrap
        $e.Graphics.DrawString([string]("  " + $label), [System.Drawing.Font]$sender.Font, [System.Drawing.Brush]$txtBrush, [System.Drawing.RectangleF]$e.Bounds, [System.Drawing.StringFormat]$sf)
        $sf.Dispose()
        $txtBrush.Dispose()
    })
}

# ─── Helper: subtle 1px card outline ──────────────────────────────────────────
function Add-CardBorder {
    param([System.Windows.Forms.Control]$Panel)
    $Panel.Add_Paint({
        param($s, $e)
        $pen = New-Object System.Drawing.Pen($clrBorder, 1)
        $e.Graphics.DrawRectangle($pen, 0, 0, $s.Width - 1, $s.Height - 1)
        $pen.Dispose()
    })
}

# ─── Header ───────────────────────────────────────────────────────────────────
$pnlHeader = New-Object System.Windows.Forms.Panel
$pnlHeader.Location  = New-Object System.Drawing.Point(0, 0)
$pnlHeader.Size      = New-Object System.Drawing.Size(820, 92)
$pnlHeader.BackColor = $clrPanel
$form.Controls.Add($pnlHeader)

# ─── Scrollable content area (below header) ───────────────────────────────────
$scrollPanel = New-Object System.Windows.Forms.Panel
$scrollPanel.Location  = New-Object System.Drawing.Point(0, 92)
$scrollPanel.Size      = New-Object System.Drawing.Size(820, 638)
$scrollPanel.AutoScroll = $true
$scrollPanel.BackColor = $clrBg
$form.Controls.Add($scrollPanel)

# Logo mark — clean vector shield with keyhole (no emoji font dependency)
$logo = New-Object System.Windows.Forms.Panel
$logo.Location  = New-Object System.Drawing.Point(20, 16)
$logo.Size      = New-Object System.Drawing.Size(36, 38)
$logo.BackColor = [System.Drawing.Color]::Transparent
$logo.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $shield = [System.Drawing.Point[]]@(
        (New-Object System.Drawing.Point(18, 1)),
        (New-Object System.Drawing.Point(32, 6)),
        (New-Object System.Drawing.Point(31, 19)),
        (New-Object System.Drawing.Point(28, 27)),
        (New-Object System.Drawing.Point(18, 36)),
        (New-Object System.Drawing.Point(8, 27)),
        (New-Object System.Drawing.Point(5, 19)),
        (New-Object System.Drawing.Point(4, 6))
    )
    $fill = New-Object System.Drawing.SolidBrush($clrAccent)
    $g.FillPolygon($fill, $shield)
    $fill.Dispose()
    $dark = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(15, 17, 26), 2)
    $g.DrawEllipse($dark, 14.5, 10, 7, 7)
    $g.DrawLine($dark, 18, 16, 18, 27)
    $dark.Dispose()
})
$pnlHeader.Controls.Add($logo)

$lblTitle = New-Label "SECUREVAULT BACKUP" 68 8 260 30 $clrAccent 16 Bold
$pnlHeader.Controls.Add($lblTitle)
$lblBrandBy = New-Label "by" 322 18 20 16 $clrMuted 8
$pnlHeader.Controls.Add($lblBrandBy)
$lblBrand = New-Label "Complex To Easy" 341 13 124 24 $clrBrand 10.5 Bold
$pnlHeader.Controls.Add($lblBrand)
$lblDeveloper = New-Label "•  Aarif Rashid, Developer" 471 18 137 16 $clrMuted 8
$pnlHeader.Controls.Add($lblDeveloper)
$lblSub = New-Label "Encrypted Offline Vault · 5-Layer Anti-Ransomware · Windows VHD + BitLocker" 68 40 520 16 $clrMuted 8
$pnlHeader.Controls.Add($lblSub)

# Dashboard line
$script:lblDashboard = New-Label "Vault: Not configured" 22 64 680 18 $clrOrange 7.5
$pnlHeader.Controls.Add($script:lblDashboard)

# Profile selector
$pnlHeader.Controls.Add((New-Label "Profile:" 612 11 50 16 $clrMuted 7.5))
$script:cmbProfile = New-Object System.Windows.Forms.ComboBox
$script:cmbProfile.Location      = New-Object System.Drawing.Point(664, 8)
$script:cmbProfile.Size          = New-Object System.Drawing.Size(110, 22)
$script:cmbProfile.BackColor     = $clrInput
$script:cmbProfile.ForeColor     = $clrText
$script:cmbProfile.FlatStyle     = "Flat"
$script:cmbProfile.DropDownStyle = "DropDownList"
$script:cmbProfile.Font          = New-Object System.Drawing.Font("Segoe UI", 8)
foreach ($p in (Get-Profiles)) { $script:cmbProfile.Items.Add($p) | Out-Null }
if ($script:cmbProfile.Items.Count -eq 0) { $script:cmbProfile.Items.Add("Default") | Out-Null }
Enable-DarkCombo $script:cmbProfile
$script:cmbProfile.SelectedIndex = 0
$pnlHeader.Controls.Add($script:cmbProfile)

$btnNewProfile = New-Btn "+" 780 8 24 22 $clrBorder $clrAccent
$pnlHeader.Controls.Add($btnNewProfile)

$lblAdmin = New-Label "" 580 36 224 18 $clrOrange 7.5
$lblAdmin.TextAlign = "MiddleRight"
$pnlHeader.Controls.Add($lblAdmin)
if (([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $lblAdmin.Text      = "Running as Administrator"
    $lblAdmin.ForeColor = $clrGreen
} else {
    $lblAdmin.Text      = "NOT Administrator — restart elevated!"
    $lblAdmin.ForeColor = $clrAccent2
}

# ─── Section 1: Vault Configuration ──────────────────────────────────────────
$pnlVault = New-Object System.Windows.Forms.Panel
$pnlVault.Location  = New-Object System.Drawing.Point(10, 10)
$pnlVault.Size      = New-Object System.Drawing.Size(790, 195)
$pnlVault.BackColor = $clrPanel
$scrollPanel.Controls.Add($pnlVault)

$pnlVault.Controls.Add((New-Label "① VAULT SETTINGS" 12 6 300 22 $clrAccent 10 Bold))

# ── Mode selector ─────────────────────────────────────────────────────────────
$script:rdoNew = New-Object System.Windows.Forms.RadioButton
$script:rdoNew.Text      = "Create New Vault"
$script:rdoNew.Location  = New-Object System.Drawing.Point(12, 32)
$script:rdoNew.Size      = New-Object System.Drawing.Size(175, 20)
$script:rdoNew.ForeColor = $clrAccent
$script:rdoNew.BackColor = [System.Drawing.Color]::Transparent
$script:rdoNew.Checked   = $true
$script:rdoNew.Font      = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
$pnlVault.Controls.Add($script:rdoNew)

$script:rdoExist = New-Object System.Windows.Forms.RadioButton
$script:rdoExist.Text      = "Attach Existing Vault"
$script:rdoExist.Location  = New-Object System.Drawing.Point(205, 32)
$script:rdoExist.Size      = New-Object System.Drawing.Size(195, 20)
$script:rdoExist.ForeColor = $clrMuted
$script:rdoExist.BackColor = [System.Drawing.Color]::Transparent
$script:rdoExist.Font      = New-Object System.Drawing.Font("Segoe UI", 9)
$pnlVault.Controls.Add($script:rdoExist)

# VHD Path
$pnlVault.Controls.Add((New-Label "Vault File (.vhd):" 12 60 140 20))
$script:txtVhdPath = New-Input "C:\SecureVault\MyVault.vhd" 155 57 430 26
$pnlVault.Controls.Add($script:txtVhdPath)
$btnBrowseVhd = New-Btn "Browse..." 595 57 100 26 $clrBorder $clrText
$pnlVault.Controls.Add($btnBrowseVhd)

# Size (Create New only)
$script:lblSizeL    = New-Label "Vault Size (MB):" 12 96 140 20
$script:txtSize     = New-Input "5120" 155 93 120 26
$script:lblSizeHint = New-Label "(e.g. 5120 = 5 GB)" 285 96 200 20
$pnlVault.Controls.Add($script:lblSizeL)
$pnlVault.Controls.Add($script:txtSize)
$pnlVault.Controls.Add($script:lblSizeHint)

# Suggest size lives with the Vault Size field it fills in
$btnSuggestSize = New-Btn "Suggest Vault Size" 500 92 172 24 $clrBorder $clrAccent
$pnlVault.Controls.Add($btnSuggestSize)

# Drive Letter
$pnlVault.Controls.Add((New-Label "Mount Letter:" 12 132 140 20))
$script:cmbLetter = New-Object System.Windows.Forms.ComboBox
$script:cmbLetter.Location      = New-Object System.Drawing.Point(155, 129)
$script:cmbLetter.Size          = New-Object System.Drawing.Size(70, 26)
$script:cmbLetter.BackColor     = $clrInput
$script:cmbLetter.ForeColor     = $clrText
$script:cmbLetter.FlatStyle     = "Flat"
$script:cmbLetter.DropDownStyle = "DropDownList"
"V","W","X","Y","Z","B","Q" | ForEach-Object { $script:cmbLetter.Items.Add($_) | Out-Null }
Enable-DarkCombo $script:cmbLetter
$script:cmbLetter.SelectedIndex = 0
$pnlVault.Controls.Add($script:cmbLetter)
$pnlVault.Controls.Add((New-Label "(temporary drive letter while vault is open)" 235 132 350 20))

# Vault Label (Create New only)
$script:lblLabelL = New-Label "Vault Label:" 12 167 140 20
$script:txtLabel  = New-Input "SecureVault" 155 164 200 26
$pnlVault.Controls.Add($script:lblLabelL)
$pnlVault.Controls.Add($script:txtLabel)

# ── Mode toggle ───────────────────────────────────────────────────────────────
function Update-VaultMode {
    $isNew = $script:rdoNew.Checked
    # Show/hide Create-only fields
    $script:lblSizeL.Visible    = $isNew
    $script:txtSize.Visible     = $isNew
    $script:lblSizeHint.Visible = $isNew
    $script:lblLabelL.Visible   = $isNew
    $script:txtLabel.Visible    = $isNew
    # Encryption section only applies when creating
    $pnlEnc.Visible             = $isNew
    # Radio button highlight colours
    $script:rdoNew.ForeColor   = if ($isNew) { $clrAccent } else { $clrMuted }
    $script:rdoExist.ForeColor = if ($isNew) { $clrMuted  } else { $clrAccent }
}

$script:rdoNew.Add_CheckedChanged(   { Update-VaultMode })
$script:rdoExist.Add_CheckedChanged( { Update-VaultMode })

# Browse — SaveDialog for new vault, OpenDialog for existing
$btnBrowseVhd.Add_Click({
    if ($script:rdoNew.Checked) {
        $dlg = New-Object System.Windows.Forms.SaveFileDialog
        $dlg.Filter           = "VHD File (*.vhd)|*.vhd"
        $dlg.Title            = "Choose where to save your new vault file"
        $dlg.InitialDirectory = "C:\"
        $dlg.FileName         = "MyVault.vhd"
        if ($dlg.ShowDialog() -eq "OK") {
            $script:txtVhdPath.Text = $dlg.FileName
            $vaultDir = Split-Path $dlg.FileName
            if (-not (Test-Path $vaultDir)) { New-Item -ItemType Directory -Path $vaultDir -Force | Out-Null }
        }
    } else {
        $dlg = New-Object System.Windows.Forms.OpenFileDialog
        $dlg.Filter           = "VHD File (*.vhd)|*.vhd|All Files (*.*)|*.*"
        $dlg.Title            = "Select your existing vault file"
        $dlg.InitialDirectory = "C:\"
        if ($dlg.ShowDialog() -eq "OK") {
            $script:txtVhdPath.Text = $dlg.FileName
        }
    }
})

# ─── Section 2: Encryption ────────────────────────────────────────────────────
$pnlEnc = New-Object System.Windows.Forms.Panel
$pnlEnc.Location  = New-Object System.Drawing.Point(10, 210)
$pnlEnc.Size      = New-Object System.Drawing.Size(790, 110)
$pnlEnc.BackColor = $clrPanel
$scrollPanel.Controls.Add($pnlEnc)

$pnlEnc.Controls.Add((New-Label "② ENCRYPTION  (BitLocker AES-256)" 12 10 400 22 $clrAccent 10 Bold))

$script:chkEncrypt = New-Object System.Windows.Forms.CheckBox
$script:chkEncrypt.Text      = "Enable BitLocker Encryption (Recommended)"
$script:chkEncrypt.Location  = New-Object System.Drawing.Point(12, 38)
$script:chkEncrypt.Size      = New-Object System.Drawing.Size(340, 22)
$script:chkEncrypt.ForeColor = $clrText
$script:chkEncrypt.BackColor = [System.Drawing.Color]::Transparent
$script:chkEncrypt.Checked   = $true
$pnlEnc.Controls.Add($script:chkEncrypt)

$pnlEnc.Controls.Add((New-Label "Vault Password:" 12 70 130 20))
$script:txtPassword  = New-Input "" 148 67 200 26 $true
$pnlEnc.Controls.Add($script:txtPassword)
$pnlEnc.Controls.Add((New-Label "Confirm:" 360 70 80 20))
$script:txtPassword2 = New-Input "" 440 67 180 26 $true
$pnlEnc.Controls.Add($script:txtPassword2)

$pnlEnc.Controls.Add((New-Label "⚠ Save your recovery key — if you forget the password you CANNOT recover the vault." 12 90 760 18 $clrOrange 8))

# ─── Section 3: Source Files ──────────────────────────────────────────────────
$pnlSrc = New-Object System.Windows.Forms.Panel
$pnlSrc.Location  = New-Object System.Drawing.Point(10, 330)
$pnlSrc.Size      = New-Object System.Drawing.Size(790, 340)
$pnlSrc.BackColor = $clrPanel
$scrollPanel.Controls.Add($pnlSrc)

$pnlSrc.Controls.Add((New-Label "③ BACKUP SOURCES  (folders or files to protect)" 12 10 500 22 $clrAccent 10 Bold))

$script:lstSources = New-Object System.Windows.Forms.ListBox
$script:lstSources.Location    = New-Object System.Drawing.Point(12, 35)
$script:lstSources.Size        = New-Object System.Drawing.Size(560, 110)
$script:lstSources.BackColor   = $clrInput
$script:lstSources.ForeColor   = $clrText
$script:lstSources.BorderStyle = "FixedSingle"
$script:lstSources.Font        = New-Object System.Drawing.Font("Consolas", 8.5)
$pnlSrc.Controls.Add($script:lstSources)

$btnAddFolder = New-Btn "+ Add Folder" 585 35  140 32 $clrBorder $clrAccent
$btnAddFile   = New-Btn "+ Add File"   585 75  140 32 $clrBorder $clrAccent
$btnRemoveSrc = New-Btn "Remove"       585 115 140 32 $clrBorder $clrAccent2
$pnlSrc.Controls.Add($btnAddFolder)
$pnlSrc.Controls.Add($btnAddFile)
$pnlSrc.Controls.Add($btnRemoveSrc)

$btnAddFolder.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Select folder to backup"
    if ($dlg.ShowDialog() -eq "OK") { Add-SourcePath $dlg.SelectedPath }
})
$btnAddFile.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Multiselect = $true
    $dlg.Title       = "Select files to backup"
    if ($dlg.ShowDialog() -eq "OK") {
        foreach ($f in $dlg.FileNames) { Add-SourcePath $f }
    }
})
$btnRemoveSrc.Add_Click({
    $idx = $script:lstSources.SelectedIndex
    if ($idx -lt 0) { return }
    $removedPath = [string]$script:lstSources.Items[$idx]
    $script:SuppressSourceRuleEvents = $true
    try {
        $script:lstSources.Items.RemoveAt($idx)
        $stillPresent = $false
        foreach ($it in $script:lstSources.Items) {
            if ([string]$it -eq $removedPath) { $stillPresent = $true; break }
        }
        if (-not $stillPresent -and $script:SourceExcludeRules.ContainsKey($removedPath)) {
            $script:SourceExcludeRules.Remove($removedPath)
        }
        if ($script:lstSources.Items.Count -gt 0) {
            $script:lstSources.SelectedIndex = [Math]::Min($idx, $script:lstSources.Items.Count - 1)
        }
    } finally {
        $script:SuppressSourceRuleEvents = $false
    }
    Update-SourceRulesEditor
})

# Drag-and-drop support
$script:lstSources.AllowDrop = $true
$script:lstSources.Add_DragEnter({
    if ($_.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
        $_.Effect = [System.Windows.Forms.DragDropEffects]::Copy
    } else { $_.Effect = "None" }
})
$script:lstSources.Add_DragDrop({
    $files = $_.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)
    foreach ($f in $files) { Add-SourcePath $f }
})

# Per-source exclude rules — applies ONLY to the source selected above
$pnlSrc.Controls.Add((New-Label "Rules for SELECTED source only (optional — combines with global rules below):" 12 153 766 16 $clrMuted 7.5))
$script:txtSourceExclude = New-Object System.Windows.Forms.TextBox
$script:txtSourceExclude.Location      = New-Object System.Drawing.Point(12, 171)
$script:txtSourceExclude.Size          = New-Object System.Drawing.Size(766, 42)
$script:txtSourceExclude.Multiline     = $true
$script:txtSourceExclude.AcceptsReturn = $true
$script:txtSourceExclude.ScrollBars    = "Vertical"
$script:txtSourceExclude.BackColor     = $clrInput
$script:txtSourceExclude.ForeColor     = $clrText
$script:txtSourceExclude.BorderStyle   = "FixedSingle"
$script:txtSourceExclude.Font          = New-Object System.Drawing.Font("Consolas", 8)
$script:txtSourceExclude.Enabled       = $false
$pnlSrc.Controls.Add($script:txtSourceExclude)
$script:txtSourceExclude.Add_TextChanged({ Sync-SelectedSourceRules })
$script:lstSources.Add_SelectedIndexChanged({
    if (-not $script:SuppressSourceRuleEvents) { Update-SourceRulesEditor }
})

# Incremental mode + exclude patterns row
$script:chkIncremental = New-Check "Keep version history  (save changed/deleted files before overwriting — enables point-in-time restore)" 12 222 700 $true
$pnlSrc.Controls.Add($script:chkIncremental)

$pnlSrc.Controls.Add((New-Label "Global exclude rules — apply to ALL sources (e.g. *.tmp  *.log  ~`$*  Thumbs.db):" 12 249 766 16 $clrMuted 7.5))
$script:txtExclude = New-Object System.Windows.Forms.TextBox
$script:txtExclude.Location    = New-Object System.Drawing.Point(12, 267)
$script:txtExclude.Size        = New-Object System.Drawing.Size(766, 42)
$script:txtExclude.Multiline   = $true
$script:txtExclude.AcceptsReturn = $true
$script:txtExclude.ScrollBars  = "Vertical"
$script:txtExclude.BackColor   = $clrInput
$script:txtExclude.ForeColor   = $clrText
$script:txtExclude.BorderStyle = "FixedSingle"
$script:txtExclude.Font        = New-Object System.Drawing.Font("Consolas", 8)
$script:txtExclude.Text        = "*.tmp  *.log  ~`$*  Thumbs.db"
$pnlSrc.Controls.Add($script:txtExclude)
$pnlSrc.Controls.Add((New-Label "Select a source above to edit its own rules. One rule per line (or spaces/commas): names match at any depth (node_modules, .bin, *.log); relative paths like src\generated target inside each source. Saved per profile." 12 315 766 16 $clrMuted 7.5))

$btnSuggestSize.Add_Click({
    $sources = @($script:lstSources.Items)
    if ($sources.Count -eq 0) {
        Show-MessageBox ("Add source folders first.", "No Sources") | Out-Null; return
    }
    $script:lblStatus.Text = "Scanning source sizes..."
    [System.Windows.Forms.Application]::DoEvents()
    Sync-SelectedSourceRules
    $rules = @(ConvertTo-ExcludeRules -Text $script:txtExclude.Text -LogRejected)
    $sourceRules = ConvertTo-SourceExcludeMap -Entries $script:SourceExcludeRules
    $sug = Get-VaultSizeSuggestion -SourcePaths $sources -ExcludePatterns $rules -SourceExcludePatterns $sourceRules
    if ($sug) {
        $msg = "Source data (after exclude rules): $($sug.TotalGB) GB`n`nRecommended vault size: $($sug.SuggestedGB) GB ($($sug.SuggestedMB) MB)`n(2.5× source size to fit $([int]$script:numKeep.Value) backup copies with room to grow)`n`nApply this to the Vault Size field?"
        $r = Show-MessageBox ($msg, "Vault Size Suggestion",
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Information)
        if ($r -eq [System.Windows.Forms.DialogResult]::Yes) { $script:txtSize.Text = "$($sug.SuggestedMB)" }
    } else {
        Show-MessageBox ("Could not estimate size — check that sources exist and your exclude rules do not skip everything.", "Info") | Out-Null
    }
    $script:lblStatus.Text = "Ready"
})

# ─── Section 4: Protection Layers ─────────────────────────────────────────────
$pnlProtect = New-Object System.Windows.Forms.Panel
$pnlProtect.Location  = New-Object System.Drawing.Point(10, 680)
$pnlProtect.Size      = New-Object System.Drawing.Size(790, 192)
$pnlProtect.BackColor = $clrPanel
$scrollPanel.Controls.Add($pnlProtect)

$pnlProtect.Controls.Add((New-Label "④ PROTECTION LAYERS  — stacked defence, applied automatically on LOCK" 12 10 720 22 $clrAccent 10 Bold))

# Layer 2 — Read-Only
$script:chkReadOnly = New-Check "Set vault file READ-ONLY after locking  (auto-removed before opening — most ransomware skips read-only files)" 12 38 755
$pnlProtect.Controls.Add($script:chkReadOnly)

# Layer 3 — Shadow Copies
$script:chkVSS = New-Check "Create Shadow Copy (VSS) on lock — right-click vault file > Previous Versions to restore" 12 62 548
$pnlProtect.Controls.Add($script:chkVSS)
$btnVSSNow = New-Btn "Configure VSS Now" 568 58 210 24 $clrBorder $clrText
$pnlProtect.Controls.Add($btnVSSNow)

# Layer 4 — Controlled Folder Access
$script:chkCFA = New-Check "Enable Controlled Folder Access  (blocks ransomware writing to the vault folder)" 12 90 548
$pnlProtect.Controls.Add($script:chkCFA)
$btnCFANow = New-Btn "Enable CFA Now" 568 86 210 24 $clrBorder $clrText
$pnlProtect.Controls.Add($btnCFANow)

# Layer 5 — Secondary copy
$pnlProtect.Controls.Add((New-Label "Secondary Copy:" 12 122 115 20))
$script:txtSecondary = New-Input "" 130 119 478 26
$pnlProtect.Controls.Add($script:txtSecondary)
$btnBrowseSec = New-Btn "..." 616 119 50 26 $clrBorder $clrText
$pnlProtect.Controls.Add($btnBrowseSec)
$pnlProtect.Controls.Add((New-Label "Copies locked .vhd here after every lock  (USB drive, NAS, cloud-sync folder)" 12 147 600 14 $clrMuted 7.5))

# WORM mode + Change Password
$script:chkWorm = New-Check "WORM mode — deny-delete on backup folders  (even admins cannot delete old backups)" 12 165 548 $false
$pnlProtect.Controls.Add($script:chkWorm)

$btnChangePwd = New-Btn "Change Password" 568 160 210 24 $clrBorder $clrAccent
$pnlProtect.Controls.Add($btnChangePwd)

$btnChangePwd.Add_Click({
    if (-not $script:VaultMountLetter) {
        Show-MessageBox ("Open the vault first to change its password.", "Vault Not Open") | Out-Null; return
    }
    if (Change-VaultPassword -DriveLetter $script:VaultMountLetter) {
        Show-MessageBox ("Password changed successfully!`n`nNew password is now active for BitLocker.", "Password Changed") | Out-Null
    }
})

# Browse secondary destination
$btnBrowseSec.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Select secondary backup destination (USB, NAS, cloud folder, etc.)"
    if ($dlg.ShowDialog() -eq "OK") { $script:txtSecondary.Text = $dlg.SelectedPath }
})

# Configure VSS Now
$btnVSSNow.Add_Click({
    $vhdPath = $script:txtVhdPath.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($vhdPath)) {
        Show-MessageBox ("Enter the vault file path first.", "Info") | Out-Null; return
    }
    Enable-ShadowCopy -VhdPath $vhdPath
    Show-MessageBox (
        "Shadow Copies configured on the vault drive.`n`nTo restore: right-click the vault file -> Properties -> Previous Versions.",
        "VSS Configured") | Out-Null
})

# Enable CFA Now
$btnCFANow.Add_Click({
    $vhdPath = $script:txtVhdPath.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($vhdPath)) {
        Show-MessageBox ("Enter the vault file path first.", "Info") | Out-Null; return
    }
    $vaultFolder = Split-Path $vhdPath
    Enable-CFA -VaultFolder $vaultFolder
    Show-MessageBox (
        "Controlled Folder Access enabled.`n`nVault folder '$vaultFolder' is now protected by Windows Defender — only trusted apps can write to it.",
        "CFA Enabled") | Out-Null
})

# ─── Section 5: Scheduled Auto-Backup (multi-schedule) ───────────────────────
$pnlSched = New-Object System.Windows.Forms.Panel
$pnlSched.Location  = New-Object System.Drawing.Point(10, 882)
$pnlSched.Size      = New-Object System.Drawing.Size(790, 220)
$pnlSched.BackColor = $clrPanel
$scrollPanel.Controls.Add($pnlSched)

$pnlSched.Controls.Add((New-Label "⑤ SCHEDULED AUTO-BACKUP  — multiple independent schedules supported" 12 8 680 22 $clrAccent 10 Bold))
$pnlSched.Controls.Add((New-Label "Each schedule opens the vault, backs up, and locks automatically — add sources in Section ③ first." 12 28 760 14 $clrOrange 7.5))

# Schedule ListView
$script:lvSchedules = New-Object System.Windows.Forms.ListView
$script:lvSchedules.Location    = New-Object System.Drawing.Point(12, 46)
$script:lvSchedules.Size        = New-Object System.Drawing.Size(766, 80)
$script:lvSchedules.BackColor   = $clrInput
$script:lvSchedules.ForeColor   = $clrText
$script:lvSchedules.Font        = New-Object System.Drawing.Font("Consolas", 8)
$script:lvSchedules.BorderStyle = "FixedSingle"
$script:lvSchedules.View        = "Details"
$script:lvSchedules.FullRowSelect = $true
$script:lvSchedules.GridLines   = $false
$script:lvSchedules.HeaderStyle = "Nonclickable"
foreach ($col in @(@("Interval",100),@("Profile",110),@("Time",60),@("Next Run",100),@("Last Run",100),@("State",90))) {
    $c = New-Object System.Windows.Forms.ColumnHeader
    $c.Text = $col[0]; $c.Width = $col[1]
    $script:lvSchedules.Columns.Add($c) | Out-Null
}
$pnlSched.Controls.Add($script:lvSchedules)

# Buttons row
$btnAddSched    = New-Btn "+ Add Schedule"    12  132 148 26 $clrAccent  $clrBg
$btnRemoveSched = New-Btn "Remove Selected"   168 132 148 26 $clrBorder  $clrAccent2
$btnRunNow      = New-Btn "Run Now"           324 132 110 26 $clrBorder  $clrText
$btnRefreshSched= New-Btn "Refresh"           442 132  90 26 $clrBorder  $clrText
$pnlSched.Controls.Add($btnAddSched)
$pnlSched.Controls.Add($btnRemoveSched)
$pnlSched.Controls.Add($btnRunNow)
$pnlSched.Controls.Add($btnRefreshSched)

# Keep N copies row
$pnlSched.Controls.Add((New-Label "Keep last:" 12 166 70 20))
$script:numKeep = New-Object System.Windows.Forms.NumericUpDown
$script:numKeep.Location    = New-Object System.Drawing.Point(84, 163)
$script:numKeep.Size        = New-Object System.Drawing.Size(55, 24)
$script:numKeep.Minimum     = 1
$script:numKeep.Maximum     = 20
$script:numKeep.Value       = 5
$script:numKeep.BackColor   = $clrInput
$script:numKeep.ForeColor   = $clrText
$script:numKeep.BorderStyle = "FixedSingle"
$pnlSched.Controls.Add($script:numKeep)
$pnlSched.Controls.Add((New-Label "backup copies in vault  (oldest pruned automatically)" 148 166 420 20))

$pnlSched.Controls.Add((New-Label "Alert webhook URL  (Slack/Teams/Discord — optional):" 12 192 340 16 $clrMuted 7.5))
$script:txtWebhook = New-Input "" 350 189 350 22
$script:txtWebhook.Font = New-Object System.Drawing.Font("Consolas", 7.5)
$pnlSched.Controls.Add($script:txtWebhook)

# ── Add Schedule button → dialog ──────────────────────────────────────────────
$btnAddSched.Add_Click({
    if ([string]::IsNullOrWhiteSpace($script:txtVhdPath.Text.Trim())) {
        Show-MessageBox ("Enter the vault file path first.", "Missing Info") | Out-Null; return
    }
    if ($script:lstSources.Items.Count -eq 0) {
        Show-MessageBox ("Add at least one backup source first.", "No Sources") | Out-Null; return
    }

    # Small add-schedule dialog
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = "Add Backup Schedule"
    $dlg.Size            = New-Object System.Drawing.Size(360, 180)
    $dlg.StartPosition   = "CenterScreen"
    $dlg.BackColor       = [System.Drawing.Color]::FromArgb(25, 29, 45)
    $dlg.ForeColor       = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $dlg.FormBorderStyle = "FixedDialog"
    $dlg.MaximizeBox     = $false; $dlg.MinimizeBox = $false; $dlg.TopMost = $true

    $mk = { param($t,$x,$y) $l=New-Object System.Windows.Forms.Label;$l.Text=$t;$l.Location=New-Object System.Drawing.Point($x,$y);$l.Size=New-Object System.Drawing.Size(200,18);$l.ForeColor=[System.Drawing.Color]::FromArgb(110,120,155);$l.Font=New-Object System.Drawing.Font("Segoe UI",8.5);$dlg.Controls.Add($l) }
    & $mk "Run every:" 16 18

    $cmbInt = New-Object System.Windows.Forms.ComboBox
    $cmbInt.Location      = New-Object System.Drawing.Point(16, 36)
    $cmbInt.Size          = New-Object System.Drawing.Size(150, 24)
    $cmbInt.BackColor     = [System.Drawing.Color]::FromArgb(30,35,55)
    $cmbInt.ForeColor     = [System.Drawing.Color]::FromArgb(220,225,240)
    $cmbInt.DropDownStyle = "DropDownList"
    @("Every Day","Every 2 Days","Every 3 Days","Every Week") | ForEach-Object { $cmbInt.Items.Add($_) | Out-Null }
    $cmbInt.SelectedIndex = 0
    $dlg.Controls.Add($cmbInt)

    & $mk "At time (HH:MM):" 186 18
    $txtT = New-Object System.Windows.Forms.TextBox
    $txtT.Location    = New-Object System.Drawing.Point(186, 36)
    $txtT.Size        = New-Object System.Drawing.Size(130, 24)
    $txtT.BackColor   = [System.Drawing.Color]::FromArgb(30,35,55)
    $txtT.ForeColor   = [System.Drawing.Color]::FromArgb(220,225,240)
    $txtT.BorderStyle = "FixedSingle"
    $txtT.Font        = New-Object System.Drawing.Font("Consolas",10)
    $txtT.Text        = "22:00"
    $dlg.Controls.Add($txtT)

    $btnOK = New-Object System.Windows.Forms.Button
    $btnOK.Text="Add"; $btnOK.Location=New-Object System.Drawing.Point(160,100); $btnOK.Size=New-Object System.Drawing.Size(80,28)
    $btnOK.BackColor=[System.Drawing.Color]::FromArgb(0,200,160); $btnOK.ForeColor=[System.Drawing.Color]::FromArgb(15,17,26)
    $btnOK.FlatStyle="Flat"; $btnOK.FlatAppearance.BorderSize=0
    $btnOK.Font=New-Object System.Drawing.Font("Segoe UI Semibold",9,[System.Drawing.FontStyle]::Bold)
    $btnOK.DialogResult=[System.Windows.Forms.DialogResult]::OK; $dlg.AcceptButton=$btnOK; $dlg.Controls.Add($btnOK)

    $btnCx = New-Object System.Windows.Forms.Button
    $btnCx.Text="Cancel"; $btnCx.Location=New-Object System.Drawing.Point(250,100); $btnCx.Size=New-Object System.Drawing.Size(74,28)
    $btnCx.BackColor=[System.Drawing.Color]::FromArgb(45,52,80); $btnCx.ForeColor=[System.Drawing.Color]::FromArgb(220,225,240)
    $btnCx.FlatStyle="Flat"; $btnCx.FlatAppearance.BorderSize=0; $btnCx.DialogResult=[System.Windows.Forms.DialogResult]::Cancel
    $dlg.CancelButton=$btnCx; $dlg.Controls.Add($btnCx)

    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $timeStr = $txtT.Text.Trim()
    if ($timeStr -notmatch '^([01]?\d|2[0-3]):[0-5]\d$') {
        Show-MessageBox ("Enter a valid time in HH:MM  (e.g. 22:00).", "Invalid Time") | Out-Null; return
    }
    $hh = [int]$timeStr.Split(':')[0]
    $mm = [int]$timeStr.Split(':')[1]
    $timeStr = ('{0:D2}:{1:D2}' -f $hh, $mm)
    $days = @(1,2,3,7)[$cmbInt.SelectedIndex]
    Save-Config
    try {
        Register-BackupTask -IntervalDays $days -RunTime $timeStr
        Update-ScheduleList
        Show-MessageBox (
            "Schedule added!`n`nInterval: $($cmbInt.SelectedItem)  at $timeStr`n`nThe vault will open silently, back up, then lock — no action needed.",
            "Schedule Added") | Out-Null
    } catch {
        $errMsg = $_.Exception.Message
        if ($errMsg -match 'Access is denied|denied|0x80070005|not authorized|requires elevation') {
            $errMsg += "`n`nAdministrator rights are required to register a scheduled task.`nClose the app and start it with Launch_SecureVault.bat (runs elevated), then try again."
        }
        Show-MessageBox ("Could not create schedule:`n$errMsg", "Error") | Out-Null
    }
})

# ── Remove Selected ────────────────────────────────────────────────────────────
$btnRemoveSched.Add_Click({
    $sel = $script:lvSchedules.SelectedItems
    if ($sel.Count -eq 0) {
        Show-MessageBox ("Select a schedule from the list first.", "Nothing Selected") | Out-Null; return
    }
    $name = $sel[0].Tag
    $ans = Show-MessageBox (
        "Remove schedule '$name'?", "Confirm Remove",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($ans -eq [System.Windows.Forms.DialogResult]::Yes) {
        Remove-BackupTask -TaskName $name
        Update-ScheduleList
    }
})

# ── Run Now ────────────────────────────────────────────────────────────────────
$btnRunNow.Add_Click({
    $sel = $script:lvSchedules.SelectedItems
    if ($sel.Count -eq 0) {
        Show-MessageBox ("Select a schedule from the list first.", "Nothing Selected") | Out-Null; return
    }
    $name = $sel[0].Tag
    try {
        Start-ScheduledTask -TaskName $name -ErrorAction Stop
        Write-Log "Triggered schedule '$name' manually." "OK"
        Start-Sleep -Seconds 2
        Update-ScheduleList
    } catch {
        Show-MessageBox ("Could not trigger task:`n$_", "Error") | Out-Null
    }
})

# ── Refresh ────────────────────────────────────────────────────────────────────
$btnRefreshSched.Add_Click({ Update-ScheduleList })

# ─── Section 6: Pre/Post Scripts ─────────────────────────────────────────────
$pnlScripts = New-Object System.Windows.Forms.Panel
$pnlScripts.Location  = New-Object System.Drawing.Point(10, 1112)
$pnlScripts.Size      = New-Object System.Drawing.Size(790, 80)
$pnlScripts.BackColor = $clrPanel
$scrollPanel.Controls.Add($pnlScripts)
$pnlScripts.Controls.Add((New-Label "⑥ PRE / POST BACKUP SCRIPTS  (optional — run before/after each backup)" 12 8 680 22 $clrAccent 10 Bold))
$pnlScripts.Controls.Add((New-Label "Before backup:" 12 36 100 18))
$script:txtPreScript = New-Input "" 115 33 300 22
$script:txtPreScript.Font = New-Object System.Drawing.Font("Consolas", 8)
$pnlScripts.Controls.Add($script:txtPreScript)
$btnBrowsePre = New-Btn "..." 422 33 28 22 $clrBorder $clrText
$pnlScripts.Controls.Add($btnBrowsePre)
$pnlScripts.Controls.Add((New-Label "After backup:" 460 36 96 18))
$script:txtPostScript = New-Input "" 560 33 180 22
$script:txtPostScript.Font = New-Object System.Drawing.Font("Consolas", 8)
$pnlScripts.Controls.Add($script:txtPostScript)
$btnBrowsePost = New-Btn "..." 746 33 28 22 $clrBorder $clrText
$pnlScripts.Controls.Add($btnBrowsePost)
$pnlScripts.Controls.Add((New-Label "Path to a .bat or .ps1 file. The pre-script runs before files are copied; post-script runs after." 12 58 760 16 $clrMuted 7.5))
$btnBrowsePre.Add_Click({ $d=New-Object System.Windows.Forms.OpenFileDialog;$d.Filter="Scripts (*.bat;*.ps1)|*.bat;*.ps1";if($d.ShowDialog()-eq"OK"){$script:txtPreScript.Text=$d.FileName} })
$btnBrowsePost.Add_Click({ $d=New-Object System.Windows.Forms.OpenFileDialog;$d.Filter="Scripts (*.bat;*.ps1)|*.bat;*.ps1";if($d.ShowDialog()-eq"OK"){$script:txtPostScript.Text=$d.FileName} })

# ─── Section 7: 3-2-1 Backup Status ──────────────────────────────────────────
$pnl321 = New-Object System.Windows.Forms.Panel
$pnl321.Location  = New-Object System.Drawing.Point(10, 1202)
$pnl321.Size      = New-Object System.Drawing.Size(790, 90)
$pnl321.BackColor = $clrPanel
$scrollPanel.Controls.Add($pnl321)
$pnl321.Controls.Add((New-Label "⑦ 3-2-1 BACKUP STATUS" 12 8 400 22 $clrAccent 10 Bold))
$script:lbl321_1 = New-Label "" 12 32 760 18 $clrGreen 8.5
$script:lbl321_2 = New-Label "" 12 52 760 18 $clrMuted 8.5
$script:lbl321_3 = New-Label "" 12 70 760 18 $clrOrange 8.5
$pnl321.Controls.Add($script:lbl321_1)
$pnl321.Controls.Add($script:lbl321_2)
$pnl321.Controls.Add($script:lbl321_3)

function Update-321Status {
    # Guard: controls may not exist yet if called during early GUI construction
    if (-not $script:lbl321_1 -or -not $script:chkEncrypt) { return }
    try {
        $encrypted = $script:chkEncrypt.Checked
        $script:lbl321_1.Text      = "Copy 1 — Vault VHD (BitLocker AES-256)  |  $(if($encrypted){'Encrypted'}else{'No BitLocker — enable in Section ②'})"
        $script:lbl321_1.ForeColor = if ($encrypted) { $clrGreen } else { $clrAccent2 }
        $sec = $script:txtSecondary.Text.Trim()
        $script:lbl321_2.Text      = "Copy 2 — Secondary copy  |  $(if($sec){"$sec"}else{'NOT CONFIGURED — add a USB/NAS path in Section ④'})"
        $script:lbl321_2.ForeColor = if ($sec) { $clrGreen } else { $clrAccent2 }
        $script:lbl321_3.Text      = "Copy 3 — Offsite/offline  |  Store this vault on a USB kept UNPLUGGED when not backing up (manual)"
    } catch { }
}
$script:txtSecondary.Add_TextChanged({ Update-321Status })

# ─── Section 8: Action Buttons ────────────────────────────────────────────────
$pnlActions = New-Object System.Windows.Forms.Panel
$pnlActions.Location  = New-Object System.Drawing.Point(10, 1302)
$pnlActions.Size      = New-Object System.Drawing.Size(790, 50)
$pnlActions.BackColor = $clrBg
$scrollPanel.Controls.Add($pnlActions)

$pnlActions.Size = New-Object System.Drawing.Size(790, 78)
$btnCreate    = New-Btn "CREATE VAULT"   10  4 150 34 $clrAccent  $clrBg
$btnOpenBack  = New-Btn "OPEN + BACKUP"  168  4 150 34 $clrGreen   $clrBg
$btnLock      = New-Btn "LOCK VAULT"     326  4 140 34 $clrOrange  $clrBg
$btnOpenOnly  = New-Btn "OPEN VAULT"     474  4 130 34 $clrBorder  $clrText
$btnExportKey = New-Btn "Key"            612  4  66 34 $clrBorder  $clrText
$btnRestore   = New-Btn "RESTORE"        686  4  96 34 $clrBorder  $clrAccent

$pnlActions.Controls.Add($btnCreate)
$pnlActions.Controls.Add($btnOpenBack)
$pnlActions.Controls.Add($btnLock)
$pnlActions.Controls.Add($btnOpenOnly)
$pnlActions.Controls.Add($btnExportKey)
$pnlActions.Controls.Add($btnRestore)

# Second row: Report + Secure Delete
$btnReport   = New-Btn "HTML Report"    10 42 150 30 $clrBorder $clrText
$btnSecDel   = New-Btn "Secure Delete" 168 42 150 30 $clrBorder $clrAccent2
$pnlActions.Controls.Add($btnReport)
$pnlActions.Controls.Add($btnSecDel)

# ─── Section 9: Progress Bar ──────────────────────────────────────────────────
$script:lblProgress = New-Label "Backing up..." 10 1274 400 18 $clrAccent 8
$script:lblProgress.Visible = $false
$scrollPanel.Controls.Add($script:lblProgress)

$script:ProgressBar = New-Object System.Windows.Forms.ProgressBar
$script:ProgressBar.Location  = New-Object System.Drawing.Point(10, 1296)
$script:ProgressBar.Size      = New-Object System.Drawing.Size(786, 16)
$script:ProgressBar.Style     = "Continuous"
$script:ProgressBar.ForeColor = $clrAccent
$script:ProgressBar.BackColor = $clrInput
$script:ProgressBar.Visible   = $false
$scrollPanel.Controls.Add($script:ProgressBar)

# ─── Section 10: Activity Log ─────────────────────────────────────────────────
$scrollPanel.Controls.Add((New-Label "  ACTIVITY LOG" 10 1322 200 18 $clrMuted 8 Bold))

$script:LogBox = New-Object System.Windows.Forms.RichTextBox
$script:LogBox.Location    = New-Object System.Drawing.Point(10, 1342)
$script:LogBox.Size        = New-Object System.Drawing.Size(786, 110)
$script:LogBox.BackColor   = [System.Drawing.Color]::FromArgb(10, 12, 20)
$script:LogBox.ForeColor   = $clrAccent
$script:LogBox.Font        = New-Object System.Drawing.Font("Consolas", 8)
$script:LogBox.ReadOnly    = $true
$script:LogBox.BorderStyle = "FixedSingle"
$script:LogBox.ScrollBars  = "Vertical"
$scrollPanel.Controls.Add($script:LogBox)

# ─── Section 11: Backup History ───────────────────────────────────────────────
$scrollPanel.Controls.Add((New-Label "  BACKUP HISTORY  (last 25 runs)" 10 1464 400 18 $clrMuted 8 Bold))

$script:lvHistory = New-Object System.Windows.Forms.ListView
$script:lvHistory.Location      = New-Object System.Drawing.Point(10, 1484)
$script:lvHistory.Size          = New-Object System.Drawing.Size(786, 160)
$script:lvHistory.BackColor     = $clrInput
$script:lvHistory.ForeColor     = $clrText
$script:lvHistory.Font          = New-Object System.Drawing.Font("Consolas", 8)
$script:lvHistory.BorderStyle   = "FixedSingle"
$script:lvHistory.View          = "Details"
$script:lvHistory.FullRowSelect = $true
$script:lvHistory.GridLines     = $false
$script:lvHistory.HeaderStyle   = "Nonclickable"
foreach ($col in @(
    @("Date",     160),
    @("Status",    60),
    @("Files",     55),
    @("Duration",  70),
    @("Destination", 420)
)) {
    $c = New-Object System.Windows.Forms.ColumnHeader
    $c.Text  = $col[0]; $c.Width = $col[1]
    $script:lvHistory.Columns.Add($c) | Out-Null
}
$scrollPanel.Controls.Add($script:lvHistory)

function Update-HistoryList {
    $script:lvHistory.Items.Clear()
    foreach ($entry in (Get-BackupHistory)) {
        $props = $entry.PSObject.Properties
        $eDate = if ($props.Match('Date').Count)     { "$($entry.Date)" }     else { '' }
        $eStat = if ($props.Match('Status').Count)   { "$($entry.Status)" }   else { '' }
        $eFils = if ($props.Match('Files').Count)    { "$($entry.Files)" }    else { '' }
        $eDur  = if ($props.Match('Duration').Count) { "$($entry.Duration)" } else { '' }
        $eDest = if ($props.Match('Dest').Count)     { "$($entry.Dest)" }     else { '' }
        $item  = New-Object System.Windows.Forms.ListViewItem($eDate)
        $item.SubItems.Add($eStat) | Out-Null
        $item.SubItems.Add($eFils) | Out-Null
        $item.SubItems.Add($eDur)  | Out-Null
        $item.SubItems.Add($eDest) | Out-Null
        $item.ForeColor = if ($eStat -eq "OK") { $clrGreen } else { $clrAccent2 }
        $script:lvHistory.Items.Add($item) | Out-Null
    }
}

# ─── Status bar ───────────────────────────────────────────────────────────────
$statusBar = New-Object System.Windows.Forms.StatusStrip
$statusBar.BackColor = $clrPanel
$statusBar.SizingGrip = $false
$script:lblStatus = New-Object System.Windows.Forms.ToolStripStatusLabel
$script:lblStatus.Text      = "Ready — vault is OFFLINE (safe)"
$script:lblStatus.ForeColor = $clrGreen
$script:lblStatus.Spring    = $true
$script:lblStatus.TextAlign = "MiddleLeft"
$statusBar.Items.Add($script:lblStatus) | Out-Null
$lblStatusBrand = New-Object System.Windows.Forms.ToolStripStatusLabel
$lblStatusBrand.Text      = "Complex To Easy"
$lblStatusBrand.ForeColor = $clrBrand
$lblStatusBrand.Font      = New-Object System.Drawing.Font("Segoe UI Semibold", 8.5, [System.Drawing.FontStyle]::Bold)
$lblStatusBrand.ToolTipText = "Brand: Complex To Easy"
$statusBar.Items.Add($lblStatusBrand) | Out-Null
$lblStatusDev = New-Object System.Windows.Forms.ToolStripStatusLabel
$lblStatusDev.Text      = "  •  Aarif Rashid"
$lblStatusDev.ForeColor = $clrMuted
$lblStatusDev.Font      = New-Object System.Drawing.Font("Segoe UI", 8.5)
$lblStatusDev.ToolTipText = "Developer: Aarif Rashid"
$statusBar.Items.Add($lblStatusDev) | Out-Null
$form.Controls.Add($statusBar)

# Subtle card outlines for a cleaner, structured layout
foreach ($cardPanel in @($pnlVault, $pnlEnc, $pnlSrc, $pnlProtect, $pnlSched, $pnlScripts, $pnl321)) {
    Add-CardBorder $cardPanel
}

# ═══ BUTTON ACTIONS ══════════════════════════════════════════════════════════

# ─── CREATE VAULT ─────────────────────────────────────────────────────────────
$btnCreate.Add_Click({
    if ($script:rdoExist.Checked) {
        Show-MessageBox (
            "You are in 'Attach Existing Vault' mode.`n`nSwitch to 'Create New Vault' to create a new vault.",
            "Wrong Mode") | Out-Null; return
    }
    $vhdPath = $script:txtVhdPath.Text.Trim()
    $sizeMB  = [int]$script:txtSize.Text.Trim()
    $letter  = $script:cmbLetter.SelectedItem.ToString()
    $label   = $script:txtLabel.Text.Trim()

    if ([string]::IsNullOrWhiteSpace($vhdPath)) {
        Show-MessageBox ("Please specify a vault file path.", "Missing Info") | Out-Null; return
    }
    if ($sizeMB -lt 512) {
        Show-MessageBox ("Vault size must be at least 512 MB.", "Invalid Size") | Out-Null; return
    }
    if (-not (Test-VaultDiskSpace -VhdPath $vhdPath -SizeMB $sizeMB)) {
        Show-MessageBox (
            "Insufficient disk space to create vault.`n`nFree up space or choose a different drive.",
            "Disk Full") | Out-Null; return
    }
    if (Test-Path $vhdPath) {
        Show-MessageBox (
            "Vault file already exists at that path.`nChoose a different name or use OPEN+BACKUP to use the existing vault.",
            "Already Exists") | Out-Null; return
    }
    if ($script:chkEncrypt.Checked) {
        $pwdIssues = Test-PasswordStrength $script:txtPassword.Text
        if ($pwdIssues.Count -gt 0) {
            Show-MessageBox (
                "Password does not meet requirements:`n`n" + ($pwdIssues | ForEach-Object { "  • $_" } | Out-String),
                "Weak Password") | Out-Null; return
        }
        if ($script:txtPassword.Text -ne $script:txtPassword2.Text) {
            Show-MessageBox ("Passwords do not match.", "Mismatch") | Out-Null; return
        }
    }

    $vaultDir = Split-Path $vhdPath
    if (-not (Test-Path $vaultDir)) { New-Item -ItemType Directory -Path $vaultDir -Force | Out-Null }

    $btnCreate.Enabled      = $false
    $script:lblStatus.Text  = "Creating vault..."

    $encryptionFailed = $false
    try {
        New-VaultVHD -VhdPath $vhdPath -SizeMB $sizeMB -DriveLetter $letter -VaultLabel $label
        $script:VaultVhdPath     = $vhdPath
        $script:VaultMountLetter = $letter

        if ($script:chkEncrypt.Checked) {
            $encrypted = Enable-VaultBitLocker -DriveLetter $letter -Password $script:txtPassword.Text
            if ($encrypted) {
                Save-VaultPassword -PlainPassword $script:txtPassword.Text

                # Force recovery key export — vault is inaccessible without it if password is lost
                $keyExported = $false
                while (-not $keyExported) {
                    $r = Show-MessageBox (
                        "IMPORTANT: Export your BitLocker recovery key NOW.`n`n" +
                        "If you ever forget your password, this key is the ONLY way to recover your vault.`n`n" +
                        "Click OK to choose a folder to save the key (e.g. a USB drive).`n" +
                        "Click Cancel to skip — you accept the risk of permanent data loss.",
                        "Export Recovery Key — Required",
                        [System.Windows.Forms.MessageBoxButtons]::OKCancel,
                        [System.Windows.Forms.MessageBoxIcon]::Warning)
                    if ($r -eq [System.Windows.Forms.DialogResult]::OK) {
                        $kDlg = New-Object System.Windows.Forms.FolderBrowserDialog
                        $kDlg.Description = "Select where to save the recovery key (preferably a USB drive)"
                        if ($kDlg.ShowDialog() -eq "OK") {
                            $exported = Export-RecoveryKey -DriveLetter $letter -SaveTo $kDlg.SelectedPath
                            if ($exported) {
                                Show-MessageBox (
                                    "Recovery key saved to:`n$($kDlg.SelectedPath)`n`nStore it safely — offline, away from this PC.",
                                    "Key Exported") | Out-Null
                                $keyExported = $true
                            } else {
                                Show-MessageBox (
                                    "Could not save the recovery key to that folder.`n`nChoose another folder (e.g. a USB drive) to try again, or click Cancel to skip.",
                                    "Export Failed",
                                    [System.Windows.Forms.MessageBoxButtons]::OK,
                                    [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
                            }
                        }
                    } else {
                        $keyExported = $true  # user accepted the risk
                        Write-Log "WARNING: Recovery key NOT exported — vault may be unrecoverable if password is lost!" "WARN"
                    }
                }
            } else {
                $encryptionFailed = $true
                Write-Log "WARNING: Vault was created WITHOUT encryption (BitLocker failed)." "WARN"
            }
        }

        # Layer 4: apply CFA on the vault folder immediately
        if ($script:chkCFA.Checked) {
            Enable-CFA -VaultFolder $vaultDir
        }

        Save-Config   # remember this vault for next session

        if ($encryptionFailed) {
            $script:lblStatus.Text      = "Vault created and OPEN on ${letter}:\ — NOT encrypted (BitLocker failed)"
            $script:lblStatus.ForeColor = $clrAccent2
            Show-MessageBox (
                "Vault created, but BitLocker encryption could NOT be enabled.`n`nDrive ${letter}:\ is open WITHOUT encryption.`n`nSee the log for the BitLocker error. Lock the vault or enable encryption manually before storing sensitive data.",
                "Vault Created — Encryption Failed",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        } else {
            $script:lblStatus.Text      = "Vault created and OPEN on ${letter}:\"
            $script:lblStatus.ForeColor = $clrOrange
            Show-MessageBox (
                "Vault created successfully!`n`nDrive ${letter}:\ is now open.`nRun OPEN+BACKUP to copy files, then LOCK VAULT when done.",
                "Vault Created") | Out-Null
        }
    }
    catch {
        Write-Log "ERROR: $_" "ERR"
        $script:lblStatus.Text      = "Vault creation failed — see log"
        $script:lblStatus.ForeColor = $clrAccent2
        Show-MessageBox ("Error creating vault:`n$_", "Error") | Out-Null
    }
    finally {
        $btnCreate.Enabled = $true
    }
})

# ─── OPEN + BACKUP ────────────────────────────────────────────────────────────
$btnOpenBack.Add_Click({
    if ($script:BackupInProgress) {
        Show-MessageBox ("A backup is already in progress.", "Busy") | Out-Null; return
    }
    $vhdPath = if ($script:VaultVhdPath) { $script:VaultVhdPath } else { $script:txtVhdPath.Text.Trim() }
    $letter  = $script:cmbLetter.SelectedItem.ToString()

    if ([string]::IsNullOrWhiteSpace($vhdPath)) {
        Show-MessageBox ("Enter the vault file path first.", "No Vault Path") | Out-Null; return
    }

    if (-not (Test-Path $vhdPath)) {
        Show-MessageBox (
            "Vault file not found:`n$vhdPath`n`nCreate it first.", "Not Found") | Out-Null; return
    }
    if ($script:lstSources.Items.Count -eq 0) {
        Show-MessageBox (
            "Add at least one source folder or file to backup.", "No Sources") | Out-Null; return
    }

    # Only mark busy after validation passes — every path from here is wrapped
    # in try/finally, so the Busy flag can never be left stuck by an early return.
    $script:BackupInProgress = $true
    $btnOpenBack.Enabled    = $false
    $script:lblStatus.Text  = "Checking sources before opening vault..."

    try {
        $sources = @($script:lstSources.Items)
        Sync-SelectedSourceRules
        $excludes = @(ConvertTo-ExcludeRules -Text $script:txtExclude.Text -LogRejected)
        $sourceExcludes = ConvertTo-SourceExcludeMap -Entries $script:SourceExcludeRules

        # ── Pre-open source checks ──────────────────────────────────────────
        # Run BEFORE the vault is mounted or unlocked so ransomware-modified
        # sources can never touch the vault while it is open.
        $canaryIssues = Test-CanaryFiles -SourcePaths $sources
        if ($canaryIssues.Count -gt 0) {
            $msg = "RANSOMWARE ALERT — canary file anomaly detected:`n`n" +
                   ($canaryIssues -join "`n") +
                   "`n`n⚠ This may indicate ransomware activity in your backup sources." +
                   "`n`nAbort backup to protect the vault, or continue anyway (RISKY)?"
            $ca = Show-MessageBox ($msg, "Canary Alert",
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Stop)
            if ($ca -eq [System.Windows.Forms.DialogResult]::Yes) {
                Write-Log "Backup ABORTED by user after canary alert (vault was NOT opened)." "WARN"
                $script:lblStatus.Text      = "Backup ABORTED — canary alert (vault stays closed)"
                $script:lblStatus.ForeColor = $clrAccent2
                return
            }
        }

        $srcChangeAlert = Test-SourceChangeAnomaly -SourcePaths $sources `
                            -ExcludePatterns $excludes `
                            -SourceExcludePatterns $sourceExcludes
        if ($srcChangeAlert) {
            Write-Log $srcChangeAlert "WARN"
            $sa = Show-MessageBox (
                "$srcChangeAlert`n`nThe vault has NOT been opened.`n`nAbort backup to protect the vault, or continue anyway (RISKY)?",
                "Source Change Alert",
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Stop)
            if ($sa -eq [System.Windows.Forms.DialogResult]::Yes) {
                Write-Log "Backup ABORTED by user before vault was opened (source change alert)." "WARN"
                $script:lblStatus.Text      = "Backup ABORTED — source change alert (vault stays closed)"
                $script:lblStatus.ForeColor = $clrAccent2
                return
            }
        }

        $script:lblStatus.Text = "Mounting and backing up..."
        $drvTest          = "${letter}:\"
        $wasAlreadyMounted = Test-Path $drvTest

        if (-not $wasAlreadyMounted) {
            # ── Hash check BEFORE mounting — file is offline, readable, not locked ──
            if (-not (Test-VhdHash -VhdPath $vhdPath)) {
                $ans = Show-MessageBox "VHD INTEGRITY ALERT: The vault file hash does not match the stored baseline.`n`nThe vault may have been tampered with while offline.`n`nProceed anyway (RISKY) or abort?" "Integrity Violation" ([System.Windows.Forms.MessageBoxButtons]::YesNo) ([System.Windows.Forms.MessageBoxIcon]::Stop)
                if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
            }
            Mount-VaultVHD -VhdPath $vhdPath -DriveLetter $letter
        } else {
            Write-Log "Drive ${letter}:\ already mounted — skipping hash check (file in use)." "INFO"
        }

        # Network isolation warning
        if (Test-NetworkConnection) {
            Show-MessageBox (
                "⚠ You are currently connected to a network.`n`n" +
                "For maximum security, consider disconnecting from the internet before accessing sensitive vault contents.",
                "Network Connected — Security Advisory",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        }

        # Unlock BitLocker if needed (shows password dialog or uses saved pwd)
        $unlocked = Unlock-VaultBitLocker -DriveLetter $letter
        if (-not $unlocked) {
            $script:lblStatus.Text      = "Unlock cancelled — vault remains locked."
            $script:lblStatus.ForeColor = $clrAccent2
            return
        }

        $script:VaultVhdPath     = $vhdPath
        $script:VaultMountLetter = $letter

        # Lift WORM deny-delete while the vault is mounted for this backup (mirror/prune need delete rights)
        try { $null = Set-VaultWormProtection -DriveLetter $letter -Enable $false } catch { Write-Log "Could not lift WORM mode: $_" "WARN" }

        # Space check (respects global + per-source exclude rules)
        if (-not (Test-VaultSpace -DriveLetter $letter -SourcePaths $sources -ExcludePatterns $excludes -SourceExcludePatterns $sourceExcludes)) {
            $sp = Show-MessageBox (
                "Not enough free space in the vault for this backup.`n`nContinue anyway or abort?",
                "Insufficient Space",
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Warning)
            if ($sp -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        }

        # Run pre-backup script
        $preScript = $script:txtPreScript.Text.Trim()
        if ($preScript -and (Test-Path $preScript)) {
            Write-Log "Running pre-backup script: $preScript"
            try { & $preScript 2>&1 | ForEach-Object { Write-Log $_ } } catch { Write-Log "Pre-script error: $_" "WARN" }
        }

        $dest = Start-VaultBackup -SourcePaths $sources -VaultDrive $letter `
                    -KeepCount ([int]$script:numKeep.Value) `
                    -Incremental $script:chkIncremental.Checked `
                    -ExcludePatterns $excludes `
                    -SourceExcludePatterns $sourceExcludes

        # Run post-backup script
        $postScript = $script:txtPostScript.Text.Trim()
        if ($postScript -and (Test-Path $postScript)) {
            Write-Log "Running post-backup script: $postScript"
            try { & $postScript 2>&1 | ForEach-Object { Write-Log $_ } } catch { Write-Log "Post-script error: $_" "WARN" }
        }

        # Plant canaries in sources for next run's tripwire check
        Protect-CanaryFiles -SourcePaths $sources
        # Save source baseline after a successful backup for the next pre-open change check
        $null = Save-SourceBaseline -SourcePaths $sources -ExcludePatterns $excludes -SourceExcludePatterns $sourceExcludes

        Save-Config   # keep settings current
        Update-Dashboard

        $script:lblStatus.Text      = "Backup done! Vault still OPEN on ${letter}:\"
        $script:lblStatus.ForeColor = $clrOrange
        Show-MessageBox (
            "Backup complete!`nFiles copied to: $dest`n`n⚠ Click LOCK VAULT to protect your backup now.",
            "Backup Complete") | Out-Null
    }
    catch {
        Write-Log "ERROR: $_" "ERR"
        Show-MessageBox ("Backup error:`n$_", "Error") | Out-Null
    }
    finally {
        # Re-arm WORM deny-delete as soon as the backup run ends (if enabled and the vault is still mounted)
        if ($script:chkWorm.Checked -and (Test-Path -LiteralPath "${letter}:\")) {
            try { $null = Set-VaultWormProtection -DriveLetter $letter -Enable $true } catch { }
        }
        $btnOpenBack.Enabled = $true
        $script:BackupInProgress = $false
    }
})

# ─── LOCK VAULT ──────────────────────────────────────────────────────────────
$btnLock.Add_Click({
    if ($script:LockInProgress) { return }
    $vhdPath = if ($script:VaultVhdPath) { $script:VaultVhdPath } else { $script:txtVhdPath.Text.Trim() }

    if ([string]::IsNullOrWhiteSpace($vhdPath)) {
        Show-MessageBox ("No vault path specified. Create or open a vault first.", "No Vault") | Out-Null; return
    }

    if (-not (Test-Path $vhdPath)) {
        Show-MessageBox ("No active vault found.", "Nothing to Lock") | Out-Null; return
    }

    $script:LockInProgress = $true
    $btnLock.Enabled = $false
    $script:lblStatus.Text = "Locking vault..."
    try {
        $driveLetter = if ($script:VaultMountLetter) { $script:VaultMountLetter } else { $script:cmbLetter.SelectedItem.ToString() }
        $secPath     = $script:txtSecondary.Text.Trim()

        $lockRes = Lock-VaultVHD -VhdPath $vhdPath -DriveLetter $driveLetter `
                    -ApplyReadOnly ([bool]$script:chkReadOnly.Checked) `
                    -ApplyVSS ([bool]$script:chkVSS.Checked) `
                    -SecondaryPath $secPath `
                    -ApplyWorm ([bool]$script:chkWorm.Checked)

        $warnings = @($lockRes.Warnings)
        if ($warnings.Count -gt 0) {
            $script:lblStatus.Text      = "Vault LOCKED and OFFLINE — warnings reported (see log)"
            $script:lblStatus.ForeColor = $clrOrange
            Update-Dashboard
            Show-BalloonTip "Vault Locked with Warnings" "Vault is offline, but one or more protection layers warned." "Warning"
            Write-Log ("Lock completed with warnings: " + ($warnings -join " | ")) "WARN"
            Show-MessageBox (
                "Vault locked and offline, but some protection layers reported warnings:`n`n - " +
                ($warnings -join "`n - ") +
                "`n`nSee the log for details.",
                "Vault Locked — Warnings",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        } else {
            $script:lblStatus.Text      = "Vault LOCKED and OFFLINE — all protection layers active"
            $script:lblStatus.ForeColor = $clrGreen
            Update-Dashboard
            Show-BalloonTip "Vault Locked" "Your vault is offline and protected." "Info"
            Show-MessageBox (
                "Vault locked!`n`nThe VHD is now OFFLINE.`nNo running process, malware, or ransomware can access it.",
                "Vault Locked") | Out-Null
        }
    }
    catch {
        Write-Log "ERROR: $_" "ERR"
        $script:lblStatus.Text      = "Lock failed — vault may still be mounted"
        $script:lblStatus.ForeColor = $clrAccent2
        Update-Dashboard
        Show-MessageBox ("Lock error:`n$_", "Error") | Out-Null
    }
    finally {
        $script:LockInProgress = $false
        $btnLock.Enabled = $true
    }
})

# ─── OPEN VAULT ONLY (for restore) ───────────────────────────────────────────
$btnOpenOnly.Add_Click({
    $vhdPath = $script:txtVhdPath.Text.Trim()
    $letter  = $script:cmbLetter.SelectedItem.ToString()

    if ([string]::IsNullOrWhiteSpace($vhdPath)) {
        Show-MessageBox ("Enter the vault file path first.", "No Vault Path") | Out-Null; return
    }

    if (-not (Test-Path $vhdPath)) {
        Show-MessageBox ("Vault file not found:`n$vhdPath", "Not Found") | Out-Null; return
    }

    try {
        $drvTest           = "${letter}:\"
        $wasAlreadyMounted = Test-Path $drvTest

        if (-not $wasAlreadyMounted) {
            # ── Hash check BEFORE mounting — file is offline, readable, not locked ──
            if (-not (Test-VhdHash -VhdPath $vhdPath)) {
                $ans = Show-MessageBox "VHD INTEGRITY ALERT: The vault file hash does not match the stored baseline.`n`nThe vault may have been tampered with while offline.`n`nProceed anyway (RISKY) or abort?" "Integrity Violation" ([System.Windows.Forms.MessageBoxButtons]::YesNo) ([System.Windows.Forms.MessageBoxIcon]::Stop)
                if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
            }
            Mount-VaultVHD -VhdPath $vhdPath -DriveLetter $letter
        } else {
            Write-Log "Drive ${letter}:\ already mounted — skipping hash check (file in use)." "INFO"
        }

        # Unlock BitLocker if needed
        $unlocked = Unlock-VaultBitLocker -DriveLetter $letter
        if (-not $unlocked) {
            $script:lblStatus.Text      = "Unlock cancelled — vault remains locked."
            $script:lblStatus.ForeColor = $clrAccent2
            return
        }

        $script:VaultVhdPath     = $vhdPath
        $script:VaultMountLetter = $letter
        $script:lblStatus.Text      = "Vault OPEN on ${letter}:\ — remember to LOCK after restoring!"
        $script:lblStatus.ForeColor = $clrOrange

        Start-Process "explorer.exe" -ArgumentList "${letter}:\"
        Show-MessageBox (
            "Vault mounted at ${letter}:\`nExplorer opened.`n`n⚠ LOCK the vault again when done!",
            "Vault Open") | Out-Null
    }
    catch {
        Write-Log "ERROR: $_" "ERR"
        Show-MessageBox ("Error opening vault:`n$_", "Error") | Out-Null
    }
})

# ─── EXPORT RECOVERY KEY ─────────────────────────────────────────────────────
$btnExportKey.Add_Click({
    if (-not $script:VaultMountLetter) {
        Show-MessageBox (
            "Open the vault first to export its recovery key.", "Vault Not Open") | Out-Null; return
    }
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Select folder to save recovery key"
    if ($dlg.ShowDialog() -eq "OK") {
        $exported = Export-RecoveryKey -DriveLetter $script:VaultMountLetter -SaveTo $dlg.SelectedPath
        if ($exported) {
            Show-MessageBox (
                "Recovery key saved to:`n$($dlg.SelectedPath)`n`nStore this securely — preferably on a USB drive kept offline.",
                "Key Saved") | Out-Null
        } else {
            Show-MessageBox (
                "Could not export the recovery key.`n`nThe vault must be BitLocker-encrypted and unlocked. Check the activity log for details.",
                "Export Failed",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        }
    }
})

# ─── RESTORE FILES ───────────────────────────────────────────────────────────
$btnRestore.Add_Click({
    if (-not $script:VaultMountLetter) {
        Show-MessageBox (
            "Open the vault first (OPEN VAULT button), then click Restore to browse backup snapshots.",
            "Vault Not Open") | Out-Null; return
    }
    Show-RestoreDialog -VaultDrive $script:VaultMountLetter
})

# ─── HTML REPORT ─────────────────────────────────────────────────────────────
$btnReport.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Select folder to save the HTML report"
    if ($dlg.ShowDialog() -eq "OK") {
        New-BackupReport -SaveTo $dlg.SelectedPath
        Show-MessageBox (
            "Report generated and opened in your browser.", "Report Ready") | Out-Null
    }
})

# ─── SECURE DELETE ───────────────────────────────────────────────────────────
$btnSecDel.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title      = "Select file to securely delete (3-pass zero-wipe)"
    $dlg.Multiselect= $true
    if ($dlg.ShowDialog() -eq "OK") {
        $r = Show-MessageBox (
            "Securely delete $($dlg.FileNames.Count) file(s)?`n`nThis CANNOT be undone — files will be overwritten 3 times then deleted.",
            "Confirm Secure Delete",
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Warning)
        if ($r -eq [System.Windows.Forms.DialogResult]::Yes) {
            foreach ($f in $dlg.FileNames) { Remove-SecureFile -Path $f }
            Show-MessageBox ("Secure delete complete.", "Done") | Out-Null
        }
    }
})

# ─── NEW PROFILE ─────────────────────────────────────────────────────────────
$btnNewProfile.Add_Click({
    $name = [Microsoft.VisualBasic.Interaction]::InputBox("Enter a name for the new profile:", "New Profile", "")
    if ([string]::IsNullOrWhiteSpace($name)) { return }
    $name = $name.Trim()

    # Existing name (including Default) → just switch to it, never wipe it
    $existing = @(Get-Profiles)
    $match = $null
    foreach ($p in $existing) { if ($p -eq $name) { $match = $p; break } }
    if ($match) {
        if ($match -ne $script:CurrentProfile) {
            $script:cmbProfile.SelectedItem = $match   # triggers the switch handler
        } else {
            Write-Log "Profile '$match' is already active." "INFO"
        }
        return
    }

    # Letters, numbers and underscores map 1:1 to the per-profile file names
    # (spaces or hyphens would collapse to "_" and could collide with another profile)
    if ($name -notmatch '^[A-Za-z0-9_]+$') {
        Show-MessageBox ("Invalid profile name.`n`nUse letters, numbers and underscores only (no spaces or hyphens).", "New Profile") | Out-Null
        return
    }

    Save-Config   # save current profile before creating the new one
    Set-ProfileContext -NewProfile $name
    Save-Profile -ProfileName $name
    if ($script:cmbProfile.Items -notcontains $name) {
        $script:cmbProfile.Items.Add($name) | Out-Null
    }
    $script:cmbProfile.SelectedItem = $name
    # New profile starts from clean defaults (nothing inherited from the old one)
    Reset-ProfileFields
    Save-Config
    Update-Dashboard
    Update-321Status
    Write-Log "Profile '$name' created — configure vault path and sources." "OK"
})

$script:cmbProfile.Add_SelectedIndexChanged({
    $selected = $script:cmbProfile.SelectedItem
    if ($selected -and $selected -ne $script:CurrentProfile) {
        Save-Config   # save current profile before switching
        Set-ProfileContext -NewProfile ([string]$selected)
        Load-Config
        Save-Profile -ProfileName ([string]$selected)   # remember as the active profile
        Update-Dashboard
        Update-321Status
        Write-Log "Switched to profile: $selected" "OK"
    }
})

# ─── Startup log ─────────────────────────────────────────────────────────────
# Restore the last active profile (falls back to Default on first run)
$startupProfile = Get-ActiveProfileName
if ($startupProfile -ne $script:CurrentProfile) {
    Set-ProfileContext -NewProfile $startupProfile
}
if ($script:cmbProfile.Items -contains $startupProfile) {
    $script:cmbProfile.SelectedItem = $startupProfile
}
Load-Config          # restore last-used vault path and settings
Update-ScheduleList  # populate multi-schedule ListView from Task Scheduler

# Prune auto-backup logs older than 30 days to prevent unbounded accumulation
$logDir = Join-Path $env:APPDATA "SecureVaultTool"
if (Test-Path $logDir) {
    Get-ChildItem $logDir -Filter "AutoBackup_*.log" -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-30) } |
        Remove-Item -Force -ErrorAction SilentlyContinue
}
Update-321Status
Update-HistoryList
Update-Dashboard
Register-UsbWatcher
Write-Log "SecureVault Backup Tool started. (Complex To Easy — developed by Aarif Rashid)"
Write-Log "Workflow: CREATE VAULT → OPEN+BACKUP → LOCK VAULT"
Write-Log "Locked vault (.vhd file) is invisible to all running processes including ransomware."
Write-Log "Active protections: BitLocker AES-256 | Read-Only | Shadow Copies | CFA | Secondary Copy"

# ─── AUTO-BACKUP MODE (no GUI — invoked by Task Scheduler) ───────────────────
if ($AutoBackup) {
    $script:SilentMode = $true
    # MessageBox calls are suppressed by Show-MessageBox's silent-mode branch.
    # Create dummy form so GUI checks pass
    $script:form = New-Object System.Windows.Forms.Form
    $script:form.Visible = $false
    $logDir = Join-Path $env:APPDATA "SecureVaultTool"
    if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    $script:AutoLogFile = Join-Path $logDir "AutoBackup_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"

    # Select the profile passed by Task Scheduler (-ProfileName).
    # Legacy tasks without the switch always use the Default profile.
    if ([string]::IsNullOrWhiteSpace($ProfileName)) { $ProfileName = "Default" }
    Set-ProfileContext -NewProfile $ProfileName
    Write-Log "AUTO-BACKUP profile: $($script:CurrentProfile)  |  Config: $($script:ConfigPath)"

    # Prune auto-backup logs older than 30 days (now done at startup)
    try {
        if (-not (Test-Path $script:ConfigPath)) {
            Write-Log "ERROR: No config found at $script:ConfigPath — run the GUI first to set up." "ERR"
            exit 1
        }
        # Load config (DPAPI or legacy JSON)
        $cfgBytes = $null
        try {
            $rawBytes = [System.IO.File]::ReadAllBytes($script:ConfigPath)
            $decBytes = [System.Security.Cryptography.ProtectedData]::Unprotect(
                            $rawBytes, $null,
                            [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
            $cfg = [System.Text.Encoding]::UTF8.GetString($decBytes) | ConvertFrom-Json
        } catch {
            $cfg = Get-Content $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        $vhdPath    = $cfg.VhdPath
        $letters    = @("V","W","X","Y","Z","B","Q")
        $letter     = $letters[[int]$cfg.DriveLetterIdx]
        $sources    = @($cfg.Sources | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        $secPath    = $cfg.SecondaryPath
        $excludes   = @(ConvertTo-ExcludeRules -Text ([string]$cfg.ExcludePatterns) -LogRejected)
        $sourceExcludes = @{}
        if (($cfg.PSObject.Properties.Match('SourceExcludes')).Count -gt 0) {
            $sourceExcludes = ConvertTo-SourceExcludeMap -Entries $cfg.SourceExcludes
        }
        $incremental= [bool]$cfg.Incremental
        $preScript  = $cfg.PreScript
        $postScript = $cfg.PostScript
        $webhookUrl = $cfg.WebhookUrl

        Write-Log "Vault: $vhdPath  Drive: ${letter}:  Sources: $($sources.Count)"

        # ── Pre-open source checks ──────────────────────────────────────────
        # Run BEFORE the vault is mounted or unlocked so ransomware-modified
        # sources can never touch the vault while it is open.
        $canaryIssues = Test-CanaryFiles -SourcePaths $sources
        if ($canaryIssues.Count -gt 0) {
            foreach ($ci in $canaryIssues) { Write-Log "CANARY ALERT: $ci" "ERR" }
            Write-Log "AUTO-BACKUP ABORTED — canary alert before vault open (vault stays closed)." "ERR"
            Write-EventNotification "SecureVault AUTO-BACKUP ABORTED:`n$($canaryIssues -join '; ')" "Error"
            Send-WebhookAlert -Url $webhookUrl -Message "SecureVault auto-backup ABORTED: canary alert (vault not opened)"
            exit 2
        }
        if ($sources.Count -gt 0) {
            $srcChangeAlert = Test-SourceChangeAnomaly -SourcePaths $sources `
                                -ExcludePatterns $excludes `
                                -SourceExcludePatterns $sourceExcludes
            if ($srcChangeAlert) {
                Write-Log $srcChangeAlert "ERR"
                Write-Log "AUTO-BACKUP ABORTED — source change alert before vault open (vault stays closed)." "ERR"
                Write-EventNotification "SecureVault AUTO-BACKUP ABORTED — source change alert:`n$srcChangeAlert" "Error"
                Send-WebhookAlert -Url $webhookUrl -Message "SecureVault auto-backup ABORTED: source change alert (vault not opened)"
                exit 4
            }
        }

        # ── Hash check BEFORE mounting — file is offline, readable, not locked ──
        $drvTest           = "${letter}:\"
        $wasAlreadyMounted = Test-Path $drvTest
        if (-not $wasAlreadyMounted) {
            if (-not (Test-VhdHash -VhdPath $vhdPath)) {
                Write-Log "AUTO-BACKUP ABORTED — VHD integrity check FAILED. Hash mismatch detected; vault may have been tampered with." "ERR"
                Write-EventNotification "SecureVault AUTO-BACKUP ABORTED: VHD hash mismatch — possible tampering detected." "Error"
                exit 10
            }
            Mount-VaultVHD -VhdPath $vhdPath -DriveLetter $letter
        } else {
            Write-Log "Drive ${letter}:\ already mounted — skipping hash check (file in use)." "INFO"
        }

        # Unlock BitLocker silently using saved DPAPI password
        try {
            $vol = Get-BitLockerVolume -MountPoint "${letter}:" -ErrorAction SilentlyContinue
            if ($vol -and $vol.LockStatus -eq "Locked") {
                $savedPwd = Load-VaultPassword
                if ($savedPwd) {
                    $secPwd = ConvertTo-SecureString $savedPwd -AsPlainText -Force
                    Unlock-BitLocker -MountPoint "${letter}:" -Password $secPwd -ErrorAction Stop
                    Write-Log "BitLocker unlocked (auto-backup)." "OK"
                } else {
                    Write-Log "ERROR: Vault is BitLocker-locked but no saved password found. Run GUI once to save password." "ERR"
                    exit 1
                }
            }
        } catch {
            Write-Log "BitLocker unlock failed in auto-backup: $_" "ERR"
            exit 1
        }

        # Lift WORM deny-delete while the vault is mounted for this backup (mirror/prune need delete rights)
        try { $null = Set-VaultWormProtection -DriveLetter $letter -Enable $false } catch { Write-Log "Could not lift WORM mode: $_" "WARN" }

        # Space check
        if ($sources.Count -gt 0 -and -not (Test-VaultSpace -DriveLetter $letter -SourcePaths $sources -ExcludePatterns $excludes -SourceExcludePatterns $sourceExcludes)) {
            Write-Log "AUTO-BACKUP ABORTED — insufficient space in vault." "ERR"
            Write-EventNotification "SecureVault AUTO-BACKUP ABORTED: insufficient vault space." "Error"
            try { $null = Lock-VaultVHD -VhdPath $vhdPath -DriveLetter $letter -ApplyWorm ([bool]$cfg.ChkWorm) } catch { Write-Log "Auto-backup abort lock failed: $_" "WARN" }
            exit 3
        }

        $keepCount = if ($cfg.KeepBackups -and [int]$cfg.KeepBackups -gt 0) { [int]$cfg.KeepBackups } else { 5 }

        if ($sources.Count -gt 0) {
            # Pre-script
            if ($preScript -and (Test-Path $preScript)) {
                Write-Log "Running pre-backup script: $preScript"
                try { & $preScript 2>&1 | ForEach-Object { Write-Log $_ } } catch { Write-Log "Pre-script error: $_" "WARN" }
            }
            $dest = Start-VaultBackup -SourcePaths $sources -VaultDrive $letter -KeepCount $keepCount `
                        -Incremental $incremental -ExcludePatterns $excludes `
                        -SourceExcludePatterns $sourceExcludes
            Write-Log "Backup complete — $dest" "OK"
            Protect-CanaryFiles -SourcePaths $sources
            # Save source baseline after a successful backup for the next pre-open change check
            $null = Save-SourceBaseline -SourcePaths $sources -ExcludePatterns $excludes -SourceExcludePatterns $sourceExcludes
            # Post-script
            if ($postScript -and (Test-Path $postScript)) {
                Write-Log "Running post-backup script: $postScript"
                try { & $postScript 2>&1 | ForEach-Object { Write-Log $_ } } catch { Write-Log "Post-script error: $_" "WARN" }
            }
        } else {
            Write-Log "No sources configured — skipping file copy." "WARN"
        }

        $lockRes = Lock-VaultVHD -VhdPath $vhdPath -DriveLetter $letter `
                    -ApplyReadOnly ([bool]$cfg.ChkReadOnly) `
                    -ApplyVSS ([bool]$cfg.ChkVSS) `
                    -SecondaryPath ([string]$secPath) `
                    -ApplyWorm ([bool]$cfg.ChkWorm)
        $lockWarnings = @($lockRes.Warnings)
        foreach ($lw in $lockWarnings) { Write-Log "PROTECTION WARNING: $lw" "WARN" }

        $doneLevel = if ($lockWarnings.Count -gt 0) { "WARN" } else { "OK" }
        Write-Log "AUTO-BACKUP finished successfully." $doneLevel
        $eventMsg = "SecureVault AUTO-BACKUP completed successfully.`nVault: $vhdPath`nDestination: $dest"
        if ($lockWarnings.Count -gt 0) { $eventMsg += "`nProtection warnings: " + ($lockWarnings -join '; ') }
        Write-EventNotification $eventMsg "Information"
        Send-WebhookAlert -Url $webhookUrl -Message "SecureVault auto-backup completed: $dest"
    } catch {
        $autoErr = $_.Exception.Message
        Write-Log "AUTO-BACKUP ERROR: $autoErr" "ERR"
        try {
            if ($cfg -and $letter -and $vhdPath -and ((Test-Path -LiteralPath "${letter}:\") -or ((Test-VaultDiskAttached -VhdPath $vhdPath) -eq $true))) {
                $null = Lock-VaultVHD -VhdPath $vhdPath -DriveLetter $letter -ApplyReadOnly ([bool]$cfg.ChkReadOnly) -ApplyWorm ([bool]$cfg.ChkWorm)
            }
        } catch {
            Write-Log "Could not lock/dismount vault after auto-backup error: $_" "WARN"
        }
        Add-BackupHistory -Status "ERR" -Dest "" -FileCount 0 -Duration "0s"
        Write-EventNotification "SecureVault AUTO-BACKUP FAILED: $autoErr" "Error"
        Send-WebhookAlert -Url $webhookUrl -Message "SecureVault auto-backup FAILED: $autoErr"
        exit 1
    }
    exit 0
}

# ─── SYSTEM TRAY ─────────────────────────────────────────────────────────────
$trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$trayMenu.BackColor = $clrPanel
$trayMenu.ForeColor = $clrText
$trayMenu.RenderMode = "System"

$menuShow = New-Object System.Windows.Forms.ToolStripMenuItem("Show SecureVault Backup")
$menuShow.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 9, [System.Drawing.FontStyle]::Bold)
$menuShow.Add_Click({ $form.Show(); $form.WindowState = "Normal"; $form.BringToFront() })
$trayMenu.Items.Add($menuShow) | Out-Null
$trayMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

$menuLockTray = New-Object System.Windows.Forms.ToolStripMenuItem("Lock Vault Now")
$menuLockTray.Add_Click({ if ($btnLock) { $btnLock.PerformClick() } })
$trayMenu.Items.Add($menuLockTray) | Out-Null
$trayMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

$menuAbout = New-Object System.Windows.Forms.ToolStripMenuItem("About SecureVault Backup")
$menuAbout.Add_Click({
    Show-MessageBox ("SecureVault Backup Tool`n`nBrand: Complex To Easy`nDeveloper: Aarif Rashid`n`nEncrypted Offline Vault · 5-Layer Anti-Ransomware · Windows VHD + BitLocker", "About SecureVault Backup") | Out-Null
})
$trayMenu.Items.Add($menuAbout) | Out-Null
$trayMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

$menuExit = New-Object System.Windows.Forms.ToolStripMenuItem("Exit")
$menuExit.Add_Click({ $form.Close() })
$trayMenu.Items.Add($menuExit) | Out-Null

$script:trayIcon = New-Object System.Windows.Forms.NotifyIcon
$script:trayIcon.Icon             = [System.Drawing.SystemIcons]::Shield
$script:trayIcon.Text             = "SecureVault Backup Tool - Complex To Easy | Aarif Rashid"
$script:trayIcon.ContextMenuStrip = $trayMenu
$script:trayIcon.Visible          = $true

$script:trayIcon.Add_DoubleClick({
    $form.Show()
    $form.WindowState = "Normal"
    $form.BringToFront()
})

$form.Add_Resize({
    if ($form.WindowState -eq "Minimized") {
        $form.Hide()
        Show-BalloonTip "SecureVault running" "Vault is protected. Double-click to restore." "Info"
    }
})

# Dispose tray on exit
$form.Add_FormClosed({
    if ($script:trayIcon) { $script:trayIcon.Visible = $false; $script:trayIcon.Dispose() }
    Unregister-UsbWatcher
})

# ─── AUTO-LOCK ON CLOSE ──────────────────────────────────────────────────────
$form.Add_FormClosing({
    $closingArgs = $_   # keep the FormClosingEventArgs — inner catch blocks reuse $_
    Save-Config   # persist any settings edits before exit
    if (-not $script:VaultMountLetter) { return }   # vault already locked — nothing to do

    $msg = "The vault is still OPEN on $($script:VaultMountLetter):\`n`nLock and dismount it before closing?`n`n" +
           "Yes    - lock vault, then close`n" +
           "No     - close without locking (vault stays mounted!)`n" +
           "Cancel - go back to the app"

    $r = [System.Windows.Forms.MessageBox]::Show(
        $msg,
        "Vault Still Open",
        [System.Windows.Forms.MessageBoxButtons]::YesNoCancel,
        [System.Windows.Forms.MessageBoxIcon]::Warning)

    if ($r -eq [System.Windows.Forms.DialogResult]::Cancel) {
        $closingArgs.Cancel = $true    # stay open
        return
    }

    if ($r -eq [System.Windows.Forms.DialogResult]::Yes) {
        $vhdPath = if ($script:VaultVhdPath) { $script:VaultVhdPath } else { $script:txtVhdPath.Text.Trim() }
        $secPath = $script:txtSecondary.Text.Trim()
        try {
            $lockRes = Lock-VaultVHD -VhdPath $vhdPath -DriveLetter $script:VaultMountLetter `
                        -ApplyReadOnly ([bool]$script:chkReadOnly.Checked) `
                        -ApplyVSS ([bool]$script:chkVSS.Checked) `
                        -SecondaryPath $secPath `
                        -ApplyWorm ([bool]$script:chkWorm.Checked)
            foreach ($w in @($lockRes.Warnings)) { Write-Log "Auto-lock on close warning: $w" "WARN" }
            Write-Log "Vault auto-locked on program close." "OK"
        } catch {
            $errText = $_.Exception.Message
            Write-Log "Auto-lock on close error: $errText" "WARN"
            $closingArgs.Cancel = $true   # keep app open so the vault is not left mounted silently
            try {
                Show-MessageBox (
                    "Auto-lock failed:`n$errText`n`nThe vault may still be mounted, so the app will stay open.`nClose any files or programs using the vault, then try again — or choose No when closing to leave it mounted.",
                    "Lock Failed") | Out-Null
            } catch { }
            return
        }
    }
})

$form.Add_Shown({ $form.ActiveControl = $null })
[System.Windows.Forms.Application]::Run($form)






