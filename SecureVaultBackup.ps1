#Requires -Version 5.1
param(
    [switch]$AutoBackup,        # run silently (no GUI) — used by Task Scheduler
    [string]$ProfileName = "",  # profile to use with -AutoBackup (defaults to Default)
    [string]$VaultId = "",      # ADV-04: optional vault id for -AutoBackup
    [string]$VaultName = "",    # ADV-04: optional vault name for -AutoBackup
    [switch]$PrivilegeSeparation # ADV-09: run the GUI with least privilege and route privileged operations through SecureVault.Helper.ps1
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
$script:OffsiteStatusPath = Join-Path $env:APPDATA "SecureVaultTool\offsite_status.json"
$script:AuditLogPath      = Join-Path $env:APPDATA "SecureVaultTool\audit_log.jsonl"
$script:lblAuditStatus    = $null
$script:auditTip          = $null

# ��� ADV-09: VERSION, RELEASE NOTES, SIGNED UPDATES & PRIVILEGE SEPARATION ����
$script:AppName               = "SecureVault Backup Tool"
$script:AppVersion            = "2.0.0"
$script:AppBuildDate          = "2026-12-30"
$script:AppPublisher          = "Complex To Easy"
$script:AppDeveloper          = "Aarif Rashid"
$script:UpdateFeedUrl         = "https://securevault.example.invalid/updates/latest.json"
$script:UpdatePublicKeyXml    = "<RSAKeyValue><Modulus>pG42jEelyEE2mpJrroCeFWeWVfnUNGW29aQqKnHGH+sqqDb9I/I246ZYUrB2A9J18i43Rabn+1eOK22xZJKFl/RHWmBnNdP96dK44+fNs8lNeNl9dd2yp8BUcw25O89vx4XGJ3c/jEZGSTdfQKsacxMBn1FfiLUo3F/qC16729l1CiNF7SpRzaSpAakln0Rgqm2vj2PSgWbsne0hj5wIL3DuUL/ygzgrfKhvSdAzvccCyEjiIFpj6645DabrUMnuZ44/k+Q+GQDrXh8QvCldRvgwNRQ54JUummq8bd0GzG1U4ekYijQKIbG7OGqkWD6qhRzYfyROsmHj/51WE6y3LQ==</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>"
$script:UpdateSignerThumbprint = ""
$script:UpdateChannel         = "stable"
$script:UpdateMaxManifestBytes = 262144
$script:UpdateMaxPackageBytes = 2147483648
$script:UpdateDownloadDir     = Join-Path $env:LOCALAPPDATA "SecureVaultTool\updates"
$script:UpdateLastResult      = $null
$script:LastUpdateCheck       = $null
$script:PrivilegeSeparation   = ([bool]$PrivilegeSeparation -or ($env:SECUREVAULT_PRIVILEGE_SEPARATION -eq "1"))
$script:PrivilegeHelperPath   = $null
$script:PrivilegeHelperTimeoutSeconds = 180
$script:lblVersion            = $null
$script:ReleaseNotes = @(
    [PSCustomObject]@{
        Version = "2.0.0"
        Date    = "2026-12-30"
        Highlights = @(
            "ADV-10: Advanced Scheduling & Retention with Grandfather-Father-Son snapshot retention, missed-backup detection and catch-up, AC-power/network task conditions, bandwidth throttling, and schedule conflict/overlap warnings.",
            "Vault resize: offline Resize Vault... dialog with quick 5/6/8/10/12/15/20 GB preset buttons that fill the editable MB size box, grows an existing fixed-size VHD, unlocks BitLocker, extends the partition, re-locks and restores protection with audit logging.",
            "ADV-09: Signed installer and signed update check/download flow with RSA-signed manifests, SHA-256 and Authenticode verification.",
            "ADV-09: Least-privilege GUI with narrow allowlisted privileged helper for diskpart, BitLocker, VSS, read-only, WORM, CFA and Task Scheduler operations.",
            "ADV-09: Version display in the header/window, About dialog, release notes and Check for Updates / Download Update actions.",
            "ADV-08: Protection Health Dashboard with 13-layer health table, flags, tray summary and HTML report.",
            "ADV-07: Tamper-evident hash-chained audit log with append-only verification and exports.",
            "ADV-06: Immutable offsite copies (folder, S3 Object Lock, Azure immutable blob).",
            "ADV-05: Stronger authentication (Windows Hello / smartcard protectors, recovery-key verification, auto-lock).",
            "ADV-04: Multiple vaults per profile.",
            "ADV-03: Continuous ransomware monitor with Defender scan and process policy.",
            "ADV-02: Integrity verification, self-healing and guided restore drills.",
            "ADV-01: Restore 2.0 with search, preview, point comparison and post-restore verification."
        )
    },
    [PSCustomObject]@{
        Version = "1.0.0"
        Date    = "2026-12-27"
        Highlights = @(
            "Encrypted offline VHD + BitLocker vault workflow with read-only, VSS, CFA and secondary copy protections.",
            "Scheduled auto-backup, profiles and restore from version snapshots."
        )
    }
)

# ─── PROTECTION HEALTH DASHBOARD (ADV-08) ────────────────────────────────────
$script:lblHealthOverall  = $null
$script:lblHealthLive     = $null
$script:lblHealthTimeline = $null
$script:lblHealthFlags    = $null
$script:lvHealthLayers    = $null
$script:healthTip         = $null
$script:LastHealthReport  = $null
$script:HealthStaleDays   = 7
$script:trayHealthHeader  = $null
$script:trayHealthSummary = $null
$script:trayHealthFlags   = $null
$script:trayHealthDetails = $null
$script:trayOpenBack      = $null
$script:trayOpenOnly      = $null
$script:trayLock          = $null
$script:trayVerify        = $null
$script:trayRestore       = $null
$script:trayDrill         = $null
$script:trayExportKey     = $null
$script:trayRefreshHealth = $null
$script:trayHealthDash    = $null
$script:SuppressOffsiteEvents = $false
$script:lblDashboard     = $null
$script:CurrentProfile   = "Default"
$script:ProfileVaults    = @()          # ADV-04: vault records for the active profile
$script:SelectedVaultId  = "primary"    # stable key used for vault-scoped files/tasks
$script:SelectedVaultName = "Main Vault"
$script:LegacyVaultConfig = $false      # true while a one-vault legacy config is loaded
$script:SuppressVaultEvents = $false
$script:cmbVault         = $null
$script:lvSchedules      = $null
$script:lbl321_1         = $null
$script:lbl321_2         = $null
$script:lbl321_3         = $null
$script:lblStatus        = $null
$script:rdoNew           = $null
$script:rdoExist         = $null
$script:btnResizeVault   = $null
$script:chkEncrypt       = $null
$script:chkIncremental   = $null
$script:chkVerifyAfter   = $null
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

# ADV-10: advanced scheduling and retention controls
$script:chkGfs            = $null
$script:numGfsDaily       = $null
$script:numGfsWeekly      = $null
$script:numGfsMonthly     = $null
$script:numGfsYearly      = $null
$script:chkCatchUp        = $null
$script:chkACPower        = $null
$script:chkRequireNetwork = $null
$script:chkBandwidth      = $null
$script:numBandwidth      = $null
$script:lblSchedWarnings  = $null

# ADV-11: notifications, dead-man's-switch and reporting controls
$script:cmbAlertSeverity     = $null
$script:chkQuietHours        = $null
$script:txtQuietStart        = $null
$script:txtQuietEnd          = $null
$script:chkEmailAlerts       = $null
$script:txtSmtpServer        = $null
$script:numSmtpPort          = $null
$script:txtEmailFrom         = $null
$script:txtEmailTo           = $null
$script:txtSmtpPassword      = $null
$script:txtSmtpUser          = $null
$script:chkSmtpSsl           = $null
$script:chkDeadMan           = $null
$script:numDeadManDays       = $null
$script:btnNotifyTemplates   = $null
$script:btnEmailTest         = $null
$script:chkReportTrend       = $null
$script:cmbReportFormat      = $null
$script:lblNotifyInfo        = $null
$script:NotificationTemplates = @{}
$script:ActiveNotificationConfig = $null

# ─── IMMUTABLE OFFSITE COPIES (ADV-06) ───────────────────────────────────────
$script:pnlOffsite             = $null
$script:pnlOffsiteFolder       = $null
$script:pnlOffsiteS3           = $null
$script:pnlOffsiteAzure        = $null
$script:cmbOffsiteProvider     = $null
$script:numOffsiteRetentionDays = $null
$script:numOffsiteKeepCopies   = $null
$script:txtOffsiteLocalPath    = $null
$script:txtOffsiteS3Endpoint   = $null
$script:txtOffsiteS3Region     = $null
$script:txtOffsiteS3Bucket     = $null
$script:txtOffsiteS3Prefix     = $null
$script:txtOffsiteS3AccessKey  = $null
$script:txtOffsiteS3SecretKey  = $null
$script:cmbOffsiteS3Mode       = $null
$script:txtOffsiteAzureUrl     = $null
$script:txtOffsiteAzurePrefix  = $null
$script:lblOffsiteStatus       = $null
$script:lblOffsiteNote         = $null
$script:lbl321_4               = $null

# ─── STRONGER AUTHENTICATION (ADV-05) ────────────────────────────────────────
$script:lblPasswordAge      = $null
$script:numPasswordDays     = $null
$script:numAutoLock         = $null
$script:chkWindowsHello     = $null
$script:AutoLockTimer       = $null
$script:AutoLockOpenedAt    = $null
$script:PasswordReminderShown = @{}
$script:SuppressAuthEvents  = $false

# ─── CONTINUOUS RANSOMWARE MONITOR (ADV-03) ──────────────────────────────────
$script:chkMonitor              = $null
$script:chkMonitorDefender      = $null
$script:chkMonitorProcessPolicy = $null
$script:txtMonitorAllowed       = $null
$script:lblMonitor              = $null
$script:SuppressMonitorEvents   = $false
$script:MonitorRunning          = $false
$script:MonitorTimer            = $null
$script:MonitorBuffer           = $null
$script:MonitorWatchers         = [System.Collections.Generic.List[object]]::new()
$script:MonitorSourceRules      = @{}
$script:MonitorSourcePaths      = @()
$script:MonitorEvents           = [System.Collections.Generic.List[object]]::new()
$script:MonitorOptions          = @{
    Enabled             = $true
    DefenderScan        = $false
    ProcessPolicy       = $false
    AllowedProcesses    = @('explorer.exe','powershell.exe','pwsh.exe')
    BurstThreshold      = 20
    BurstWindowSeconds  = 10
    CanaryIntervalSeconds = 2
    ProcessIntervalSeconds = 5
    AlertCooldownSeconds = 60
}
$script:MonitorBurstThreshold       = 20
$script:MonitorBurstWindowSeconds   = 10
$script:MonitorAlertCooldown        = @{}
$script:MonitorBackupPaused         = $false
$script:MonitorPauseReason          = ""
$script:MonitorLastCanaryCheck      = [DateTime]::MinValue
$script:MonitorLastProcessCheck     = [DateTime]::MinValue
$script:MonitorCanaryDirty          = $true
$script:MonitorCanaryCacheStamp     = $null
$script:MonitorTrackedCanaryRoots   = $null
$script:MonitorLastAlert            = $null
$script:MonitorAlertCount           = 0
$script:MonitorTickInProgress       = $false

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
# ============================================================================
#  ADV-09: APP VERSION / RELEASE NOTES / SIGNED UPDATES
# ============================================================================
function Test-IsAdministrator {
    try {
        $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object System.Security.Principal.WindowsPrincipal($id)
        return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Get-AppProperty {
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name) -and $null -ne $Object[$Name]) { return $Object[$Name] }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop -and $null -ne $prop.Value) { return $prop.Value }
    return $Default
}

function Get-AppVersionInfo {
    return [PSCustomObject]@{
        Name                = $script:AppName
        Version             = $script:AppVersion
        BuildDate           = $script:AppBuildDate
        Publisher           = $script:AppPublisher
        Developer           = $script:AppDeveloper
        IsAdministrator     = (Test-IsAdministrator)
        PrivilegeSeparation = [bool]$script:PrivilegeSeparation
        PrivilegeHelperPath = (Get-PrivilegeHelperPath)
    }
}

function Get-ReleaseNotes {
    param([string]$Version = "", [switch]$All)
    $lines = New-Object System.Collections.Generic.List[string]
    $wanted = if ([string]::IsNullOrWhiteSpace($Version)) { $script:AppVersion } else { $Version }
    foreach ($rel in @($script:ReleaseNotes)) {
        if ($null -eq $rel) { continue }
        $relVersion = [string](Get-AppProperty $rel "Version" "")
        if (-not $All -and $relVersion -ne $wanted) { continue }
        $date = [string](Get-AppProperty $rel "Date" "")
        $title = $script:AppName + " v" + $relVersion
        if ($date) { $title += " (" + $date + ")" }
        $lines.Add($title) | Out-Null
        foreach ($h in @(Get-AppProperty $rel "Highlights" @())) {
            $lines.Add("  - " + [string]$h) | Out-Null
        }
        $lines.Add("") | Out-Null
    }
    if ($lines.Count -eq 0) {
        return ("No release notes are available for version " + $wanted + ".")
    }
    return ($lines.ToArray() -join "`r`n").TrimEnd()
}

function Get-ReleaseNotesText {
    param([string]$Version = "", [switch]$All)
    return (Get-ReleaseNotes -Version $Version -All:$All)
}

function ConvertTo-AppVersionParts {
    param([string]$Version)
    if ([string]::IsNullOrWhiteSpace($Version)) { return $null }
    $v = $Version.Trim().TrimStart("v", "V")
    if ($v -notmatch '^\d+(\.\d+){0,3}$') { return $null }
    return @($v.Split('.') | ForEach-Object { [int]$_ })
}

function Compare-AppVersion {
    param([string]$Left, [string]$Right)
    $l = ConvertTo-AppVersionParts -Version $Left
    $r = ConvertTo-AppVersionParts -Version $Right
    if ($null -eq $l) { throw "Invalid version string: '$Left'." }
    if ($null -eq $r) { throw "Invalid version string: '$Right'." }
    for ($i = 0; $i -lt 4; $i++) {
        $lv = if ($i -lt $l.Count) { [int]$l[$i] } else { 0 }
        $rv = if ($i -lt $r.Count) { [int]$r[$i] } else { 0 }
        if ($lv -lt $rv) { return -1 }
        if ($lv -gt $rv) { return 1 }
    }
    return 0
}

function Get-UpdateManifestCanonicalText {
    param($Manifest)
    $fields = @("Version", "Channel", "Url", "Sha256", "Size", "Published", "Notes")
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $fields.Count; $i++) {
        $name = $fields[$i]
        $raw = Get-AppProperty $Manifest $name $null
        $val = ""
        if ($null -ne $raw) {
            if ($name -eq "Size") {
                $num = [int64]0
                if ([int64]::TryParse([string]$raw, [ref]$num)) {
                    $val = $num.ToString([System.Globalization.CultureInfo]::InvariantCulture)
                } else {
                    $val = [string]$raw
                }
            } else {
                $val = [string]$raw
            }
        }
        if ($i -gt 0) { [void]$sb.Append("`n") }
        [void]$sb.Append($name + "=" + $val)
    }
    return $sb.ToString()
}

function Test-UpdateUrlSafe {
    param([string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url)) { return $false }
    [System.Uri]$parsed = $null
    if (-not [System.Uri]::TryCreate($Url.Trim(), [System.UriKind]::Absolute, [ref]$parsed)) { return $false }
    if ($null -eq $parsed -or -not [string]::IsNullOrWhiteSpace($parsed.UserInfo)) { return $false }
    if ($parsed.Scheme -eq "https") { return $true }
    if ($parsed.Scheme -eq "http") {
        $hostName = $parsed.Host.Trim('[', ']').ToLowerInvariant()
        if ($hostName -eq "localhost" -or $hostName -eq "127.0.0.1") { return $true }
        $loopIp = [System.Net.IPAddress]$null
        if ([System.Net.IPAddress]::TryParse($hostName, [ref]$loopIp) -and [System.Net.IPAddress]::IsLoopback($loopIp)) { return $true }
    }
    return $false
}

function Test-UpdateManifestSignature {
    param($Manifest, [string]$PublicKeyXml = "")
    $keyXml = if (-not [string]::IsNullOrWhiteSpace($PublicKeyXml)) { $PublicKeyXml } else { $script:UpdatePublicKeyXml }
    if ([string]::IsNullOrWhiteSpace($keyXml)) { return $false }
    $sigB64 = [string](Get-AppProperty $Manifest "Signature" "")
    if ([string]::IsNullOrWhiteSpace($sigB64)) { return $false }
    $rsa = $null
    try {
        $sigBytes = [System.Convert]::FromBase64String($sigB64)
        if ($sigBytes.Length -lt 128 -or $sigBytes.Length -gt 1024) { return $false }
        $payload = Get-UpdateManifestCanonicalText -Manifest $Manifest
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $hash = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($payload))
        } finally {
            $sha.Dispose()
        }
        $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
        try { $rsa.PersistKeyInCsp = $false } catch { }
        $rsa.FromXmlString($keyXml)
        $oid = [System.Security.Cryptography.CryptoConfig]::MapNameToOID("SHA256")
        return [bool]$rsa.VerifyHash($hash, $oid, $sigBytes)
    } catch {
        return $false
    } finally {
        if ($rsa) { try { $rsa.Dispose() } catch { } }
    }
}

function Test-UpdateManifest {
    param(
        $Manifest,
        [string]$PublicKeyXml = "",
        [string]$CurrentVersion = $script:AppVersion
    )
    $result = [ordered]@{
        Valid      = $false
        IsNewer    = $false
        Error      = ""
        Version    = ""
        Channel    = "stable"
        Url        = ""
        Sha256     = ""
        Size       = [int64]0
        Published  = ""
        Notes      = ""
        Manifest   = $Manifest
    }
    try {
        if ($null -eq $Manifest) { throw "Update manifest is empty." }
        if ($Manifest -is [System.Array]) { throw "Update manifest must be a single JSON object." }

        $version = ([string](Get-AppProperty $Manifest "Version" "")).Trim()
        if ($version -notmatch '^\d+(\.\d+){0,3}$') { throw "Update manifest has an invalid version." }

        $channel = ([string](Get-AppProperty $Manifest "Channel" "stable")).Trim()
        if ([string]::IsNullOrWhiteSpace($channel)) { $channel = "stable" }
        if ($channel -notmatch '^[A-Za-z0-9_-]{1,32}$') { throw "Update manifest has an invalid channel." }

        $url = ([string](Get-AppProperty $Manifest "Url" "")).Trim()
        if (-not (Test-UpdateUrlSafe -Url $url)) { throw "Update manifest download URL must be HTTPS (HTTP is only allowed for localhost testing)." }

        $sha = ([string](Get-AppProperty $Manifest "Sha256" "")).Trim()
        if ($sha -notmatch '^[0-9A-Fa-f]{64}$') { throw "Update manifest has an invalid SHA-256 value." }

        $sizeRaw = Get-AppProperty $Manifest "Size" $null
        $size = [int64]0
        if ($null -eq $sizeRaw -or -not [int64]::TryParse([string]$sizeRaw, [ref]$size)) { throw "Update manifest has an invalid package size." }
        if ($size -lt 1 -or $size -gt [int64]$script:UpdateMaxPackageBytes) { throw "Update manifest package size is out of range." }

        $published = ([string](Get-AppProperty $Manifest "Published" "")).Trim()
        if ($published.Length -gt 64) { throw "Update manifest Published value is too long." }

        $notes = [string](Get-AppProperty $Manifest "Notes" "")
        if ($notes.Length -gt 16384) { throw "Update manifest release notes are too long." }

        if (-not (Test-UpdateManifestSignature -Manifest $Manifest -PublicKeyXml $PublicKeyXml)) {
            throw "Update manifest signature verification failed."
        }

        $isNewer = $false
        try { $isNewer = ((Compare-AppVersion -Left $version -Right $CurrentVersion) -gt 0) } catch { $isNewer = $false }

        $result.Valid = $true
        $result.IsNewer = $isNewer
        $result.Version = $version
        $result.Channel = $channel
        $result.Url = $url
        $result.Sha256 = $sha.ToLowerInvariant()
        $result.Size = $size
        $result.Published = $published
        $result.Notes = $notes
    } catch {
        $result.Error = [string]$_.Exception.Message
    }
    return [PSCustomObject]$result
}

function Invoke-UpdateHttpGet {
    param([string]$Uri, [int]$TimeoutSec = 20)
    $resp = Invoke-WebRequest -Uri $Uri -UseBasicParsing -TimeoutSec $TimeoutSec -ErrorAction Stop
    return [string]$resp.Content
}

function Invoke-UpdateFileDownload {
    param([string]$Uri, [string]$OutFile, [int]$TimeoutSec = 300)
    $prev = $ProgressPreference
    try {
        $ProgressPreference = "SilentlyContinue"
        Invoke-WebRequest -Uri $Uri -OutFile $OutFile -UseBasicParsing -TimeoutSec $TimeoutSec -ErrorAction Stop
    } finally {
        $ProgressPreference = $prev
    }
}

function Check-ForUpdates {
    param(
        [string]$ManifestUrl = "",
        [string]$PublicKeyXml = "",
        [string]$CurrentVersion = $script:AppVersion
    )
    $url = if (-not [string]::IsNullOrWhiteSpace($ManifestUrl)) { $ManifestUrl.Trim() } else { ([string]$script:UpdateFeedUrl).Trim() }
    $result = [ordered]@{
        Success         = $false
        UpdateAvailable = $false
        CurrentVersion  = $CurrentVersion
        LatestVersion   = ""
        DownloadUrl     = ""
        Sha256          = ""
        Size            = [int64]0
        Channel         = "stable"
        Published       = ""
        Notes           = ""
        Message         = ""
        Error           = ""
        Manifest        = $null
        CheckedAt       = (Get-Date).ToString("o")
    }
    try {
        if ([string]::IsNullOrWhiteSpace($url)) { throw "No update feed URL is configured." }
        if (-not (Test-UpdateUrlSafe -Url $url)) { throw "Update feed URL must be HTTPS (HTTP is only allowed for localhost testing)." }
        $raw = Invoke-UpdateHttpGet -Uri $url -TimeoutSec 20
        if ([string]::IsNullOrWhiteSpace($raw)) { throw "Update feed returned an empty manifest." }
        if ([System.Text.Encoding]::UTF8.GetByteCount($raw) -gt [int]$script:UpdateMaxManifestBytes) { throw "Update manifest is too large." }
        $manifest = $raw | ConvertFrom-Json
        $check = Test-UpdateManifest -Manifest $manifest -PublicKeyXml $PublicKeyXml -CurrentVersion $CurrentVersion
        if (-not $check.Valid) { throw $check.Error }
        $result.LatestVersion = $check.Version
        $result.DownloadUrl = $check.Url
        $result.Sha256 = $check.Sha256
        $result.Size = $check.Size
        $result.Channel = $check.Channel
        $result.Published = $check.Published
        $result.Notes = $check.Notes
        $result.Manifest = $manifest
        $result.Success = $true
        if ($check.IsNewer) {
            $result.UpdateAvailable = $true
            $result.Message = "Update v$($check.Version) is available (current v$CurrentVersion)."
        } else {
            $result.UpdateAvailable = $false
            $result.Message = "You are running the latest version (v$CurrentVersion)."
        }
    } catch {
        $result.Success = $false
        $result.UpdateAvailable = $false
        $result.Message = "Update check failed: $($_.Exception.Message)"
        $result.Error = [string]$_.Exception.Message
    }
    $obj = [PSCustomObject]$result
    $script:UpdateLastResult = $obj
    return $obj
}

function Invoke-SignedUpdateDownload {
    param(
        $Manifest = $null,
        [string]$ManifestUrl = "",
        [string]$PublicKeyXml = "",
        [string]$DestinationDir = "",
        [string]$SignerThumbprint = "",
        [string]$CurrentVersion = $script:AppVersion
    )
    $result = [ordered]@{
        Success   = $false
        FilePath  = ""
        Version   = ""
        Sha256    = ""
        Size      = [int64]0
        Message   = ""
        Error     = ""
        Manifest  = $Manifest
    }
    $partPath = ""
    try {
        if ($null -eq $Manifest) {
            $chk = Check-ForUpdates -ManifestUrl $ManifestUrl -PublicKeyXml $PublicKeyXml -CurrentVersion $CurrentVersion
            if (-not $chk.Success) { throw $chk.Message }
            if (-not $chk.UpdateAvailable) { throw "No newer update is available." }
            $Manifest = $chk.Manifest
        }
        $check = Test-UpdateManifest -Manifest $Manifest -PublicKeyXml $PublicKeyXml -CurrentVersion $CurrentVersion
        if (-not $check.Valid) { throw $check.Error }
        if (-not $check.IsNewer) { throw "The update manifest is not newer than the installed version (v$CurrentVersion)." }

        $dest = if (-not [string]::IsNullOrWhiteSpace($DestinationDir)) { $DestinationDir } else { $script:UpdateDownloadDir }
        if (-not (Test-Path -LiteralPath $dest)) { New-Item -ItemType Directory -Path $dest -Force | Out-Null }
        $fileName = "SecureVaultBackup-Setup-" + $check.Version + ".exe"
        $finalPath = Join-Path $dest $fileName
        $partPath = Join-Path $dest ($fileName + "." + [guid]::NewGuid().ToString("N").Substring(0,8) + ".part")

        Invoke-UpdateFileDownload -Uri $check.Url -OutFile $partPath -TimeoutSec 300
        if (-not (Test-Path -LiteralPath $partPath -PathType Leaf)) { throw "Download did not produce a file." }
        $actualSize = (Get-Item -LiteralPath $partPath -Force).Length
        if ($actualSize -ne $check.Size) { throw "Downloaded package size mismatch: expected $($check.Size) bytes, got $actualSize bytes." }

        $actualHash = (Get-FileHash -LiteralPath $partPath -Algorithm SHA256 -ErrorAction Stop).Hash
        if (-not [string]::Equals($actualHash, $check.Sha256, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Downloaded package SHA-256 mismatch."
        }

        $auth = Get-AuthenticodeSignature -LiteralPath $partPath -ErrorAction Stop
        if ($null -eq $auth -or [string]$auth.Status -ne "Valid") {
            $status = if ($null -eq $auth) { "missing" } else { [string]$auth.Status }
            throw "Downloaded package Authenticode signature is not valid ($status)."
        }
        $pin = if (-not [string]::IsNullOrWhiteSpace($SignerThumbprint)) { $SignerThumbprint } else { [string]$script:UpdateSignerThumbprint }
        if (-not [string]::IsNullOrWhiteSpace($pin)) {
            $signer = $auth.SignerCertificate
            if ($null -eq $signer) { throw "Downloaded package has no signer certificate." }
            $actualThumb = ([string]$signer.Thumbprint).Trim().ToUpperInvariant()
            if ($actualThumb -ne $pin.Trim().ToUpperInvariant()) { throw "Downloaded package signer thumbprint does not match the pinned publisher certificate." }
        }

        if (Test-Path -LiteralPath $finalPath) { Remove-Item -LiteralPath $finalPath -Force -ErrorAction SilentlyContinue }
        Move-Item -LiteralPath $partPath -Destination $finalPath -Force -ErrorAction Stop
        $partPath = ""
        $result.Success = $true
        $result.FilePath = $finalPath
        $result.Version = $check.Version
        $result.Sha256 = $check.Sha256
        $result.Size = $check.Size
        $result.Manifest = $Manifest
        $result.Message = "Signed update v$($check.Version) downloaded and verified."
    } catch {
        $result.Success = $false
        $result.Message = "Update download failed: $($_.Exception.Message)"
        $result.Error = [string]$_.Exception.Message
    } finally {
        if ($partPath -and (Test-Path -LiteralPath $partPath)) {
            Remove-Item -LiteralPath $partPath -Force -ErrorAction SilentlyContinue
        }
    }
    return [PSCustomObject]$result
}

function Start-UpdateInstaller {
    param([string]$FilePath)
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        throw "Update installer file was not found."
    }
    return (Start-Process -FilePath $FilePath -PassThru)
}

function Get-AboutText {
    param([string]$Version = $script:AppVersion)
    $isAdmin = Test-IsAdministrator
    if ($isAdmin) {
        $mode = "Administrator"
    } elseif (Test-UsePrivilegeHelper) {
        $mode = "Least privilege (narrow privileged helper on demand)"
    } else {
        $mode = "Standard user (helper not active - restart via Launch_SecureVault.bat)"
    }
    $helperText = if (Test-PrivilegeHelperAvailable) { Get-PrivilegeHelperPath } else { "not found" }
    $lines = @(
        "$($script:AppName) v$Version",
        "Build date: $($script:AppBuildDate)",
        "Publisher: $($script:AppPublisher)",
        "Developer: $($script:AppDeveloper)",
        "",
        "Privilege mode: $mode",
        "Privilege helper: $helperText",
        "",
        "Encrypted Offline Vault - 5-Layer Anti-Ransomware - Windows VHD + BitLocker",
        "",
        "Release notes:",
        (Get-ReleaseNotes -Version $Version)
    )
    return ($lines -join "`r`n")
}

function Show-AboutDialog {
    if ($script:SilentMode) {
        return (Get-AboutText)
    }
    if (-not (Get-Variable -Name form -Scope Script -ErrorAction SilentlyContinue) -or $null -eq $script:form) {
        Show-MessageBox (Get-AboutText) "About SecureVault Backup" | Out-Null
        return
    }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "About SecureVault Backup"
    $dlg.ClientSize = New-Object System.Drawing.Size(660, 590)
    $dlg.StartPosition = "CenterParent"
    $dlg.FormBorderStyle = "FixedDialog"
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.BackColor = [System.Drawing.Color]::FromArgb(25, 29, 45)
    $dlg.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $dlg.Font = New-Object System.Drawing.Font("Segoe UI", 9)

    $lblHead = New-Object System.Windows.Forms.Label
    $lblHead.Text = "$($script:AppName) v$($script:AppVersion)"
    $lblHead.Location = New-Object System.Drawing.Point(18, 14)
    $lblHead.Size = New-Object System.Drawing.Size(620, 26)
    $lblHead.ForeColor = [System.Drawing.Color]::FromArgb(0, 200, 160)
    $lblHead.Font = New-Object System.Drawing.Font("Segoe UI", 13, [System.Drawing.FontStyle]::Bold)
    $dlg.Controls.Add($lblHead)

    $lblMeta = New-Object System.Windows.Forms.Label
    $modeLabel = if (Test-IsAdministrator) { "Administrator" } elseif (Test-UsePrivilegeHelper) { "Least privilege (helper on demand)" } else { "Standard user" }
    $lblMeta.Text = "Build $($script:AppBuildDate)  |  $($script:AppPublisher)  |  Developer: $($script:AppDeveloper)`r`nPrivilege mode: $modeLabel"
    $lblMeta.Location = New-Object System.Drawing.Point(18, 44)
    $lblMeta.Size = New-Object System.Drawing.Size(620, 38)
    $lblMeta.ForeColor = [System.Drawing.Color]::FromArgb(139, 149, 184)
    $dlg.Controls.Add($lblMeta)

    $lblNotes = New-Object System.Windows.Forms.Label
    $lblNotes.Text = "Release notes"
    $lblNotes.Location = New-Object System.Drawing.Point(18, 88)
    $lblNotes.Size = New-Object System.Drawing.Size(200, 18)
    $lblNotes.ForeColor = [System.Drawing.Color]::FromArgb(0, 200, 160)
    $lblNotes.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $dlg.Controls.Add($lblNotes)

    $txtNotes = New-Object System.Windows.Forms.TextBox
    $txtNotes.Multiline = $true
    $txtNotes.ReadOnly = $true
    $txtNotes.ScrollBars = "Vertical"
    $txtNotes.Location = New-Object System.Drawing.Point(18, 110)
    $txtNotes.Size = New-Object System.Drawing.Size(620, 330)
    $txtNotes.BackColor = [System.Drawing.Color]::FromArgb(30, 35, 55)
    $txtNotes.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $txtNotes.Font = New-Object System.Drawing.Font("Consolas", 8.5)
    $txtNotes.Text = Get-ReleaseNotes -Version $script:AppVersion
    $dlg.Controls.Add($txtNotes)

    $lblUpdate = New-Object System.Windows.Forms.Label
    $lblUpdate.Text = "Updates are verified with a pinned RSA signature, SHA-256 and Authenticode."
    $lblUpdate.Location = New-Object System.Drawing.Point(18, 450)
    $lblUpdate.Size = New-Object System.Drawing.Size(620, 34)
    $lblUpdate.ForeColor = [System.Drawing.Color]::FromArgb(139, 149, 184)
    $dlg.Controls.Add($lblUpdate)

    $btnCheck = New-Object System.Windows.Forms.Button
    $btnCheck.Text = "Check for Updates"
    $btnCheck.Location = New-Object System.Drawing.Point(18, 496)
    $btnCheck.Size = New-Object System.Drawing.Size(150, 32)
    $btnCheck.BackColor = [System.Drawing.Color]::FromArgb(0, 200, 160)
    $btnCheck.ForeColor = [System.Drawing.Color]::FromArgb(15, 17, 26)
    $btnCheck.FlatStyle = "Flat"
    $btnCheck.FlatAppearance.BorderSize = 0
    $btnCheck.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 9, [System.Drawing.FontStyle]::Bold)
    $dlg.Controls.Add($btnCheck)

    $btnDownload = New-Object System.Windows.Forms.Button
    $btnDownload.Text = "Download Update"
    $btnDownload.Location = New-Object System.Drawing.Point(178, 496)
    $btnDownload.Size = New-Object System.Drawing.Size(150, 32)
    $btnDownload.BackColor = [System.Drawing.Color]::FromArgb(52, 60, 92)
    $btnDownload.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $btnDownload.FlatStyle = "Flat"
    $btnDownload.FlatAppearance.BorderSize = 0
    $btnDownload.Enabled = $false
    $dlg.Controls.Add($btnDownload)

    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text = "Close"
    $btnClose.Location = New-Object System.Drawing.Point(562, 496)
    $btnClose.Size = New-Object System.Drawing.Size(76, 32)
    $btnClose.BackColor = [System.Drawing.Color]::FromArgb(52, 60, 92)
    $btnClose.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $btnClose.FlatStyle = "Flat"
    $btnClose.FlatAppearance.BorderSize = 0
    $btnClose.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.CancelButton = $btnClose
    $dlg.Controls.Add($btnClose)

    $btnCheck.Add_Click({
        $btnCheck.Enabled = $false
        $btnDownload.Enabled = $false
        $lblUpdate.Text = "Checking signed update manifest..."
        [System.Windows.Forms.Application]::DoEvents()
        try {
            $chk = Check-ForUpdates
            $script:LastUpdateCheck = $chk
            if ($chk.Success -and $chk.UpdateAvailable) {
                $lblUpdate.Text = "Update v$($chk.LatestVersion) is available (current v$($script:AppVersion)). " + [string]$chk.Notes
                $btnDownload.Enabled = $true
            } elseif ($chk.Success) {
                $lblUpdate.Text = [string]$chk.Message
            } else {
                $lblUpdate.Text = [string]$chk.Message
            }
        } catch {
            $lblUpdate.Text = "Update check failed: $_"
        } finally {
            $btnCheck.Enabled = $true
        }
    })

    $btnDownload.Add_Click({
        $chk = $script:LastUpdateCheck
        if ($null -eq $chk -or -not [bool]$chk.UpdateAvailable) {
            $lblUpdate.Text = "Check for updates first."
            return
        }
        $btnCheck.Enabled = $false
        $btnDownload.Enabled = $false
        $lblUpdate.Text = "Downloading and verifying signed update..."
        [System.Windows.Forms.Application]::DoEvents()
        try {
            $res = Invoke-SignedUpdateDownload -Manifest $chk.Manifest -DestinationDir $script:UpdateDownloadDir
            if ($res.Success) {
                $lblUpdate.Text = "Verified update saved: $($res.FilePath)"
                $ans = Show-MessageBox ("Signed update verified and saved to:`r`n$($res.FilePath)`r`n`r`nRun the installer now?") `
                    "Update Ready" ([System.Windows.Forms.MessageBoxButtons]::YesNo) ([System.Windows.Forms.MessageBoxIcon]::Question)
                if ($ans -eq [System.Windows.Forms.DialogResult]::Yes) {
                    try { Start-UpdateInstaller -FilePath $res.FilePath | Out-Null } catch { $lblUpdate.Text = "Could not start installer: $_" }
                }
            } else {
                $lblUpdate.Text = [string]$res.Message
            }
        } catch {
            $lblUpdate.Text = "Update download failed: $_"
        } finally {
            $btnCheck.Enabled = $true
        }
    })

    $dlg.Add_Shown({ $dlg.ActiveControl = $null })
    $dlg.ShowDialog() | Out-Null
    $dlg.Dispose()
}

# ============================================================================
#  ADV-09: NARROW PRIVILEGED HELPER BRIDGE (least privilege GUI)
# ============================================================================
function Get-PrivilegeHelperPath {
    if (-not [string]::IsNullOrWhiteSpace([string]$script:PrivilegeHelperPath)) {
        return [string]$script:PrivilegeHelperPath
    }
    $base = $PSScriptRoot
    if ([string]::IsNullOrWhiteSpace($base)) {
        $cmd = Get-Variable -Name MyInvocation -ErrorAction SilentlyContinue
        if ($cmd -and $cmd.Value -and $cmd.Value.MyCommand -and $cmd.Value.MyCommand.Path) {
            $base = Split-Path -Parent $cmd.Value.MyCommand.Path
        }
    }
    if ([string]::IsNullOrWhiteSpace($base)) { return "SecureVault.Helper.ps1" }
    return (Join-Path $base "SecureVault.Helper.ps1")
}

function Test-PrivilegeHelperAvailable {
    try {
        $p = Get-PrivilegeHelperPath
        return (-not [string]::IsNullOrWhiteSpace($p) -and (Test-Path -LiteralPath $p -PathType Leaf))
    } catch {
        return $false
    }
}

function Test-UsePrivilegeHelper {
    return ([bool]$script:PrivilegeSeparation -and (Test-PrivilegeHelperAvailable))
}

function Get-HelperAllowedOperations {
    return @(
        "Ping", "Diskpart", "ReadOnly", "BitLockerStatus", "BitLockerEnable",
        "BitLockerUnlock", "BitLockerLock", "BitLockerRecoveryKey",
        "BitLockerChangePassword", "BitLockerSmartcardAdd", "BitLockerSmartcardRemove",
        "ShadowCopy", "CfaEnable", "CfaAllowAttrib",
        "WormSet", "ScheduleRegister", "ScheduleUnregister", "ScheduleStart"
    )
}

function Invoke-HelperProcess {
    param(
        [string]$RequestPath,
        [string]$ResponsePath,
        [string]$HelperPath
    )
    $psExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    if (-not (Test-Path -LiteralPath $psExe)) { $psExe = "powershell.exe" }
    $argLine = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -RequestPath "{1}" -ResponsePath "{2}"' -f $HelperPath, $RequestPath, $ResponsePath
    if (Test-IsAdministrator) {
        $proc = Start-Process -FilePath $psExe -ArgumentList $argLine -PassThru -Wait -WindowStyle Hidden -ErrorAction Stop
        return [int]$proc.ExitCode
    }
    $proc = Start-Process -FilePath $psExe -ArgumentList $argLine -Verb RunAs -PassThru -Wait -WindowStyle Hidden -ErrorAction Stop
    return [int]$proc.ExitCode
}

function Invoke-PrivilegedHelper {
    param(
        [Parameter(Mandatory = $true)][string]$Operation,
        $Arguments = @{},
        [string]$HelperPath = ""
    )
    $res = [ordered]@{ Success = $false; Data = $null; Error = "" }
    if ([string]::IsNullOrWhiteSpace($Operation) -or ((Get-HelperAllowedOperations) -notcontains $Operation)) {
        $res.Error = "Operation is not allowed: $Operation"
        return [PSCustomObject]$res
    }
    if (-not [bool]$script:PrivilegeSeparation) {
        $res.Error = "Privilege separation is not enabled."
        return [PSCustomObject]$res
    }
    $helper = if (-not [string]::IsNullOrWhiteSpace($HelperPath)) { $HelperPath } else { Get-PrivilegeHelperPath }
    if (-not (Test-Path -LiteralPath $helper -PathType Leaf)) {
        $res.Error = "Privilege helper script was not found: $helper"
        return [PSCustomObject]$res
    }
    if ($null -eq $Arguments) { $Arguments = @{} }

    $baseDir = Join-Path $env:LOCALAPPDATA "SecureVaultTool\helper"
    $reqPath = ""
    $respPath = ""
    try {
        if (-not (Test-Path -LiteralPath $baseDir)) { New-Item -ItemType Directory -Path $baseDir -Force | Out-Null }
        $id = [guid]::NewGuid().ToString("N")
        $reqPath = Join-Path $baseDir ("req_" + $id + ".json")
        $respPath = Join-Path $baseDir ("resp_" + $id + ".json")
        $request = [ordered]@{
            Format    = "SecureVaultHelper/1"
            Operation = $Operation
            Arguments = $Arguments
        }
        $json = $request | ConvertTo-Json -Depth 8 -Compress
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($reqPath, $json, $utf8)

        $exitCode = Invoke-HelperProcess -RequestPath $reqPath -ResponsePath $respPath -HelperPath $helper
        if (-not (Test-Path -LiteralPath $respPath -PathType Leaf)) {
            $res.Error = "Privileged helper did not return a response (exit code $exitCode)."
            return [PSCustomObject]$res
        }
        $raw = [System.IO.File]::ReadAllText($respPath, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($raw)) {
            $res.Error = "Privileged helper returned an empty response."
            return [PSCustomObject]$res
        }
        $parsed = $raw | ConvertFrom-Json
        $res.Success = [bool](Get-AppProperty $parsed "Success" $false)
        $res.Data = Get-AppProperty $parsed "Data" $null
        $res.Error = [string](Get-AppProperty $parsed "Error" "")
    } catch {
        $res.Success = $false
        $res.Data = $null
        $res.Error = "Privileged helper failed: $($_.Exception.Message)"
    } finally {
        if ($reqPath -and (Test-Path -LiteralPath $reqPath)) { Remove-Item -LiteralPath $reqPath -Force -ErrorAction SilentlyContinue }
        if ($respPath -and (Test-Path -LiteralPath $respPath)) { Remove-Item -LiteralPath $respPath -Force -ErrorAction SilentlyContinue }
    }
    return [PSCustomObject]$res
}

function Get-VaultBitLockerVolumeState {
    param([string]$MountPoint, [switch]$IncludeRecoveryKey)
    if (Test-UsePrivilegeHelper) {
        $r = Invoke-PrivilegedHelper -Operation "BitLockerStatus" -Arguments @{
            MountPoint = $MountPoint
            IncludeRecoveryKey = [bool]$IncludeRecoveryKey
        }
        if (-not $r.Success) { throw [string]$r.Error }
        $d = $r.Data
        $protectors = @()
        foreach ($p in @(Get-AppProperty $d "KeyProtector" @())) {
            if ($null -eq $p) { continue }
            $protObj = [ordered]@{
                KeyProtectorId   = [string](Get-AppProperty $p "KeyProtectorId" "")
                KeyProtectorType = [string](Get-AppProperty $p "KeyProtectorType" "")
                Thumbprint       = [string](Get-AppProperty $p "Thumbprint" "")
            }
            if ($IncludeRecoveryKey) {
                $protObj["RecoveryPassword"] = [string](Get-AppProperty $p "RecoveryPassword" "")
            }
            $protectors += [PSCustomObject]$protObj
        }
        return [PSCustomObject]@{
            MountPoint           = [string](Get-AppProperty $d "MountPoint" $MountPoint)
            ProtectionStatus     = [string](Get-AppProperty $d "ProtectionStatus" "")
            LockStatus           = [string](Get-AppProperty $d "LockStatus" "")
            EncryptionMethod     = [string](Get-AppProperty $d "EncryptionMethod" "")
            VolumeStatus         = [string](Get-AppProperty $d "VolumeStatus" "")
            EncryptionPercentage = (Get-AppProperty $d "EncryptionPercentage" 0)
            KeyProtector         = @($protectors)
        }
    }
    return (Get-BitLockerVolume -MountPoint $MountPoint -ErrorAction Stop)
}

function Invoke-VaultBitLockerUnlock {
    param([string]$DriveLetter, [string]$Password)
    $letter = $DriveLetter.Trim().TrimEnd(':').ToUpperInvariant()
    if (Test-UsePrivilegeHelper) {
        $r = Invoke-PrivilegedHelper -Operation "BitLockerUnlock" -Arguments @{
            DriveLetter = $letter
            Password    = $Password
        }
        return [PSCustomObject]@{ Success = [bool]$r.Success; Error = [string]$r.Error }
    }
    try {
        $sec = ConvertTo-SecureString $Password -AsPlainText -Force
        Unlock-BitLocker -MountPoint "${letter}:" -Password $sec -ErrorAction Stop | Out-Null
        return [PSCustomObject]@{ Success = $true; Error = "" }
    } catch {
        return [PSCustomObject]@{ Success = $false; Error = [string]$_.Exception.Message }
    }
}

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
    if (Test-UsePrivilegeHelper) {
        $hr = Invoke-PrivilegedHelper -Operation "Diskpart" -Arguments @{ ScriptText = $ScriptText }
        if (-not $hr.Success) {
            return [PSCustomObject]@{ ExitCode = -1; Output = [string]$hr.Error }
        }
        $code = [int](Get-AppProperty $hr.Data "ExitCode" -1)
        $out  = [string](Get-AppProperty $hr.Data "Output" "")
        return [PSCustomObject]@{ ExitCode = $code; Output = $out }
    }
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

# ─── HELPER: Is the drive letter assigned to the (possibly BitLocker-locked) volume? ──
# Test-Path returns false for a BitLocker-locked volume even though Windows has
# already assigned the drive letter to the partition. Check the partition/volume
# mapping so mounting an encrypted vault does not fail before the unlock step.
function Test-VaultVolumeAssigned {
    param(
        [string]$DriveLetter,
        [string]$VhdPath = ""
    )
    if ([string]::IsNullOrWhiteSpace($DriveLetter)) { return $false }
    $DriveLetter = $DriveLetter.Trim().TrimEnd(':').ToUpperInvariant()
    if (Test-Path -LiteralPath "${DriveLetter}:\") { return $true }
    try {
        $part = Get-Partition -DriveLetter $DriveLetter -ErrorAction Stop | Select-Object -First 1
        if ($part) {
            if (-not [string]::IsNullOrWhiteSpace($VhdPath)) {
                try {
                    $disk  = Get-Disk -Number $part.DiskNumber -ErrorAction Stop
                    $loc   = ([string]$disk.Location -replace '^\\\\\?\\', '').TrimEnd('\')
                    $target = [System.IO.Path]::GetFullPath($VhdPath).TrimEnd('\')
                    if ($loc -and ($loc -ine $target)) { return $false }
                    if (-not $loc) { return $false }
                } catch { return $true }
            }
            return $true
        }
    } catch { }
    if (-not [string]::IsNullOrWhiteSpace($VhdPath)) {
        if ((Test-VaultDiskAttached -VhdPath $VhdPath) -ne $true) { return $false }
    }
    try {
        if (Get-Volume -DriveLetter $DriveLetter -ErrorAction Stop) { return $true }
    } catch { }
    return $false
}

# ─── HELPER: Wait until the filesystem path (e.g. W:\) is accessible ─────────
function Wait-VaultDrivePath {
    param(
        [string]$DriveLetter,
        [int]$TimeoutSeconds = 15
    )
    if ([string]::IsNullOrWhiteSpace($DriveLetter)) { return $false }
    $loops = [Math]::Max($TimeoutSeconds * 2, 1)
    for ($i = 0; $i -lt $loops; $i++) {
        if (Test-Path -LiteralPath "${DriveLetter}:\") { return $true }
        Start-Sleep -Milliseconds 500
    }
    return (Test-Path -LiteralPath "${DriveLetter}:\")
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

    $skipAttach = $false
    $skipAssign = $false
    $conflictLetter = ''
    try {
        $targetPath = [System.IO.Path]::GetFullPath($VhdPath).TrimEnd('\')
        $vd = @(Get-Disk -ErrorAction Stop | Where-Object {
                    $l = ([string]$_.Location -replace '^\\\\\?\\', '').TrimEnd('\')
                    $l -and ($l -ieq $targetPath)
              }) | Select-Object -First 1
        if ($vd) {
            $skipAttach = $true
            Write-Log "VHD is already attached (Disk $($vd.Number)) — skipping attach." "WARN"
            $existingPart = @(Get-Partition -DiskNumber $vd.Number -ErrorAction SilentlyContinue |
                              Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_.DriveLetter) }) |
                            Select-Object -First 1
            if ($existingPart) {
                $existingLetter = ([string]$existingPart.DriveLetter).Trim().TrimEnd(':')
                if ($existingLetter -ieq $DriveLetter) {
                    $skipAssign = $true
                    Write-Log "Drive letter ${DriveLetter}: already assigned to the vault — skipping assign." "WARN"
                } else {
                    $conflictLetter = $existingLetter
                }
            }
        }
    } catch { }

    if ($conflictLetter) {
        throw "Vault is already attached as drive ${conflictLetter}: but SecureVault is configured to use ${DriveLetter}:.`n`nClick LOCK VAULT to detach the vault, or select drive ${conflictLetter}: and try again."
    }

    # ── Step 1: Attach vdisk (tolerate "already attached") ──────────────────
    if (-not $skipAttach) {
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
    }

    # ── Step 2: Assign drive letter (tolerate "already assigned") ───────────
    if (-not $skipAssign) {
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
    }

    # Make sure the drive letter is actually assigned to the volume. A BitLocker-
    # locked volume has a valid partition + letter but Test-Path is false until
    # the unlock step runs, so check partition/volume assignment rather than only
    # the filesystem path.
    $assigned = $false
    for ($i = 0; $i -lt 20; $i++) {
        if (Test-VaultVolumeAssigned -DriveLetter $DriveLetter -VhdPath $VhdPath) { $assigned = $true; break }
        Start-Sleep -Milliseconds 500
    }
    if (-not $assigned) {
        throw "Vault was attached but drive ${DriveLetter}: did not appear. The drive letter may be in use by another volume."
    }

    if (Test-Path -LiteralPath "${DriveLetter}:\") {
        Write-Log "VHD mounted as ${DriveLetter}:\" "OK"
        Start-Sleep -Seconds 2
        # Vault health check (background — non-blocking)
        try { Test-VaultHealth -DriveLetter $DriveLetter | Out-Null } catch { }
    } else {
        Write-Log "Vault volume assigned to ${DriveLetter}: — filesystem not accessible yet (BitLocker may be locked); unlock step continues." "INFO"
    }
}

# ─── CORE: Dismount VHD vault ────────────────────────────────────────────────
function Dismount-VaultVHD {
    param([string]$VhdPath, [string]$DriveLetter = "", [switch]$SkipHashUpdate)

    # Already offline? Then there is nothing to detach (keeps repeat clicks safe).
    $diskAttached = Test-VaultDiskAttached -VhdPath $VhdPath
    $letterMounted = if ($DriveLetter) { Test-Path "${DriveLetter}:\" } else { $false }
    if (($diskAttached -eq $false) -and -not $letterMounted) {
        Write-Log "Vault is already offline — nothing to detach." "INFO"
        return
    }

    Write-Log "Locking and dismounting vault..."

    # Step 0 - Lock BitLocker BEFORE detaching so the drive re-locks on next attach
    if ($DriveLetter) {
      if (Test-UsePrivilegeHelper) {
        try {
            $lr = Invoke-PrivilegedHelper -Operation "BitLockerLock" -Arguments @{ DriveLetter = $DriveLetter }
            if ($lr.Success) {
                $action = [string](Get-AppProperty $lr.Data "Action" "Locked")
                $lmsg = [string](Get-AppProperty $lr.Data "Message" "BitLocker lock completed.")
                $lvl = if ($action -eq "Locked") { "OK" } else { "INFO" }
                Write-Log $lmsg $lvl
            } else {
                Write-Log "Could not lock BitLocker before dismount (will still detach): $($lr.Error)" "WARN"
            }
        } catch {
            Write-Log "Could not lock BitLocker before dismount (will still detach): $_" "WARN"
        }
      } else {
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
    }

    # Step 1 - Detach the VHD, retrying briefly if Windows is still releasing it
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
    if (-not $SkipHashUpdate) { try { Save-VhdHash -VhdPath $VhdPath } catch { } }
}

# ─── CORE: Resize an offline existing VHD vault ──────────────────────────────
function Get-VaultVHDCurrentSizeMB {
    param([string]$VhdPath)
    if ([string]::IsNullOrWhiteSpace($VhdPath)) { return [int64]0 }
    try {
        $item = Get-Item -LiteralPath $VhdPath -Force -ErrorAction Stop
        if ($item.PSIsContainer) { return [int64]0 }
        return [int64][Math]::Floor(([double]$item.Length / 1MB))
    } catch {
        return [int64]0
    }
}

function Test-VaultResizeRequest {
    param(
        [string]$VhdPath,
        [int]$TargetSizeMB,
        [switch]$SkipDiskSpaceCheck
    )
    $bufferMB = [int64]256
    $res = [ordered]@{
        Ok           = $false
        Error        = ""
        CurrentMB    = [int64]0
        TargetMB     = [int64]$TargetSizeMB
        AdditionalMB = [int64]0
        FreeMB       = [int64]0
        BufferMB     = $bufferMB
    }
    if ([string]::IsNullOrWhiteSpace($VhdPath)) {
        $res.Error = "No vault file path specified."
        return [PSCustomObject]$res
    }
    if ($VhdPath -match '["\r\n]') {
        $res.Error = "Vault path contains characters that are not allowed."
        return [PSCustomObject]$res
    }
    if ($VhdPath -notmatch '\.vhd$') {
        $res.Error = "Vault file must use the .vhd extension."
        return [PSCustomObject]$res
    }
    if (-not (Test-Path -LiteralPath $VhdPath -PathType Leaf)) {
        $res.Error = "Vault file was not found: $VhdPath"
        return [PSCustomObject]$res
    }
    if ($TargetSizeMB -lt 1) {
        $res.Error = "Enter a new vault size in MB."
        return [PSCustomObject]$res
    }
    if ($TargetSizeMB -gt 2097152) {
        $res.Error = "Vault size cannot exceed 2097152 MB (2 TB)."
        return [PSCustomObject]$res
    }
    $current = Get-VaultVHDCurrentSizeMB -VhdPath $VhdPath
    $res.CurrentMB = $current
    if ($current -lt 1) {
        $res.Error = "Could not determine the current vault size."
        return [PSCustomObject]$res
    }
    if ($TargetSizeMB -le $current) {
        $res.Error = "New size must be larger than the current size ($current MB)."
        return [PSCustomObject]$res
    }
    $additional = [int64]$TargetSizeMB - $current
    $res.AdditionalMB = $additional
    if ($SkipDiskSpaceCheck) {
        $res.Ok = $true
        return [PSCustomObject]$res
    }
    try {
        $drive = Split-Path -Qualifier $VhdPath
        $driveInfo = [System.IO.DriveInfo]::new($drive)
        $res.FreeMB = [int64][Math]::Floor(([double]$driveInfo.AvailableFreeSpace / 1MB))
    } catch {
        $res.Error = "Could not check free disk space for ${VhdPath}: $($_.Exception.Message)"
        return [PSCustomObject]$res
    }
    $required = $additional + $bufferMB
    if ($res.FreeMB -lt $required) {
        $res.Error = "Insufficient disk space to grow the vault. Need $required MB free (including $bufferMB MB safety buffer); only $($res.FreeMB) MB available on $(Split-Path -Qualifier $VhdPath)."
        return [PSCustomObject]$res
    }
    $res.Ok = $true
    return [PSCustomObject]$res
}

function Resize-VaultVHD {
    param(
        [Parameter(Mandatory = $true)][string]$VhdPath,
        [Parameter(Mandatory = $true)][int]$TargetSizeMB,
        [string]$DriveLetter = ""
    )
    if ([string]::IsNullOrWhiteSpace($DriveLetter)) {
        throw "No temporary drive letter was selected for resizing the vault."
    }
    $letter = $DriveLetter.Trim().TrimEnd(':').ToUpperInvariant()
    if ($letter -notmatch '^[A-Z]$') {
        throw "Invalid drive letter '$DriveLetter'. Choose a single drive letter (for example W)."
    }

    $plan = Test-VaultResizeRequest -VhdPath $VhdPath -TargetSizeMB $TargetSizeMB
    if (-not $plan.Ok) { throw $plan.Error }

    if (Get-Command Test-VaultDiskAttached -ErrorAction SilentlyContinue) {
        $attached = Test-VaultDiskAttached -VhdPath $VhdPath
        if ($attached -eq $true) {
            throw "The vault disk is still attached. Lock the vault and close any program using it before resizing."
        }
    }
    if (Get-Command Test-DriveLetterInUse -ErrorAction SilentlyContinue) {
        if (Test-DriveLetterInUse -DriveLetter $letter) {
            throw "Drive letter ${letter}: is already in use. Choose a free Mount Letter before resizing the vault."
        }
    }

    # Extra offline guard: succeed only if no other handle (including an attached
    # VHD held by the Virtual Disk service) has the file open.
    $probe = $null
    try {
        $probe = [System.IO.File]::Open($VhdPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
    } catch {
        throw "The vault file is in use or still attached. Lock the vault and close any program using it before resizing. ($($_.Exception.Message))"
    } finally {
        if ($probe) { $probe.Dispose() }
    }

    $previousMB = [int64]$plan.CurrentMB
    $wasReadOnly = $false
    try { $wasReadOnly = [bool](Get-Item -LiteralPath $VhdPath -Force -ErrorAction Stop).IsReadOnly } catch { }
    $success = $false
    $errorMessage = ""
    $attachedForExtend = $false
    $readOnlyRestoreFailed = $false
    $vhdTouched = $false

    try {
        if (-not (Set-VaultReadOnly -VhdPath $VhdPath -ReadOnly $false)) {
            throw "Could not clear the READ-ONLY attribute on the vault file."
        }

        $vhdTouched = $true
        $dpExpand = @"
select vdisk file="$VhdPath"
expand vdisk maximum=$TargetSizeMB
exit
"@
        $rExpand = Invoke-DiskpartScript -ScriptText $dpExpand
        $outExpand = [string]$rExpand.Output
        if ($rExpand.ExitCode -ne 0 -or $outExpand -match 'Virtual Disk Service error|DiskPart has encountered an error|not enough space|failed') {
            throw "Could not expand the detached VHD: $outExpand"
        }
        $afterMB = Get-VaultVHDCurrentSizeMB -VhdPath $VhdPath
        if ($afterMB -lt $TargetSizeMB) {
            throw "VHD expansion did not reach the requested size ($afterMB MB of $TargetSizeMB MB)."
        }

        $attachedForExtend = $true
        Mount-VaultVHD -VhdPath $VhdPath -DriveLetter $letter
        $unlocked = Unlock-VaultBitLocker -DriveLetter $letter
        if (-not $unlocked) {
            throw "Could not unlock the vault for resizing. The VHD file is expanded, but its partition was not extended. Retry with a slightly larger target size (for example $($TargetSizeMB + 1) MB) after confirming the password or recovery key, or extend the partition in Disk Management."
        }
        if (-not (Wait-VaultDrivePath -DriveLetter $letter -TimeoutSeconds 20)) {
            throw "Drive ${letter}: did not become accessible after unlocking the expanded vault."
        }

        $dpExtend = @"
select vdisk file="$VhdPath"
select partition 1
extend
exit
"@
        $rExtend = Invoke-DiskpartScript -ScriptText $dpExtend
        $outExtend = [string]$rExtend.Output
        if ($rExtend.ExitCode -ne 0 -or $outExtend -match 'Virtual Disk Service error|DiskPart has encountered an error|failed') {
            throw "Could not extend the vault partition: $outExtend"
        }

        Dismount-VaultVHD -VhdPath $VhdPath -DriveLetter $letter -SkipHashUpdate
        $attachedForExtend = $false
        $success = $true
    } catch {
        $errorMessage = $_.Exception.Message
    } finally {
        if ($attachedForExtend) {
            try {
                Dismount-VaultVHD -VhdPath $VhdPath -DriveLetter $letter -SkipHashUpdate
                $attachedForExtend = $false
            } catch {
                try {
                    $cleanupScript = "select vdisk file=`"$VhdPath`"`ndetach vdisk`nexit`n"
                    $null = Invoke-DiskpartScript -ScriptText $cleanupScript
                } catch { }
            }
        }
        if ($wasReadOnly) {
            try {
                if (-not (Set-VaultReadOnly -VhdPath $VhdPath -ReadOnly $true)) { $readOnlyRestoreFailed = $true }
            } catch {
                $readOnlyRestoreFailed = $true
            }
        }
        if ($vhdTouched) {
            try { Save-VhdHash -VhdPath $VhdPath } catch { }
        }
        if (-not $success -and [string]::IsNullOrWhiteSpace($errorMessage)) {
            $errorMessage = "Vault resize failed."
        }
    }

    if (-not $success) {
        if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
            try {
                Write-AuditEvent -Event "Resize" -Result "FAIL" -Details "Vault resize failed for ${VhdPath} (${previousMB} MB -> ${TargetSizeMB} MB): $errorMessage" | Out-Null
            } catch { }
        }
        throw $errorMessage
    }

    $warning = ""
    if ($readOnlyRestoreFailed) {
        $warning = "The vault was resized, but the READ-ONLY attribute could not be restored. Lock the vault again or set the file read-only manually."
    }
    if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
        try {
            $auditResult = if ($readOnlyRestoreFailed) { "WARN" } else { "OK" }
            $auditDetails = "Vault resized: ${VhdPath} (${previousMB} MB -> ${TargetSizeMB} MB, drive ${letter}:)"
            if ($readOnlyRestoreFailed) { $auditDetails += "; READ-ONLY attribute restore failed" }
            Write-AuditEvent -Event "Resize" -Result $auditResult -Details $auditDetails | Out-Null
        } catch { }
    }
    return [PSCustomObject]@{
        Success     = $true
        VhdPath     = $VhdPath
        PreviousMB  = $previousMB
        NewMB       = [int64]$TargetSizeMB
        DriveLetter = $letter
        Warning     = $warning
    }
}

# ─── CORE: Encrypt VHD with BitLocker ────────────────────────────────────────
function Enable-VaultBitLocker {
    param(
        [string]$DriveLetter,
        [string]$Password
    )

    if (Test-UsePrivilegeHelper) {
        Write-Log "Enabling BitLocker encryption on ${DriveLetter}: via privileged helper ..."
        $hr = Invoke-PrivilegedHelper -Operation "BitLockerEnable" -Arguments @{
            DriveLetter = $DriveLetter
            Password    = $Password
        }
        if ($hr.Success) {
            foreach ($m in @(Get-AppProperty $hr.Data "Messages" @())) { Write-Log ([string]$m) "OK" }
            foreach ($w in @(Get-AppProperty $hr.Data "Warnings" @())) { Write-Log ([string]$w) "WARN" }
            return $true
        }
        foreach ($m in @(Get-AppProperty $hr.Data "Messages" @())) { Write-Log ([string]$m) "OK" }
        foreach ($w in @(Get-AppProperty $hr.Data "Warnings" @())) { Write-Log ([string]$w) "WARN" }
        Write-Log "BitLocker failed: $($hr.Error) - vault created WITHOUT encryption. Enable BitLocker manually or recreate the vault." "WARN"
        return $false
    }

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
# ADV-10: GFS retention and bandwidth throttling helpers
function Get-VersionSnapshotTimestamp {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return $null }
    $m = [regex]::Match($Name, '^v(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})$')
    if (-not $m.Success) { return $null }
    try {
        return [datetime]::new(
            [int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value,
            [int]$m.Groups[4].Value, [int]$m.Groups[5].Value, [int]$m.Groups[6].Value,
            [System.DateTimeKind]::Local)
    } catch { return $null }
}

function Get-VersionSnapshotRetention {
    param(
        [string[]]$SnapshotNames = @(),
        [int]$KeepCount = 5,
        [bool]$GfsEnabled = $false,
        [int]$DailyCount = 7,
        [int]$WeeklyCount = 4,
        [int]$MonthlyCount = 12,
        [int]$YearlyCount = 3
    )
    if ($KeepCount -lt 1) { $KeepCount = 1 }
    if ($KeepCount -gt 20) { $KeepCount = 20 }
    if ($DailyCount -lt 0) { $DailyCount = 0 }
    if ($WeeklyCount -lt 0) { $WeeklyCount = 0 }
    if ($MonthlyCount -lt 0) { $MonthlyCount = 0 }
    if ($YearlyCount -lt 0) { $YearlyCount = 0 }

    $recognized = New-Object System.Collections.Generic.List[object]
    $unknown = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    foreach ($raw in @($SnapshotNames)) {
        $name = [string]$raw
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        if ($seen.ContainsKey($name)) { continue }
        $seen[$name] = $true
        $ts = Get-VersionSnapshotTimestamp -Name $name
        if ($null -eq $ts) { $unknown.Add($name) | Out-Null; continue }
        $recognized.Add([PSCustomObject]@{ Name = $name; Timestamp = $ts }) | Out-Null
    }
    $sorted = @($recognized.ToArray() | Sort-Object -Property @{ Expression = { $_.Timestamp }; Descending = $true }, @{ Expression = { $_.Name }; Descending = $true })

    $reasons = @{}
    foreach ($k in @($seen.Keys)) { $reasons[$k] = New-Object System.Collections.Generic.List[string] }
    $addReason = {
        param([string]$Name, [string]$Reason)
        if (-not $reasons.ContainsKey($Name)) { $reasons[$Name] = New-Object System.Collections.Generic.List[string] }
        if (-not $reasons[$Name].Contains($Reason)) { $reasons[$Name].Add($Reason) | Out-Null }
    }

    for ($i = 0; $i -lt $sorted.Count -and $i -lt $KeepCount; $i++) {
        & $addReason $sorted[$i].Name 'KeepLast'
    }

    if ($GfsEnabled) {
        $bucketDefs = @(
            @{ Count = $DailyCount;   Reason = 'Daily';   Selector = { param($d) $d.ToString('yyyy-MM-dd') } },
            @{ Count = $WeeklyCount;  Reason = 'Weekly';  Selector = { param($d)
                    $dow = [int]$d.DayOfWeek
                    $offset = if ($dow -eq 0) { 6 } else { $dow - 1 }
                    return $d.Date.AddDays(-$offset).ToString('yyyy-MM-dd') } },
            @{ Count = $MonthlyCount; Reason = 'Monthly'; Selector = { param($d) $d.ToString('yyyy-MM') } },
            @{ Count = $YearlyCount;  Reason = 'Yearly';  Selector = { param($d) $d.ToString('yyyy') } }
        )
        foreach ($def in $bucketDefs) {
            if ([int]$def.Count -le 0 -or $sorted.Count -eq 0) { continue }
            $picked = @{}
            $bucketCount = 0
            foreach ($item in $sorted) {
                $key = & $def.Selector $item.Timestamp
                if ($picked.ContainsKey($key)) { continue }
                $picked[$key] = $true
                & $addReason $item.Name $def.Reason
                $bucketCount++
                if ($bucketCount -ge [int]$def.Count) { break }
            }
        }
    }

    $keepNames = New-Object System.Collections.Generic.List[string]
    $deleteNames = New-Object System.Collections.Generic.List[string]
    $reasonMap = @{}
    foreach ($item in $sorted) {
        $r = @($reasons[$item.Name].ToArray())
        if ($r.Count -gt 0) {
            $keepNames.Add($item.Name) | Out-Null
            $reasonMap[$item.Name] = @($r)
        } else {
            $deleteNames.Add($item.Name) | Out-Null
        }
    }
    foreach ($u in @($unknown.ToArray())) {
        $keepNames.Add($u) | Out-Null
        $reasonMap[$u] = @('Unrecognized')
    }
    $keepArr = @($keepNames.ToArray() | Sort-Object)
    $deleteArr = @($deleteNames.ToArray() | Sort-Object)
    $summary = if ($GfsEnabled) {
        "GFS Daily=$DailyCount Weekly=$WeeklyCount Monthly=$MonthlyCount Yearly=$YearlyCount + last $KeepCount"
    } else { "Last $KeepCount copies" }
    return [PSCustomObject]@{
        Keep          = @($keepArr)
        Delete        = @($deleteArr)
        KeepReasons   = $reasonMap
        Unknown       = @($unknown.ToArray())
        GfsEnabled    = [bool]$GfsEnabled
        Summary       = $summary
        SnapshotCount = $sorted.Count
    }
}

function Get-GfsRetentionSummary {
    param(
        [bool]$GfsEnabled = $false,
        [int]$KeepCount = 5,
        [int]$DailyCount = 7,
        [int]$WeeklyCount = 4,
        [int]$MonthlyCount = 12,
        [int]$YearlyCount = 3
    )
    if (-not $GfsEnabled) { return "Keep last $KeepCount version snapshot(s)" }
    return "Keep last $KeepCount + GFS daily $DailyCount / weekly $WeeklyCount / monthly $MonthlyCount / yearly $YearlyCount"
}

function Get-RobocopyIpgMilliseconds {
    param([int]$LimitKBps = 0)
    if ($LimitKBps -le 0) { return 0 }
    $bytesPerSec = [double]$LimitKBps * 1024.0
    if ($bytesPerSec -le 0) { return 0 }
    # Robocopy /IPG is an inter-packet gap in milliseconds. A 64 KB packet is
    # assumed so the derived gap approximates the requested KB/s ceiling.
    $ms = [int][Math]::Ceiling((65536.0 / $bytesPerSec) * 1000.0)
    if ($ms -lt 1) { $ms = 1 }
    if ($ms -gt 60000) { $ms = 60000 }
    return $ms
}

function Copy-StreamWithThrottle {
    param(
        [Parameter(Mandatory = $true)][System.IO.Stream]$Source,
        [Parameter(Mandatory = $true)][System.IO.Stream]$Destination,
        [int]$LimitKBps = 0,
        [int]$BufferSize = 65536
    )
    if ($BufferSize -lt 1024) { $BufferSize = 1024 }
    if ($LimitKBps -le 0) {
        $Source.CopyTo($Destination, $BufferSize)
        return
    }
    $buffer = New-Object byte[] $BufferSize
    $bytesPerSec = [double]$LimitKBps * 1024.0
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $total = [int64]0
    while (($read = $Source.Read($buffer, 0, $buffer.Length)) -gt 0) {
        $Destination.Write($buffer, 0, $read)
        $total += $read
        $expectedMs = ([double]$total / $bytesPerSec) * 1000.0
        $waitMs = [int][Math]::Ceiling($expectedMs - $sw.Elapsed.TotalMilliseconds)
        if ($waitMs -gt 0) {
            if ($waitMs -gt 60000) { $waitMs = 60000 }
            Start-Sleep -Milliseconds $waitMs
        }
    }
}

function Copy-FileWithThrottle {
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $true)][string]$DestinationPath,
        [int]$LimitKBps = 0
    )
    if ($LimitKBps -le 0) {
        Copy-Item -LiteralPath $SourcePath -Destination $DestinationPath -Force -ErrorAction Stop
        return
    }
    $destDir = Split-Path -Parent $DestinationPath
    if ($destDir -and -not (Test-Path -LiteralPath $destDir)) {
        New-Item -ItemType Directory -Path $destDir -Force | Out-Null
    }
    $srcAttrs = $null
    $srcLastWriteUtc = $null
    $srcCreationUtc = $null
    try { $srcAttrs = [System.IO.File]::GetAttributes($SourcePath) } catch { $srcAttrs = $null }
    try {
        $srcInfo = Get-Item -LiteralPath $SourcePath -Force -ErrorAction Stop
        $srcLastWriteUtc = $srcInfo.LastWriteTimeUtc
        $srcCreationUtc = $srcInfo.CreationTimeUtc
    } catch { }
    if (Test-Path -LiteralPath $DestinationPath -PathType Leaf) {
        try {
            $dstAttrs = [System.IO.File]::GetAttributes($DestinationPath)
            if (($dstAttrs -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
                [System.IO.File]::SetAttributes($DestinationPath, ($dstAttrs -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
            }
        } catch { }
    }
    $src = $null; $dst = $null
    try {
        $src = [System.IO.File]::Open($SourcePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        $dst = [System.IO.File]::Open($DestinationPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        Copy-StreamWithThrottle -Source $src -Destination $dst -LimitKBps $LimitKBps
    } finally {
        if ($dst) { $dst.Dispose() }
        if ($src) { $src.Dispose() }
    }
    # Match Copy-Item metadata behavior (notably read-only vault copies and timestamps).
    if ($null -ne $srcLastWriteUtc) {
        try { [System.IO.File]::SetLastWriteTimeUtc($DestinationPath, [datetime]$srcLastWriteUtc) } catch { }
    }
    if ($null -ne $srcCreationUtc) {
        try { [System.IO.File]::SetCreationTimeUtc($DestinationPath, [datetime]$srcCreationUtc) } catch { }
    }
    if ($null -ne $srcAttrs) {
        try { [System.IO.File]::SetAttributes($DestinationPath, $srcAttrs) } catch { }
    }
}

function Get-BandwidthLimitFromConfig {
    param($Config)
    if ($null -eq $Config) { return 0 }
    $val = 0
    if ($Config -is [System.Collections.IDictionary]) {
        if ($Config.Contains('BandwidthLimitKBps') -and $null -ne $Config['BandwidthLimitKBps']) { $val = [int]$Config['BandwidthLimitKBps'] }
    } elseif (($Config.PSObject.Properties.Match('BandwidthLimitKBps')).Count -gt 0) {
        $val = [int]$Config.BandwidthLimitKBps
    }
    if ($val -lt 0) { $val = 0 }
    if ($val -gt 1048576) { $val = 1048576 }
    return $val
}

function Get-BandwidthLimitFromUI {
    if ($script:chkBandwidth -and $script:chkBandwidth.Checked -and $script:numBandwidth) {
        return [Math]::Min([Math]::Max([int]$script:numBandwidth.Value, 0), 1048576)
    }
    return 0
}

function Update-AdvancedScheduleOptionsUI {
    $gfsOn = [bool]($script:chkGfs -and $script:chkGfs.Checked)
    foreach ($n in @($script:numGfsDaily, $script:numGfsWeekly, $script:numGfsMonthly, $script:numGfsYearly)) {
        if ($null -ne $n) { $n.Enabled = $gfsOn }
    }
    if ($script:numBandwidth) {
        $script:numBandwidth.Enabled = [bool]($script:chkBandwidth -and $script:chkBandwidth.Checked)
    }
}

function Update-NotifyPanelState {
    $quietOn = [bool]($script:chkQuietHours -and $script:chkQuietHours.Checked)
    if ($script:txtQuietStart) { $script:txtQuietStart.Enabled = $quietOn }
    if ($script:txtQuietEnd) { $script:txtQuietEnd.Enabled = $quietOn }
    $emailOn = [bool]($script:chkEmailAlerts -and $script:chkEmailAlerts.Checked)
    foreach ($c in @($script:txtSmtpServer, $script:numSmtpPort, $script:txtEmailFrom, $script:txtEmailTo, $script:txtSmtpPassword, $script:txtSmtpUser, $script:chkSmtpSsl)) {
        if ($null -ne $c) { $c.Enabled = $emailOn }
    }
    if ($script:numDeadManDays) {
        $script:numDeadManDays.Enabled = [bool]($script:chkDeadMan -and $script:chkDeadMan.Checked)
    }
}

function Test-RuntimeBackupConditions {
    param(
        [bool]$RequireACPower = $false,
        [bool]$RequireNetwork = $false
    )
    $result = [PSCustomObject]@{ Met = $true; Reason = ""; OnBattery = $false; NetworkAvailable = $true }
    if ($RequireACPower) {
        $onBattery = $false
        $checked = $false
        try {
            $ps = [System.Windows.Forms.SystemInformation]::PowerStatus
            if ($null -ne $ps) {
                $checked = $true
                if ($ps.PowerLineStatus -eq [System.Windows.Forms.PowerLineStatus]::Offline) { $onBattery = $true }
            }
        } catch { }
        if (-not $checked) {
            try {
                $batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
                if ($batteries.Count -gt 0) {
                    $acOnline = $false
                    foreach ($b in $batteries) {
                        if ([int]$b.BatteryStatus -eq 2) { $acOnline = $true; break }
                    }
                    if (-not $acOnline) { $onBattery = $true }
                }
            } catch { }
        }
        if ($onBattery) {
            $result.OnBattery = $true
            $result.Met = $false
            $result.Reason = "on battery power (AC power required)"
        }
    }
    if ($RequireNetwork) {
        $networkUp = $true
        try { $networkUp = [bool][System.Net.NetworkInformation.NetworkInterface]::GetIsNetworkAvailable() } catch { $networkUp = $true }
        $result.NetworkAvailable = $networkUp
        if (-not $networkUp) {
            $result.Met = $false
            if ($result.Reason) { $result.Reason += "; no network connection available" }
            else { $result.Reason = "no network connection available" }
        }
    }
    return $result
}

# ADV-10: schedule conflict, overlap and missed-run helpers
function Get-ScheduleOverlapWarnings {
    param(
        $Schedules = @(),
        [datetime]$ReferenceTime = (Get-Date),
        [int]$HorizonDays = 14,
        [int]$OverlapWindowMinutes = 30
    )
    $items = New-Object System.Collections.Generic.List[object]
    foreach ($s in @($Schedules)) {
        if ($null -eq $s) { continue }
        $state = [string](Get-HealthProperty $s 'State' 'Ready')
        if ($state -ieq 'Disabled') { continue }
        $days = 1
        $rawDays = Get-HealthProperty $s 'IntervalDays' 1
        if ("$rawDays" -match '^\d+$' -and [int]$rawDays -ge 1) { $days = [int]$rawDays }
        $timeText = [string](Get-HealthProperty $s 'RunTime' '')
        $time = [TimeSpan]::Zero
        if (-not [TimeSpan]::TryParse($timeText, [ref]$time)) {
            $parsed = [datetime]::MinValue
            if (-not [datetime]::TryParse($timeText, [ref]$parsed)) { continue }
            $time = $parsed.TimeOfDay
        }
        $items.Add([PSCustomObject]@{
            Name         = [string](Get-HealthProperty $s 'TaskName' 'Scheduled task')
            Profile      = [string](Get-HealthProperty $s 'Profile' 'Default')
            VaultId      = [string](Get-HealthProperty $s 'VaultId' 'primary')
            Days         = $days
            Time         = $time
            IntervalDays = $days
            NextRunTime  = (Get-HealthProperty $s 'NextRunTime' $null)
            StartDate    = (Get-HealthProperty $s 'StartDate' $null)
        }) | Out-Null
    }
    $warnings = New-Object System.Collections.Generic.List[string]
    $occurrences = New-Object System.Collections.Generic.List[object]
    $startDay = $ReferenceTime.Date
    $horizon = [Math]::Max(1, [Math]::Min($HorizonDays, 60))
    foreach ($it in $items) {
        $anchor = $null
        $nextRaw = $it.NextRunTime
        if ($nextRaw -is [datetime]) { $anchor = $nextRaw } elseif ($nextRaw) { try { $anchor = [datetime]$nextRaw } catch { $anchor = $null } }
        if ($anchor -and $anchor -lt $ReferenceTime.AddMinutes(-1)) { $anchor = $null }
        if ($null -eq $anchor) {
            $startRaw = $it.StartDate
            $startDt = $null
            if ($startRaw -is [datetime]) { $startDt = $startRaw } elseif ($startRaw) { try { $startDt = [datetime]$startRaw } catch { $startDt = $null } }
            if ($startDt) {
                $first = $startDt
                if ($first -lt $ReferenceTime) {
                    $steps = [Math]::Floor((($ReferenceTime - $first).TotalDays) / $it.Days)
                    if ($steps -lt 0) { $steps = 0 }
                    $first = $first.AddDays($steps * $it.Days)
                    while ($first -lt $ReferenceTime) { $first = $first.AddDays($it.Days) }
                }
                $anchor = $first
            }
        }
        if ($null -eq $anchor) {
            $anchor = $startDay.Add($it.Time)
            if ($anchor -lt $ReferenceTime) { $anchor = $anchor.AddDays($it.Days) }
        }
        $cur = $anchor
        $limit = $ReferenceTime.Date.AddDays($horizon + $it.Days)
        while ($cur -lt $limit) {
            $occurrences.Add([PSCustomObject]@{ Name = $it.Name; Time = $cur; Profile = $it.Profile; VaultId = $it.VaultId; Days = $it.Days }) | Out-Null
            $cur = $cur.AddDays($it.Days)
        }
    }
    $sortedOcc = @($occurrences.ToArray() | Sort-Object Time)
    $seenPairs = @{}
    for ($i = 0; $i -lt $sortedOcc.Count; $i++) {
        for ($j = $i + 1; $j -lt $sortedOcc.Count; $j++) {
            $a = $sortedOcc[$i]; $b = $sortedOcc[$j]
            if ($a.Name -eq $b.Name) { continue }
            $delta = [Math]::Abs(($b.Time - $a.Time).TotalMinutes)
            if ($delta -gt $OverlapWindowMinutes) { break }
            if ($a.Time -gt $b.Time) { $tmp = $a; $a = $b; $b = $tmp }
            $pairKey = (@($a.Name, $b.Name) | Sort-Object) -join '|'
            if ($seenPairs.ContainsKey($pairKey)) { continue }
            $seenPairs[$pairKey] = $true
            $sameVault = ($a.Profile -ieq $b.Profile) -and ($a.VaultId -eq $b.VaultId)
            $when = $a.Time.ToString('yyyy-MM-dd HH:mm')
            if ($sameVault -and $a.Time -eq $b.Time) {
                $warnings.Add("Conflict: '$($a.Name)' and '$($b.Name)' are both scheduled for $when on the same vault.") | Out-Null
            } elseif ($sameVault) {
                $warnings.Add("Overlap: '$($a.Name)' ($($a.Time.ToString('HH:mm'))) and '$($b.Name)' ($($b.Time.ToString('HH:mm'))) target the same vault within $OverlapWindowMinutes minutes (next: $when).") | Out-Null
            } else {
                $warnings.Add("Overlap: '$($a.Name)' and '$($b.Name)' run within $OverlapWindowMinutes minutes of each other (next: $when).") | Out-Null
            }
        }
    }
    return @($warnings.ToArray())
}

function Get-MissedBackupReport {
    param(
        $Tasks = @(),
        [datetime]$Now = (Get-Date),
        [datetime]$LastSuccessfulBackup = [datetime]::MinValue,
        [int]$GraceMinutes = 15
    )
    if ($GraceMinutes -lt 0) { $GraceMinutes = 0 }
    $results = New-Object System.Collections.Generic.List[object]
    $any = $false
    foreach ($t in @($Tasks)) {
        if ($null -eq $t) { continue }
        $name = [string](Get-HealthProperty $t 'TaskName' 'Scheduled task')
        $state = [string](Get-HealthProperty $t 'State' 'Ready')
        if ($state -ieq 'Disabled') { continue }
        $days = 1
        $rawDays = Get-HealthProperty $t 'IntervalDays' 1
        if ("$rawDays" -match '^\d+$' -and [int]$rawDays -ge 1) { $days = [int]$rawDays }
        $runTimeText = [string](Get-HealthProperty $t 'RunTime' '')
        $time = [TimeSpan]::Zero
        if (-not [TimeSpan]::TryParse($runTimeText, [ref]$time)) {
            $parsed = [datetime]::MinValue
            if ([datetime]::TryParse($runTimeText, [ref]$parsed)) { $time = $parsed.TimeOfDay }
        }
        $missedRuns = 0
        $rawMissed = Get-HealthProperty $t 'MissedRuns' 0
        if ("$rawMissed" -match '^\d+$') { $missedRuns = [int]$rawMissed }

        $nextRaw = Get-HealthProperty $t 'NextRunTime' $null
        $lastRaw = Get-HealthProperty $t 'LastRunTime' $null
        $createdRaw = Get-HealthProperty $t 'CreatedAt' $null
        $startRaw = Get-HealthProperty $t 'StartDate' $null
        $nextRun = $null; $lastRun = $null; $createdAt = $null; $startDate = $null
        if ($nextRaw -is [datetime]) { $nextRun = $nextRaw } elseif ($nextRaw) { try { $nextRun = [datetime]$nextRaw } catch { } }
        if ($lastRaw -is [datetime]) { $lastRun = $lastRaw } elseif ($lastRaw) { try { $lastRun = [datetime]$lastRaw } catch { } }
        if ($createdRaw -is [datetime]) { $createdAt = $createdRaw } elseif ($createdRaw) { try { $createdAt = [datetime]$createdRaw } catch { } }
        if ($startRaw -is [datetime]) { $startDate = $startRaw } elseif ($startRaw) { try { $startDate = [datetime]$startRaw } catch { } }
        if ($lastRun -and $lastRun -lt [datetime]::MinValue.AddYears(1)) { $lastRun = $null }
        $cutoff = $Now.AddMinutes(1)
        $minReal = [datetime]::MinValue.AddYears(1)

        $expected = $null
        if ($nextRun -and $nextRun -gt $minReal) {
            $cand = $nextRun
            $stepGuard = 0
            while ($cand -gt $cutoff -and $stepGuard -lt 5000) {
                $cand = $cand.AddDays(-$days)
                $stepGuard++
            }
            if ($cand -le $cutoff -and $cand -gt $minReal) { $expected = $cand }
        }
        if ($null -eq $expected -and $startDate -and $startDate -le $cutoff) {
            $cand = $startDate
            $steps = [Math]::Floor((($cutoff - $cand).TotalDays) / $days)
            if ($steps -gt 0) { $cand = $cand.AddDays($steps * $days) }
            while ($cand -gt $cutoff) { $cand = $cand.AddDays(-$days) }
            $expected = $cand
        }
        if ($null -eq $expected) {
            $cand = $Now.Date.Add($time)
            while ($cand -gt $cutoff) { $cand = $cand.AddDays(-$days) }
            $expected = $cand
        }
        # A newly created schedule cannot have missed a run that predates its creation.
        $expectedEligible = $true
        if ($createdAt -and $expected -and $expected -lt $createdAt.AddMinutes(-1)) { $expectedEligible = $false }

        $missed = $false
        $reason = ""
        if ($missedRuns -gt 0) {
            $missed = $true
            $reason = "Task Scheduler reports $missedRuns missed run(s)."
        } elseif ($expectedEligible -and $null -ne $lastRun -and $expected -and $expected -le $Now.AddMinutes(-$GraceMinutes)) {
            if ($lastRun -lt $expected.AddMinutes(-2)) {
                $missed = $true
                if ($lastRun.Year -le 2000) {
                    $reason = "Scheduled run at $($expected.ToString('yyyy-MM-dd HH:mm')) was missed; no previous run was recorded."
                } else {
                    $reason = "Scheduled run at $($expected.ToString('yyyy-MM-dd HH:mm')) was missed; last run was $($lastRun.ToString('yyyy-MM-dd HH:mm'))."
                }
            }
        } elseif ($expectedEligible -and $LastSuccessfulBackup -gt [datetime]::MinValue.AddYears(1) -and $expected -and $expected -le $Now.AddMinutes(-$GraceMinutes)) {
            if ($LastSuccessfulBackup -lt $expected.AddMinutes(-2)) {
                $missed = $true
                $reason = "No successful backup since scheduled run at $($expected.ToString('yyyy-MM-dd HH:mm'))."
            }
        }
        if ($missed) {
            $any = $true
            $results.Add([PSCustomObject]@{
                TaskName = $name; Missed = $true; Reason = $reason
                ExpectedRun = if ($expected) { $expected.ToString('o') } else { '' }
                MissedRuns = $missedRuns; CatchUpRecommended = $true
                Profile = [string](Get-HealthProperty $t 'Profile' '')
                VaultId = [string](Get-HealthProperty $t 'VaultId' '')
            }) | Out-Null
        } else {
            $results.Add([PSCustomObject]@{
                TaskName = $name; Missed = $false; Reason = ''
                ExpectedRun = if ($expected) { $expected.ToString('o') } else { '' }
                MissedRuns = $missedRuns; CatchUpRecommended = $false
                Profile = [string](Get-HealthProperty $t 'Profile' '')
                VaultId = [string](Get-HealthProperty $t 'VaultId' '')
            }) | Out-Null
        }
    }
    $arr = @($results.ToArray())
    $missedArr = @($arr | Where-Object { $_.Missed })
    return [PSCustomObject]@{
        CheckedAt = $Now.ToString('o')
        AnyMissed = $any
        MissedCount = $missedArr.Count
        Results = $arr
        Missed = $missedArr
        Summary = if ($any) { "$($missedArr.Count) missed backup schedule(s) detected." } else { "No missed backups detected." }
    }
}

function Invoke-MissedBackupCatchUp {
    param(
        $Tasks = $null,
        [datetime]$Now = (Get-Date),
        [string]$StatePath = "",
        [bool]$CatchUpEnabled = $true,
        [scriptblock]$TriggerAction = $null,
        [switch]$WhatIf
    )
    if ([string]::IsNullOrWhiteSpace($StatePath)) { $StatePath = Join-Path $env:APPDATA "SecureVaultTool\schedule_catchup.json" }
    $out = New-Object System.Collections.Generic.List[object]
    $state = @{}
    try {
        if (Test-Path -LiteralPath $StatePath -PathType Leaf) {
            $raw = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($raw) {
                foreach ($p in $raw.PSObject.Properties) {
                    if ($p.Value -is [datetime]) { $state[$p.Name] = $p.Value.ToString('o') }
                    else { $state[$p.Name] = [string]$p.Value }
                }
            }
        }
    } catch { $state = @{} }
    if ($null -eq $Tasks) {
        try { $Tasks = @(Get-HealthTaskRecords) } catch { $Tasks = @() }
    }
    $lastSuccess = [datetime]::MinValue
    try {
        if (Get-Command Get-BackupHistory -ErrorAction SilentlyContinue) {
            foreach ($h in @(Get-BackupHistory)) {
                if ($null -eq $h) { continue }
                $st = [string](Get-HealthProperty $h 'Status' '')
                if ($st -ine 'OK') { continue }
                $dt = ConvertTo-HealthDate ([string](Get-HealthProperty $h 'Date' ''))
                if ($dt -and $dt -gt $lastSuccess) { $lastSuccess = $dt }
            }
        }
    } catch { }
    $report = Get-MissedBackupReport -Tasks $Tasks -Now $Now -LastSuccessfulBackup $lastSuccess
    foreach ($m in @($report.Missed)) {
        $entry = [PSCustomObject]@{ Triggered = $false; Skipped = $false; TaskName = $m.TaskName; Reason = $m.Reason; ExpectedRun = $m.ExpectedRun; Message = '' }
        if (-not $CatchUpEnabled) {
            $entry.Skipped = $true; $entry.Message = "Catch-up disabled for this vault."
            $out.Add($entry) | Out-Null; continue
        }
        $alreadyCaughtUp = $false
        if ($state.ContainsKey($m.TaskName)) {
            if ($state[$m.TaskName] -eq $m.ExpectedRun) {
                $alreadyCaughtUp = $true
            } elseif (-not [string]::IsNullOrWhiteSpace($m.ExpectedRun)) {
                try {
                    $prevDt = [datetime]::Parse($state[$m.TaskName], [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)
                    $expDt = [datetime]::Parse([string]$m.ExpectedRun, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)
                    if ($prevDt.ToUniversalTime() -eq $expDt.ToUniversalTime()) { $alreadyCaughtUp = $true }
                } catch { }
            }
        }
        if ($alreadyCaughtUp) {
            $entry.Skipped = $true; $entry.Message = "Catch-up already triggered for this missed run."
            $out.Add($entry) | Out-Null; continue
        }
        if ($WhatIf) {
            $entry.Skipped = $true; $entry.Message = "WhatIf: would trigger catch-up for '$($m.TaskName)'."
            $out.Add($entry) | Out-Null; continue
        }
        try {
            if ($null -ne $TriggerAction) { & $TriggerAction $m.TaskName }
            elseif (Get-Command Start-BackupTask -ErrorAction SilentlyContinue) { Start-BackupTask -TaskName $m.TaskName }
            $entry.Triggered = $true
            $entry.Message = "Catch-up triggered for '$($m.TaskName)'."
            $state[$m.TaskName] = $m.ExpectedRun
        } catch {
            $entry.Message = "Catch-up trigger failed for '$($m.TaskName)': $($_.Exception.Message)"
        }
        $out.Add($entry) | Out-Null
    }
    try {
        $dir = Split-Path -Parent $StatePath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $obj = [ordered]@{}
        foreach ($k in @($state.Keys)) { $obj[[string]$k] = [string]$state[$k] }
        ($obj | ConvertTo-Json -Depth 3) | Set-Content -LiteralPath $StatePath -Encoding UTF8
    } catch { }
    return [PSCustomObject]@{
        CheckedAt = $Now.ToString('o')
        Report = $report
        Actions = @($out.ToArray())
        TriggeredCount = @($out.ToArray() | Where-Object { $_.Triggered }).Count
    }
}

function Invoke-StartupMissedBackupCatchUp {
    if ($script:SilentMode) { return $null }
    $tasks = @()
    try { $tasks = @(Get-HealthTaskRecords) } catch { $tasks = @() }
    if ($tasks.Count -eq 0) { return $null }
    $profileName = [string]$script:CurrentProfile
    if ([string]::IsNullOrWhiteSpace($profileName)) { $profileName = 'Default' }
    $condByVault = @{}
    foreach ($v in @($script:ProfileVaults)) {
        if ($null -eq $v) { continue }
        $vid = [string](Get-HealthProperty $v 'Id' '')
        if ([string]::IsNullOrWhiteSpace($vid)) { $vid = 'primary' }
        $condByVault[$vid] = [PSCustomObject]@{
            CatchUp        = [bool](Get-HealthProperty $v 'CatchUpMissedBackups' $true)
            ACOnly         = [bool](Get-HealthProperty $v 'RunOnACPowerOnly' $false)
            RequireNetwork = [bool](Get-HealthProperty $v 'RequireNetwork' $false)
        }
    }
    $defaultCond = [PSCustomObject]@{ CatchUp = $true; ACOnly = $false; RequireNetwork = $false }
    $selRaw = $null
    try { $selRaw = Get-SelectedVaultEntry } catch { $selRaw = $null }
    if ($null -ne $selRaw) {
        $defaultCond = [PSCustomObject]@{
            CatchUp        = [bool](Get-HealthProperty $selRaw 'CatchUpMissedBackups' $true)
            ACOnly         = [bool](Get-HealthProperty $selRaw 'RunOnACPowerOnly' $false)
            RequireNetwork = [bool](Get-HealthProperty $selRaw 'RequireNetwork' $false)
        }
    } elseif ($script:chkCatchUp) {
        $defaultCond = [PSCustomObject]@{
            CatchUp        = [bool]$script:chkCatchUp.Checked
            ACOnly         = [bool]($script:chkACPower -and $script:chkACPower.Checked)
            RequireNetwork = [bool]($script:chkRequireNetwork -and $script:chkRequireNetwork.Checked)
        }
    }
    $conditionCache = @{}
    $filtered = @($tasks | Where-Object {
        $tp = [string](Get-HealthProperty $_ 'Profile' 'Default')
        if ($tp -and $tp -ine $profileName) { return $false }
        $tv = [string](Get-HealthProperty $_ 'VaultId' 'primary')
        $cond = if ($condByVault.ContainsKey($tv)) { $condByVault[$tv] } else { $defaultCond }
        if (-not $cond.CatchUp) { return $false }
        if ($cond.ACOnly -or $cond.RequireNetwork) {
            $ck = "$($cond.ACOnly)|$($cond.RequireNetwork)"
            if (-not $conditionCache.ContainsKey($ck)) {
                $conditionCache[$ck] = Test-RuntimeBackupConditions -RequireACPower ([bool]$cond.ACOnly) -RequireNetwork ([bool]$cond.RequireNetwork)
            }
            if (-not $conditionCache[$ck].Met) { return $false }
        }
        return $true
    })
    if ($filtered.Count -eq 0) { return $null }
    $res = Invoke-MissedBackupCatchUp -Tasks $filtered -CatchUpEnabled $true
    if ($res.TriggeredCount -gt 0) {
        Write-Log "Missed-backup catch-up triggered for $($res.TriggeredCount) schedule(s)." "OK"
    } elseif ($res.Report.AnyMissed) {
        Write-Log ("Missed backup detected but not triggered: " + $res.Report.Summary) "WARN"
    }
    return $res
}

function Start-VaultBackup {
    param(
        [string[]]$SourcePaths,
        [string]  $VaultDrive,
        [int]     $KeepCount    = 5,
        [bool]    $Incremental  = $true,   # $true = keep version history (recommended)
        [string[]]$ExcludePatterns = @(),
        [hashtable]$SourceExcludePatterns = @{},
        [bool]    $GfsEnabled   = $false,
        [int]     $GfsDaily     = 7,
        [int]     $GfsWeekly    = 4,
        [int]     $GfsMonthly   = 12,
        [int]     $GfsYearly    = 3,
        [int]     $BandwidthLimitKBps = 0
    )

    $startTime   = Get-Date
    $currentDir  = "${VaultDrive}:\Backup_Current"
    $versionsDir = "${VaultDrive}:\Backup_Versions"
    $isFirst     = -not (Test-Path $currentDir)
    $snapDir     = $null
    # Continuous ransomware monitor pause points (ADV-03). Guarded so isolated
    # function tests that do not extract the monitor module still work.
    $monitorPauseCheck = {
        param([string]$Stage)
        if (Get-Command Test-MonitorBackupPausePoint -ErrorAction SilentlyContinue) {
            Test-MonitorBackupPausePoint -Stage $Stage
        }
    }
    if (Get-Command Reset-MonitorBackupPause -ErrorAction SilentlyContinue) { Reset-MonitorBackupPause }
    & $monitorPauseCheck 'backup start'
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
            & $monitorPauseCheck 'version snapshot'
            # Build a unique destination name from the full path to avoid collisions
            # when multiple sources share the same leaf name (e.g. two users' Documents folders).
            # e.g.  C:\Users\Alice\Documents  ->  Users_Alice_Documents
            #        C:\Users\Bob\Documents   ->  Users_Bob_Documents
            $srcName = ($src -replace '^[A-Za-z]:\\', '' -replace '[\\/:*?"<>|]+', '_').TrimEnd('_')
            if ([string]::IsNullOrWhiteSpace($srcName)) { $srcName = Split-Path $src -Leaf }
            $curSub  = Join-Path $currentDir $srcName
            if (-not (Test-Path $curSub)) { continue }

            Get-ChildItem -LiteralPath $curSub -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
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
                    if ($BandwidthLimitKBps -gt 0) {
                        try { Copy-FileWithThrottle -SourcePath $_.FullName -DestinationPath $vDest -LimitKBps $BandwidthLimitKBps }
                        catch { }
                    } else {
                        Copy-Item -Path $_.FullName -Destination $vDest -Force -ErrorAction SilentlyContinue
                    }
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
            # Save the pre-backup full manifest with the snapshot so point comparisons
            # and previews know the complete state represented by this restore point.
            $prevManifestPath = Join-Path $currentDir "_backup_manifest_sha256.json"
            if ($snapDir -and (Test-Path -LiteralPath $prevManifestPath -PathType Leaf)) {
                Copy-Item -LiteralPath $prevManifestPath -Destination (Join-Path $snapDir "_manifest_before.json") -Force -ErrorAction SilentlyContinue
            }
        }
    } elseif ($isFirst) {
        Write-Log "First backup — creating initial full copy in Backup_Current." "OK"
    }

    # ── Step 2: Mirror sources → Backup_Current (Robocopy /MIR) ──────────────
    New-Item -ItemType Directory -Path $currentDir -Force | Out-Null
    $fileCount = 0
    $done      = 0

    foreach ($src in $SourcePaths) {
        & $monitorPauseCheck 'before source mirror'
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
            $ipgMs = Get-RobocopyIpgMilliseconds -LimitKBps $BandwidthLimitKBps
            if ($ipgMs -gt 0) {
                $rcArgs.Add("/IPG:$ipgMs")
            }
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
                $singleDest = Join-Path $currentDir $srcName
                if ($BandwidthLimitKBps -gt 0) {
                    Copy-FileWithThrottle -SourcePath $src -DestinationPath $singleDest -LimitKBps $BandwidthLimitKBps
                } else {
                    Copy-Item -Path $src -Destination $singleDest -Force
                }
                $fileCount++
            }
        }

        & $monitorPauseCheck 'after source mirror'
        $done++
        if ($script:ProgressBar) { $script:ProgressBar.Value = $done; [System.Windows.Forms.Application]::DoEvents() }
    }

    # ── Step 2b: Store source path metadata for accurate original-location restores ──
    # Maps the flattened backup folder name (e.g. Users_Alice_Documents) back to the
    # original source path (e.g. D:\Users\Alice\Documents) so restoration can target
    # the right drive/folder instead of guessing.
    try {
        $srcMap = @{}
        foreach ($src in $SourcePaths) {
            if ([string]::IsNullOrWhiteSpace($src)) { continue }
            $metaName = ($src -replace '^[A-Za-z]:\\', '' -replace '[\\/:*?"<>|]+', '_').TrimEnd('_')
            if ([string]::IsNullOrWhiteSpace($metaName)) { $metaName = Split-Path $src -Leaf }
            $srcMap[$metaName] = $src
        }
        $srcMetaJson = ConvertTo-Json -InputObject $srcMap -Depth 3
        $srcMetaJson | Set-Content -LiteralPath (Join-Path $currentDir "_backup_sources.json") -Encoding UTF8
        if ($snapDir -and (Test-Path -LiteralPath $snapDir)) {
            $srcMetaJson | Set-Content -LiteralPath (Join-Path $snapDir "_backup_sources.json") -Encoding UTF8
        }
    } catch {
        Write-Log "Source path metadata error: $_" "WARN"
    }

    # ── Step 3: SHA-256 integrity manifest on Backup_Current ─────────────────
    & $monitorPauseCheck 'before manifest'
    Write-Log "Generating SHA-256 integrity manifest..."
    try {
        $manifest = @{}
        Get-ChildItem -LiteralPath $currentDir -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notin @("_backup_manifest_sha256.json", "_manifest_after.json", "_manifest_before.json", "_backup_sources.json") } |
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

        # Append the manifest hash to the tamper-evident hash chain (when available)
        if (Get-Command Add-ManifestChainEntry -ErrorAction SilentlyContinue) {
            try {
                $null = Add-ManifestChainEntry -VaultDrive $VaultDrive `
                            -ManifestPath (Join-Path $currentDir "_backup_manifest_sha256.json") -Note "Backup"
            } catch {
                Write-Log "Manifest chain entry failed: $_" "WARN"
            }
        }
    } catch {
        Write-Log "Manifest error: $_" "WARN"
    }

    & $monitorPauseCheck 'after manifest'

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
    # Step 5: prune version snapshots using last-N or GFS retention (ADV-10)
    if (Test-Path $versionsDir) {
        try {
            $allVer = @(Get-ChildItem $versionsDir -Directory | Sort-Object Name)
            $retention = Get-VersionSnapshotRetention -SnapshotNames @($allVer | ForEach-Object { $_.Name }) `
                            -KeepCount $KeepCount -GfsEnabled $GfsEnabled `
                            -DailyCount $GfsDaily -WeeklyCount $GfsWeekly `
                            -MonthlyCount $GfsMonthly -YearlyCount $GfsYearly
            Write-Log "Retention policy: $($retention.Summary) - keeping $($retention.Keep.Count), pruning $($retention.Delete.Count)." "INFO"
            foreach ($delName in @($retention.Delete)) {
                $dir = Join-Path $versionsDir $delName
                if (Test-Path -LiteralPath $dir) {
                    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
                    Write-Log "Pruned old version snapshot: $delName"
                }
            }
        } catch { Write-Log "Pruning error: $_" "WARN" }
    }

    & $monitorPauseCheck 'before completion'

    $duration = [Math]::Round(((Get-Date) - $startTime).TotalSeconds)

    if ($script:ProgressBar) { $script:ProgressBar.Visible = $false; $script:lblProgress.Visible = $false }

    $snapInfo = if ($snapDir) { "  |  version snapshot: $(Split-Path $snapDir -Leaf)" } else { "" }
    Write-Log "Backup complete — $fileCount file(s) synced in ${duration}s$snapInfo" "OK"
    Write-Log "Live copy: $currentDir" "OK"

    # ADV-11: capture backup size for trend summaries.
    $backupSizeBytes = 0
    try { $backupSizeBytes = [long](Get-SourceSizeBytes -SourcePaths $SourcePaths -ExcludeRules $ExcludePatterns -SourceExcludePatterns $SourceExcludePatterns) } catch { $backupSizeBytes = 0 }
    if ($backupSizeBytes -le 0) {
        try {
            $sizeMeasured = Get-ChildItem -LiteralPath $currentDir -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum
            if ($null -ne $sizeMeasured -and $null -ne $sizeMeasured.Sum) { $backupSizeBytes = [long]$sizeMeasured.Sum }
        } catch { $backupSizeBytes = 0 }
    }
    $backupSizeMB = [Math]::Round(($backupSizeBytes / 1MB), 2)
    Add-BackupHistory -Status "OK" -Dest $currentDir -FileCount $fileCount -Duration "${duration}s" -SizeMB $backupSizeMB
    if ($script:lvHistory) { Update-HistoryList }

    if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
        try {
            $auditBackupResult = if ($anomaly) { "WARN" } else { "OK" }
            $auditBackupDetails = "Backup complete: $fileCount file(s) synced from $(@($SourcePaths).Count) source(s) to $currentDir in ${duration}s"
            if ($snapDir) { $auditBackupDetails += "; version snapshot $(Split-Path $snapDir -Leaf)" }
            if ($anomaly) { $auditBackupDetails += "; anomaly: $anomaly" }
            Write-AuditEvent -Event "Backup" -Result $auditBackupResult -Details $auditBackupDetails | Out-Null
        } catch { }
    }

    return $currentDir
}

# ─── CORE: Export BitLocker recovery key ─────────────────────────────────────
function Export-RecoveryKey {
    param([string]$DriveLetter, [string]$SaveTo)
    try {
        if (-not (Test-Path $SaveTo)) { New-Item -ItemType Directory -Path $SaveTo -Force | Out-Null }
        if (Test-UsePrivilegeHelper) {
            $hr = Invoke-PrivilegedHelper -Operation "BitLockerRecoveryKey" -Arguments @{
                DriveLetter = $DriveLetter
                CreateIfMissing = $true
                IncludeKey = $true
            }
            if (-not $hr.Success) {
                Write-Log "Recovery key export failed: $($hr.Error)" "ERR"
                return $false
            }
            $recoveryText = [string](Get-AppProperty $hr.Data "RecoveryPassword" "")
            if ([string]::IsNullOrWhiteSpace($recoveryText)) {
                $why = [string](Get-AppProperty $hr.Data "Message" "no RecoveryPassword protector found")
                Write-Log "Recovery key export failed: $why" "ERR"
                return $false
            }
            $keyFile = Join-Path $SaveTo "VaultRecoveryKey_$(Get-Date -Format 'yyyyMMdd').txt"
            "BitLocker Recovery Key for Vault`r`nDate: $(Get-Date)`r`nKey: $recoveryText" | Set-Content $keyFile -Encoding UTF8
            if (-not (Test-Path $keyFile)) {
                Write-Log "Recovery key export failed: file was not written to $SaveTo" "ERR"
                return $false
            }
            Write-Log "Recovery key saved to: $keyFile" "OK"
            if (Get-Command Set-VaultRecoveryKeyState -ErrorAction SilentlyContinue) {
                try { $null = Set-VaultRecoveryKeyState -DriveLetter $DriveLetter -ExportedAt ((Get-Date).ToString("o")) } catch { }
            }
            return $true
        }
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
        if (Get-Command Set-VaultRecoveryKeyState -ErrorAction SilentlyContinue) {
            try { $null = Set-VaultRecoveryKeyState -DriveLetter $DriveLetter -ExportedAt ((Get-Date).ToString("o")) } catch { }
        }
        return $true
    } catch {
        Write-Log "Could not export recovery key: $_" "WARN"
        return $false
    }
}

# ─── ADV-05: Recovery-key verification ───────────────────────────────────────
function Test-VaultRecoveryKey {
    param(
        [string]$DriveLetter,
        [switch]$CreateIfMissing
    )
    $checkedAt = (Get-Date).ToString("o")
    if ([string]::IsNullOrWhiteSpace($DriveLetter)) {
        return [PSCustomObject]@{
            Ok = $false; HasProtector = $false; KeyId = ""
            Message = "No vault drive letter was provided."; CheckedAt = $checkedAt
        }
    }
    $mount = "$($DriveLetter.Trim().TrimEnd(':')):"
    if (Test-UsePrivilegeHelper) {
        $hr = Invoke-PrivilegedHelper -Operation "BitLockerRecoveryKey" -Arguments @{
            DriveLetter = $DriveLetter
            CreateIfMissing = [bool]$CreateIfMissing
            IncludeKey = $false
        }
        if (-not $hr.Success) {
            return [PSCustomObject]@{
                Ok = $false; HasProtector = $false; KeyId = ""
                Message = "Recovery key verification error: $($hr.Error)"; CheckedAt = $checkedAt
            }
        }
        $ok = [bool](Get-AppProperty $hr.Data "Ok" $false)
        $hasProt = [bool](Get-AppProperty $hr.Data "HasProtector" $false)
        $keyId = [string](Get-AppProperty $hr.Data "KeyId" "")
        $msg = [string](Get-AppProperty $hr.Data "Message" "Recovery key check completed.")
        $checked = [string](Get-AppProperty $hr.Data "CheckedAt" $checkedAt)
        if ($ok -and (Get-Command Set-VaultRecoveryKeyState -ErrorAction SilentlyContinue)) {
            try { $null = Set-VaultRecoveryKeyState -DriveLetter $DriveLetter -VerifiedAt $checked } catch { }
        }
        return [PSCustomObject]@{
            Ok = $ok; HasProtector = $hasProt; KeyId = $keyId
            Message = $msg; CheckedAt = $checked
        }
    }
    try {
        $vol = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
        $getKey = {
            param($Volume)
            $prot = @($Volume.KeyProtector | Where-Object {
                $_.KeyProtectorType -eq "RecoveryPassword" -and
                -not [string]::IsNullOrWhiteSpace([string]$_.RecoveryPassword)
            } | Select-Object -First 1)
            if ($prot.Count -gt 0) { return $prot[0] }
            return $null
        }
        $key = & $getKey $vol
        if ($null -eq $key -and $CreateIfMissing) {
            if ($vol.LockStatus -ne "Unlocked") {
                return [PSCustomObject]@{
                    Ok = $false; HasProtector = $false; KeyId = ""
                    Message = "Vault must be unlocked to add a recovery password protector."; CheckedAt = $checkedAt
                }
            }
            Add-BitLockerKeyProtector -MountPoint $mount -RecoveryPasswordProtector -ErrorAction Stop | Out-Null
            $vol = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
            $key = & $getKey $vol
        }
        if ($null -eq $key) {
            return [PSCustomObject]@{
                Ok = $false; HasProtector = $false; KeyId = ""
                Message = "No RecoveryPassword protector with a readable recovery key was found."; CheckedAt = $checkedAt
            }
        }
        $raw = ([string]$key.RecoveryPassword) -replace '\s', ''
        $compact = $raw -replace '-', ''
        if ($compact -notmatch '^\d{48}$') {
            return [PSCustomObject]@{
                Ok = $false; HasProtector = $true; KeyId = [string]$key.KeyProtectorId
                Message = "Recovery key format is invalid (expected 48 digits)."; CheckedAt = $checkedAt
            }
        }
        if (Get-Command Set-VaultRecoveryKeyState -ErrorAction SilentlyContinue) {
            try { $null = Set-VaultRecoveryKeyState -DriveLetter $DriveLetter -VerifiedAt $checkedAt } catch { }
        }
        return [PSCustomObject]@{
            Ok = $true; HasProtector = $true; KeyId = [string]$key.KeyProtectorId
            Message = "RecoveryPassword protector is present and the recovery key has a valid 48-digit format."
            CheckedAt = $checkedAt
        }
    } catch {
        return [PSCustomObject]@{
            Ok = $false; HasProtector = $false; KeyId = ""
            Message = "Recovery key verification error: $_"; CheckedAt = $checkedAt
        }
    }
}

# ─── ADV-05: Windows Hello / TPM-backed unlock helpers ──────────────────────
function Wait-WinRtOperation {
    param($Operation, [Type]$ResultType, [int]$TimeoutMs = 30000)
    Add-Type -AssemblyName System.Runtime.WindowsRuntime -ErrorAction Stop
    $asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Count -eq 1 -and
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    } | Select-Object -First 1
    if (-not $asTask) { throw "WinRT async support is not available on this system." }
    $task = $asTask.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
    if (-not $task.Wait($TimeoutMs)) { throw "Windows Hello did not respond in time." }
    return $task.Result
}

function Test-WindowsHelloSupport {
    try {
        [Windows.Security.Credentials.UI.UserConsentVerifier, Windows.Security.Credentials.UI, ContentType=WindowsRuntime] | Out-Null
        $avail = Wait-WinRtOperation -Operation ([Windows.Security.Credentials.UI.UserConsentVerifier]::CheckAvailabilityAsync()) `
                    -ResultType ([Windows.Security.Credentials.UI.UserConsentVerifierAvailability]) -TimeoutMs 5000
        $isAvailable = ($avail -eq [Windows.Security.Credentials.UI.UserConsentVerifierAvailability]::Available)
        $msg = switch ([string]$avail) {
            "Available"            { "Windows Hello is available on this PC." }
            "DeviceNotPresent"     { "Windows Hello is not available: no PIN, fingerprint or face device is configured." }
            "NotConfiguredForUser" { "Windows Hello is not configured for this Windows user." }
            "DisabledByPolicy"     { "Windows Hello is disabled by policy on this PC." }
            "DeviceBusy"           { "Windows Hello is busy. Try again." }
            default                { "Windows Hello is unavailable ($avail)." }
        }
        return [PSCustomObject]@{ Available = $isAvailable; Availability = [string]$avail; Message = $msg }
    } catch {
        return [PSCustomObject]@{
            Available = $false; Availability = "Unsupported"
            Message = "Windows Hello is not available: $($_.Exception.Message)"
        }
    }
}

function Request-WindowsHelloVerification {
    param([string]$Message = "Verify your identity to unlock the SecureVault vault.")
    $support = Test-WindowsHelloSupport
    if (-not $support.Available) {
        return [PSCustomObject]@{ Verified = $false; Canceled = $false; Message = $support.Message }
    }
    try {
        [Windows.Security.Credentials.UI.UserConsentVerifier, Windows.Security.Credentials.UI, ContentType=WindowsRuntime] | Out-Null
        $result = Wait-WinRtOperation -Operation ([Windows.Security.Credentials.UI.UserConsentVerifier]::RequestVerificationAsync($Message)) `
                    -ResultType ([Windows.Security.Credentials.UI.UserConsentVerificationResult]) -TimeoutMs 60000
        $verified = ($result -eq [Windows.Security.Credentials.UI.UserConsentVerificationResult]::Verified)
        $resultName = [string]$result
        if ($verified) {
            $msg = "Windows Hello verification passed."
        } elseif ($resultName -eq "Canceled") {
            $msg = "Windows Hello verification was cancelled."
        } elseif ($resultName -eq "RetriesExhausted") {
            $msg = "Windows Hello verification failed after too many attempts."
        } elseif ($resultName -eq "DeviceNotPresent") {
            $msg = "Windows Hello device is not available."
        } elseif ($resultName -eq "NotConfiguredForUser") {
            $msg = "Windows Hello is not configured for this user."
        } elseif ($resultName -eq "DisabledByPolicy") {
            $msg = "Windows Hello is disabled by policy."
        } elseif ($resultName -eq "DeviceBusy") {
            $msg = "Windows Hello is busy. Try again."
        } else {
            $msg = "Windows Hello verification failed ($resultName)."
        }
        return [PSCustomObject]@{ Verified = $verified; Canceled = ($resultName -eq "Canceled"); Message = $msg }
    } catch {
        return [PSCustomObject]@{ Verified = $false; Canceled = $false; Message = "Windows Hello verification error: $($_.Exception.Message)" }
    }
}

# ─── ADV-05: Smartcard / YubiKey certificate protector helpers ──────────────
function Invoke-ManageBde {
    param([string[]]$Arguments)
    $exe = Join-Path $env:SystemRoot 'System32\manage-bde.exe'
    if (-not (Test-Path -LiteralPath $exe)) {
        return [PSCustomObject]@{ Success = $false; ExitCode = -1; Output = "manage-bde.exe was not found." }
    }
    try {
        $out = & $exe @Arguments 2>&1 | Out-String
        $code = $LASTEXITCODE
        return [PSCustomObject]@{ Success = ($code -eq 0); ExitCode = $code; Output = $out.Trim() }
    } catch {
        return [PSCustomObject]@{ Success = $false; ExitCode = -1; Output = "$_" }
    }
}

function Get-VaultCertificateKind {
    param($Certificate)
    try {
        foreach ($ext in @($Certificate.Extensions)) {
            if ($ext.Oid -and $ext.Oid.Value -eq '2.5.29.37') {
                $eku = [System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]$ext
                foreach ($u in @($eku.EnhancedKeyUsages)) {
                    if ($u.Value -eq '1.3.6.1.4.1.311.20.2.2') { return "Smartcard/YubiKey (PIV)" }
                }
            }
        }
        $pk = $Certificate.PrivateKey
        if ($pk -and $pk.CspKeyContainerInfo -and $pk.CspKeyContainerInfo.ProviderName -match 'Smart Card') {
            return "Smartcard/YubiKey (PIV)"
        }
    } catch { }
    return "Certificate"
}

function Get-VaultSmartcardCertificates {
    $list = New-Object System.Collections.Generic.List[object]
    $store = $null
    try {
        $store = New-Object System.Security.Cryptography.X509Certificates.X509Store("My", "CurrentUser")
        $store.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadOnly)
        foreach ($cert in @($store.Certificates)) {
            if (-not $cert.HasPrivateKey) { continue }
            if ($cert.NotAfter -lt (Get-Date)) { continue }
            $list.Add([PSCustomObject]@{
                Subject    = [string]$cert.Subject
                Thumbprint = ([string]$cert.Thumbprint).ToUpperInvariant()
                NotAfter   = $cert.NotAfter
                Kind       = Get-VaultCertificateKind -Certificate $cert
            })
        }
    } catch {
        Write-Log "Could not enumerate user certificates: $_" "WARN"
    } finally {
        if ($store) { try { $store.Close() } catch { } }
    }
    return @($list.ToArray())
}

function Get-VaultSmartcardProtectors {
    param([string]$DriveLetter)
    if ([string]::IsNullOrWhiteSpace($DriveLetter)) { return @() }
    $mount = "$($DriveLetter.Trim().TrimEnd(':')):"
    try {
        $vol = Get-VaultBitLockerVolumeState -MountPoint $mount
        return @($vol.KeyProtector | Where-Object { $_.KeyProtectorType -eq "PublicKey" })
    } catch { return @() }
}

function Add-VaultSmartcardProtector {
    param([string]$DriveLetter, [string]$Thumbprint)
    $res = [ordered]@{ Success = $false; Message = ""; KeyProtectorId = "" }
    if ([string]::IsNullOrWhiteSpace($DriveLetter)) {
        $res.Message = "No vault drive letter was provided."
        return [PSCustomObject]$res
    }
    $thumb = (([string]$Thumbprint).Trim().ToUpperInvariant()) -replace '\s', ''
    if ($thumb -notmatch '^[0-9A-F]{40}$') {
        $res.Message = "Invalid certificate thumbprint (expected 40 hex characters)."
        return [PSCustomObject]$res
    }
    if (Test-UsePrivilegeHelper) {
        $hr = Invoke-PrivilegedHelper -Operation "BitLockerSmartcardAdd" -Arguments @{
            DriveLetter = $DriveLetter
            Thumbprint  = $thumb
        }
        if (-not $hr.Success) {
            $res.Message = [string]$hr.Error
            return [PSCustomObject]$res
        }
        $res.Success = [bool](Get-AppProperty $hr.Data "Success" $true)
        $res.KeyProtectorId = [string](Get-AppProperty $hr.Data "KeyProtectorId" "")
        $res.Message = [string](Get-AppProperty $hr.Data "Message" "")
        return [PSCustomObject]$res
    }
    $mount = "$($DriveLetter.Trim().TrimEnd(':')):"
    try {
        $vol = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
        if ($vol.LockStatus -ne "Unlocked") {
            $res.Message = "The vault must be open and unlocked to add a smartcard/YubiKey protector."
            return [PSCustomObject]$res
        }
        $existing = @($vol.KeyProtector | Where-Object {
            $_.KeyProtectorType -eq "PublicKey" -and ((([string]$_.Thumbprint) -replace '\s', '') -ieq $thumb)
        } | Select-Object -First 1)
        if ($existing.Count -gt 0) {
            $res.Success = $true
            $res.KeyProtectorId = [string]$existing[0].KeyProtectorId
            $res.Message = "A smartcard/YubiKey certificate protector for this certificate is already present."
            return [PSCustomObject]$res
        }
        $oldIds = @($vol.KeyProtector | ForEach-Object { [string]$_.KeyProtectorId })
        $bde = Invoke-ManageBde -Arguments @("-protectors", "-add", $mount, "-Certificate", "-ct", $thumb)
        if (-not $bde.Success) {
            $res.Message = "manage-bde could not add the certificate protector (exit $($bde.ExitCode)): $($bde.Output)"
            return [PSCustomObject]$res
        }
        $volAfter = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
        $added = @($volAfter.KeyProtector | Where-Object {
            $_.KeyProtectorType -eq "PublicKey" -and ($oldIds -notcontains [string]$_.KeyProtectorId)
        } | Select-Object -First 1)
        if ($added.Count -eq 0) {
            $res.Message = "Windows did not confirm a new certificate protector; no protector was added."
            return [PSCustomObject]$res
        }
        $res.Success = $true
        $res.KeyProtectorId = [string]$added[0].KeyProtectorId
        $res.Message = "Smartcard/YubiKey certificate protector added (thumbprint $thumb)."
    } catch {
        $res.Message = "Could not add smartcard/YubiKey protector: $_"
    }
    return [PSCustomObject]$res
}

function Remove-VaultSmartcardProtector {
    param([string]$DriveLetter, [string]$KeyProtectorId)
    $res = [ordered]@{ Success = $false; Message = "" }
    if ([string]::IsNullOrWhiteSpace($DriveLetter) -or [string]::IsNullOrWhiteSpace($KeyProtectorId)) {
        $res.Message = "A vault drive letter and protector id are required."
        return [PSCustomObject]$res
    }
    $letter = $DriveLetter.Trim().TrimEnd(':').ToUpperInvariant()
    if ($letter -notmatch '^[A-Z]$') {
        $res.Message = "Invalid drive letter: '$DriveLetter'."
        return [PSCustomObject]$res
    }
    $mount = "${letter}:"
    $id = ([string]$KeyProtectorId).Trim()
    if (Test-UsePrivilegeHelper) {
        $hr = Invoke-PrivilegedHelper -Operation "BitLockerSmartcardRemove" -Arguments @{
            DriveLetter    = $letter
            KeyProtectorId = $id
        }
        if (-not $hr.Success) {
            $res.Message = [string]$hr.Error
            return [PSCustomObject]$res
        }
        $res.Success = [bool](Get-AppProperty $hr.Data "Success" $true)
        $res.Message = [string](Get-AppProperty $hr.Data "Message" "")
        return [PSCustomObject]$res
    }
    try {
        $vol = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
        if ($vol.LockStatus -ne "Unlocked") {
            $res.Message = "The vault must be open and unlocked to remove a smartcard/YubiKey protector."
            return [PSCustomObject]$res
        }
        $target = @($vol.KeyProtector | Where-Object { [string]$_.KeyProtectorId -eq $id } | Select-Object -First 1)
        if ($target.Count -eq 0) {
            $res.Message = "That key protector was not found on the vault."
            return [PSCustomObject]$res
        }
        if ([string]$target[0].KeyProtectorType -ne "PublicKey") {
            $res.Message = "Only smartcard/certificate (PublicKey) protectors can be removed here."
            return [PSCustomObject]$res
        }
        $pwdCount = @($vol.KeyProtector | Where-Object { $_.KeyProtectorType -eq "Password" }).Count
        if ($pwdCount -eq 0) {
            $res.Message = "Refusing to remove the smartcard protector because no password protector remains."
            return [PSCustomObject]$res
        }
        Remove-BitLockerKeyProtector -MountPoint $mount -KeyProtectorId $id -ErrorAction Stop | Out-Null
        $volAfter = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
        if (@($volAfter.KeyProtector | Where-Object { [string]$_.KeyProtectorId -eq $id }).Count -gt 0) {
            $res.Message = "Windows did not confirm removal of the smartcard protector."
            return [PSCustomObject]$res
        }
        $res.Success = $true
        $res.Message = "Smartcard/YubiKey protector removed."
    } catch {
        $res.Message = "Could not remove smartcard/YubiKey protector: $_"
    }
    return [PSCustomObject]$res
}

function Update-SmartcardProtectorList {
    param([string]$DriveLetter, $ListView)
    if (-not $ListView) { return }
    $ListView.Items.Clear()
    if ([string]::IsNullOrWhiteSpace($DriveLetter)) { return }
    try {
        $vol = Get-VaultBitLockerVolumeState -MountPoint "$($DriveLetter.Trim().TrimEnd(':')):"
        foreach ($p in @($vol.KeyProtector)) {
            $type = [string]$p.KeyProtectorType
            $detail = if ($type -eq "PublicKey") { [string]$p.Thumbprint }
                      elseif ($type -eq "RecoveryPassword") { "Recovery key protector" }
                      elseif ($type -eq "Password") { "Password protector" }
                      else { "" }
            $item = New-Object System.Windows.Forms.ListViewItem($type)
            $item.SubItems.Add($detail) | Out-Null
            $item.SubItems.Add([string]$p.KeyProtectorId) | Out-Null
            $item.Tag = [string]$p.KeyProtectorId
            $ListView.Items.Add($item) | Out-Null
        }
    } catch { }
}

function Update-SmartcardCertificateList {
    param($ListView)
    if (-not $ListView) { return }
    $ListView.Items.Clear()
    foreach ($cert in @(Get-VaultSmartcardCertificates)) {
        $item = New-Object System.Windows.Forms.ListViewItem([string]$cert.Subject)
        $item.SubItems.Add([string]$cert.Thumbprint) | Out-Null
        $item.SubItems.Add([string]$cert.Kind) | Out-Null
        $item.SubItems.Add(([datetime]$cert.NotAfter).ToString('yyyy-MM-dd')) | Out-Null
        $item.Tag = [string]$cert.Thumbprint
        $ListView.Items.Add($item) | Out-Null
    }
}

function Show-SmartcardDialog {
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = "Smartcard / YubiKey Protector"
    $dlg.Size            = New-Object System.Drawing.Size(760, 565)
    $dlg.StartPosition   = "CenterScreen"
    $dlg.BackColor       = [System.Drawing.Color]::FromArgb(25, 29, 45)
    $dlg.ForeColor       = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $dlg.FormBorderStyle = "FixedDialog"
    $dlg.MaximizeBox     = $false
    $dlg.MinimizeBox     = $false
    $dlg.TopMost         = $true

    $mkLabel = {
        param($t,$x,$y,$w,$h=18,$sz=8.5)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $t
        $l.Location = New-Object System.Drawing.Point($x, $y)
        $l.Size = New-Object System.Drawing.Size($w, $h)
        $l.ForeColor = [System.Drawing.Color]::FromArgb(110, 120, 155)
        $l.Font = New-Object System.Drawing.Font("Segoe UI", $sz)
        $dlg.Controls.Add($l)
    }
    $mkButton = {
        param($t,$x,$y,$w,$h,$bg,$fg)
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $t
        $b.Location = New-Object System.Drawing.Point($x, $y)
        $b.Size = New-Object System.Drawing.Size($w, $h)
        $b.BackColor = $bg
        $b.ForeColor = $fg
        $b.FlatStyle = "Flat"
        $b.FlatAppearance.BorderSize = 0
        $b.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 8.5, [System.Drawing.FontStyle]::Bold)
        return $b
    }

    $vaultText = if ($script:VaultMountLetter) { "$($script:VaultMountLetter):" } else { "(vault not open)" }
    & $mkLabel "Vault: $vaultText — choose a user certificate with a private key to add a BitLocker smartcard/YubiKey protector." 16 12 720 18 8
    & $mkLabel "User certificates (PIV smartcard / YubiKey):" 16 40 400 18
    $lvCerts = New-Object System.Windows.Forms.ListView
    $lvCerts.Location = New-Object System.Drawing.Point(16, 62)
    $lvCerts.Size = New-Object System.Drawing.Size(710, 150)
    $lvCerts.BackColor = [System.Drawing.Color]::FromArgb(30, 35, 55)
    $lvCerts.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $lvCerts.Font = New-Object System.Drawing.Font("Consolas", 8)
    $lvCerts.BorderStyle = "FixedSingle"
    $lvCerts.View = "Details"
    $lvCerts.FullRowSelect = $true
    $lvCerts.GridLines = $false
    $lvCerts.HeaderStyle = "Nonclickable"
    foreach ($col in @(@("Subject", 215), @("Thumbprint", 255), @("Type", 150), @("Expires", 80))) {
        $c = New-Object System.Windows.Forms.ColumnHeader
        $c.Text = $col[0]; $c.Width = $col[1]
        $lvCerts.Columns.Add($c) | Out-Null
    }
    $dlg.Controls.Add($lvCerts)

    $btnAddCert = & $mkButton "Add Selected Certificate as Protector" 16 220 280 26 ([System.Drawing.Color]::FromArgb(0, 200, 160)) ([System.Drawing.Color]::FromArgb(15, 17, 26))
    $dlg.Controls.Add($btnAddCert)
    $btnRefreshCerts = & $mkButton "Refresh Certificates" 306 220 160 26 ([System.Drawing.Color]::FromArgb(45, 52, 80)) ([System.Drawing.Color]::FromArgb(220, 225, 240))
    $dlg.Controls.Add($btnRefreshCerts)
    $btnRefreshProt = & $mkButton "Refresh Protectors" 476 220 150 26 ([System.Drawing.Color]::FromArgb(45, 52, 80)) ([System.Drawing.Color]::FromArgb(220, 225, 240))
    $dlg.Controls.Add($btnRefreshProt)

    & $mkLabel "Existing BitLocker protectors on the vault:" 16 252 400 18
    $lvProt = New-Object System.Windows.Forms.ListView
    $lvProt.Location = New-Object System.Drawing.Point(16, 274)
    $lvProt.Size = New-Object System.Drawing.Size(710, 150)
    $lvProt.BackColor = [System.Drawing.Color]::FromArgb(30, 35, 55)
    $lvProt.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $lvProt.Font = New-Object System.Drawing.Font("Consolas", 8)
    $lvProt.BorderStyle = "FixedSingle"
    $lvProt.View = "Details"
    $lvProt.FullRowSelect = $true
    $lvProt.GridLines = $false
    $lvProt.HeaderStyle = "Nonclickable"
    foreach ($col in @(@("Type", 120), @("Detail", 300), @("KeyProtectorId", 280))) {
        $c = New-Object System.Windows.Forms.ColumnHeader
        $c.Text = $col[0]; $c.Width = $col[1]
        $lvProt.Columns.Add($c) | Out-Null
    }
    $dlg.Controls.Add($lvProt)

    $btnRemoveProt = & $mkButton "Remove Selected PublicKey Protector" 16 434 280 28 ([System.Drawing.Color]::FromArgb(45, 52, 80)) ([System.Drawing.Color]::FromArgb(255, 80, 100))
    $dlg.Controls.Add($btnRemoveProt)
    $btnCloseDlg = & $mkButton "Close" 640 434 86 28 ([System.Drawing.Color]::FromArgb(45, 52, 80)) ([System.Drawing.Color]::FromArgb(220, 225, 240))
    $btnCloseDlg.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.CancelButton = $btnCloseDlg
    $dlg.Controls.Add($btnCloseDlg)

    $lblInfo = New-Object System.Windows.Forms.Label
    $lblInfo.Location = New-Object System.Drawing.Point(16, 470)
    $lblInfo.Size = New-Object System.Drawing.Size(710, 40)
    $lblInfo.ForeColor = [System.Drawing.Color]::FromArgb(139, 149, 184)
    $lblInfo.Font = New-Object System.Drawing.Font("Segoe UI", 8)
    $dlg.Controls.Add($lblInfo)

    $refreshProt = {
        $lvProt.Items.Clear()
        if (-not $script:VaultMountLetter) { return }
        Update-SmartcardProtectorList -DriveLetter $script:VaultMountLetter -ListView $lvProt
    }

    $btnRefreshCerts.Add_Click({
        Update-SmartcardCertificateList -ListView $lvCerts
        $lblInfo.Text = "Loaded $(@($lvCerts.Items).Count) certificate(s) from CurrentUser\My."
    })
    $btnRefreshProt.Add_Click({
        if (-not $script:VaultMountLetter) {
            $lblInfo.Text = "Open the vault first to inspect or change its protectors."
            return
        }
        & $refreshProt
        $lblInfo.Text = "Loaded $(@($lvProt.Items).Count) BitLocker protector(s) from $($script:VaultMountLetter):."
    })
    $btnAddCert.Add_Click({
        if (-not $script:VaultMountLetter) {
            $lblInfo.Text = "Open the vault first — the vault must be unlocked to add a protector."
            return
        }
        if ($lvCerts.SelectedItems.Count -eq 0) {
            $lblInfo.Text = "Select a certificate from the list first."
            return
        }
        $thumb = [string]$lvCerts.SelectedItems[0].Tag
        $res = Add-VaultSmartcardProtector -DriveLetter $script:VaultMountLetter -Thumbprint $thumb
        $lblInfo.Text = $res.Message
        Write-Log ("Smartcard/YubiKey protector: " + $res.Message) $(if ($res.Success) { "OK" } else { "WARN" })
        & $refreshProt
        Show-MessageBox $res.Message "Smartcard / YubiKey Protector" ([System.Windows.Forms.MessageBoxButtons]::OK) $(if ($res.Success) { [System.Windows.Forms.MessageBoxIcon]::Information } else { [System.Windows.Forms.MessageBoxIcon]::Warning }) | Out-Null
    })
    $btnRemoveProt.Add_Click({
        if (-not $script:VaultMountLetter) {
            $lblInfo.Text = "Open the vault first — the vault must be unlocked to remove a protector."
            return
        }
        if ($lvProt.SelectedItems.Count -eq 0) {
            $lblInfo.Text = "Select a protector from the list first."
            return
        }
        $item = $lvProt.SelectedItems[0]
        if ([string]$item.Text -ne "PublicKey") {
            $lblInfo.Text = "Only smartcard/certificate (PublicKey) protectors can be removed here."
            return
        }
        $id = [string]$item.Tag
        $ans = Show-MessageBox (
            "Remove this smartcard/YubiKey protector from the vault?`n`n" +
            "KeyProtectorId: $id`n`nThe password and recovery-key protectors will be kept.") `
            "Remove Protector" ([System.Windows.Forms.MessageBoxButtons]::YesNo) ([System.Windows.Forms.MessageBoxIcon]::Warning)
        if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        $res = Remove-VaultSmartcardProtector -DriveLetter $script:VaultMountLetter -KeyProtectorId $id
        $lblInfo.Text = $res.Message
        Write-Log ("Smartcard/YubiKey protector: " + $res.Message) $(if ($res.Success) { "OK" } else { "WARN" })
        & $refreshProt
        Show-MessageBox $res.Message "Smartcard / YubiKey Protector" ([System.Windows.Forms.MessageBoxButtons]::OK) $(if ($res.Success) { [System.Windows.Forms.MessageBoxIcon]::Information } else { [System.Windows.Forms.MessageBoxIcon]::Warning }) | Out-Null
    })

    Update-SmartcardCertificateList -ListView $lvCerts
    & $refreshProt
    if ($script:VaultMountLetter) {
        $lblInfo.Text = "Loaded $(@($lvCerts.Items).Count) certificate(s) and $(@($lvProt.Items).Count) protector(s)."
    } else {
        $lblInfo.Text = "Open the vault first to manage protectors. Certificates can still be inspected."
    }
    $dlg.ShowDialog() | Out-Null
    $dlg.Dispose()
}

# ─── ADV-05: Windows Hello configuration + auto-lock helpers ────────────────
function Test-VaultWindowsHelloConfigured {
    if ($script:chkWindowsHello) { return [bool]$script:chkWindowsHello.Checked }
    $entry = Get-SelectedVaultEntry
    if ($entry) { return [bool](Get-VaultEntryField $entry 'UseWindowsHelloUnlock' $false) }
    return $false
}

function Get-VaultAutoLockMinutes {
    $mins = 0
    if ($script:numAutoLock) {
        $mins = [int]$script:numAutoLock.Value
    } else {
        $entry = Get-SelectedVaultEntry
        if ($entry) {
            $raw = Get-VaultEntryField $entry 'AutoLockMinutes' 0
            if ("$raw" -match '^\d+$') { $mins = [int]$raw }
        }
    }
    if ($mins -lt 0) { $mins = 0 }
    if ($mins -gt 1440) { $mins = 1440 }
    return $mins
}

function Stop-AutoLockTimer {
    if ($script:AutoLockTimer) {
        try { $script:AutoLockTimer.Stop() } catch { }
    }
    $script:AutoLockOpenedAt = $null
}

function Start-AutoLockTimer {
    if (-not $script:AutoLockTimer) { return }
    $mins = Get-VaultAutoLockMinutes
    if ($mins -le 0 -or -not $script:VaultMountLetter) {
        Stop-AutoLockTimer
        return
    }
    $script:AutoLockOpenedAt = Get-Date
    try {
        $script:AutoLockTimer.Stop()
        $script:AutoLockTimer.Interval = 15000
        $script:AutoLockTimer.Start()
        Write-Log "Auto-lock timer armed: vault will lock after $mins minute(s) open." "INFO"
    } catch {
        Write-Log "Could not start auto-lock timer: $_" "WARN"
    }
}

function Invoke-VaultAutoLock {
    if (-not $script:VaultMountLetter) { Stop-AutoLockTimer; return $false }
    if ($script:LockInProgress -or $script:BackupInProgress) { return $false }
    $vhdPath = if ($script:VaultVhdPath) { $script:VaultVhdPath } else { if ($script:txtVhdPath) { $script:txtVhdPath.Text.Trim() } else { "" } }
    if ([string]::IsNullOrWhiteSpace($vhdPath)) { Stop-AutoLockTimer; return $false }
    $letter = $script:VaultMountLetter
    $script:LockInProgress = $true
    try {
        $mins = Get-VaultAutoLockMinutes
        Write-Log "Auto-lock timeout reached (${mins} min) — locking vault ${letter}:." "INFO"
        $secPath = if ($script:txtSecondary) { $script:txtSecondary.Text.Trim() } else { "" }
        $offsiteOpts = $null
        try { $offsiteOpts = Get-OffsiteOptionsFromCurrentContext } catch { $offsiteOpts = $null }
        $bandwidthLimitAutoLock = if (Get-Command Get-BandwidthLimitFromUI -ErrorAction SilentlyContinue) { [int](Get-BandwidthLimitFromUI) } else { 0 }
        $lockRes = Lock-VaultVHD -VhdPath $vhdPath -DriveLetter $letter `
                    -ApplyReadOnly ([bool]($script:chkReadOnly -and $script:chkReadOnly.Checked)) `
                    -ApplyVSS ([bool]($script:chkVSS -and $script:chkVSS.Checked)) `
                    -SecondaryPath $secPath `
                    -ApplyWorm ([bool]($script:chkWorm -and $script:chkWorm.Checked)) `
                    -OffsiteOptions $offsiteOpts `
                    -BandwidthLimitKBps $bandwidthLimitAutoLock
        $lockWarnings = @($lockRes.Warnings)
        foreach ($w in $lockWarnings) { Write-Log "Auto-lock warning: $w" "WARN" }
        try { if (Get-Command Update-OffsiteUiFromEvent -ErrorAction SilentlyContinue) { Update-OffsiteUiFromEvent } } catch { }
        Stop-AutoLockTimer
        if ($lockWarnings.Count -gt 0) {
            if ($script:lblStatus) {
                $script:lblStatus.Text = "Vault AUTO-LOCKED (timeout) — warnings reported (see log)"
                $script:lblStatus.ForeColor = $clrOrange
            }
            if (Get-Command Update-Dashboard -ErrorAction SilentlyContinue) { Update-Dashboard }
            if (Get-Command Show-BalloonTip -ErrorAction SilentlyContinue) {
                Show-BalloonTip "Vault auto-locked with warnings" "Auto-lock locked the vault, but one or more protection layers warned." "Warning"
            }
            Write-Log ("Vault auto-locked after timeout with warnings: " + ($lockWarnings -join " | ")) "WARN"
        } else {
            if ($script:lblStatus) {
                $script:lblStatus.Text = "Vault AUTO-LOCKED (timeout) — offline and protected"
                $script:lblStatus.ForeColor = $clrGreen
            }
            if (Get-Command Update-Dashboard -ErrorAction SilentlyContinue) { Update-Dashboard }
            if (Get-Command Show-BalloonTip -ErrorAction SilentlyContinue) {
                Show-BalloonTip "Vault auto-locked" "Auto-lock timeout reached — the vault is offline." "Info"
            }
            Write-Log "Vault auto-locked after timeout." "OK"
        }
        return $true
    } catch {
        Stop-AutoLockTimer
        Write-Log "Auto-lock timeout failed: $_" "ERR"
        if ($script:lblStatus) {
            $script:lblStatus.Text = "Auto-lock failed — vault may still be open"
            $script:lblStatus.ForeColor = $clrAccent2
        }
        return $false
    } finally {
        $script:LockInProgress = $false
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
        return $true
    } catch {
        Write-Log "Could not save password: $_" "WARN"
        return $false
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
        $vol = Get-VaultBitLockerVolumeState -MountPoint "${DriveLetter}:"
    } catch {
        # BitLocker cmdlet not available or drive not encrypted — nothing to do
        Write-Log "BitLocker check skipped (not available or not encrypted)." "INFO"
        return $true
    }

    if ($vol.LockStatus -eq "Unlocked") {
        if (-not (Wait-VaultDrivePath -DriveLetter $DriveLetter -TimeoutSeconds 10)) {
            Write-Log "BitLocker drive ${DriveLetter}: is unlocked but its filesystem is not accessible yet." "WARN"
        } else {
            Write-Log "BitLocker drive ${DriveLetter}: already unlocked." "OK"
        }
        return $true
    }

    Write-Log "BitLocker drive ${DriveLetter}: is LOCKED - requesting password..."

    # Load saved password (pre-fills the dialog / used with the Windows Hello gate)
    $savedPwd = Load-VaultPassword

    # ADV-05: optional Windows Hello / TPM-backed verification before unlock.
    # Where supported, a successful Windows Hello check lets SecureVault use the
    # DPAPI-protected saved password to unlock without typing the vault password.
    # If Hello is unavailable, cancelled or fails, fall back to the password dialog.
    if (Test-VaultWindowsHelloConfigured) {
        if (-not $savedPwd) {
            Write-Log "Windows Hello unlock is enabled, but no saved DPAPI password is available; using the password prompt." "WARN"
        } else {
            $hello = Request-WindowsHelloVerification -Message "Verify your identity to unlock SecureVault vault ${DriveLetter}:."
            if ($hello.Verified) {
                Write-Log "Windows Hello verification passed for ${DriveLetter}:." "OK"
                try {
                    $helloUnlock = Invoke-VaultBitLockerUnlock -DriveLetter $DriveLetter -Password $savedPwd
                    if (-not $helloUnlock.Success) { throw $helloUnlock.Error }
                    if (Wait-VaultDrivePath -DriveLetter $DriveLetter -TimeoutSeconds 20) {
                        Write-Log "BitLocker drive ${DriveLetter}: unlocked via Windows Hello + saved DPAPI password." "OK"
                        return $true
                    }
                    Write-Log "Windows Hello verified and BitLocker unlocked, but drive ${DriveLetter}: did not become accessible." "ERR"
                } catch {
                    Write-Log "Windows Hello unlock with saved password failed ($_); falling back to password prompt." "WARN"
                }
            } elseif ($hello.Canceled) {
                Write-Log "Windows Hello verification cancelled - falling back to password prompt." "WARN"
            } else {
                Write-Log ("Windows Hello verification unavailable/failed - falling back to password prompt: " + $hello.Message) "WARN"
            }
        }
    }

    # GUI password prompt (up to 3 attempts) - always shown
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
            $unlockRes = Invoke-VaultBitLockerUnlock -DriveLetter $DriveLetter -Password $enteredPwd
            if (-not $unlockRes.Success) { throw $unlockRes.Error }
            if (-not (Wait-VaultDrivePath -DriveLetter $DriveLetter -TimeoutSeconds 20)) {
                Write-Log "BitLocker unlocked but drive ${DriveLetter}:\ did not become accessible." "ERR"
                Show-MessageBox (
                    "BitLocker accepted the password, but drive ${DriveLetter}:\ did not become accessible.`n`nWait a moment and try OPEN+BACKUP again.",
                    "Vault Not Accessible",
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                return $false
            }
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
# ??? ADV-04: VAULT LIST / SCOPED STORAGE HELPERS ?????????????????????????
$script:VaultDriveLetters = @("V","W","X","Y","Z","B","Q")

function Get-ProfileStorageToken {
    param([string]$ProfileName = $script:CurrentProfile)
    if ([string]::IsNullOrWhiteSpace($ProfileName) -or $ProfileName -eq "Default") { return "" }
    return "_" + ($ProfileName -replace '[^A-Za-z0-9_]', '_')
}

# Resolve vault-scoped file locations. Legacy one-vault configs keep the exact
# old filenames (global history/hash, profile password, config-leaf baseline).
function Get-VaultStoragePaths {
    param(
        [string]$ProfileName = $script:CurrentProfile,
        [string]$VaultId = $script:SelectedVaultId,
        [switch]$Legacy
    )
    $baseDir = Join-Path $env:APPDATA "SecureVaultTool"
    $profTok = Get-ProfileStorageToken -ProfileName $ProfileName
    $vid = [string]$VaultId
    if ([string]::IsNullOrWhiteSpace($vid)) { $vid = "primary" }
    if ($Legacy) {
        return @{
            Pwd      = Join-Path $baseDir ("vaultpwd$profTok.dat")
            History  = Join-Path $baseDir "backup_history.json"
            Hash     = Join-Path $baseDir "vault_hash.dat"
            Baseline = Join-Path $baseDir ("source_baseline$profTok.json")
            Offsite  = Join-Path $baseDir ("offsite_status$profTok.json")
            Audit    = Join-Path $baseDir "audit_log.jsonl"
        }
    }
    if ($vid -eq "primary") {
        $histName  = if ($profTok) { "backup_history$profTok.json" } else { "backup_history.json" }
        $hashName  = if ($profTok) { "vault_hash$profTok.dat" } else { "vault_hash.dat" }
        $auditName = if ($profTok) { "audit_log$profTok.jsonl" } else { "audit_log.jsonl" }
        return @{
            Pwd      = Join-Path $baseDir ("vaultpwd$profTok.dat")
            History  = Join-Path $baseDir $histName
            Hash     = Join-Path $baseDir $hashName
            Baseline = Join-Path $baseDir ("source_baseline$profTok.json")
            Offsite  = Join-Path $baseDir ("offsite_status$profTok.json")
            Audit    = Join-Path $baseDir $auditName
        }
    }
    $vtok = "_" + ($vid -replace '[^A-Za-z0-9_]', '_')
    return @{
        Pwd      = Join-Path $baseDir ("vaultpwd$profTok$vtok.dat")
        History  = Join-Path $baseDir ("backup_history$profTok$vtok.json")
        Hash     = Join-Path $baseDir ("vault_hash$profTok$vtok.dat")
        Baseline = Join-Path $baseDir ("source_baseline$profTok$vtok.json")
        Offsite  = Join-Path $baseDir ("offsite_status$profTok$vtok.json")
        Audit    = Join-Path $baseDir ("audit_log$profTok$vtok.jsonl")
    }
}

function Update-VaultStoragePaths {
    param([switch]$Legacy)
    $paths = Get-VaultStoragePaths -ProfileName $script:CurrentProfile -VaultId $script:SelectedVaultId -Legacy:$Legacy
    $script:PwdFile     = [string]$paths.Pwd
    $script:HistoryPath = [string]$paths.History
    $script:VhdHashPath = [string]$paths.Hash
    $script:OffsiteStatusPath = [string]$paths.Offsite
    $script:AuditLogPath = [string]$paths.Audit
}

# Migrate a legacy one-vault config's global history/hash into profile-scoped
# primary vault files before switching the config to the multi-vault format.
function ConvertTo-ScopedVaultStorage {
    if (-not [bool]$script:LegacyVaultConfig) { return }
    try {
        $oldPaths = Get-VaultStoragePaths -ProfileName $script:CurrentProfile -VaultId 'primary' -Legacy
        $newPaths = Get-VaultStoragePaths -ProfileName $script:CurrentProfile -VaultId 'primary'
        $oldAuditHead = [System.IO.Path]::ChangeExtension([string]$oldPaths.Audit, '.head.json')
        $newAuditHead = [System.IO.Path]::ChangeExtension([string]$newPaths.Audit, '.head.json')
        foreach ($pair in @(@($oldPaths.History, $newPaths.History), @($oldPaths.Hash, $newPaths.Hash),
                            @($oldPaths.Audit, $newPaths.Audit), @($oldAuditHead, $newAuditHead))) {
            if ($pair[0] -ne $pair[1] -and (Test-Path -LiteralPath $pair[0]) -and -not (Test-Path -LiteralPath $pair[1])) {
                Copy-Item -LiteralPath $pair[0] -Destination $pair[1] -Force -ErrorAction SilentlyContinue
            }
        }
    } catch { }
    $script:LegacyVaultConfig = $false
}

function Get-VaultEntryField {
    param($Entry, [string]$Name, $Default = $null)
    if ($null -eq $Entry) { return $Default }
    if ($Entry -is [hashtable]) {
        if ($Entry.ContainsKey($Name)) {
            $v = $Entry[$Name]
            if ($null -ne $v) { return $v }
        }
        return $Default
    }
    $matches = $Entry.PSObject.Properties.Match($Name)
    if ($matches.Count -gt 0) {
        $v = $Entry.$Name
        if ($null -ne $v) { return $v }
    }
    return $Default
}

function Get-DefaultVaultSettings {
    return @{
        VhdPath        = ""
        SizeMB         = "5120"
        DriveLetterIdx = 0
        VaultLabel     = "SecureVault"
        SecondaryPath  = ""
        ChkEncrypt     = $true
        ChkReadOnly    = $true
        ChkVSS         = $true
        ChkCFA         = $true
        Sources        = @()
        SourceExcludes = @()
        KeepBackups    = 5
        Incremental    = $true
        VerifyAfterBackup = $false
        ExcludePatterns = '*.tmp  *.log  ~$*  Thumbs.db'
        PreScript      = ""
        PostScript     = ""
        WebhookUrl     = ""
        ChkWorm        = $false
        # ADV-10: advanced retention, scheduling conditions and throttling
        GfsEnabled              = $false
        GfsDaily                = 7
        GfsWeekly               = 4
        GfsMonthly              = 12
        GfsYearly               = 3
        CatchUpMissedBackups    = $true
        RunOnACPowerOnly        = $false
        RequireNetwork          = $false
        BandwidthLimitKBps      = 0
        MonitorEnabled = $true
        MonitorDefenderScan = $false
        MonitorProcessPolicy = $false
        MonitorAllowedProcesses = 'explorer.exe, powershell.exe, pwsh.exe'
        MonitorBurstThreshold = 20
        MonitorBurstWindowSeconds = 10
        # ADV-05: stronger authentication
        PasswordChangedAt = ""
        PasswordRotationDays = 90
        UseWindowsHelloUnlock = $false
        AutoLockMinutes = 0
        # ADV-08: recovery-key tracking for protection health
        RecoveryKeyExportedAt = ""
        RecoveryKeyVerifiedAt = ""
        # ADV-06: immutable offsite copies
        OffsiteProvider = "Off"
        OffsiteLocalPath = ""
        OffsiteRetentionDays = 30
        OffsiteKeepCopies = 5
        OffsiteS3Endpoint = ""
        OffsiteS3Region = "us-east-1"
        OffsiteS3Bucket = ""
        OffsiteS3Prefix = "securevault/"
        OffsiteS3AccessKey = ""
        OffsiteS3SecretKey = ""
        OffsiteS3ObjectLockMode = "COMPLIANCE"
        OffsiteAzureContainerUrl = ""
        OffsiteAzurePrefix = "securevault/"
        # ADV-11: notifications, dead-man's-switch and reporting
        AlertMinSeverity = "Info"
        QuietHoursEnabled = $false
        QuietHoursStart = "22:00"
        QuietHoursEnd = "07:00"
        EmailEnabled = $false
        EmailSmtpServer = ""
        EmailSmtpPort = 587
        EmailUseSsl = $true
        EmailFrom = ""
        EmailTo = ""
        EmailUsername = ""
        EmailPassword = ""
        EmailSubjectTemplate = '[SecureVault] {Severity}: {Title}'
        EmailBodyTemplate = "SecureVault Backup Tool notification`n`nSeverity: {Severity}`nEvent: {Title}`nProfile: {Profile}`nVault: {Vault}`nTime: {Timestamp}`n`n{Message}`n`n--`nComplex To Easy - SecureVault Backup Tool"
        SlackTemplate = "*{Severity}* {Title}`n{Message}"
        TeamsTemplate = "**{Severity}** {Title}`n`n{Message}"
        DiscordTemplate = "**{Severity}** {Title}`n{Message}"
        DeadManSwitchEnabled = $false
        DeadManSwitchDays = 3
        ReportFormat = "HTML"
        ReportIncludeTrendSummary = $true
    }
}

function Get-VaultSettingsFromUI {
    Sync-SelectedSourceRules
    $settings = @{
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
        VerifyAfterBackup = if ($script:chkVerifyAfter) { [bool]$script:chkVerifyAfter.Checked } else { $false }
        ExcludePatterns = $script:txtExclude.Text.Trim()
        PreScript      = $script:txtPreScript.Text.Trim()
        PostScript     = $script:txtPostScript.Text.Trim()
        WebhookUrl     = $script:txtWebhook.Text.Trim()
        ChkWorm        = $script:chkWorm.Checked
        # ADV-10: advanced retention, scheduling conditions and throttling
        GfsEnabled              = if ($script:chkGfs) { [bool]$script:chkGfs.Checked } else { $false }
        GfsDaily                = if ($script:numGfsDaily) { [int]$script:numGfsDaily.Value } else { 7 }
        GfsWeekly               = if ($script:numGfsWeekly) { [int]$script:numGfsWeekly.Value } else { 4 }
        GfsMonthly              = if ($script:numGfsMonthly) { [int]$script:numGfsMonthly.Value } else { 12 }
        GfsYearly               = if ($script:numGfsYearly) { [int]$script:numGfsYearly.Value } else { 3 }
        CatchUpMissedBackups    = if ($script:chkCatchUp) { [bool]$script:chkCatchUp.Checked } else { $true }
        RunOnACPowerOnly        = if ($script:chkACPower) { [bool]$script:chkACPower.Checked } else { $false }
        RequireNetwork          = if ($script:chkRequireNetwork) { [bool]$script:chkRequireNetwork.Checked } else { $false }
        BandwidthLimitKBps      = if (Get-Command Get-BandwidthLimitFromUI -ErrorAction SilentlyContinue) { [int](Get-BandwidthLimitFromUI) } else { 0 }
        MonitorEnabled        = if ($script:chkMonitor) { [bool]$script:chkMonitor.Checked } else { $true }
        MonitorDefenderScan   = if ($script:chkMonitorDefender) { [bool]$script:chkMonitorDefender.Checked } else { $false }
        MonitorProcessPolicy  = if ($script:chkMonitorProcessPolicy) { [bool]$script:chkMonitorProcessPolicy.Checked } else { $false }
        MonitorAllowedProcesses = if ($script:txtMonitorAllowed) { $script:txtMonitorAllowed.Text.Trim() } else { "" }
        MonitorBurstThreshold = [int]$script:MonitorBurstThreshold
        MonitorBurstWindowSeconds = [int]$script:MonitorBurstWindowSeconds
        # ADV-05: stronger authentication
        PasswordRotationDays = if ($script:numPasswordDays) { [int]$script:numPasswordDays.Value } else { 90 }
        UseWindowsHelloUnlock = if ($script:chkWindowsHello) { [bool]$script:chkWindowsHello.Checked } else { $false }
        AutoLockMinutes = if ($script:numAutoLock) { [int]$script:numAutoLock.Value } else { 0 }
        # ADV-11: notifications, dead-man's-switch and reporting
        AlertMinSeverity = if ($script:cmbAlertSeverity -and $script:cmbAlertSeverity.SelectedItem) { [string]$script:cmbAlertSeverity.SelectedItem } else { 'Info' }
        QuietHoursEnabled = if ($script:chkQuietHours) { [bool]$script:chkQuietHours.Checked } else { $false }
        QuietHoursStart = if ($script:txtQuietStart) { $script:txtQuietStart.Text.Trim() } else { '22:00' }
        QuietHoursEnd = if ($script:txtQuietEnd) { $script:txtQuietEnd.Text.Trim() } else { '07:00' }
        EmailEnabled = if ($script:chkEmailAlerts) { [bool]$script:chkEmailAlerts.Checked } else { $false }
        EmailSmtpServer = if ($script:txtSmtpServer) { $script:txtSmtpServer.Text.Trim() } else { '' }
        EmailSmtpPort = if ($script:numSmtpPort) { [int]$script:numSmtpPort.Value } else { 587 }
        EmailUseSsl = if ($script:chkSmtpSsl) { [bool]$script:chkSmtpSsl.Checked } else { $true }
        EmailFrom = if ($script:txtEmailFrom) { $script:txtEmailFrom.Text.Trim() } else { '' }
        EmailTo = if ($script:txtEmailTo) { $script:txtEmailTo.Text.Trim() } else { '' }
        EmailUsername = if ($script:txtSmtpUser) { $script:txtSmtpUser.Text.Trim() } else { '' }
        EmailPassword = if ($script:txtSmtpPassword) { [string]$script:txtSmtpPassword.Text } else { '' }
        EmailSubjectTemplate = if ($script:NotificationTemplates -and $script:NotificationTemplates.ContainsKey('EmailSubject')) { [string]$script:NotificationTemplates['EmailSubject'] } else { (Get-DefaultNotificationTemplates).EmailSubject }
        EmailBodyTemplate = if ($script:NotificationTemplates -and $script:NotificationTemplates.ContainsKey('EmailBody')) { [string]$script:NotificationTemplates['EmailBody'] } else { (Get-DefaultNotificationTemplates).EmailBody }
        SlackTemplate = if ($script:NotificationTemplates -and $script:NotificationTemplates.ContainsKey('Slack')) { [string]$script:NotificationTemplates['Slack'] } else { (Get-DefaultNotificationTemplates).Slack }
        TeamsTemplate = if ($script:NotificationTemplates -and $script:NotificationTemplates.ContainsKey('Teams')) { [string]$script:NotificationTemplates['Teams'] } else { (Get-DefaultNotificationTemplates).Teams }
        DiscordTemplate = if ($script:NotificationTemplates -and $script:NotificationTemplates.ContainsKey('Discord')) { [string]$script:NotificationTemplates['Discord'] } else { (Get-DefaultNotificationTemplates).Discord }
        DeadManSwitchEnabled = if ($script:chkDeadMan) { [bool]$script:chkDeadMan.Checked } else { $false }
        DeadManSwitchDays = if ($script:numDeadManDays) { [int]$script:numDeadManDays.Value } else { 3 }
        ReportFormat = if ($script:cmbReportFormat -and $script:cmbReportFormat.SelectedIndex -eq 1) { 'PDF' } elseif ($script:cmbReportFormat -and $script:cmbReportFormat.SelectedIndex -eq 2) { 'Both' } else { 'HTML' }
        ReportIncludeTrendSummary = if ($script:chkReportTrend) { [bool]$script:chkReportTrend.Checked } else { $true }
    }
    $offsiteFields = @{}
    if (Get-Command Get-OffsiteConfigFieldsFromUI -ErrorAction SilentlyContinue) {
        $offsiteFields = Get-OffsiteConfigFieldsFromUI
    }
    foreach ($k in @($offsiteFields.Keys)) { $settings[$k] = $offsiteFields[$k] }
    return $settings
}

function ConvertTo-VaultEntryHashtable {
    param($Entry, [string]$DefaultId = "primary", [string]$FallbackName = "")
    $h = @{}
    if ($null -ne $Entry) {
        if ($Entry -is [System.Collections.IDictionary]) {
            foreach ($k in @($Entry.Keys)) { $h[[string]$k] = $Entry[$k] }
        } else {
            foreach ($p in $Entry.PSObject.Properties) { $h[$p.Name] = $p.Value }
        }
    }
    $id = [string](Get-VaultEntryField $h 'Id' '')
    if ([string]::IsNullOrWhiteSpace($id)) { $id = $DefaultId }
    $name = [string](Get-VaultEntryField $h 'Name' '')
    if ([string]::IsNullOrWhiteSpace($name)) {
        $vp = [string](Get-VaultEntryField $h 'VhdPath' '')
        if (-not [string]::IsNullOrWhiteSpace($vp)) {
            try { $name = [System.IO.Path]::GetFileNameWithoutExtension($vp) } catch { }
        }
    }
    if ([string]::IsNullOrWhiteSpace($name)) { $name = $FallbackName }
    if ([string]::IsNullOrWhiteSpace($name)) { $name = "Main Vault" }
    $h['Id']   = $id.Trim()
    $h['Name'] = $name.Trim()

    $letters = @($script:VaultDriveLetters)
    $idx = -1
    $rawIdx = Get-VaultEntryField $h 'DriveLetterIdx' $null
    if ($null -ne $rawIdx -and "$rawIdx" -match '^\d+$' -and [int]$rawIdx -ge 0 -and [int]$rawIdx -lt $letters.Count) {
        $idx = [int]$rawIdx
    }
    if ($idx -lt 0) {
        $ml = [string](Get-VaultEntryField $h 'MountLetter' '')
        if (-not [string]::IsNullOrWhiteSpace($ml)) {
            $ml = $ml.Trim().TrimEnd(':').ToUpper()
            for ($i = 0; $i -lt $letters.Count; $i++) {
                if ($letters[$i] -eq $ml) { $idx = $i; break }
            }
        }
    }
    if ($idx -lt 0) { $idx = 0 }
    $h['DriveLetterIdx'] = $idx
    $h['MountLetter'] = $letters[$idx]
    return $h
}

function Get-NormalizedVaultList {
    param($RawVaults, $LegacyConfig = $null)
    $list = New-Object System.Collections.Generic.List[object]
    $seenIds = @{}
    $seenNames = @{}
    $rawArr = @()
    if ($null -ne $RawVaults) { $rawArr = @($RawVaults) }
    $i = 0
    foreach ($raw in $rawArr) {
        if ($null -eq $raw) { continue }
        $defaultId = if ($i -eq 0) { "primary" } else { "v_" + [guid]::NewGuid().ToString('N').Substring(0,8) }
        $h = ConvertTo-VaultEntryHashtable -Entry $raw -DefaultId $defaultId
        while ($seenIds.ContainsKey($h['Id'].ToLowerInvariant())) {
            $h['Id'] = "v_" + [guid]::NewGuid().ToString('N').Substring(0,8)
        }
        $baseName = [string]$h['Name']
        $cand = $baseName
        $n = 2
        while ($seenNames.ContainsKey($cand.ToLowerInvariant())) {
            $cand = "$baseName ($n)"
            $n++
        }
        $h['Name'] = $cand
        $seenIds[$h['Id'].ToLowerInvariant()] = $true
        $seenNames[$cand.ToLowerInvariant()] = $true
        $list.Add($h)
        $i++
    }
    if ($list.Count -eq 0) {
        $h = @{}
        if ($null -ne $LegacyConfig) {
            if ($LegacyConfig -is [System.Collections.IDictionary]) {
                foreach ($k in @($LegacyConfig.Keys)) { $h[[string]$k] = $LegacyConfig[$k] }
            } else {
                foreach ($p in $LegacyConfig.PSObject.Properties) { $h[$p.Name] = $p.Value }
            }
        } else {
            $defs = Get-DefaultVaultSettings
            foreach ($k in @($defs.Keys)) { $h[$k] = $defs[$k] }
        }
        $h = ConvertTo-VaultEntryHashtable -Entry $h -DefaultId "primary" -FallbackName "Main Vault"
        $list.Add($h)
    }
    return @($list.ToArray())
}

function Merge-VaultIntoConfig {
    param($Config, $Entry)
    $ht = [ordered]@{}
    if ($null -ne $Config) {
        foreach ($p in $Config.PSObject.Properties) { $ht[$p.Name] = $p.Value }
    }
    if ($null -ne $Entry) {
        if ($Entry -is [System.Collections.IDictionary]) {
            foreach ($k in @($Entry.Keys)) {
                if ($k -in @('Id','Name','MountLetter')) { continue }
                $ht[[string]$k] = $Entry[$k]
            }
        } else {
            foreach ($p in $Entry.PSObject.Properties) {
                if ($p.Name -in @('Id','Name','MountLetter')) { continue }
                $ht[$p.Name] = $p.Value
            }
        }
    }
    return [PSCustomObject]$ht
}

function ConvertTo-VaultConfigObject {
    param($Entry)
    $ht = [ordered]@{}
    if ($null -ne $Entry) {
        if ($Entry -is [System.Collections.IDictionary]) {
            foreach ($k in @($Entry.Keys)) { $ht[[string]$k] = $Entry[$k] }
        } else {
            foreach ($p in $Entry.PSObject.Properties) { $ht[$p.Name] = $p.Value }
        }
    }
    return [PSCustomObject]$ht
}

function Get-SelectedVaultEntry {
    $entry = Find-VaultEntry -Id $script:SelectedVaultId
    if ($null -eq $entry -and @($script:ProfileVaults).Count -gt 0) {
        $entry = @($script:ProfileVaults)[0]
    }
    return $entry
}

function Find-VaultEntry {
    param([string]$Id = "", [string]$Name = "")
    $pv = Get-Variable -Name ProfileVaults -Scope Script -ErrorAction SilentlyContinue
    $allVaults = @()
    if ($pv -and $null -ne $pv.Value) { $allVaults = @($pv.Value) }
    if (-not [string]::IsNullOrWhiteSpace($Id)) {
        foreach ($v in $allVaults) {
            if ([string](Get-VaultEntryField $v 'Id' '') -eq $Id) { return $v }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($Name)) {
        foreach ($v in $allVaults) {
            if ([string](Get-VaultEntryField $v 'Name' '') -ieq $Name) { return $v }
        }
    }
    return $null
}

function Update-VaultSelector {
    if (-not $script:cmbVault) { return }
    $was = $script:SuppressVaultEvents
    $script:SuppressVaultEvents = $true
    try {
        $script:cmbVault.Items.Clear()
        $names = New-Object System.Collections.Generic.List[string]
        foreach ($v in @($script:ProfileVaults)) {
            $n = [string](Get-VaultEntryField $v 'Name' '')
            if (-not [string]::IsNullOrWhiteSpace($n)) { $names.Add($n) }
        }
        if ($names.Count -eq 0) {
            $fallback = if (-not [string]::IsNullOrWhiteSpace($script:SelectedVaultName)) { $script:SelectedVaultName } else { "Main Vault" }
            $names.Add($fallback)
        }
        foreach ($n in $names) { $script:cmbVault.Items.Add($n) | Out-Null }
        $selIdx = 0
        for ($i = 0; $i -lt $names.Count; $i++) {
            if ($names[$i] -ieq [string]$script:SelectedVaultName) { $selIdx = $i; break }
        }
        if ($script:cmbVault.Items.Count -gt 0) { $script:cmbVault.SelectedIndex = $selIdx }
    } finally {
        $script:SuppressVaultEvents = $was
    }
}

function Sync-CurrentVaultEntry {
    $settings = Get-VaultSettingsFromUI
    $vid  = if (-not [string]::IsNullOrWhiteSpace($script:SelectedVaultId)) { [string]$script:SelectedVaultId } else { "primary" }
    $vname = if (-not [string]::IsNullOrWhiteSpace($script:SelectedVaultName)) { [string]$script:SelectedVaultName } else { "Main Vault" }
    $letters = @($script:VaultDriveLetters)
    $idx = [int]$settings['DriveLetterIdx']
    if ($idx -lt 0 -or $idx -ge $letters.Count) { $idx = 0 }
    $settings['DriveLetterIdx'] = $idx

    $existing = @($script:ProfileVaults)
    $newList = New-Object System.Collections.Generic.List[object]
    $found = $false
    foreach ($raw in $existing) {
        $h = ConvertTo-VaultEntryHashtable -Entry $raw -DefaultId $vid -FallbackName $vname
        if (-not $found -and [string]$h['Id'] -eq $vid) {
            foreach ($k in @($settings.Keys)) { $h[$k] = $settings[$k] }
            $h['Id'] = $vid
            $h['Name'] = $vname
            $h['MountLetter'] = $letters[$idx]
            $newList.Add($h)
            $found = $true
        } else {
            $newList.Add($h)
        }
    }
    if (-not $found) {
        $h = @{}
        foreach ($k in @($settings.Keys)) { $h[$k] = $settings[$k] }
        $h['Id'] = $vid
        $h['Name'] = $vname
        $h['MountLetter'] = $letters[$idx]
        $newList.Add($h)
    }
    $script:ProfileVaults = @($newList.ToArray())
    return $settings
}

function Test-VaultNameValid {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    $trim = $Name.Trim()
    if ($trim.Length -gt 60) { return $false }
    # Keep vault names safe for task descriptions and scheduled-task arguments
    # (no quotes, pipes, path separators, control chars or shell metacharacters).
    if ($trim -notmatch '^[A-Za-z0-9 _.\-()+@#]+$') { return $false }
    return $true
}

function Test-VaultNameExists {
    param([string]$Name, [string]$IgnoreId = "")
    $target = $Name.Trim()
    foreach ($v in @($script:ProfileVaults)) {
        $vid = [string](Get-VaultEntryField $v 'Id' '')
        if ($IgnoreId -and $vid -eq $IgnoreId) { continue }
        if ([string](Get-VaultEntryField $v 'Name' '') -ieq $target) { return $true }
    }
    if (@($script:ProfileVaults).Count -eq 0) {
        $implicitId = if ([string]::IsNullOrWhiteSpace($script:SelectedVaultId)) { "primary" } else { [string]$script:SelectedVaultId }
        if ($IgnoreId -and $implicitId -eq $IgnoreId) { return $false }
        if ([string]$script:SelectedVaultName -ieq $target) { return $true }
    }
    return $false
}

function New-ProfileVaultRecord {
    param([string]$Name)
    $letters = @($script:VaultDriveLetters)
    $used = @{}
    foreach ($v in @($script:ProfileVaults)) {
        $rawIdx = Get-VaultEntryField $v 'DriveLetterIdx' $null
        if ($null -ne $rawIdx -and "$rawIdx" -match '^\d+$') { $used[[int]$rawIdx] = $true }
    }
    $pick = 0
    for ($i = 0; $i -lt $letters.Count; $i++) {
        if (-not $used.ContainsKey($i)) { $pick = $i; break }
    }
    $id = "v_" + [guid]::NewGuid().ToString('N').Substring(0, 8)
    $defs = Get-DefaultVaultSettings
    $h = @{}
    foreach ($k in @($defs.Keys)) { $h[$k] = $defs[$k] }
    $h['Sources'] = @()
    $h['SourceExcludes'] = @()
    $h['DriveLetterIdx'] = $pick
    $h['MountLetter'] = $letters[$pick]
    $h['Id'] = $id
    $h['Name'] = $Name.Trim()
    return $h
}

function Add-ProfileVaultEntry {
    param([string]$Name)
    $trim = if ($null -eq $Name) { "" } else { $Name.Trim() }
    if (-not (Test-VaultNameValid $trim)) { throw "Invalid vault name. Use 1-60 characters without quotes or pipes." }
    if (Test-VaultNameExists -Name $trim) { throw "A vault named '$trim' already exists in this profile." }
    $null = Sync-CurrentVaultEntry
    if (Test-VaultNameExists -Name $trim) { throw "A vault named '$trim' already exists in this profile." }

    # If the profile still only has the untouched implicit primary placeholder,
    # name that placeholder instead of leaving a blank extra vault behind.
    $existing = @($script:ProfileVaults)
    if ($existing.Count -eq 1) {
        $only = $existing[0]
        $onlyId = [string](Get-VaultEntryField $only 'Id' '')
        $onlyName = [string](Get-VaultEntryField $only 'Name' '')
        $onlyPath = [string](Get-VaultEntryField $only 'VhdPath' '')
        $onlySrc = @(Get-VaultEntryField $only 'Sources' @())
        if ($onlyId -eq 'primary' -and $onlyName -ieq 'Main Vault' -and [string]::IsNullOrWhiteSpace($onlyPath) -and $onlySrc.Count -eq 0) {
            $rec = ConvertTo-VaultEntryHashtable -Entry $only -DefaultId 'primary' -FallbackName $trim
            $rec['Id'] = 'primary'
            $rec['Name'] = $trim
            $script:ProfileVaults = @($rec)
            $script:SelectedVaultId = 'primary'
            $script:SelectedVaultName = $trim
            ConvertTo-ScopedVaultStorage
            Update-VaultStoragePaths
            Update-VaultSelector
            return $rec
        }
    }

    $rec = New-ProfileVaultRecord -Name $trim
    $script:ProfileVaults = @(@($script:ProfileVaults) + @($rec))
    $script:SelectedVaultId = [string]$rec['Id']
    $script:SelectedVaultName = [string]$rec['Name']
    ConvertTo-ScopedVaultStorage
    Update-VaultStoragePaths
    Apply-VaultSettingsToUI -Config (ConvertTo-VaultConfigObject -Entry $rec)
    Update-VaultSelector
    return $rec
}

function Select-ProfileVault {
    param([string]$Id = "", [string]$Name = "")
    $target = Find-VaultEntry -Id $Id -Name $Name
    if ($null -eq $target) { return $false }
    $tId = [string](Get-VaultEntryField $target 'Id' 'primary')
    $tName = [string](Get-VaultEntryField $target 'Name' 'Main Vault')
    if ($tId -eq [string]$script:SelectedVaultId -and $tName -ieq [string]$script:SelectedVaultName) {
        return $true
    }
    $null = Sync-CurrentVaultEntry
    $target = Find-VaultEntry -Id $tId
    if ($null -eq $target) { return $false }
    ConvertTo-ScopedVaultStorage
    $script:SelectedVaultId = $tId
    $script:SelectedVaultName = $tName
    $script:LegacyVaultConfig = $false
    Update-VaultStoragePaths
    Apply-VaultSettingsToUI -Config (ConvertTo-VaultConfigObject -Entry $target)
    Update-VaultSelector
    return $true
}

function Rename-SelectedVaultEntry {
    param([string]$NewName)
    $trim = if ($null -eq $NewName) { "" } else { $NewName.Trim() }
    if (-not (Test-VaultNameValid $trim)) { throw "Invalid vault name. Use 1-60 characters without quotes or pipes." }
    $null = Sync-CurrentVaultEntry
    $curId = [string]$script:SelectedVaultId
    if (Test-VaultNameExists -Name $trim -IgnoreId $curId) {
        throw "A vault named '$trim' already exists in this profile."
    }
    $newList = New-Object System.Collections.Generic.List[object]
    foreach ($raw in @($script:ProfileVaults)) {
        $h = ConvertTo-VaultEntryHashtable -Entry $raw -DefaultId $curId -FallbackName $script:SelectedVaultName
        if ([string]$h['Id'] -eq $curId) { $h['Name'] = $trim }
        $newList.Add($h)
    }
    $script:ProfileVaults = @($newList.ToArray())
    $script:SelectedVaultName = $trim
    Update-VaultSelector
    return $true
}

function Remove-SelectedVaultEntry {
    $null = Sync-CurrentVaultEntry
    $curId = [string]$script:SelectedVaultId
    $list = @($script:ProfileVaults)
    if ($list.Count -le 1) { return $false }
    ConvertTo-ScopedVaultStorage
    $removedIdx = -1
    for ($i = 0; $i -lt $list.Count; $i++) {
        if ([string](Get-VaultEntryField $list[$i] 'Id' '') -eq $curId) { $removedIdx = $i; break }
    }
    if ($removedIdx -lt 0) { return $false }
    $kept = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $list.Count; $i++) {
        if ($i -eq $removedIdx) { continue }
        $kept.Add((ConvertTo-VaultEntryHashtable -Entry $list[$i] -DefaultId ([string](Get-VaultEntryField $list[$i] 'Id' 'v'))))
    }
    if ($kept.Count -eq 0) { return $false }
    $nextIdx = if ($removedIdx -lt $kept.Count) { $removedIdx } else { $kept.Count - 1 }
    $next = $kept[$nextIdx]
    $script:ProfileVaults = @($kept.ToArray())
    $script:SelectedVaultId = [string](Get-VaultEntryField $next 'Id' 'primary')
    $script:SelectedVaultName = [string](Get-VaultEntryField $next 'Name' 'Main Vault')
    $script:LegacyVaultConfig = $false
    Update-VaultStoragePaths
    Apply-VaultSettingsToUI -Config (ConvertTo-VaultConfigObject -Entry $next)
    Update-VaultSelector
    return $true
}

function Get-VaultStatusInfo {
    param($Entry, [string]$ProfileName = $script:CurrentProfile, [bool]$IsSelected = $false)
    $id = [string](Get-VaultEntryField $Entry 'Id' 'primary')
    if ([string]::IsNullOrWhiteSpace($id)) { $id = "primary" }
    $name = [string](Get-VaultEntryField $Entry 'Name' 'Main Vault')
    if ([string]::IsNullOrWhiteSpace($name)) { $name = "Main Vault" }
    $vhd = [string](Get-VaultEntryField $Entry 'VhdPath' '')
    if ($IsSelected -and [string]::IsNullOrWhiteSpace($vhd)) {
        $tv = Get-Variable -Name txtVhdPath -Scope Script -ErrorAction SilentlyContinue
        if ($tv -and $tv.Value) { $vhd = [string]$tv.Value.Text.Trim() }
    }
    $mount = [string](Get-VaultEntryField $Entry 'MountLetter' '')
    if ([string]::IsNullOrWhiteSpace($mount)) {
        $letters = @($script:VaultDriveLetters)
        $rawIdx = Get-VaultEntryField $Entry 'DriveLetterIdx' 0
        $idx = 0
        if ($null -ne $rawIdx -and "$rawIdx" -match '^\d+$' -and [int]$rawIdx -ge 0 -and [int]$rawIdx -lt $letters.Count) { $idx = [int]$rawIdx }
        $mount = $letters[$idx]
    }
    $legacyFor = ($id -eq "primary" -and [bool]$script:LegacyVaultConfig)
    $paths = Get-VaultStoragePaths -ProfileName $ProfileName -VaultId $id -Legacy:$legacyFor
    $hist = @()
    try {
        if (Test-Path -LiteralPath $paths.History) {
            $rawHist = Get-Content -LiteralPath $paths.History -Raw -Encoding UTF8
            if (-not [string]::IsNullOrWhiteSpace($rawHist)) {
                $parsedHist = $rawHist | ConvertFrom-Json
                if ($null -ne $parsedHist) { $hist = @($parsedHist) }
            }
        }
    } catch { $hist = @() }
    $last = "Never"
    if ($hist.Count -gt 0) {
        $first = $hist[0]
        if ($null -ne $first -and ($first.PSObject.Properties.Match('Date')).Count -gt 0 -and $first.Date) {
            $last = [string]$first.Date
        }
    }
    $exists = (-not [string]::IsNullOrWhiteSpace($vhd)) -and (Test-Path -LiteralPath $vhd)
    $sizeGB = 0
    if ($exists) {
        try { $sizeGB = [Math]::Round((Get-Item -LiteralPath $vhd -ErrorAction Stop).Length / 1GB, 2) } catch { $sizeGB = 0 }
    }
    $status = if ($IsSelected -and $script:VaultMountLetter) {
                  "OPEN ($($script:VaultMountLetter):\)"
              } elseif ([string]::IsNullOrWhiteSpace($vhd)) {
                  "Not configured"
              } elseif (-not $exists) {
                  "VHD missing"
              } else {
                  "LOCKED (offline)"
              }
    return [PSCustomObject]@{
        Id         = $id
        Name       = $name
        VhdPath    = $vhd
        MountLetter = $mount
        Status     = $status
        LastBackup = $last
        SizeGB     = $sizeGB
        Exists     = $exists
    }
}

function Get-ProfileVaultStatuses {
    $entries = @($script:ProfileVaults)
    if ($entries.Count -eq 0) {
        $fallback = @{
            Id = if ([string]::IsNullOrWhiteSpace($script:SelectedVaultId)) { "primary" } else { $script:SelectedVaultId }
            Name = if ([string]::IsNullOrWhiteSpace($script:SelectedVaultName)) { "Main Vault" } else { $script:SelectedVaultName }
            VhdPath = ""
            DriveLetterIdx = 0
        }
        $tv = Get-Variable -Name txtVhdPath -Scope Script -ErrorAction SilentlyContinue
        if ($tv -and $tv.Value) { $fallback['VhdPath'] = [string]$tv.Value.Text.Trim() }
        $cl = Get-Variable -Name cmbLetter -Scope Script -ErrorAction SilentlyContinue
        if ($cl -and $cl.Value -and $cl.Value.SelectedIndex -ge 0) { $fallback['DriveLetterIdx'] = [int]$cl.Value.SelectedIndex }
        $letters = @($script:VaultDriveLetters)
        $mi = [int]$fallback['DriveLetterIdx']
        if ($mi -lt 0 -or $mi -ge $letters.Count) { $mi = 0 }
        $fallback['MountLetter'] = $letters[$mi]
        $entries = @($fallback)
    }
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($e in $entries) {
        if ($null -eq $e) { continue }
        $eid = [string](Get-VaultEntryField $e 'Id' 'primary')
        $isSel = ($eid -eq [string]$script:SelectedVaultId)
        $out.Add((Get-VaultStatusInfo -Entry $e -ProfileName $script:CurrentProfile -IsSelected:$isSel))
    }
    return @($out.ToArray())
}

function Update-VaultRelatedViews {
    Update-VaultSelector
    if (Get-Command Update-HistoryList -ErrorAction SilentlyContinue) { Update-HistoryList }
    if (Get-Command Update-Dashboard -ErrorAction SilentlyContinue) { Update-Dashboard }
    if (Get-Command Update-ScheduleList -ErrorAction SilentlyContinue) { Update-ScheduleList }
    if (Get-Command Update-321Status -ErrorAction SilentlyContinue) { Update-321Status }
    if (Get-Command Update-AuditStatus -ErrorAction SilentlyContinue) { Update-AuditStatus }
    $monVar = Get-Variable -Name MonitorRunning -Scope Script -ErrorAction SilentlyContinue
    if ($monVar -and $monVar.Value -and (Get-Command Restart-RansomwareMonitor -ErrorAction SilentlyContinue)) {
        Restart-RansomwareMonitor
    }
}

# Apply a vault settings object to every profile-scoped UI control.
function Apply-VaultSettingsToUI {
    param($Config)
    $cfg = $Config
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
    # selected profile/vault can never bleed into this one.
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
    if ($script:chkVerifyAfter) {
        $script:chkVerifyAfter.Checked = [bool](& $getVal 'VerifyAfterBackup' $false)
    }
    $script:txtExclude.Text        = [string](& $getVal 'ExcludePatterns' '*.tmp  *.log  ~$*  Thumbs.db')
    $script:txtPreScript.Text      = [string](& $getVal 'PreScript' '')
    $script:txtPostScript.Text     = [string](& $getVal 'PostScript' '')
    $script:txtWebhook.Text        = [string](& $getVal 'WebhookUrl' '')
    $script:chkWorm.Checked        = [bool](& $getVal 'ChkWorm' $false)

    # Advanced retention, scheduling conditions and throttling (ADV-10)
    if ($script:chkGfs) {
        $script:chkGfs.Checked = [bool](& $getVal 'GfsEnabled' $false)
        $gfsDaily = 7; $gfsWeekly = 4; $gfsMonthly = 12; $gfsYearly = 3
        $rawGfs = & $getVal 'GfsDaily' 7
        if ("$rawGfs" -match '^\d+$') { $gfsDaily = [Math]::Min([Math]::Max([int]$rawGfs, 0), 365) }
        $rawGfs = & $getVal 'GfsWeekly' 4
        if ("$rawGfs" -match '^\d+$') { $gfsWeekly = [Math]::Min([Math]::Max([int]$rawGfs, 0), 104) }
        $rawGfs = & $getVal 'GfsMonthly' 12
        if ("$rawGfs" -match '^\d+$') { $gfsMonthly = [Math]::Min([Math]::Max([int]$rawGfs, 0), 120) }
        $rawGfs = & $getVal 'GfsYearly' 3
        if ("$rawGfs" -match '^\d+$') { $gfsYearly = [Math]::Min([Math]::Max([int]$rawGfs, 0), 50) }
        if ($script:numGfsDaily)   { $script:numGfsDaily.Value   = $gfsDaily }
        if ($script:numGfsWeekly)  { $script:numGfsWeekly.Value  = $gfsWeekly }
        if ($script:numGfsMonthly) { $script:numGfsMonthly.Value = $gfsMonthly }
        if ($script:numGfsYearly)  { $script:numGfsYearly.Value  = $gfsYearly }
    }
    if ($script:chkCatchUp) {
        $script:chkCatchUp.Checked = [bool](& $getVal 'CatchUpMissedBackups' $true)
    }
    if ($script:chkACPower) {
        $script:chkACPower.Checked = [bool](& $getVal 'RunOnACPowerOnly' $false)
    }
    if ($script:chkRequireNetwork) {
        $script:chkRequireNetwork.Checked = [bool](& $getVal 'RequireNetwork' $false)
    }
    if ($script:chkBandwidth) {
        $bw = 0
        $rawBw = & $getVal 'BandwidthLimitKBps' 0
        if ("$rawBw" -match '^\d+$') { $bw = [Math]::Min([Math]::Max([int]$rawBw, 0), 1048576) }
        $script:chkBandwidth.Checked = ($bw -gt 0)
        if ($script:numBandwidth -and $bw -gt 0) { $script:numBandwidth.Value = $bw }
    }
    Update-AdvancedScheduleOptionsUI

    # Notifications, dead-man's-switch and reporting (ADV-11)
    if ($script:cmbAlertSeverity) {
        $sevVal = Normalize-AlertSeverity ([string](& $getVal 'AlertMinSeverity' 'Info'))
        $sevIdx = 0
        if ($sevVal -eq 'Warning') { $sevIdx = 1 } elseif ($sevVal -eq 'Critical') { $sevIdx = 2 }
        if ($sevIdx -lt $script:cmbAlertSeverity.Items.Count) { $script:cmbAlertSeverity.SelectedIndex = $sevIdx }
    }
    if ($script:chkQuietHours) { $script:chkQuietHours.Checked = ConvertTo-AlertBool (& $getVal 'QuietHoursEnabled' $false) $false }
    if ($script:txtQuietStart) {
        $qStart = [string](& $getVal 'QuietHoursStart' '22:00')
        if (-not (Test-QuietTimeValue $qStart)) { $qStart = '22:00' }
        $script:txtQuietStart.Text = $qStart
    }
    if ($script:txtQuietEnd) {
        $qEnd = [string](& $getVal 'QuietHoursEnd' '07:00')
        if (-not (Test-QuietTimeValue $qEnd)) { $qEnd = '07:00' }
        $script:txtQuietEnd.Text = $qEnd
    }
    if ($script:chkEmailAlerts) { $script:chkEmailAlerts.Checked = ConvertTo-AlertBool (& $getVal 'EmailEnabled' $false) $false }
    if ($script:txtSmtpServer) { $script:txtSmtpServer.Text = [string](& $getVal 'EmailSmtpServer' '') }
    if ($script:numSmtpPort) {
        $spPort = 587
        $rawSpPort = & $getVal 'EmailSmtpPort' 587
        if ("$rawSpPort" -match '^\d+$' -and [int]$rawSpPort -ge 1 -and [int]$rawSpPort -le 65535) { $spPort = [int]$rawSpPort }
        $script:numSmtpPort.Value = $spPort
    }
    if ($script:chkSmtpSsl) { $script:chkSmtpSsl.Checked = ConvertTo-AlertBool (& $getVal 'EmailUseSsl' $true) $true }
    if ($script:txtEmailFrom) { $script:txtEmailFrom.Text = [string](& $getVal 'EmailFrom' '') }
    if ($script:txtEmailTo) { $script:txtEmailTo.Text = [string](& $getVal 'EmailTo' '') }
    if ($script:txtSmtpUser) { $script:txtSmtpUser.Text = [string](& $getVal 'EmailUsername' '') }
    if ($script:txtSmtpPassword) { $script:txtSmtpPassword.Text = [string](& $getVal 'EmailPassword' '') }
    $defTpl = Get-DefaultNotificationTemplates
    $tplES = [string](& $getVal 'EmailSubjectTemplate' $defTpl.EmailSubject); if ([string]::IsNullOrWhiteSpace($tplES)) { $tplES = $defTpl.EmailSubject }
    $tplEB = [string](& $getVal 'EmailBodyTemplate' $defTpl.EmailBody); if ([string]::IsNullOrWhiteSpace($tplEB)) { $tplEB = $defTpl.EmailBody }
    $tplSL = [string](& $getVal 'SlackTemplate' $defTpl.Slack); if ([string]::IsNullOrWhiteSpace($tplSL)) { $tplSL = $defTpl.Slack }
    $tplTE = [string](& $getVal 'TeamsTemplate' $defTpl.Teams); if ([string]::IsNullOrWhiteSpace($tplTE)) { $tplTE = $defTpl.Teams }
    $tplDI = [string](& $getVal 'DiscordTemplate' $defTpl.Discord); if ([string]::IsNullOrWhiteSpace($tplDI)) { $tplDI = $defTpl.Discord }
    $script:NotificationTemplates = @{
        EmailSubject = $tplES
        EmailBody    = $tplEB
        Slack        = $tplSL
        Teams        = $tplTE
        Discord      = $tplDI
    }
    if ($script:chkDeadMan) { $script:chkDeadMan.Checked = ConvertTo-AlertBool (& $getVal 'DeadManSwitchEnabled' $false) $false }
    if ($script:numDeadManDays) {
        $dmDays = 3
        $rawDmDays = & $getVal 'DeadManSwitchDays' 3
        if ("$rawDmDays" -match '^\d+$') { $dmDays = [Math]::Min([Math]::Max([int]$rawDmDays, 1), 365) }
        $script:numDeadManDays.Value = $dmDays
    }
    if ($script:cmbReportFormat) {
        $rfVal = [string](& $getVal 'ReportFormat' 'HTML')
        $rfIdx = 0
        if ($rfVal -ieq 'PDF') { $rfIdx = 1 } elseif ($rfVal -ieq 'Both' -or $rfVal -ieq 'HTML + PDF' -or $rfVal -ieq 'HTML+PDF') { $rfIdx = 2 }
        if ($rfIdx -lt $script:cmbReportFormat.Items.Count) { $script:cmbReportFormat.SelectedIndex = $rfIdx }
    }
    if ($script:chkReportTrend) { $script:chkReportTrend.Checked = ConvertTo-AlertBool (& $getVal 'ReportIncludeTrendSummary' $true) $true }
    Update-NotifyPanelState

    # Continuous ransomware monitoring settings (ADV-03)
    $script:SuppressMonitorEvents = $true
    try {
        if ($script:chkMonitor) {
            $script:chkMonitor.Checked = [bool](& $getVal 'MonitorEnabled' $true)
        }
        if ($script:chkMonitorDefender) {
            $script:chkMonitorDefender.Checked = [bool](& $getVal 'MonitorDefenderScan' $false)
        }
        if ($script:chkMonitorProcessPolicy) {
            $script:chkMonitorProcessPolicy.Checked = [bool](& $getVal 'MonitorProcessPolicy' $false)
        }
        if ($script:txtMonitorAllowed) {
            $allowedRaw = [string](& $getVal 'MonitorAllowedProcesses' 'explorer.exe, powershell.exe, pwsh.exe')
            if ([string]::IsNullOrWhiteSpace($allowedRaw)) { $allowedRaw = 'explorer.exe, powershell.exe, pwsh.exe' }
            $script:txtMonitorAllowed.Text = $allowedRaw
            $script:txtMonitorAllowed.Enabled = [bool]$script:chkMonitorProcessPolicy.Checked
        }
        $rawThresh = & $getVal 'MonitorBurstThreshold' 20
        if ("$rawThresh" -match '^\d+$' -and [int]$rawThresh -ge 3 -and [int]$rawThresh -le 1000) {
            $script:MonitorBurstThreshold = [int]$rawThresh
        } else { $script:MonitorBurstThreshold = 20 }
        $rawWindow = & $getVal 'MonitorBurstWindowSeconds' 10
        if ("$rawWindow" -match '^\d+$' -and [int]$rawWindow -ge 2 -and [int]$rawWindow -le 300) {
            $script:MonitorBurstWindowSeconds = [int]$rawWindow
        } else { $script:MonitorBurstWindowSeconds = 10 }
    } finally {
        $script:SuppressMonitorEvents = $false
    }

    # Stronger authentication settings (ADV-05)
    $script:SuppressAuthEvents = $true
    try {
        if ($script:numPasswordDays) {
            $rot = 90
            $rawRot = & $getVal 'PasswordRotationDays' 90
            if ("$rawRot" -match '^\d+$' -and [int]$rawRot -ge 0 -and [int]$rawRot -le 3650) { $rot = [int]$rawRot }
            $script:numPasswordDays.Value = $rot
        }
        if ($script:chkWindowsHello) {
            $script:chkWindowsHello.Checked = [bool](& $getVal 'UseWindowsHelloUnlock' $false)
        }
        if ($script:numAutoLock) {
            $autoMin = 0
            $rawAuto = & $getVal 'AutoLockMinutes' 0
            if ("$rawAuto" -match '^\d+$' -and [int]$rawAuto -ge 0 -and [int]$rawAuto -le 1440) { $autoMin = [int]$rawAuto }
            $script:numAutoLock.Value = $autoMin
        }
    } finally {
        $script:SuppressAuthEvents = $false
    }
    Update-PasswordAgeStatus

    # Immutable offsite copies (ADV-06)
    $script:SuppressOffsiteEvents = $true
    try {
        $off = Get-OffsiteOptionsFromSettings $cfg
        if ($script:cmbOffsiteProvider) {
            $pIdx = Convert-OffsiteProviderCodeToIndex ([string]$off.Provider)
            if ($pIdx -ge 0 -and $pIdx -lt $script:cmbOffsiteProvider.Items.Count) {
                $script:cmbOffsiteProvider.SelectedIndex = $pIdx
            }
        }
        if ($script:numOffsiteRetentionDays) {
            $dVal = [int]$off.RetentionDays
            if ($dVal -lt [int]$script:numOffsiteRetentionDays.Minimum) { $dVal = [int]$script:numOffsiteRetentionDays.Minimum }
            if ($dVal -gt [int]$script:numOffsiteRetentionDays.Maximum) { $dVal = [int]$script:numOffsiteRetentionDays.Maximum }
            $script:numOffsiteRetentionDays.Value = $dVal
        }
        if ($script:numOffsiteKeepCopies) {
            $kVal = [int]$off.KeepCopies
            if ($kVal -lt [int]$script:numOffsiteKeepCopies.Minimum) { $kVal = [int]$script:numOffsiteKeepCopies.Minimum }
            if ($kVal -gt [int]$script:numOffsiteKeepCopies.Maximum) { $kVal = [int]$script:numOffsiteKeepCopies.Maximum }
            $script:numOffsiteKeepCopies.Value = $kVal
        }
        if ($script:txtOffsiteLocalPath) { $script:txtOffsiteLocalPath.Text = [string]$off.LocalPath }
        if ($script:txtOffsiteS3Endpoint) { $script:txtOffsiteS3Endpoint.Text = [string]$off.S3Endpoint }
        if ($script:txtOffsiteS3Region) { $script:txtOffsiteS3Region.Text = [string]$off.S3Region }
        if ($script:txtOffsiteS3Bucket) { $script:txtOffsiteS3Bucket.Text = [string]$off.S3Bucket }
        if ($script:txtOffsiteS3Prefix) { $script:txtOffsiteS3Prefix.Text = [string]$off.S3Prefix }
        if ($script:txtOffsiteS3AccessKey) { $script:txtOffsiteS3AccessKey.Text = [string]$off.S3AccessKey }
        if ($script:txtOffsiteS3SecretKey) { $script:txtOffsiteS3SecretKey.Text = [string]$off.S3SecretKey }
        if ($script:cmbOffsiteS3Mode) {
            $script:cmbOffsiteS3Mode.SelectedIndex = if ([string]$off.S3ObjectLockMode -eq 'GOVERNANCE') { 1 } else { 0 }
        }
        if ($script:txtOffsiteAzureUrl) { $script:txtOffsiteAzureUrl.Text = [string]$off.AzureContainerUrl }
        if ($script:txtOffsiteAzurePrefix) { $script:txtOffsiteAzurePrefix.Text = [string]$off.AzurePrefix }
    } finally {
        $script:SuppressOffsiteEvents = $false
    }
    if (Get-Command Update-OffsiteUIState -ErrorAction SilentlyContinue) { Update-OffsiteUIState }

    # Passwords are never stored in the config ? clear any half-typed values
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

    # Auto-select mode based on whether the vault file already exists
    if ($script:txtVhdPath.Text -and (Test-Path $script:txtVhdPath.Text)) {
        $script:rdoExist.Checked = $true
        Update-VaultMode
        $script:lblStatus.Text      = "Vault found ? ready to OPEN+BACKUP or OPEN VAULT."
        $script:lblStatus.ForeColor = $clrOrange
    } else {
        $script:rdoNew.Checked = $true
        Update-VaultMode
    }

    # Keep the active vault path in sync with the selected vault when no vault is open
    if (-not $script:VaultMountLetter) {
        $vpNow = $script:txtVhdPath.Text.Trim()
        $script:VaultVhdPath = if ([string]::IsNullOrWhiteSpace($vpNow)) { $null } else { $vpNow }
    }
}

function Save-Config {
    try {
        $settings = Sync-CurrentVaultEntry
        $cfgDir = Split-Path $script:ConfigPath
        if (-not (Test-Path $cfgDir)) { New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null }

        # Migrate legacy profile-level history/hash into the new primary vault scope
        if ($script:LegacyVaultConfig) {
            ConvertTo-ScopedVaultStorage
            Update-VaultStoragePaths
        }

        $selEntry = Find-VaultEntry -Id $script:SelectedVaultId -Name $script:SelectedVaultName
        if ($null -eq $selEntry) {
            $allVaults = @(Get-NormalizedVaultList -RawVaults $script:ProfileVaults)
            if ($allVaults.Count -gt 0) { $selEntry = $allVaults[0] }
        }
        $selId   = [string](Get-VaultEntryField $selEntry 'Id' $script:SelectedVaultId)
        $selName = [string](Get-VaultEntryField $selEntry 'Name' $script:SelectedVaultName)
        $script:SelectedVaultId = $selId
        $script:SelectedVaultName = $selName

        $cfg = @{}
        foreach ($k in @($settings.Keys)) { $cfg[$k] = $settings[$k] }
        $cfg['Profile'] = $script:CurrentProfile
        $cfg['SelectedVault'] = $selName
        $cfg['SelectedVaultId'] = $selId
        $vaultList = @()
        foreach ($v in @($script:ProfileVaults)) {
            $vh = ConvertTo-VaultEntryHashtable -Entry $v -DefaultId $selId
            $vout = @{}
            foreach ($k in @($vh.Keys)) { $vout[$k] = $vh[$k] }
            $vaultList += $vout
        }
        $cfg['Vaults'] = @($vaultList)

        $json  = $cfg | ConvertTo-Json -Depth 6
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
        $enc   = [System.Security.Cryptography.ProtectedData]::Protect(
                     $bytes, $null,
                     [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        [System.IO.File]::WriteAllBytes($script:ConfigPath, $enc)
        $script:ActiveNotificationConfig = $cfg
        Write-Log "Settings saved (DPAPI-encrypted)." "OK"
    } catch {
        Write-Log "Could not save config: $_" "WARN"
    }
}

function Load-Config {
    try {
        if (-not (Test-Path $script:ConfigPath)) {
            # Missing config (new profile or deleted file) ? clean defaults, never
            # leave the previous profile's values showing under the new context.
            Reset-ProfileFields
            Update-VaultSelector
            Write-Log "No saved config yet for profile '$($script:CurrentProfile)' ? starting with clean defaults." "INFO"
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
            # Legacy plain JSON ? load then immediately re-save encrypted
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
                Write-Log "Config migration to DPAPI failed ? file remains as plain JSON: $_" "WARN"
            }
        }

        # ADV-04: load the profile's vault list (or migrate a legacy single-vault config)
        $hasVaultsProp = ($cfg.PSObject.Properties.Match('Vaults')).Count -gt 0
        $rawVaults = @()
        if ($hasVaultsProp) { $rawVaults = @($cfg.Vaults) }
        $isLegacy = ($rawVaults.Count -eq 0)
        if ($isLegacy) {
            $vaults = @(Get-NormalizedVaultList -RawVaults $null -LegacyConfig $cfg)
        } else {
            $vaults = @(Get-NormalizedVaultList -RawVaults $rawVaults)
        }
        $script:ProfileVaults = @($vaults)
        $script:LegacyVaultConfig = $isLegacy

        $sel = $null
        $wantId = ''
        $wantName = ''
        if (($cfg.PSObject.Properties.Match('SelectedVaultId')).Count -gt 0) { $wantId = [string]$cfg.SelectedVaultId }
        if (($cfg.PSObject.Properties.Match('SelectedVault')).Count -gt 0) { $wantName = [string]$cfg.SelectedVault }
        if (-not [string]::IsNullOrWhiteSpace($wantId)) {
            foreach ($v in $vaults) { if ([string](Get-VaultEntryField $v 'Id' '') -eq $wantId) { $sel = $v; break } }
        }
        if ($null -eq $sel -and -not [string]::IsNullOrWhiteSpace($wantName)) {
            foreach ($v in $vaults) { if ([string](Get-VaultEntryField $v 'Name' '') -ieq $wantName) { $sel = $v; break } }
        }
        if ($null -eq $sel -and $vaults.Count -gt 0) { $sel = $vaults[0] }
        if ($null -ne $sel) {
            $script:SelectedVaultId = [string](Get-VaultEntryField $sel 'Id' 'primary')
            $script:SelectedVaultName = [string](Get-VaultEntryField $sel 'Name' 'Main Vault')
        } else {
            $script:SelectedVaultId = 'primary'
            $script:SelectedVaultName = 'Main Vault'
        }
        Update-VaultStoragePaths -Legacy:$isLegacy

        $rootCfg = $cfg
        if ($null -ne $sel) { $cfg = Merge-VaultIntoConfig -Config $rootCfg -Entry $sel }
        $script:ActiveNotificationConfig = $cfg
        Apply-VaultSettingsToUI -Config $cfg
        Update-VaultSelector
        Write-Log "Last session settings restored from config." "OK"
    } catch {
        Reset-ProfileFields
        Update-VaultSelector
        Write-Log "Could not load config ? reset to clean defaults: $_" "WARN"
    }
}


# ─── HELPER: Allow attrib.exe through Controlled Folder Access ───────────────
# Only the tiny native attrib.exe is whitelisted (not PowerShell), so CFA can
# keep blocking arbitrary PowerShell/cmd writes while still letting SecureVault
# set/clear the vault file's read-only attribute on lock/open.
function Grant-CFAHostAccess {
    param([string]$ExePath = "")
    if (Test-UsePrivilegeHelper) {
        $hr = Invoke-PrivilegedHelper -Operation "CfaAllowAttrib" -Arguments @{ ExePath = $ExePath }
        if ($hr.Success -and [bool](Get-AppProperty $hr.Data "Changed" $false)) {
            $msg = [string](Get-AppProperty $hr.Data "Message" "CFA: allowed attrib.exe so SecureVault can manage the vault file read-only attribute.")
            Write-Log $msg "INFO"
            return $true
        }
        if (-not $hr.Success) { Write-Log "CFA: could not allow attrib.exe through CFA: $($hr.Error)" "WARN" }
        return $false
    }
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
    $state    = if ($ReadOnly) { "READ-ONLY - ransomware resistant" } else { "writable - ready for backup" }
    $attribOp = if ($ReadOnly) { "+R" } else { "-R" }

    if (Test-UsePrivilegeHelper) {
        $hr = Invoke-PrivilegedHelper -Operation "ReadOnly" -Arguments @{
            VhdPath = $VhdPath
            ReadOnly = [bool]$ReadOnly
        }
        $msg = if ($hr.Success) {
            [string](Get-AppProperty $hr.Data "Message" "Vault file attribute set.")
        } else {
            [string]$hr.Error
        }
        if ($hr.Success) {
            Write-Log ("Vault file attribute: $state ($msg)") "OK"
            return $true
        }
        Write-Log ("Could not set vault file attribute to '$state': $msg") "WARN"
        return $false
    }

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
    if (Test-UsePrivilegeHelper) {
        $hr = Invoke-PrivilegedHelper -Operation "ShadowCopy" -Arguments @{ VhdPath = $VhdPath }
        if ($hr.Success) {
            $msg = [string](Get-AppProperty $hr.Data "Message" "VSS snapshot created.")
            Write-Log $msg "OK"
            return $true
        }
        $emsg = if ($hr.Error) { $hr.Error } else { [string](Get-AppProperty $hr.Data "Message" "VSS snapshot failed.") }
        Write-Log $emsg "WARN"
        return $false
    }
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
    if (Test-UsePrivilegeHelper) {
        Write-Log "Enabling Controlled Folder Access for: $VaultFolder ..."
        $hr = Invoke-PrivilegedHelper -Operation "CfaEnable" -Arguments @{ VaultFolder = $VaultFolder }
        if ($hr.Success) {
            Write-Log ([string](Get-AppProperty $hr.Data "Message" "CFA ON.")) "OK"
            $attribMsg = [string](Get-AppProperty $hr.Data "AllowAttribMessage" "")
            if ($attribMsg) { Write-Log $attribMsg "INFO" }
            return
        }
        Write-Log "CFA: $($hr.Error)" "WARN"
        return
    }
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
    param([string]$VhdPath, [string]$Destination, [int]$LimitKBps = 0)
    try {
        if (-not (Test-Path $Destination)) {
            New-Item -ItemType Directory -Path $Destination -Force | Out-Null
        }
        $fileName = Split-Path $VhdPath -Leaf
        $destFile = Join-Path $Destination $fileName
        $throttleNote = if ($LimitKBps -gt 0) { " (throttled to $LimitKBps KB/s)" } else { "" }
        Write-Log "Copying vault to secondary location: $destFile$throttleNote"
        if ($LimitKBps -gt 0) {
            Copy-FileWithThrottle -SourcePath $VhdPath -DestinationPath $destFile -LimitKBps $LimitKBps
        } else {
            Copy-Item -Path $VhdPath -Destination $destFile -Force -ErrorAction Stop
        }
        Write-Log "Secondary copy complete — $destFile" "OK"
        return $true
    } catch {
        Write-Log "Secondary copy failed: $_" "WARN"
        return $false
    }
}

# ─── ADV-06: IMMUTABLE OFFSITE COPIES ────────────────────────────────────────
# Supports three offsite backends after every lock (Copy 3):
#   Folder : rotated USB/folder copies with sequential numbering and retention
#   S3     : S3-compatible buckets with Object Lock (COMPLIANCE/GOVERNANCE)
#   Azure  : Azure Blob Storage with a locked time-based immutability policy
# Provider credentials live only in the DPAPI-encrypted profile/vault config.

function Get-OffsiteProp {
    param($Obj, [string]$Name, $Default = $null)
    if ($null -eq $Obj) { return $Default }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name) -and $null -ne $Obj[$Name]) { return $Obj[$Name] }
        return $Default
    }
    $m = $Obj.PSObject.Properties.Match($Name)
    if ($m.Count -gt 0) {
        $v = $Obj.$Name
        if ($null -ne $v) { return $v }
    }
    return $Default
}

function Convert-OffsiteProviderToCode {
    param([string]$Provider = "Off")
    $p = ([string]$Provider).Trim().ToLowerInvariant()
    switch ($p) {
        "folder"  { return "Folder" }
        "usb"     { return "Folder" }
        "local"   { return "Folder" }
        "s3"      { return "S3" }
        "objectlock" { return "S3" }
        "azure"   { return "Azure" }
        "blob"    { return "Azure" }
        default   { return "Off" }
    }
}

function Convert-OffsiteProviderIndexToCode {
    param([int]$Index = 0)
    switch ($Index) {
        1 { return "Folder" }
        2 { return "S3" }
        3 { return "Azure" }
        default { return "Off" }
    }
}

function Convert-OffsiteProviderCodeToIndex {
    param([string]$Code = "Off")
    switch (Convert-OffsiteProviderToCode $Code) {
        "Folder" { return 1 }
        "S3"     { return 2 }
        "Azure"  { return 3 }
        default  { return 0 }
    }
}

function Get-OffsiteProviderLabel {
    param([string]$Provider = "Off")
    switch (Convert-OffsiteProviderToCode $Provider) {
        "Folder" { return "Rotated USB / folder" }
        "S3"     { return "S3-compatible Object Lock" }
        "Azure"  { return "Azure immutable blob" }
        default  { return "Disabled" }
    }
}

function Get-OffsiteOptionsFromSettings {
    param($Settings)
    $provider = Convert-OffsiteProviderToCode ([string](Get-OffsiteProp $Settings 'OffsiteProvider' 'Off'))

    $days = 30
    $rawDays = Get-OffsiteProp $Settings 'OffsiteRetentionDays' 30
    if ("$rawDays" -match '^-?\d+$') { $days = [int]$rawDays }
    if ($days -lt 0) { $days = 0 }
    if ($days -gt 36500) { $days = 36500 }

    $keep = 5
    $rawKeep = Get-OffsiteProp $Settings 'OffsiteKeepCopies' 5
    if ("$rawKeep" -match '^-?\d+$') { $keep = [int]$rawKeep }
    if ($keep -lt 1) { $keep = 1 }
    if ($keep -gt 100) { $keep = 100 }

    $mode = ([string](Get-OffsiteProp $Settings 'OffsiteS3ObjectLockMode' 'COMPLIANCE')).Trim().ToUpperInvariant()
    if ($mode -ne 'GOVERNANCE' -and $mode -ne 'COMPLIANCE') { $mode = 'COMPLIANCE' }

    $region = ([string](Get-OffsiteProp $Settings 'OffsiteS3Region' 'us-east-1')).Trim()
    if ([string]::IsNullOrWhiteSpace($region)) { $region = 'us-east-1' }

    $s3Prefix = ([string](Get-OffsiteProp $Settings 'OffsiteS3Prefix' 'securevault/')).Trim().Trim('/')
    $azPrefix = ([string](Get-OffsiteProp $Settings 'OffsiteAzurePrefix' 'securevault/')).Trim().Trim('/')

    return @{
        Provider = $provider
        LocalPath = ([string](Get-OffsiteProp $Settings 'OffsiteLocalPath' '')).Trim()
        RetentionDays = $days
        KeepCopies = $keep
        S3Endpoint = ([string](Get-OffsiteProp $Settings 'OffsiteS3Endpoint' '')).Trim()
        S3Region = $region
        S3Bucket = ([string](Get-OffsiteProp $Settings 'OffsiteS3Bucket' '')).Trim()
        S3Prefix = $s3Prefix
        S3AccessKey = ([string](Get-OffsiteProp $Settings 'OffsiteS3AccessKey' '')).Trim()
        S3SecretKey = [string](Get-OffsiteProp $Settings 'OffsiteS3SecretKey' '')
        S3ObjectLockMode = $mode
        AzureContainerUrl = ([string](Get-OffsiteProp $Settings 'OffsiteAzureContainerUrl' '')).Trim()
        AzurePrefix = $azPrefix
    }
}

function Test-OffsiteOptions {
    param($Options)
    $provider = Convert-OffsiteProviderToCode ([string](Get-OffsiteProp $Options 'Provider' 'Off'))
    if ($provider -eq 'Off') {
        return [PSCustomObject]@{ Valid = $true; Message = 'Offsite copies are disabled.'; Provider = 'Off' }
    }
    $days = [int](Get-OffsiteProp $Options 'RetentionDays' 0)
    $keep = [int](Get-OffsiteProp $Options 'KeepCopies' 0)
    if ($keep -lt 1 -or $keep -gt 100) {
        return [PSCustomObject]@{ Valid = $false; Message = 'Keep copies must be between 1 and 100.'; Provider = $provider }
    }
    if ($days -lt 0 -or $days -gt 36500) {
        return [PSCustomObject]@{ Valid = $false; Message = 'Retention days must be between 0 and 36500.'; Provider = $provider }
    }
    if ($provider -eq 'Folder') {
        $localPath = ([string](Get-OffsiteProp $Options 'LocalPath' '')).Trim()
        if ([string]::IsNullOrWhiteSpace($localPath)) {
            return [PSCustomObject]@{ Valid = $false; Message = 'USB / folder path is required for rotated offsite copies.'; Provider = $provider }
        }
        return [PSCustomObject]@{ Valid = $true; Message = 'Offsite USB / folder copy configured.'; Provider = $provider }
    }
    if ($days -lt 1) {
        return [PSCustomObject]@{ Valid = $false; Message = 'Retention days must be at least 1 for immutable cloud copies.'; Provider = $provider }
    }
    if ($provider -eq 'S3') {
        $endpoint = ([string](Get-OffsiteProp $Options 'S3Endpoint' '')).Trim()
        $uri = $null
        if (-not [Uri]::TryCreate($endpoint, [UriKind]::Absolute, [ref]$uri) -or ($uri.Scheme -ne 'http' -and $uri.Scheme -ne 'https') -or [string]::IsNullOrWhiteSpace($uri.Host)) {
            return [PSCustomObject]@{ Valid = $false; Message = 'S3 endpoint must be an absolute http/https URL (e.g. https://s3.us-east-1.amazonaws.com).'; Provider = $provider }
        }
        $region = ([string](Get-OffsiteProp $Options 'S3Region' '')).Trim()
        if ([string]::IsNullOrWhiteSpace($region)) {
            return [PSCustomObject]@{ Valid = $false; Message = 'S3 region is required.'; Provider = $provider }
        }
        $bucket = ([string](Get-OffsiteProp $Options 'S3Bucket' '')).Trim()
        if ([string]::IsNullOrWhiteSpace($bucket) -or $bucket -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{1,62}$') {
            return [PSCustomObject]@{ Valid = $false; Message = 'S3 bucket name is missing or invalid.'; Provider = $provider }
        }
        $ak = ([string](Get-OffsiteProp $Options 'S3AccessKey' '')).Trim()
        $sk = [string](Get-OffsiteProp $Options 'S3SecretKey' '')
        if ([string]::IsNullOrWhiteSpace($ak) -or [string]::IsNullOrWhiteSpace($sk)) {
            return [PSCustomObject]@{ Valid = $false; Message = 'S3 access key and secret key are required.'; Provider = $provider }
        }
        $mode = ([string](Get-OffsiteProp $Options 'S3ObjectLockMode' 'COMPLIANCE')).Trim().ToUpperInvariant()
        if ($mode -ne 'COMPLIANCE' -and $mode -ne 'GOVERNANCE') {
            return [PSCustomObject]@{ Valid = $false; Message = 'S3 Object Lock mode must be COMPLIANCE or GOVERNANCE.'; Provider = $provider }
        }
        return [PSCustomObject]@{ Valid = $true; Message = 'S3 Object Lock offsite copy configured.'; Provider = $provider }
    }
    if ($provider -eq 'Azure') {
        $containerUrl = ([string](Get-OffsiteProp $Options 'AzureContainerUrl' '')).Trim()
        $uri = $null
        if (-not [Uri]::TryCreate($containerUrl, [UriKind]::Absolute, [ref]$uri) -or ($uri.Scheme -ne 'http' -and $uri.Scheme -ne 'https') -or [string]::IsNullOrWhiteSpace($uri.Host)) {
            return [PSCustomObject]@{ Valid = $false; Message = 'Azure container SAS URL must be an absolute http/https URL.'; Provider = $provider }
        }
        if ([string]::IsNullOrWhiteSpace($uri.AbsolutePath.Trim('/'))) {
            return [PSCustomObject]@{ Valid = $false; Message = 'Azure container SAS URL must include the container name in its path.'; Provider = $provider }
        }
        if ([string]::IsNullOrWhiteSpace($uri.Query) -or $uri.Query.Length -lt 4) {
            return [PSCustomObject]@{ Valid = $false; Message = 'Azure container SAS URL must include its SAS query string (for example ?sv=...&sig=...).'; Provider = $provider }
        }
        return [PSCustomObject]@{ Valid = $true; Message = 'Azure immutable blob offsite copy configured.'; Provider = $provider }
    }
    return [PSCustomObject]@{ Valid = $false; Message = 'Unknown offsite provider.'; Provider = $provider }
}

function Get-OffsiteRetentionPolicyText {
    param($Options)
    $provider = Convert-OffsiteProviderToCode ([string](Get-OffsiteProp $Options 'Provider' 'Off'))
    $days = [int](Get-OffsiteProp $Options 'RetentionDays' 0)
    $keep = [int](Get-OffsiteProp $Options 'KeepCopies' 5)
    switch ($provider) {
        'Folder' {
            if ($days -gt 0) {
                return "Rotated copies; keep last $keep and never prune copies younger than $days day(s)"
            }
            return "Rotated copies; keep last $keep"
        }
        'S3' {
            $mode = ([string](Get-OffsiteProp $Options 'S3ObjectLockMode' 'COMPLIANCE')).ToUpperInvariant()
            return "S3 Object Lock $mode; retain $days day(s)"
        }
        'Azure' {
            return "Azure immutable blob locked; retain $days day(s)"
        }
        default { return 'Not configured' }
    }
}

function Get-OffsiteStatusPath {
    $p = Get-Variable -Name OffsiteStatusPath -Scope Script -ErrorAction SilentlyContinue
    if ($p -and -not [string]::IsNullOrWhiteSpace([string]$p.Value)) { return [string]$p.Value }
    return Join-Path $env:APPDATA "SecureVaultTool\offsite_status.json"
}

function Get-OffsiteStatus {
    param([string]$StatusPath = "")
    if ([string]::IsNullOrWhiteSpace($StatusPath)) { $StatusPath = Get-OffsiteStatusPath }
    $default = [PSCustomObject]@{
        Provider = ''
        LastAttempt = ''
        LastSuccess = $false
        LastError = ''
        LastCopyNumber = 0
        NextCopyNumber = 1
        LastObject = ''
        LastTarget = ''
        LastRetainUntil = ''
        LastMessage = ''
        History = @()
    }
    if ([string]::IsNullOrWhiteSpace($StatusPath) -or -not (Test-Path -LiteralPath $StatusPath)) { return $default }
    try {
        $raw = Get-Content -LiteralPath $StatusPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $hist = @()
        $rawHist = Get-OffsiteProp $raw 'History' @()
        if ($null -ne $rawHist) { $hist = @($rawHist) }
        $next = [int](Get-OffsiteProp $raw 'NextCopyNumber' 1)
        if ($next -lt 1) { $next = 1 }
        return [PSCustomObject]@{
            Provider = [string](Get-OffsiteProp $raw 'Provider' '')
            LastAttempt = [string](Get-OffsiteProp $raw 'LastAttempt' '')
            LastSuccess = [bool](Get-OffsiteProp $raw 'LastSuccess' $false)
            LastError = [string](Get-OffsiteProp $raw 'LastError' '')
            LastCopyNumber = [int](Get-OffsiteProp $raw 'LastCopyNumber' 0)
            NextCopyNumber = $next
            LastObject = [string](Get-OffsiteProp $raw 'LastObject' '')
            LastTarget = [string](Get-OffsiteProp $raw 'LastTarget' '')
            LastRetainUntil = [string](Get-OffsiteProp $raw 'LastRetainUntil' '')
            LastMessage = [string](Get-OffsiteProp $raw 'LastMessage' '')
            History = @($hist)
        }
    } catch {
        return $default
    }
}

function Save-OffsiteStatus {
    param([string]$StatusPath = "", $Status)
    if ([string]::IsNullOrWhiteSpace($StatusPath)) { $StatusPath = Get-OffsiteStatusPath }
    try {
        $dir = Split-Path -Parent $StatusPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $Status | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $StatusPath -Encoding UTF8
        return $true
    } catch {
        Write-Log "Could not save offsite status: $_" "WARN"
        return $false
    }
}

function Update-OffsiteStatus {
    param([string]$StatusPath = "", $Result)
    if ([string]::IsNullOrWhiteSpace($StatusPath)) { $StatusPath = Get-OffsiteStatusPath }
    $now = (Get-Date).ToString('o')
    $old = Get-OffsiteStatus -StatusPath $StatusPath
    $success = [bool](Get-OffsiteProp $Result 'Success' $false)
    $created = [bool](Get-OffsiteProp $Result 'Created' $false)
    $copyNum = [int](Get-OffsiteProp $Result 'CopyNumber' 0)
    $provider = [string](Get-OffsiteProp $Result 'Provider' ($old.Provider))
    $message = [string](Get-OffsiteProp $Result 'Message' '')
    $objectName = [string](Get-OffsiteProp $Result 'ObjectName' '')
    $target = [string](Get-OffsiteProp $Result 'Target' '')
    $retainUntil = [string](Get-OffsiteProp $Result 'RetainUntil' '')
    $sizeBytes = [long](Get-OffsiteProp $Result 'SizeBytes' 0)

    $history = New-Object System.Collections.Generic.List[object]
    if ($success -or $created) {
        $history.Add([PSCustomObject]@{
            Time = $now
            Success = $success
            CopyNumber = $copyNum
            Provider = $provider
            Target = $target
            Object = $objectName
            RetainUntil = $retainUntil
            SizeBytes = $sizeBytes
            Message = $message
        }) | Out-Null
    }
    foreach ($h in @($old.History)) {
        if ($history.Count -ge 20) { break }
        if ($null -ne $h) { $history.Add($h) | Out-Null }
    }

    $nextNum = [int]$old.NextCopyNumber
    if ($nextNum -lt 1) { $nextNum = 1 }
    if (($success -or $created) -and $copyNum -ge $nextNum) { $nextNum = $copyNum + 1 }

    $lastSuccess = $success
    $lastAttempt = $now
    $lastError = if ($success) { '' } else { $message }
    $lastCopy = if ($success -or $created) { $copyNum } else { [int]$old.LastCopyNumber }
    $lastObject = if ($success -or $created) { $objectName } else { [string]$old.LastObject }
    $lastTarget = if ($success -or $created) { $target } else { [string]$old.LastTarget }
    $lastRetain = if ($success -or $created) { $retainUntil } else { [string]$old.LastRetainUntil }

    $newStatus = [PSCustomObject]@{
        Provider = $provider
        LastAttempt = $lastAttempt
        LastSuccess = $lastSuccess
        LastError = $lastError
        LastCopyNumber = $lastCopy
        NextCopyNumber = $nextNum
        LastObject = $lastObject
        LastTarget = $lastTarget
        LastRetainUntil = $lastRetain
        LastMessage = $message
        History = @($history.ToArray())
    }
    $null = Save-OffsiteStatus -StatusPath $StatusPath -Status $newStatus
    return $newStatus
}

function Format-OffsiteTimestamp {
    param([string]$Value = "")
    if ([string]::IsNullOrWhiteSpace($Value)) { return "" }
    try {
        $dt = [datetime]::Parse($Value, [System.Globalization.CultureInfo]::InvariantCulture,
            ([System.Globalization.DateTimeStyles]::RoundtripKind -bor [System.Globalization.DateTimeStyles]::AllowWhiteSpaces))
        return $dt.ToLocalTime().ToString('yyyy-MM-dd HH:mm')
    } catch {
        return $Value
    }
}

function Get-OffsiteStatusSummary {
    param($Options = $null, [string]$StatusPath = "")
    if ($null -eq $Options) { $Options = Get-OffsiteOptionsFromCurrentContext }
    if ([string]::IsNullOrWhiteSpace($StatusPath)) { $StatusPath = Get-OffsiteStatusPath }
    $provider = Convert-OffsiteProviderToCode ([string](Get-OffsiteProp $Options 'Provider' 'Off'))
    $label = Get-OffsiteProviderLabel $provider
    $policy = Get-OffsiteRetentionPolicyText $Options
    $validation = Test-OffsiteOptions $Options
    $enabled = ($provider -ne 'Off')
    $status = Get-OffsiteStatus -StatusPath $StatusPath

    $targetText = ''
    if ($provider -eq 'Folder') {
        $targetText = [string](Get-OffsiteProp $Options 'LocalPath' '')
    } elseif ($provider -eq 'S3') {
        $bucket = [string](Get-OffsiteProp $Options 'S3Bucket' '')
        $prefix = [string](Get-OffsiteProp $Options 'S3Prefix' '')
        $targetText = "s3://$bucket"
        if (-not [string]::IsNullOrWhiteSpace($prefix)) { $targetText += "/$prefix" }
    } elseif ($provider -eq 'Azure') {
        try {
            $u = [Uri]([string](Get-OffsiteProp $Options 'AzureContainerUrl' ''))
            $targetText = $u.GetLeftPart([UriPartial]::Path)
        } catch { $targetText = '' }
    }

    $level = 'warn'
    $stateText = ''
    $lastSuccess = $false
    $lastAttemptFmt = Format-OffsiteTimestamp ([string]$status.LastAttempt)
    $lastRetainFmt = Format-OffsiteTimestamp ([string]$status.LastRetainUntil)
    if (-not $enabled) {
        $stateText = 'Not configured'
        $level = 'warn'
    } elseif (-not $validation.Valid) {
        $stateText = "Invalid configuration: $($validation.Message)"
        $level = 'error'
    } elseif ([string]$status.Provider -eq $provider -and [bool]$status.LastSuccess) {
        $lastSuccess = $true
        $level = 'ok'
        $stateText = "Last copy #$($status.LastCopyNumber) OK at $lastAttemptFmt"
        if (-not [string]::IsNullOrWhiteSpace($lastRetainFmt)) {
            $stateText += "; retain until $lastRetainFmt"
        }
    } elseif ([string]$status.Provider -eq $provider -and -not [string]::IsNullOrWhiteSpace([string]$status.LastAttempt) -and -not [bool]$status.LastSuccess) {
        $level = 'error'
        $stateText = "Last attempt FAILED at $lastAttemptFmt"
        if (-not [string]::IsNullOrWhiteSpace([string]$status.LastError)) {
            $stateText += ": $($status.LastError)"
        }
    } else {
        $level = 'warn'
        $stateText = "Configured - no copy yet ($policy)"
    }

    $panelText = ''
    if (-not $enabled) {
        $panelText = 'Copy 3 — Offsite/offline  |  NOT CONFIGURED — configure Offsite Immutable Copies in Section ⑤ or store a USB copy unplugged manually'
    } else {
        $panelText = "Copy 3 — Offsite/offline ($label)  |  $stateText"
    }
    $detailText = if (-not $enabled) {
        'Offsite: disabled (select a provider above to add Copy 3 to the 3-2-1 status)'
    } else {
        "Offsite: $stateText  |  Policy: $policy"
    }

    return [PSCustomObject]@{
        Provider = $provider
        ProviderLabel = $label
        Enabled = $enabled
        Valid = [bool]$validation.Valid
        ValidationMessage = $validation.Message
        PolicyText = $policy
        TargetText = $targetText
        StatusText = $stateText
        DetailText = $detailText
        PanelText = $panelText
        Level = $level
        LastSuccess = $lastSuccess
        LastAttempt = [string]$status.LastAttempt
        LastAttemptDisplay = $lastAttemptFmt
        LastCopyNumber = [int]$status.LastCopyNumber
        LastTarget = [string]$status.LastTarget
        LastRetainUntil = [string]$status.LastRetainUntil
        LastRetainUntilDisplay = $lastRetainFmt
        LastError = [string]$status.LastError
        Status = $status
    }
}

function Get-OffsiteLocalCopies {
    param([string]$Destination, [string]$VaultBaseName)
    $out = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Destination) -or [string]::IsNullOrWhiteSpace($VaultBaseName)) { return @() }
    if (-not (Test-Path -LiteralPath $Destination)) { return @() }
    $escaped = [regex]::Escape($VaultBaseName)
    $pattern = '^' + $escaped + '_Offsite_(\d{4,})_(\d{8}_\d{6})\.vhd$'
    try {
        foreach ($f in @(Get-ChildItem -LiteralPath $Destination -Filter ($VaultBaseName + '_Offsite_*.vhd') -File -ErrorAction SilentlyContinue)) {
            if ($f.Name -match $pattern) {
                $out.Add([PSCustomObject]@{
                    Name = $f.Name
                    Path = $f.FullName
                    CopyNumber = [int]$Matches[1]
                    Stamp = [string]$Matches[2]
                    Length = [long]$f.Length
                    LastWriteTime = $f.LastWriteTime
                    IsReadOnly = [bool]$f.IsReadOnly
                }) | Out-Null
            }
        }
    } catch { }
    return @($out.ToArray())
}

function Get-OffsiteBaseName {
    param([string]$VhdPath)
    $leaf = Split-Path -Path $VhdPath -Leaf
    $base = [System.IO.Path]::GetFileNameWithoutExtension($leaf)
    if ([string]::IsNullOrWhiteSpace($base)) { $base = 'Vault' }
    $base = $base -replace '[^A-Za-z0-9._-]', '_'
    return $base
}

function Copy-VaultToOffsiteFolder {
    param([string]$VhdPath, $Options, [int]$CopyNumber = 1, [string]$ObjectName = "", [int]$LimitKBps = 0)
    $provider = 'Folder'
    $localPath = ([string](Get-OffsiteProp $Options 'LocalPath' '')).Trim()
    $days = [int](Get-OffsiteProp $Options 'RetentionDays' 0)
    $keep = [int](Get-OffsiteProp $Options 'KeepCopies' 5)
    if ($keep -lt 1) { $keep = 1 }
    $result = [PSCustomObject]@{
        Success = $false; Created = $false; Provider = $provider; CopyNumber = $CopyNumber
        ObjectName = ''; Target = ''; RetainUntil = ''; SizeBytes = 0; Message = ''; Pruned = @()
    }
    try {
        if (-not (Test-Path -LiteralPath $localPath)) {
            New-Item -ItemType Directory -Path $localPath -Force -ErrorAction Stop | Out-Null
        }
        $base = Get-OffsiteBaseName -VhdPath $VhdPath
        $existing = @(Get-OffsiteLocalCopies -Destination $localPath -VaultBaseName $base)
        $maxExisting = 0
        foreach ($c in $existing) { if ([int]$c.CopyNumber -gt $maxExisting) { $maxExisting = [int]$c.CopyNumber } }
        $num = [Math]::Max($CopyNumber, $maxExisting + 1)
        $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
        $fileName = if (-not [string]::IsNullOrWhiteSpace($ObjectName)) { $ObjectName } else { "$base`_Offsite_$('{0:D4}' -f $num)_$stamp.vhd" }
        $destFile = Join-Path $localPath $fileName
        while (Test-Path -LiteralPath $destFile) {
            $num++
            $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
            $fileName = "$base`_Offsite_$('{0:D4}' -f $num)_$stamp.vhd"
            $destFile = Join-Path $localPath $fileName
        }
        $result.CopyNumber = $num
        $result.ObjectName = $fileName
        $result.Target = $destFile
        $srcLen = [long](Get-Item -LiteralPath $VhdPath -ErrorAction Stop).Length
        if ($LimitKBps -gt 0) {
            Copy-FileWithThrottle -SourcePath $VhdPath -DestinationPath $destFile -LimitKBps $LimitKBps
        } else {
            Copy-Item -LiteralPath $VhdPath -Destination $destFile -Force -ErrorAction Stop
        }
        $result.Created = $true
        $dstLen = [long](Get-Item -LiteralPath $destFile -ErrorAction Stop).Length
        if ($dstLen -ne $srcLen) {
            throw "Size mismatch after copy ($dstLen bytes vs $srcLen bytes)."
        }
        Set-ItemProperty -LiteralPath $destFile -Name IsReadOnly -Value $true -ErrorAction Stop
        $result.SizeBytes = $dstLen
        $now = Get-Date
        if ($days -gt 0) { $result.RetainUntil = $now.ToUniversalTime().AddDays($days).ToString('o') }

        # Retention policy: always keep the newest $keep copies; older copies are
        # pruned only once they are also older than RetentionDays (when > 0).
        $pruned = New-Object System.Collections.Generic.List[string]
        $after = @(Get-OffsiteLocalCopies -Destination $localPath -VaultBaseName $base | Sort-Object CopyNumber)
        if ($after.Count -gt $keep) {
            $candidateCount = $after.Count - $keep
            for ($i = 0; $i -lt $candidateCount; $i++) {
                $c = $after[$i]
                if ([int]$c.CopyNumber -eq $num) { continue }
                $ageDays = ($now - [datetime]$c.LastWriteTime).TotalDays
                if ($days -le 0 -or $ageDays -ge $days) {
                    try {
                        Set-ItemProperty -LiteralPath $c.Path -Name IsReadOnly -Value $false -ErrorAction SilentlyContinue
                        Remove-Item -LiteralPath $c.Path -Force -ErrorAction Stop
                        $pruned.Add($c.Name) | Out-Null
                    } catch {
                        Write-Log "Offsite retention could not prune '$($c.Name)': $_" "WARN"
                    }
                }
            }
        }
        $result.Pruned = @($pruned.ToArray())
        $msg = "Copied to '$destFile' as copy #$num"
        if ($pruned.Count -gt 0) { $msg += " (pruned $($pruned.Count) old copy/copies)" }
        $result.Message = $msg
        $result.Success = $true
    } catch {
        $result.Created = $false
        $result.Success = $false
        $result.Message = "USB / folder offsite copy failed: $($_.Exception.Message)"
        if (-not [string]::IsNullOrWhiteSpace($result.Target) -and (Test-Path -LiteralPath $result.Target)) {
            try {
                Set-ItemProperty -LiteralPath $result.Target -Name IsReadOnly -Value $false -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $result.Target -Force -ErrorAction SilentlyContinue
            } catch { }
        }
    }
    return $result
}

function Get-OffsiteConfigFieldsFromUI {
    $provider = 'Off'
    if ($script:cmbOffsiteProvider) {
        $provider = Convert-OffsiteProviderIndexToCode -Index ([int]$script:cmbOffsiteProvider.SelectedIndex)
    }
    $days = 30
    if ($script:numOffsiteRetentionDays) { $days = [int]$script:numOffsiteRetentionDays.Value }
    $keep = 5
    if ($script:numOffsiteKeepCopies) { $keep = [int]$script:numOffsiteKeepCopies.Value }
    $localPath = ""
    if ($script:txtOffsiteLocalPath) { $localPath = $script:txtOffsiteLocalPath.Text.Trim() }
    $s3Endpoint = ""
    if ($script:txtOffsiteS3Endpoint) { $s3Endpoint = $script:txtOffsiteS3Endpoint.Text.Trim() }
    $s3Region = "us-east-1"
    if ($script:txtOffsiteS3Region) { $s3Region = $script:txtOffsiteS3Region.Text.Trim() }
    $s3Bucket = ""
    if ($script:txtOffsiteS3Bucket) { $s3Bucket = $script:txtOffsiteS3Bucket.Text.Trim() }
    $s3Prefix = "securevault/"
    if ($script:txtOffsiteS3Prefix) { $s3Prefix = $script:txtOffsiteS3Prefix.Text.Trim() }
    $s3AccessKey = ""
    if ($script:txtOffsiteS3AccessKey) { $s3AccessKey = $script:txtOffsiteS3AccessKey.Text.Trim() }
    $s3SecretKey = ""
    if ($script:txtOffsiteS3SecretKey) { $s3SecretKey = [string]$script:txtOffsiteS3SecretKey.Text }
    $s3Mode = "COMPLIANCE"
    if ($script:cmbOffsiteS3Mode -and [int]$script:cmbOffsiteS3Mode.SelectedIndex -eq 1) { $s3Mode = "GOVERNANCE" }
    $azureUrl = ""
    if ($script:txtOffsiteAzureUrl) { $azureUrl = $script:txtOffsiteAzureUrl.Text.Trim() }
    $azurePrefix = "securevault/"
    if ($script:txtOffsiteAzurePrefix) { $azurePrefix = $script:txtOffsiteAzurePrefix.Text.Trim() }
    return @{
        OffsiteProvider = $provider
        OffsiteLocalPath = $localPath
        OffsiteRetentionDays = $days
        OffsiteKeepCopies = $keep
        OffsiteS3Endpoint = $s3Endpoint
        OffsiteS3Region = $s3Region
        OffsiteS3Bucket = $s3Bucket
        OffsiteS3Prefix = $s3Prefix
        OffsiteS3AccessKey = $s3AccessKey
        OffsiteS3SecretKey = $s3SecretKey
        OffsiteS3ObjectLockMode = $s3Mode
        OffsiteAzureContainerUrl = $azureUrl
        OffsiteAzurePrefix = $azurePrefix
    }
}

function Get-OffsiteOptionsFromCurrentContext {
    if ($script:cmbOffsiteProvider) {
        return Get-OffsiteOptionsFromSettings (Get-OffsiteConfigFieldsFromUI)
    }
    $src = $null
    try {
        if (Get-Command Get-SelectedVaultEntry -ErrorAction SilentlyContinue) {
            $src = Get-SelectedVaultEntry
        }
    } catch { $src = $null }
    if ($null -eq $src) {
        $src = Get-DefaultVaultSettings
    }
    return Get-OffsiteOptionsFromSettings $src
}

function Resolve-OffsiteOptions {
    param($Options)
    if ($null -eq $Options) {
        if (Get-Command Get-OffsiteOptionsFromCurrentContext -ErrorAction SilentlyContinue) {
            $Options = Get-OffsiteOptionsFromCurrentContext
        } else {
            $Options = @{}
        }
    }
    $hasProvider = $false
    if ($Options -is [System.Collections.IDictionary]) {
        if ($Options.Contains('Provider')) { $hasProvider = $true }
    } else {
        if (($Options.PSObject.Properties.Match('Provider')).Count -gt 0) { $hasProvider = $true }
    }
    if ($hasProvider) { return $Options }
    return Get-OffsiteOptionsFromSettings $Options
}

function ConvertTo-OffsiteUriEncode {
    param([string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return "" }
    $sb = New-Object System.Text.StringBuilder
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Value)
    foreach ($b in $bytes) {
        $isUnreserved = (($b -ge 0x41 -and $b -le 0x5A) -or ($b -ge 0x61 -and $b -le 0x7A) -or
                         ($b -ge 0x30 -and $b -le 0x39) -or $b -eq 0x2D -or $b -eq 0x5F -or $b -eq 0x2E -or $b -eq 0x7E)
        if ($isUnreserved) {
            [void]$sb.Append([char]$b)
        } else {
            [void]$sb.Append(('%{0:X2}' -f $b))
        }
    }
    return $sb.ToString()
}

function ConvertTo-OffsiteEncodedPath {
    param([string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { return "" }
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($seg in @($Path -split '/')) {
        if ([string]::IsNullOrEmpty($seg)) { continue }
        $parts.Add((ConvertTo-OffsiteUriEncode -Value $seg)) | Out-Null
    }
    return ($parts.ToArray() -join '/')
}

function Get-OffsiteSha256Hex {
    param([byte[]]$Bytes)
    if ($null -eq $Bytes) { $Bytes = @() }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($Bytes)
        return ([BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
}

function Get-OffsiteStringSha256Hex {
    param([string]$Text)
    if ($null -eq $Text) { $Text = "" }
    return Get-OffsiteSha256Hex -Bytes ([System.Text.Encoding]::UTF8.GetBytes($Text))
}

function Get-OffsiteFileSha256Hex {
    param([string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $fs = $null
    try {
        $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        $hash = $sha.ComputeHash($fs)
        return ([BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
    } finally {
        if ($fs) { $fs.Dispose() }
        $sha.Dispose()
    }
}

function Get-OffsiteHmacSha256Bytes {
    param([byte[]]$Key, [string]$Text)
    $hmac = New-Object System.Security.Cryptography.HMACSHA256
    try {
        $hmac.Key = $Key
        return $hmac.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Text))
    } finally { $hmac.Dispose() }
}

function Get-OffsiteS3SignatureHeaders {
    param(
        [string]$Method = "PUT",
        [Uri]$Uri,
        [hashtable]$Headers,
        [string]$AccessKey,
        [string]$SecretKey,
        [string]$Region,
        [string]$Service = "s3",
        [datetime]$Now = ([datetime]::UtcNow)
    )
    $all = @{}
    if ($Headers) {
        foreach ($k in @($Headers.Keys)) { $all[[string]$k] = [string]$Headers[$k] }
    }
    $all['host'] = $Uri.Authority
    $nowUtc = $Now.ToUniversalTime()
    $amzDate = $nowUtc.ToString('yyyyMMddTHHmmssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    if ($all.ContainsKey('x-amz-date')) {
        $amzDate = [string]$all['x-amz-date']
    } else {
        $all['x-amz-date'] = $amzDate
    }
    $dateStamp = if ($amzDate.Length -ge 8) { $amzDate.Substring(0, 8) } else { $nowUtc.ToString('yyyyMMdd', [System.Globalization.CultureInfo]::InvariantCulture) }

    $lowerKeys = New-Object System.Collections.Generic.List[string]
    foreach ($k in @($all.Keys)) {
        $lk = ([string]$k).ToLowerInvariant()
        if (-not $lowerKeys.Contains($lk)) { $lowerKeys.Add($lk) | Out-Null }
    }
    $keyArray = $lowerKeys.ToArray()
    [Array]::Sort($keyArray, [System.StringComparer]::Ordinal)

    $canonicalLines = New-Object System.Collections.Generic.List[string]
    foreach ($name in $keyArray) {
        $value = ""
        foreach ($k in @($all.Keys)) {
            if (([string]$k).ToLowerInvariant() -eq $name) {
                $value = ([string]$all[$k]).Trim() -replace '\s+', ' '
                break
            }
        }
        $canonicalLines.Add($name + ':' + $value) | Out-Null
    }
    $canonicalHeaders = (($canonicalLines.ToArray() -join "`n") + "`n")
    $signedHeaders = ($keyArray -join ';')

    $payloadHash = ""
    if ($all.ContainsKey('x-amz-content-sha256')) {
        $payloadHash = [string]$all['x-amz-content-sha256']
    } else {
        $payloadHash = Get-OffsiteStringSha256Hex ""
    }
    $canonicalUri = $Uri.AbsolutePath
    if ([string]::IsNullOrEmpty($canonicalUri)) { $canonicalUri = "/" }
    $canonicalQuery = $Uri.Query
    if ($canonicalQuery.StartsWith("?")) { $canonicalQuery = $canonicalQuery.Substring(1) }

    $canonicalRequest = $Method + "`n" + $canonicalUri + "`n" + $canonicalQuery + "`n" + $canonicalHeaders + "`n" + $signedHeaders + "`n" + $payloadHash
    $scope = $dateStamp + "/" + $Region + "/" + $Service + "/aws4_request"
    $stringToSign = "AWS4-HMAC-SHA256`n" + $amzDate + "`n" + $scope + "`n" + (Get-OffsiteStringSha256Hex -Text $canonicalRequest)

    $kDate = Get-OffsiteHmacSha256Bytes -Key ([System.Text.Encoding]::UTF8.GetBytes("AWS4" + $SecretKey)) -Text $dateStamp
    $kRegion = Get-OffsiteHmacSha256Bytes -Key $kDate -Text $Region
    $kService = Get-OffsiteHmacSha256Bytes -Key $kRegion -Text $Service
    $kSigning = Get-OffsiteHmacSha256Bytes -Key $kService -Text "aws4_request"
    $sigBytes = Get-OffsiteHmacSha256Bytes -Key $kSigning -Text $stringToSign
    $signature = ([BitConverter]::ToString($sigBytes) -replace '-', '').ToLowerInvariant()
    $authorization = "AWS4-HMAC-SHA256 Credential=$AccessKey/$scope, SignedHeaders=$signedHeaders, Signature=$signature"
    return [PSCustomObject]@{
        Authorization = $authorization
        Signature = $signature
        SignedHeaders = $signedHeaders
        Scope = $scope
        AmzDate = $amzDate
        CanonicalRequest = $canonicalRequest
        StringToSign = $stringToSign
    }
}

function Invoke-OffsiteHttpPut {
    param(
        [string]$Uri,
        [hashtable]$Headers,
        [string]$FilePath,
        [long]$ContentLength = -1,
        [int]$TimeoutMs = 3600000,
        [int]$LimitKBps = 0
    )
    $result = [PSCustomObject]@{ Success = $false; StatusCode = 0; ResponseBody = ''; ErrorMessage = '' }
    if ($ContentLength -lt 0) {
        $ContentLength = [long](Get-Item -LiteralPath $FilePath -ErrorAction Stop).Length
    }
    try {
        try {
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        } catch { }
        $req = [System.Net.HttpWebRequest]::Create($Uri)
        $req.Method = 'PUT'
        $req.ContentLength = $ContentLength
        $req.Timeout = $TimeoutMs
        $req.ReadWriteTimeout = $TimeoutMs
        $req.AllowWriteStreamBuffering = $false
        try { $req.ServicePoint.Expect100Continue = $false } catch { }
        $req.KeepAlive = $true
        if ($Headers) {
            foreach ($k in @($Headers.Keys)) {
                $name = [string]$k
                $val = [string]$Headers[$k]
                if ($name -ieq 'Content-Type') { $req.ContentType = $val }
                elseif ($name -ieq 'Host') { $req.Host = $val }
                elseif ($name -ieq 'Content-Length') { }
                else { $req.Headers[$name] = $val }
            }
        }
        $reqStream = $req.GetRequestStream()
        $fs = $null
        try {
            $fs = [System.IO.File]::Open($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
            if ($LimitKBps -gt 0) {
                Copy-StreamWithThrottle -Source $fs -Destination $reqStream -LimitKBps $LimitKBps -BufferSize 65536
            } else {
                $fs.CopyTo($reqStream, 65536)
            }
        } finally {
            if ($fs) { $fs.Dispose() }
            $reqStream.Dispose()
        }
        $resp = $null
        try {
            $resp = [System.Net.HttpWebResponse]$req.GetResponse()
            $result.StatusCode = [int]$resp.StatusCode
            $result.Success = ($result.StatusCode -ge 200 -and $result.StatusCode -lt 300)
            $rs = $resp.GetResponseStream()
            if ($rs) {
                $sr = New-Object System.IO.StreamReader($rs)
                try { $result.ResponseBody = $sr.ReadToEnd() } finally { $sr.Dispose(); $rs.Dispose() }
            }
        } finally {
            if ($resp) { $resp.Dispose() }
        }
    } catch [System.Net.WebException] {
        $we = $_.Exception
        if ($we.Response) {
            try {
                $er = [System.Net.HttpWebResponse]$we.Response
                $result.StatusCode = [int]$er.StatusCode
                $es = $er.GetResponseStream()
                if ($es) {
                    $esr = New-Object System.IO.StreamReader($es)
                    try { $result.ResponseBody = $esr.ReadToEnd() } finally { $esr.Dispose(); $es.Dispose() }
                }
                $er.Dispose()
            } catch { }
        }
        $result.ErrorMessage = $we.Message
    } catch {
        $result.ErrorMessage = $_.Exception.Message
    }
    return $result
}

function Get-OffsiteHttpErrorText {
    param($Result)
    $status = [int](Get-OffsiteProp $Result 'StatusCode' 0)
    $err = [string](Get-OffsiteProp $Result 'ErrorMessage' '')
    $body = [string](Get-OffsiteProp $Result 'ResponseBody' '')
    $detail = ''
    if (-not [string]::IsNullOrWhiteSpace($body)) {
        if ($body -match '(?s)<Message>(.*?)</Message>') { $detail = $Matches[1] }
        elseif ($body -match '"message"\s*:\s*"([^"]+)"') { $detail = $Matches[1] }
        else {
            $detail = ($body -replace '\s+', ' ').Trim()
            if ($detail.Length -gt 200) { $detail = $detail.Substring(0, 200) }
        }
    }
    $parts = New-Object System.Collections.Generic.List[string]
    if ($status -gt 0) { $parts.Add("HTTP $status") | Out-Null }
    if (-not [string]::IsNullOrWhiteSpace($err)) { $parts.Add($err) | Out-Null }
    if (-not [string]::IsNullOrWhiteSpace($detail)) { $parts.Add($detail.Trim()) | Out-Null }
    if ($parts.Count -eq 0) { return "Unknown HTTP error" }
    return ($parts.ToArray() -join ' - ')
}

function New-OffsiteCopyObjectName {
    param([string]$VhdPath, [int]$CopyNumber = 1)
    $base = Get-OffsiteBaseName -VhdPath $VhdPath
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    return ("{0}_Offsite_{1}_{2}.vhd" -f $base, ('{0:D4}' -f $CopyNumber), $stamp)
}

function Invoke-OffsiteS3Upload {
    param(
        [string]$VhdPath,
        $Options,
        [string]$ObjectName = "",
        [int]$CopyNumber = 1,
        [int]$LimitKBps = 0
    )
    $opts = Resolve-OffsiteOptions $Options
    $res = [PSCustomObject]@{
        Success = $false; Created = $false; Provider = 'S3'; CopyNumber = $CopyNumber
        ObjectName = $ObjectName; Target = ''; RetainUntil = ''; SizeBytes = 0; Message = ''
    }
    try {
        $validation = Test-OffsiteOptions $opts
        if (-not $validation.Valid) { throw $validation.Message }
        if (-not (Test-Path -LiteralPath $VhdPath -PathType Leaf)) { throw "Vault file not found: $VhdPath" }
        $endpoint = ([string](Get-OffsiteProp $opts 'S3Endpoint' '')).Trim()
        $bucket = ([string](Get-OffsiteProp $opts 'S3Bucket' '')).Trim()
        $prefix = ([string](Get-OffsiteProp $opts 'S3Prefix' '')).Trim().Trim('/')
        $region = ([string](Get-OffsiteProp $opts 'S3Region' '')).Trim()
        $accessKey = ([string](Get-OffsiteProp $opts 'S3AccessKey' '')).Trim()
        $secretKey = [string](Get-OffsiteProp $opts 'S3SecretKey' '')
        $mode = ([string](Get-OffsiteProp $opts 'S3ObjectLockMode' 'COMPLIANCE')).Trim().ToUpperInvariant()
        $days = [int](Get-OffsiteProp $opts 'RetentionDays' 30)
        if ([string]::IsNullOrWhiteSpace($ObjectName)) {
            $ObjectName = New-OffsiteCopyObjectName -VhdPath $VhdPath -CopyNumber $CopyNumber
        }
        $res.ObjectName = $ObjectName
        $key = if ([string]::IsNullOrWhiteSpace($prefix)) { $ObjectName } else { "$prefix/$ObjectName" }
        $res.Target = "s3://$bucket/$key"
        $baseUri = [Uri]$endpoint
        $basePath = $baseUri.AbsolutePath.TrimEnd('/')
        $bucketEnc = ConvertTo-OffsiteUriEncode -Value $bucket
        $keyEnc = ConvertTo-OffsiteEncodedPath -Path $key
        $url = $baseUri.GetLeftPart([UriPartial]::Authority) + $basePath + '/' + $bucketEnc + '/' + $keyEnc
        $uri = [Uri]$url
        $size = [long](Get-Item -LiteralPath $VhdPath -ErrorAction Stop).Length
        if ($size -gt (5L * 1024L * 1024L * 1024L)) {
            throw "S3 PutObject supports files up to 5 GiB; this vault is $([Math]::Round($size / 1GB, 2)) GiB. Use the folder backend for larger vaults."
        }
        $res.SizeBytes = $size
        $now = [DateTime]::UtcNow
        $amzDate = $now.ToString('yyyyMMddTHHmmssZ', [System.Globalization.CultureInfo]::InvariantCulture)
        $retainUtc = $now.AddDays($days)
        $retainHeader = $retainUtc.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
        $payloadHash = Get-OffsiteFileSha256Hex -Path $VhdPath
        $headers = @{
            'Content-Type' = 'application/octet-stream'
            'x-amz-content-sha256' = $payloadHash
            'x-amz-date' = $amzDate
            'x-amz-object-lock-mode' = $mode
            'x-amz-object-lock-retain-until-date' = $retainHeader
        }
        $sig = Get-OffsiteS3SignatureHeaders -Method 'PUT' -Uri $uri -Headers $headers -AccessKey $accessKey -SecretKey $secretKey -Region $region -Service 's3' -Now $now
        $headers['Authorization'] = $sig.Authorization
        $http = Invoke-OffsiteHttpPut -Uri $uri.AbsoluteUri -Headers $headers -FilePath $VhdPath -ContentLength $size -LimitKBps $LimitKBps
        if (-not $http.Success) {
            $detail = Get-OffsiteHttpErrorText $http
            throw "S3 Object Lock upload failed: $detail"
        }
        $res.Created = $true
        $res.Success = $true
        $res.RetainUntil = $retainUtc.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
        $res.Message = "Uploaded to $($res.Target) as copy #$CopyNumber (Object Lock $mode until $retainHeader)"
    } catch {
        $res.Created = $false
        $res.Success = $false
        $res.Message = $_.Exception.Message
    }
    return $res
}

function Invoke-OffsiteAzureUpload {
    param(
        [string]$VhdPath,
        $Options,
        [string]$ObjectName = "",
        [int]$CopyNumber = 1,
        [int]$LimitKBps = 0
    )
    $opts = Resolve-OffsiteOptions $Options
    $res = [PSCustomObject]@{
        Success = $false; Created = $false; Provider = 'Azure'; CopyNumber = $CopyNumber
        ObjectName = $ObjectName; Target = ''; RetainUntil = ''; SizeBytes = 0; Message = ''
    }
    try {
        $validation = Test-OffsiteOptions $opts
        if (-not $validation.Valid) { throw $validation.Message }
        if (-not (Test-Path -LiteralPath $VhdPath -PathType Leaf)) { throw "Vault file not found: $VhdPath" }
        $containerUrl = ([string](Get-OffsiteProp $opts 'AzureContainerUrl' '')).Trim()
        $prefix = ([string](Get-OffsiteProp $opts 'AzurePrefix' '')).Trim().Trim('/')
        $days = [int](Get-OffsiteProp $opts 'RetentionDays' 30)
        if ([string]::IsNullOrWhiteSpace($ObjectName)) {
            $ObjectName = New-OffsiteCopyObjectName -VhdPath $VhdPath -CopyNumber $CopyNumber
        }
        $res.ObjectName = $ObjectName
        $size = [long](Get-Item -LiteralPath $VhdPath -ErrorAction Stop).Length
        if ($size -gt (5000L * 1024L * 1024L)) {
            throw "Azure Put Blob supports files up to 5000 MiB; this vault is $([Math]::Round($size / 1MB, 1)) MiB. Use the folder backend for larger vaults."
        }
        $res.SizeBytes = $size
        $key = if ([string]::IsNullOrWhiteSpace($prefix)) { $ObjectName } else { "$prefix/$ObjectName" }
        $u = [Uri]$containerUrl
        $authority = $u.GetLeftPart([UriPartial]::Authority)
        $basePath = $u.AbsolutePath.TrimEnd('/')
        $keyEnc = ConvertTo-OffsiteEncodedPath -Path $key
        $blobUrl = $authority + $basePath + '/' + $keyEnc + $u.Query
        $uri = [Uri]$blobUrl
        $res.Target = $authority + $basePath + '/' + $key
        $now = [DateTime]::UtcNow
        $retainUtc = $now.AddDays($days)
        $headers = @{
            'Content-Type' = 'application/octet-stream'
            'x-ms-blob-type' = 'BlockBlob'
            'x-ms-version' = '2021-12-02'
            'x-ms-date' = $now.ToString('R', [System.Globalization.CultureInfo]::InvariantCulture)
            'x-ms-immutability-policy-until-date' = $retainUtc.ToString('R', [System.Globalization.CultureInfo]::InvariantCulture)
            'x-ms-immutability-policy-mode' = 'locked'
        }
        $http = Invoke-OffsiteHttpPut -Uri $uri.AbsoluteUri -Headers $headers -FilePath $VhdPath -ContentLength $size -LimitKBps $LimitKBps
        if (-not $http.Success) {
            $detail = Get-OffsiteHttpErrorText $http
            throw "Azure immutable blob upload failed: $detail"
        }
        $res.Created = $true
        $res.Success = $true
        $res.RetainUntil = $retainUtc.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
        $res.Message = "Uploaded to $($res.Target) as copy #$CopyNumber (immutability policy locked until $($headers['x-ms-immutability-policy-until-date']))"
    } catch {
        $res.Created = $false
        $res.Success = $false
        $res.Message = $_.Exception.Message
    }
    return $res
}

function Invoke-OffsiteCopy {
    param(
        [string]$VhdPath,
        $Options = $null,
        [string]$StatusPath = "",
        [int]$CopyNumber = 0,
        [int]$LimitKBps = 0
    )
    if ([string]::IsNullOrWhiteSpace($StatusPath)) { $StatusPath = Get-OffsiteStatusPath }
    $opts = Resolve-OffsiteOptions $Options
    $provider = Convert-OffsiteProviderToCode ([string](Get-OffsiteProp $opts 'Provider' 'Off'))
    $result = [PSCustomObject]@{
        Success = $true; Created = $false; Skipped = $true; Provider = $provider; CopyNumber = 0
        ObjectName = ''; Target = ''; RetainUntil = ''; SizeBytes = 0; Message = ''; Pruned = @()
    }
    if ($provider -eq 'Off') {
        $result.Message = 'Offsite copies are disabled.'
        return $result
    }
    $result.Skipped = $false
    $validation = Test-OffsiteOptions $opts
    if (-not $validation.Valid) {
        $fail = [PSCustomObject]@{
            Success = $false; Created = $false; Skipped = $false; Provider = $provider; CopyNumber = 0
            ObjectName = ''; Target = ''; RetainUntil = ''; SizeBytes = 0; Message = ("Invalid offsite configuration: " + $validation.Message); Pruned = @()
        }
        $null = Update-OffsiteStatus -StatusPath $StatusPath -Result $fail
        return $fail
    }
    if ([string]::IsNullOrWhiteSpace($VhdPath) -or -not (Test-Path -LiteralPath $VhdPath -PathType Leaf)) {
        $fail = [PSCustomObject]@{
            Success = $false; Created = $false; Skipped = $false; Provider = $provider; CopyNumber = 0
            ObjectName = ''; Target = ''; RetainUntil = ''; SizeBytes = 0; Message = "Vault file not found: $VhdPath"; Pruned = @()
        }
        $null = Update-OffsiteStatus -StatusPath $StatusPath -Result $fail
        return $fail
    }
    $status = Get-OffsiteStatus -StatusPath $StatusPath
    $next = [int]$status.NextCopyNumber
    if ($next -lt 1) { $next = 1 }
    if ($CopyNumber -gt 0) { $next = $CopyNumber }
    $upload = $null
    try {
        switch ($provider) {
            'Folder' {
                $upload = Copy-VaultToOffsiteFolder -VhdPath $VhdPath -Options $opts -CopyNumber $next -LimitKBps $LimitKBps
            }
            'S3' {
                $name = New-OffsiteCopyObjectName -VhdPath $VhdPath -CopyNumber $next
                $upload = Invoke-OffsiteS3Upload -VhdPath $VhdPath -Options $opts -ObjectName $name -CopyNumber $next -LimitKBps $LimitKBps
            }
            'Azure' {
                $name = New-OffsiteCopyObjectName -VhdPath $VhdPath -CopyNumber $next
                $upload = Invoke-OffsiteAzureUpload -VhdPath $VhdPath -Options $opts -ObjectName $name -CopyNumber $next -LimitKBps $LimitKBps
            }
            default {
                $upload = [PSCustomObject]@{
                    Success = $false; Created = $false; Provider = $provider; CopyNumber = $next
                    ObjectName = ''; Target = ''; RetainUntil = ''; SizeBytes = 0; Message = 'Unknown offsite provider.'; Pruned = @()
                }
            }
        }
    } catch {
        $upload = [PSCustomObject]@{
            Success = $false; Created = $false; Provider = $provider; CopyNumber = $next
            ObjectName = ''; Target = ''; RetainUntil = ''; SizeBytes = 0; Message = $_.Exception.Message; Pruned = @()
        }
    }
    $updateResult = [PSCustomObject]@{
        Success = [bool]$upload.Success
        Created = [bool]$upload.Created
        Provider = $provider
        CopyNumber = [int]$upload.CopyNumber
        ObjectName = [string]$upload.ObjectName
        Target = [string]$upload.Target
        RetainUntil = [string]$upload.RetainUntil
        SizeBytes = [long]$upload.SizeBytes
        Message = [string]$upload.Message
    }
    $null = Update-OffsiteStatus -StatusPath $StatusPath -Result $updateResult
    $out = [PSCustomObject]@{
        Success = [bool]$upload.Success
        Created = [bool]$upload.Created
        Skipped = $false
        Provider = $provider
        CopyNumber = [int]$upload.CopyNumber
        ObjectName = [string]$upload.ObjectName
        Target = [string]$upload.Target
        RetainUntil = [string]$upload.RetainUntil
        SizeBytes = [long]$upload.SizeBytes
        Message = [string]$upload.Message
        Pruned = @($upload.Pruned)
    }
    return $out
}

function Update-OffsiteUIState {
    if (-not $script:cmbOffsiteProvider) { return }
    try {
        $provider = Convert-OffsiteProviderIndexToCode -Index ([int]$script:cmbOffsiteProvider.SelectedIndex)
        if ($script:pnlOffsiteFolder) { $script:pnlOffsiteFolder.Visible = ($provider -eq 'Folder') }
        if ($script:pnlOffsiteS3) { $script:pnlOffsiteS3.Visible = ($provider -eq 'S3') }
        if ($script:pnlOffsiteAzure) { $script:pnlOffsiteAzure.Visible = ($provider -eq 'Azure') }
        $opts = Get-OffsiteOptionsFromSettings (Get-OffsiteConfigFieldsFromUI)
        $summary = Get-OffsiteStatusSummary -Options $opts
        if ($script:lblOffsiteStatus) {
            $txt = "Status: " + $summary.StatusText
            if ($summary.Enabled) { $txt = "Status: " + $summary.ProviderLabel + " - " + $summary.StatusText }
            if (-not [string]::IsNullOrWhiteSpace($summary.TargetText)) { $txt += "  |  Target: " + $summary.TargetText }
            $script:lblOffsiteStatus.Text = $txt
            if ($summary.Level -eq 'ok') { $script:lblOffsiteStatus.ForeColor = $clrGreen }
            elseif ($summary.Level -eq 'error') { $script:lblOffsiteStatus.ForeColor = $clrAccent2 }
            else { $script:lblOffsiteStatus.ForeColor = $clrOrange }
        }
    } catch { }
}

function Update-OffsiteUiFromEvent {
    if ($script:SuppressOffsiteEvents) { return }
    Update-OffsiteUIState
    if (Get-Command Update-321Status -ErrorAction SilentlyContinue) { Update-321Status }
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

# ─── ADV-05: PASSWORD ROTATION TRACKING ──────────────────────────────────────
function Get-PasswordAgeInfo {
    param(
        [string]$ChangedAt = "",
        [int]$RotationDays = 90,
        [datetime]$Now = (Get-Date)
    )
    $rotation = if ($RotationDays -lt 0) { 0 } else { $RotationDays }
    $changedDate = $null
    if (-not [string]::IsNullOrWhiteSpace($ChangedAt)) {
        try {
            $changedDate = [datetime]::Parse(
                $ChangedAt,
                [System.Globalization.CultureInfo]::InvariantCulture,
                ([System.Globalization.DateTimeStyles]::RoundtripKind -bor [System.Globalization.DateTimeStyles]::AllowWhiteSpaces))
        } catch {
            try { $changedDate = [datetime]::Parse($ChangedAt) } catch { $changedDate = $null }
        }
    }
    if ($null -eq $changedDate) {
        $untracked = if ($rotation -gt 0) {
            "age not tracked yet (rotation reminder after $rotation days)"
        } else {
            "age not tracked yet"
        }
        return [PSCustomObject]@{
            IsTracked = $false; ChangedAt = ""; AgeDays = $null; RotationDays = $rotation
            RemainingDays = $null; IsOverdue = $false; DisplayText = $untracked
        }
    }
    $days = [Math]::Floor(($Now.ToUniversalTime() - $changedDate.ToUniversalTime()).TotalDays)
    if ($days -lt 0) { $days = 0 }
    $days = [int]$days
    $isOverdue = $false
    $remaining = $null
    if ($rotation -gt 0) {
        $remaining = [int]($rotation - $days)
        if ($remaining -le 0) {
            $isOverdue = $true
            $over = [Math]::Max(0, $days - $rotation)
            $text = "changed $days day(s) ago - rotation due now ($over day(s) overdue, limit $rotation days)"
        } else {
            $text = "changed $days day(s) ago - rotation due in $remaining day(s) (limit $rotation days)"
        }
    } else {
        $text = "changed $days day(s) ago - rotation reminder off"
    }
    return [PSCustomObject]@{
        IsTracked = $true; ChangedAt = $changedDate.ToString("o"); AgeDays = $days; RotationDays = $rotation
        RemainingDays = $remaining; IsOverdue = $isOverdue; DisplayText = $text
    }
}

function Set-VaultPasswordChangedAt {
    param([string]$VaultId = $script:SelectedVaultId, [string]$Timestamp = "", [string]$DriveLetter = "")
    $vid = if ([string]::IsNullOrWhiteSpace($VaultId)) { "primary" } else { [string]$VaultId }
    if ([string]::IsNullOrWhiteSpace($Timestamp)) { $Timestamp = (Get-Date).ToString("o") }
    if (-not [string]::IsNullOrWhiteSpace($DriveLetter)) {
        $ltr = $DriveLetter.Trim().TrimEnd(':').ToUpperInvariant()
        foreach ($raw in @($script:ProfileVaults)) {
            $h = ConvertTo-VaultEntryHashtable -Entry $raw -DefaultId $vid -FallbackName $script:SelectedVaultName
            if (([string]$h['MountLetter']).ToUpperInvariant() -eq $ltr) {
                $vid = [string]$h['Id']
                break
            }
        }
    }
    if (@($script:ProfileVaults).Count -eq 0 -and $script:txtVhdPath -and $script:cmbLetter) {
        try { $null = Sync-CurrentVaultEntry } catch { }
    }
    $applyTimestamp = {
        $updated = $false
        $newList = New-Object System.Collections.Generic.List[object]
        foreach ($raw in @($script:ProfileVaults)) {
            $h = ConvertTo-VaultEntryHashtable -Entry $raw -DefaultId $vid -FallbackName $script:SelectedVaultName
            if ([string]$h['Id'] -eq $vid) {
                $h['PasswordChangedAt'] = $Timestamp
                $updated = $true
            }
            $newList.Add($h)
        }
        if ($updated) { $script:ProfileVaults = @($newList.ToArray()) }
        return $updated
    }
    $changed = & $applyTimestamp
    if (-not $changed -and $script:txtVhdPath -and $script:cmbLetter) {
        try {
            $null = Sync-CurrentVaultEntry
            $changed = & $applyTimestamp
        } catch { }
    }
    if ($changed) { Update-PasswordAgeStatus }
    return [bool]$changed
}

# ADV-08: persist when the vault recovery key was exported/verified so the
# protection health dashboard can flag a missing recovery-key export.
function Set-VaultRecoveryKeyState {
    param(
        [string]$VaultId = $script:SelectedVaultId,
        [string]$DriveLetter = "",
        [string]$ExportedAt = "",
        [string]$VerifiedAt = ""
    )
    if ([string]::IsNullOrWhiteSpace($ExportedAt) -and [string]::IsNullOrWhiteSpace($VerifiedAt)) { return $false }
    $vid = if ([string]::IsNullOrWhiteSpace($VaultId)) { "primary" } else { [string]$VaultId }
    if (-not [string]::IsNullOrWhiteSpace($DriveLetter)) {
        $ltr = $DriveLetter.Trim().TrimEnd(':').ToUpperInvariant()
        foreach ($raw in @($script:ProfileVaults)) {
            $h = ConvertTo-VaultEntryHashtable -Entry $raw -DefaultId $vid -FallbackName $script:SelectedVaultName
            if (([string]$h['MountLetter']).ToUpperInvariant() -eq $ltr) {
                $vid = [string]$h['Id']
                break
            }
        }
    }
    $tv = Get-Variable -Name txtVhdPath -Scope Script -ErrorAction SilentlyContinue
    $cl = Get-Variable -Name cmbLetter -Scope Script -ErrorAction SilentlyContinue
    $applyState = {
        $updated = $false
        $newList = New-Object System.Collections.Generic.List[object]
        foreach ($raw in @($script:ProfileVaults)) {
            $h = ConvertTo-VaultEntryHashtable -Entry $raw -DefaultId $vid -FallbackName $script:SelectedVaultName
            if ([string]$h['Id'] -eq $vid) {
                if (-not [string]::IsNullOrWhiteSpace($ExportedAt)) { $h['RecoveryKeyExportedAt'] = $ExportedAt }
                if (-not [string]::IsNullOrWhiteSpace($VerifiedAt)) { $h['RecoveryKeyVerifiedAt'] = $VerifiedAt }
                $updated = $true
            }
            $newList.Add($h)
        }
        if ($updated) { $script:ProfileVaults = @($newList.ToArray()) }
        return $updated
    }
    $changed = & $applyState
    if (-not $changed -and $tv -and $tv.Value -and $cl -and $cl.Value) {
        try {
            $null = Sync-CurrentVaultEntry
            $changed = & $applyState
        } catch { }
    }
    if ($changed -and $tv -and $tv.Value) {
        if (Get-Command Save-Config -ErrorAction SilentlyContinue) { try { Save-Config } catch { } }
    }
    return [bool]$changed
}

function Update-PasswordAgeStatus {
    if (-not $script:lblPasswordAge) { return }
    $entry = Get-SelectedVaultEntry
    $changed = if ($entry) { [string](Get-VaultEntryField $entry 'PasswordChangedAt' '') } else { '' }
    $rotation = 90
    if ($script:numPasswordDays) {
        $rotation = [int]$script:numPasswordDays.Value
    } elseif ($entry) {
        $raw = Get-VaultEntryField $entry 'PasswordRotationDays' 90
        if ("$raw" -match '^\d+$') { $rotation = [int]$raw }
    }
    $info = Get-PasswordAgeInfo -ChangedAt $changed -RotationDays $rotation
    $script:lblPasswordAge.Text = "Password: $($info.DisplayText)"
    if ($info.IsOverdue) {
        $script:lblPasswordAge.ForeColor = $clrAccent2
    } elseif ($info.IsTracked) {
        $script:lblPasswordAge.ForeColor = $clrGreen
    } else {
        $script:lblPasswordAge.ForeColor = $clrMuted
    }
}

function Show-PasswordRotationReminder {
    if ($script:SilentMode) { return }
    $entry = Get-SelectedVaultEntry
    if ($null -eq $entry) { return }
    $changed = [string](Get-VaultEntryField $entry 'PasswordChangedAt' '')
    $rotation = 90
    if ($script:numPasswordDays) {
        $rotation = [int]$script:numPasswordDays.Value
    } else {
        $raw = Get-VaultEntryField $entry 'PasswordRotationDays' 90
        if ("$raw" -match '^\d+$') { $rotation = [int]$raw }
    }
    $info = Get-PasswordAgeInfo -ChangedAt $changed -RotationDays $rotation
    if (-not $info.IsOverdue) { return }
    if (-not $script:PasswordReminderShown) { $script:PasswordReminderShown = @{} }
    $key = "$($script:CurrentProfile)|$($script:SelectedVaultId)|$($info.AgeDays)|$rotation"
    if ($script:PasswordReminderShown.ContainsKey($key)) { return }
    $script:PasswordReminderShown[$key] = $true
    Write-Log ("Password rotation reminder: " + $info.DisplayText) "WARN"
    Show-MessageBox (
        "Password rotation reminder`n`nVault: $($script:SelectedVaultName)`n$($info.DisplayText)`n`n" +
        "Change the password from Protection Layers -> Change Password, then export the recovery key again if needed.") `
        "Password Rotation Reminder" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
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
    param([string[]]$SourcePaths, [hashtable]$TrackedRoots = $null)
    $issues = [System.Collections.Generic.List[string]]::new()
    # Sources covered by the last successful backup baseline are expected to still
    # have their canary; brand-new sources (no baseline entries yet) are not.
    $tracked = @{}
    if ($null -ne $TrackedRoots) {
        $tracked = $TrackedRoots
    } else {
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
    if (Get-Command Restart-RansomwareMonitor -ErrorAction SilentlyContinue) {
        $monVar = Get-Variable -Name MonitorRunning -Scope Script -ErrorAction SilentlyContinue
        if ($monVar -and $monVar.Value) { Restart-RansomwareMonitor }
    }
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
    param([string]$Status, [string]$Dest, [int]$FileCount, [string]$Duration, [string]$Details = "", [double]$SizeMB = 0)
    try {
        $entryProps = [ordered]@{
            Date     = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
            Status   = $Status
            Files    = $FileCount
            Duration = $Duration
            Dest     = $Dest
            Details  = $Details
        }
        if ($PSBoundParameters.ContainsKey('SizeMB')) {
            $entryProps['SizeMB'] = [Math]::Round([double]$SizeMB, 2)
        }
        $entry = [PSCustomObject]$entryProps
        $history = @()
        if (Test-Path $script:HistoryPath) {
            # Assign before wrapping: in Windows PowerShell 5.1, ConvertFrom-Json
            # emits a JSON array as one object, so @(... | ConvertFrom-Json) would
            # nest the existing entries instead of flattening them.
            $parsedHistory = Get-Content $script:HistoryPath -Raw -Encoding UTF8 |
                             ConvertFrom-Json -ErrorAction SilentlyContinue
            if ($null -ne $parsedHistory) { $history = @($parsedHistory) }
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
        $parsedHistory = Get-Content $script:HistoryPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($null -eq $parsedHistory) { return ,@() }
        return ,@($parsedHistory)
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

# ─── INTEGRITY CHAIN & FULL-VAULT VERIFICATION ───────────────────────────────
function Get-StringSha256 {
    param([string]$Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        $hash  = $sha.ComputeHash($bytes)
        return (($hash | ForEach-Object { $_.ToString('X2') }) -join '')
    } finally {
        $sha.Dispose()
    }
}

function Get-ManifestChainPath {
    param([string]$VaultDrive)
    return (Join-Path "${VaultDrive}:\" "Backup_Integrity\manifest_chain.json")
}

function Add-ManifestChainEntry {
    param(
        [string]$VaultDrive,
        [string]$ManifestPath,
        [string]$Note = ""
    )
    try {
        if (-not (Test-Path -LiteralPath $ManifestPath)) {
            Write-Log "Manifest chain: manifest not found at $ManifestPath" "WARN"
            return $null
        }
        $manifestHash = (Get-FileHash -LiteralPath $ManifestPath -Algorithm SHA256).Hash
        $chainPath = Get-ManifestChainPath -VaultDrive $VaultDrive
        $chainDir  = Split-Path -Parent $chainPath
        if (-not (Test-Path -LiteralPath $chainDir)) {
            New-Item -ItemType Directory -Path $chainDir -Force | Out-Null
        }

        $entries = @()
        if (Test-Path -LiteralPath $chainPath) {
            $raw = Get-Content -LiteralPath $chainPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                $parsed = $raw | ConvertFrom-Json
                if ($null -ne $parsed) { $entries = @($parsed) }
            }
        }

        $seq      = $entries.Count + 1
        $prevHash = if ($entries.Count -gt 0) { [string]$entries[$entries.Count - 1].ChainHash } else { "GENESIS" }
        $timestamp = (Get-Date).ToUniversalTime().ToString('o')
        $material  = "$prevHash|$seq|$timestamp|$manifestHash|$Note"
        $chainHash = Get-StringSha256 -Text $material
        $entry = [PSCustomObject]@{
            Seq            = $seq
            Timestamp      = $timestamp
            ManifestSha256 = $manifestHash
            PrevHash       = $prevHash
            ChainHash      = $chainHash
            Note           = $Note
        }
        $entries = @($entries) + $entry
        $json = ConvertTo-Json -InputObject @($entries) -Depth 4
        $json | Set-Content -LiteralPath $chainPath -Encoding UTF8
        Write-Log "Manifest chain: entry #$seq recorded ($Note)." "INFO"
        return $entry
    } catch {
        Write-Log "Manifest chain error: $_" "WARN"
        return $null
    }
}

function Test-ManifestChain {
    param(
        [string]$VaultDrive = "",
        [string]$ChainPath = ""
    )
    $result = [PSCustomObject]@{
        Valid                = $true
        Exists               = $false
        Count                = 0
        BrokenAt             = 0
        LatestManifestSha256 = ""
        Message              = "No manifest chain yet."
    }
    try {
        if ([string]::IsNullOrWhiteSpace($ChainPath)) {
            if ([string]::IsNullOrWhiteSpace($VaultDrive)) { return $result }
            $ChainPath = Get-ManifestChainPath -VaultDrive $VaultDrive
        }
        if (-not (Test-Path -LiteralPath $ChainPath)) { return $result }
        $result.Exists = $true
        $raw = Get-Content -LiteralPath $ChainPath -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw)) {
            $result.Valid = $false
            $result.Message = "Manifest chain file is empty."
            return $result
        }
        $parsed = $raw | ConvertFrom-Json
        $entries = @()
        if ($null -ne $parsed) { $entries = @($parsed) }
        $result.Count = $entries.Count
        if ($entries.Count -eq 0) {
            $result.Valid = $false
            $result.Message = "Manifest chain has no entries."
            return $result
        }
        $prev = "GENESIS"
        for ($i = 0; $i -lt $entries.Count; $i++) {
            $e = $entries[$i]
            $seq = [int]$e.Seq
            $material  = "$prev|$($e.Seq)|$($e.Timestamp)|$($e.ManifestSha256)|$($e.Note)"
            $expected  = Get-StringSha256 -Text $material
            if (($seq -ne ($i + 1)) -or ([string]$e.PrevHash -ne $prev) -or ([string]$e.ChainHash -ne $expected)) {
                $result.Valid = $false
                $result.BrokenAt = $i + 1
                $result.Message = "Manifest chain BROKEN at entry #$($i + 1) — manifest history may have been tampered with."
                return $result
            }
            $prev = [string]$e.ChainHash
        }
        $result.Valid = $true
        $result.LatestManifestSha256 = [string]$entries[$entries.Count - 1].ManifestSha256
        $result.Message = "Manifest chain valid ($($entries.Count) entries)."
        return $result
    } catch {
        $result.Valid = $false
        $result.Message = "Manifest chain check error: $_"
        return $result
    }
}

# ─── TAMPER-EVIDENT AUDIT LOG (ADV-07) ───────────────────────────────────────
# Append-only JSON Lines log (%APPDATA%\SecureVaultTool\audit_log.jsonl). Every
# entry carries Seq, PrevHash and Hash (SHA-256 over the canonical fields) so
# editing, reordering or deleting entries breaks the chain. audit_log.head.json
# stores the latest head so deletion/truncation of the tail is detectable too.
function Get-AuditLogPathValue {
    param([string]$LogPath = "")
    if (-not [string]::IsNullOrWhiteSpace($LogPath)) { return $LogPath }
    $lpVar = Get-Variable -Name AuditLogPath -Scope Script -ErrorAction SilentlyContinue
    if ($lpVar -and -not [string]::IsNullOrWhiteSpace([string]$lpVar.Value)) { return [string]$lpVar.Value }
    return (Join-Path $env:APPDATA "SecureVaultTool\audit_log.jsonl")
}

function Get-AuditHeadPathValue {
    param([string]$HeadPath = "", [string]$LogPath = "")
    if (-not [string]::IsNullOrWhiteSpace($HeadPath)) { return $HeadPath }
    $lp = Get-AuditLogPathValue -LogPath $LogPath
    return [System.IO.Path]::ChangeExtension($lp, '.head.json')
}

function Get-AuditStringHash {
    param([string]$Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$Text)
        $hash  = $sha.ComputeHash($bytes)
        return (($hash | ForEach-Object { $_.ToString('X2') }) -join '')
    } finally {
        $sha.Dispose()
    }
}

function ConvertTo-AuditLogDetails {
    param([string]$Text, [int]$MaxLength = 2000)
    if ($null -eq $Text) { return "" }
    $s = [string]$Text
    # Never record signed URL query strings or key=value secrets.
    $s = [regex]::Replace($s, '(?i)(https?://[^\s?]+)\?[^\s]*', '$1')
    $s = [regex]::Replace($s, '(?i)\b(sig|sas|password|pwd|secret|token|accesskey|secretkey)\s*=\s*[^&\s;]+', '$1=<redacted>')
    $s = $s -replace "`r`n", ' | '
    $s = $s -replace "[`r`n`t]+", ' | '
    $s = $s.Trim()
    if ($MaxLength -gt 0 -and $s.Length -gt $MaxLength) {
        $s = $s.Substring(0, $MaxLength) + '...'
    }
    return $s
}

function ConvertFrom-AuditJson {
    param([string]$Text)
    # PowerShell 7.5+ parses ISO date strings into DateTime by default, which
    # would change Timestamp text and break hash verification on read-back.
    # Keep every field as its original JSON string for stable hashing.
    $cmd = Get-Command ConvertFrom-Json -ErrorAction SilentlyContinue
    if ($cmd -and (@($cmd.Parameters.Keys) -contains 'DateKind')) {
        return ($Text | ConvertFrom-Json -DateKind String -ErrorAction Stop)
    }
    return ($Text | ConvertFrom-Json -ErrorAction Stop)
}

function Get-AuditEntryField {
    param($Entry, [string]$Name, [string]$Default = "")
    if ($null -eq $Entry) { return $Default }
    try {
        $props = @($Entry.PSObject.Properties.Match($Name))
        if ($props.Count -gt 0 -and $null -ne $props[0].Value) {
            return [string]$props[0].Value
        }
    } catch { }
    return $Default
}

function Get-AuditEntryHash {
    param($Entry)
    $material = @(
        (Get-AuditEntryField $Entry 'Seq'),
        (Get-AuditEntryField $Entry 'Timestamp'),
        (Get-AuditEntryField $Entry 'Event'),
        (Get-AuditEntryField $Entry 'Result'),
        (Get-AuditEntryField $Entry 'Profile'),
        (Get-AuditEntryField $Entry 'VaultId'),
        (Get-AuditEntryField $Entry 'VaultName'),
        (Get-AuditEntryField $Entry 'Actor'),
        (Get-AuditEntryField $Entry 'Machine'),
        (Get-AuditEntryField $Entry 'Details'),
        (Get-AuditEntryField $Entry 'PrevHash')
    ) -join '|'
    return (Get-AuditStringHash -Text $material)
}

function Format-AuditLogTime {
    param([string]$Timestamp)
    if ([string]::IsNullOrWhiteSpace($Timestamp)) { return "" }
    try {
        $dt = [DateTime]::Parse($Timestamp, [System.Globalization.CultureInfo]::InvariantCulture,
                                 [System.Globalization.DateTimeStyles]::RoundtripKind)
        return $dt.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss')
    } catch {
        return $Timestamp
    }
}

function Add-AuditLogEntry {
    param(
        [Parameter(Mandatory = $true)][string]$Event,
        [string]$Result = "OK",
        [string]$Details = "",
        [string]$Profile = "",
        [string]$VaultId = "",
        [string]$VaultName = "",
        [string]$Actor = "",
        [string]$Machine = "",
        [string]$Timestamp = "",
        [string]$LogPath = "",
        [string]$HeadPath = ""
    )
    if ([string]::IsNullOrWhiteSpace($Event)) { throw "Audit event name is required." }
    $lp = Get-AuditLogPathValue -LogPath $LogPath
    $hp = Get-AuditHeadPathValue -HeadPath $HeadPath -LogPath $lp
    $dir = Split-Path -Parent $lp
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }

    # Refuse to extend a log that already fails verification. Otherwise a
    # deleted tail (or edited entry) could be hidden by the next append and the
    # new head anchor would legitimise the truncated chain.
    $logExists  = Test-Path -LiteralPath $lp -PathType Leaf
    $headExists = Test-Path -LiteralPath $hp -PathType Leaf
    $lastSeq  = 0
    $prevHash = "GENESIS"
    if ($logExists -or $headExists) {
        $pre = Test-AuditLog -LogPath $lp -HeadPath $hp
        if (-not $pre.Valid) {
            throw "Existing audit log failed verification; refusing to append: $($pre.Error)"
        }
        if ($pre.Exists) {
            $lastSeq  = [int]$pre.LastSeq
            $prevHash = [string]$pre.LastHash
        }
    }

    if ([string]::IsNullOrWhiteSpace($Profile)) {
        $pv = Get-Variable -Name CurrentProfile -Scope Script -ErrorAction SilentlyContinue
        if ($pv -and -not [string]::IsNullOrWhiteSpace([string]$pv.Value)) { $Profile = [string]$pv.Value }
        if ([string]::IsNullOrWhiteSpace($Profile)) { $Profile = "Default" }
    }
    if ([string]::IsNullOrWhiteSpace($VaultId)) {
        $vv = Get-Variable -Name SelectedVaultId -Scope Script -ErrorAction SilentlyContinue
        if ($vv -and -not [string]::IsNullOrWhiteSpace([string]$vv.Value)) { $VaultId = [string]$vv.Value }
        if ([string]::IsNullOrWhiteSpace($VaultId)) { $VaultId = "primary" }
    }
    if ([string]::IsNullOrWhiteSpace($VaultName)) {
        $vn = Get-Variable -Name SelectedVaultName -Scope Script -ErrorAction SilentlyContinue
        if ($vn -and -not [string]::IsNullOrWhiteSpace([string]$vn.Value)) { $VaultName = [string]$vn.Value }
        if ([string]::IsNullOrWhiteSpace($VaultName)) { $VaultName = "Main Vault" }
    }
    if ([string]::IsNullOrWhiteSpace($Actor))   { $Actor   = [Environment]::UserName }
    if ([string]::IsNullOrWhiteSpace($Machine)) { $Machine = [Environment]::MachineName }
    if ([string]::IsNullOrWhiteSpace($Timestamp)) {
        $Timestamp = (Get-Date).ToUniversalTime().ToString('o')
    }

    $seq = $lastSeq + 1
    $entry = [PSCustomObject]@{
        Seq       = $seq
        Timestamp = $Timestamp
        Event     = $Event.Trim()
        Result    = $Result
        Profile   = $Profile
        VaultId   = $VaultId
        VaultName = $VaultName
        Actor     = $Actor
        Machine   = $Machine
        Details   = (ConvertTo-AuditLogDetails -Text $Details)
        PrevHash  = $prevHash
        Hash      = ""
    }
    $hash = Get-AuditEntryHash -Entry $entry
    $entry.Hash = $hash

    $json = $entry | ConvertTo-Json -Compress -Depth 3
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::AppendAllText($lp, $json + "`r`n", $utf8)

    $head = [PSCustomObject]@{
        Count     = $seq
        LastSeq   = $seq
        LastHash  = $hash
        UpdatedAt = $Timestamp
    }
    $headDir = Split-Path -Parent $hp
    if ($headDir -and -not (Test-Path -LiteralPath $headDir)) {
        New-Item -ItemType Directory -Path $headDir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($hp, ($head | ConvertTo-Json -Compress -Depth 3), $utf8)
    return $entry
}

function Write-AuditEvent {
    param(
        [Parameter(Mandatory = $true)][string]$Event,
        [string]$Result = "OK",
        [string]$Details = "",
        [string]$Profile = "",
        [string]$VaultId = "",
        [string]$VaultName = ""
    )
    try {
        $null = Add-AuditLogEntry -Event $Event -Result $Result -Details $Details `
                    -Profile $Profile -VaultId $VaultId -VaultName $VaultName
        if (Get-Command Update-AuditStatus -ErrorAction SilentlyContinue) {
            try { Update-AuditStatus } catch { }
        }
        return $true
    } catch {
        if (Get-Command Write-Log -ErrorAction SilentlyContinue) {
            try { Write-Log "Audit log write failed: $($_.Exception.Message)" "WARN" } catch { }
        }
        return $false
    }
}

function Update-AuditStatus {
    $lblVar = Get-Variable -Name lblAuditStatus -Scope Script -ErrorAction SilentlyContinue
    if (-not $lblVar -or -not $lblVar.Value) { return }
    try {
        $summary = Get-AuditLogSummary
        $label = $lblVar.Value
        $text = "Audit: $($summary.StatusText)  |  Last: $($summary.LastText)  |  $($summary.EventsText)"
        $label.Text = $text
        $greenVar   = Get-Variable -Name clrGreen -Scope Script -ErrorAction SilentlyContinue
        $orangeVar  = Get-Variable -Name clrOrange -Scope Script -ErrorAction SilentlyContinue
        $mutedVar   = Get-Variable -Name clrMuted -Scope Script -ErrorAction SilentlyContinue
        $accent2Var = Get-Variable -Name clrAccent2 -Scope Script -ErrorAction SilentlyContinue
        if ($summary.Level -eq 'ok' -and $greenVar) { $label.ForeColor = $greenVar.Value }
        elseif ($summary.Level -eq 'error' -and $accent2Var) { $label.ForeColor = $accent2Var.Value }
        elseif ($summary.Level -eq 'none' -and $orangeVar) { $label.ForeColor = $orangeVar.Value }
        elseif ($mutedVar) { $label.ForeColor = $mutedVar.Value }
        $tipVar = Get-Variable -Name auditTip -Scope Script -ErrorAction SilentlyContinue
        if ($tipVar -and $tipVar.Value) {
            $tipText = "$($summary.Message)`nLog: $($summary.LogPath)`nHead: $($summary.HeadPath)"
            $tipVar.Value.SetToolTip($label, $tipText)
        }
    } catch { }
}

function Get-AuditLogEntries {
    param([string]$LogPath = "", [string]$HeadPath = "")
    $lp = Get-AuditLogPathValue -LogPath $LogPath
    $entries = New-Object System.Collections.Generic.List[object]
    if (-not (Test-Path -LiteralPath $lp -PathType Leaf)) { return @() }
    try {
        $raw = [System.IO.File]::ReadAllText($lp, [System.Text.Encoding]::UTF8)
    } catch {
        return @()
    }
    if ([string]::IsNullOrEmpty($raw)) { return @() }
    foreach ($line in @($raw -split "`r?`n")) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try {
            $e = ConvertFrom-AuditJson -Text $line
            if ($null -ne $e) { $entries.Add($e) | Out-Null }
        } catch { }
    }
    return @($entries.ToArray())
}

function Test-AuditLog {
    param([string]$LogPath = "", [string]$HeadPath = "")
    $lp = Get-AuditLogPathValue -LogPath $LogPath
    $hp = Get-AuditHeadPathValue -HeadPath $HeadPath -LogPath $lp
    $result = [PSCustomObject]@{
        Valid          = $true
        Exists         = $false
        EntryCount     = 0
        BrokenAt       = 0
        AnchorChecked  = $false
        AnchorMismatch = $false
        LastSeq        = 0
        LastHash       = ""
        Error          = ""
        Message        = "No audit log yet."
        LogPath        = $lp
        HeadPath       = $hp
    }
    try {
        $anchorSeq  = 0
        $anchorHash = ""
        $hasAnchor  = $false
        if (Test-Path -LiteralPath $hp -PathType Leaf) {
            $result.AnchorChecked = $true
            try {
                $headRaw = [System.IO.File]::ReadAllText($hp, [System.Text.Encoding]::UTF8)
                $headObj = ConvertFrom-AuditJson -Text $headRaw
                $aSeqRaw = Get-AuditEntryField $headObj 'LastSeq'
                if ([string]::IsNullOrWhiteSpace($aSeqRaw)) { $aSeqRaw = Get-AuditEntryField $headObj 'Count' }
                [void][int]::TryParse($aSeqRaw, [ref]$anchorSeq)
                $anchorHash = Get-AuditEntryField $headObj 'LastHash'
                $hasAnchor  = $true
            } catch {
                $result.Valid = $false
                $result.Error = "Audit head anchor is unreadable or corrupt."
                $result.Message = $result.Error
                return $result
            }
        }

        if (-not (Test-Path -LiteralPath $lp -PathType Leaf)) {
            if ($hasAnchor -and $anchorSeq -gt 0) {
                $result.Valid = $false
                $result.AnchorMismatch = $true
                $result.Error = "Audit log file is missing but the head anchor expects $anchorSeq entries (possible deletion)."
                $result.Message = $result.Error
            }
            return $result
        }
        $result.Exists = $true
        if (-not $hasAnchor) {
            $result.Valid = $false
            $result.Error = "Audit head anchor is missing while the log exists (possible deletion or tail truncation)."
            $result.Message = $result.Error
            return $result
        }
        $raw = [System.IO.File]::ReadAllText($lp, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrEmpty($raw)) {
            $result.Valid = $false
            $result.Error = "Audit log file is empty."
            $result.Message = $result.Error
            return $result
        }
        $lines = @($raw -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($lines.Count -eq 0) {
            $result.Valid = $false
            $result.Error = "Audit log file has no entries."
            $result.Message = $result.Error
            return $result
        }

        $prev = "GENESIS"
        $count = 0
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $lineNo = $i + 1
            try {
                $e = ConvertFrom-AuditJson -Text $lines[$i]
            } catch {
                $result.Valid = $false
                $result.BrokenAt = $lineNo
                $result.Error = "Malformed audit log entry #$lineNo (invalid JSON)."
                $result.Message = $result.Error
                return $result
            }
            if ($null -eq $e) {
                $result.Valid = $false
                $result.BrokenAt = $lineNo
                $result.Error = "Malformed audit log entry #$lineNo (empty object)."
                $result.Message = $result.Error
                return $result
            }
            $seqRaw = Get-AuditEntryField $e 'Seq'
            $seq = 0
            if (-not [int]::TryParse($seqRaw, [ref]$seq)) {
                $result.Valid = $false
                $result.BrokenAt = $lineNo
                $result.Error = "Invalid sequence number at audit log entry #$lineNo."
                $result.Message = $result.Error
                return $result
            }
            $storedHash = Get-AuditEntryField $e 'Hash'
            $prevHash   = Get-AuditEntryField $e 'PrevHash'
            if ($seq -ne $lineNo) {
                $result.Valid = $false
                $result.BrokenAt = $lineNo
                $result.Error = "Audit log sequence break at entry #$lineNo (expected $lineNo, found $seq; entries may have been inserted or deleted)."
                $result.Message = $result.Error
                return $result
            }
            if ($prevHash -ne $prev) {
                $result.Valid = $false
                $result.BrokenAt = $lineNo
                $result.Error = "Audit log hash chain break at entry #$lineNo (previous hash mismatch; entries may have been deleted or reordered)."
                $result.Message = $result.Error
                return $result
            }
            $expectedHash = Get-AuditEntryHash -Entry $e
            if ($storedHash -ne $expectedHash) {
                $result.Valid = $false
                $result.BrokenAt = $lineNo
                $result.Error = "Audit log hash mismatch at entry #$lineNo (entry content was modified)."
                $result.Message = $result.Error
                return $result
            }
            $prev = $storedHash
            $count = $lineNo
            $result.LastSeq = $seq
            $result.LastHash = $storedHash
        }
        $result.EntryCount = $count

        if ($anchorSeq -ne $count -or $anchorHash -ne $prev) {
            $result.Valid = $false
            $result.AnchorMismatch = $true
            $result.Error = "Audit log does not match the head anchor (expected $anchorSeq entries; found $count; tail entries may have been deleted or truncated)."
            $result.Message = $result.Error
            return $result
        }
        $result.Message = "Audit log valid ($count entries); hash chain and head anchor verified."
        return $result
    } catch {
        $result.Valid = $false
        $result.Error = "Audit log verification error: $($_.Exception.Message)"
        $result.Message = $result.Error
        return $result
    }
}

function Get-AuditLogSummary {
    param([string]$LogPath = "", [string]$HeadPath = "")
    $lp = Get-AuditLogPathValue -LogPath $LogPath
    $hp = Get-AuditHeadPathValue -HeadPath $HeadPath -LogPath $lp
    $verify = Test-AuditLog -LogPath $lp -HeadPath $hp
    $entries = @(Get-AuditLogEntries -LogPath $lp -HeadPath $hp)
    $counts = [ordered]@{
        Create = 0; Open = 0; Backup = 0; Lock = 0; Resize = 0; Restore = 0; Alert = 0; Verify = 0; Repair = 0
    }
    $otherCount = 0
    $failedCount = 0
    $lastEntry = $null
    foreach ($e in $entries) {
        $ev = Get-AuditEntryField $e 'Event'
        if ($counts.Contains($ev)) { $counts[$ev] = [int]$counts[$ev] + 1 } else { $otherCount++ }
        $res = Get-AuditEntryField $e 'Result'
        if ($res -match 'FAIL|ERR|WARN|ALERT|ABORT') { $failedCount++ }
        $lastEntry = $e
    }
    $eventParts = New-Object System.Collections.Generic.List[string]
    foreach ($k in @('Create','Open','Backup','Lock','Restore','Alert','Verify')) {
        $eventParts.Add("$k $($counts[$k])") | Out-Null
    }
    if ([int]$counts['Resize'] -gt 0) { $eventParts.Add("Resize $($counts['Resize'])") | Out-Null }
    if ([int]$counts['Repair'] -gt 0) { $eventParts.Add("Repair $($counts['Repair'])") | Out-Null }
    if ($otherCount -gt 0) { $eventParts.Add("Other $otherCount") | Out-Null }

    $level = 'none'
    $statusText = 'No audit events yet'
    if ($verify.Valid) {
        if ($verify.Exists) {
            $level = 'ok'
            $statusText = "Valid - $($verify.EntryCount) entries"
        } else {
            $level = 'none'
            $statusText = 'No audit events yet'
        }
    } else {
        $level = 'error'
        $statusText = "TAMPERED - $($verify.Message)"
    }

    $lastTimestamp = ""
    $lastEvent = ""
    $lastResult = ""
    $lastDetails = ""
    $lastText = "None"
    if ($null -ne $lastEntry) {
        $lastTimestamp = Get-AuditEntryField $lastEntry 'Timestamp'
        $lastEvent = Get-AuditEntryField $lastEntry 'Event'
        $lastResult = Get-AuditEntryField $lastEntry 'Result'
        $lastDetails = Get-AuditEntryField $lastEntry 'Details'
        $lastText = (Format-AuditLogTime -Timestamp $lastTimestamp) + " | " + $lastEvent + " [" + $lastResult + "]"
        if (-not [string]::IsNullOrWhiteSpace($lastDetails)) { $lastText += " | " + $lastDetails }
    }

    $recent = New-Object System.Collections.Generic.List[object]
    $n = $entries.Count
    $start = [Math]::Max(0, $n - 10)
    for ($i = $n - 1; $i -ge $start -and $i -ge 0; $i--) {
        $recent.Add($entries[$i]) | Out-Null
    }

    return [PSCustomObject]@{
        Exists         = [bool]$verify.Exists
        Valid          = [bool]$verify.Valid
        EntryCount     = [int]$verify.EntryCount
        BrokenAt       = [int]$verify.BrokenAt
        AnchorChecked  = [bool]$verify.AnchorChecked
        AnchorMismatch = [bool]$verify.AnchorMismatch
        Error          = [string]$verify.Error
        Message        = [string]$verify.Message
        Level          = $level
        StatusText     = $statusText
        EventsText     = ($eventParts -join ' | ')
        EventCounts    = $counts
        FailedCount    = $failedCount
        LastTimestamp  = $lastTimestamp
        LastEvent      = $lastEvent
        LastResult     = $lastResult
        LastDetails    = $lastDetails
        LastText       = $lastText
        RecentEntries  = @($recent.ToArray())
        LogPath        = $lp
        HeadPath       = $hp
    }
}

function Export-AuditLog {
    param(
        [Parameter(Mandatory = $true)][string]$Destination,
        [ValidateSet('Csv','Json','Jsonl')][string]$Format = 'Csv',
        [string]$LogPath = "",
        [string]$HeadPath = ""
    )
    $lp = Get-AuditLogPathValue -LogPath $LogPath
    $hp = Get-AuditHeadPathValue -HeadPath $HeadPath -LogPath $lp
    $res = [PSCustomObject]@{
        Success = $false; Path = $Destination; Format = $Format
        EntryCount = 0; VerificationValid = $false; Message = ""
    }
    try {
        $dest = $Destination
        $ext = if ($Format -eq 'Csv') { 'csv' } elseif ($Format -eq 'Json') { 'json' } else { 'jsonl' }
        if (Test-Path -LiteralPath $dest -PathType Container) {
            $dest = Join-Path $dest ("SecureVault_Audit_" + (Get-Date -Format 'yyyyMMdd_HHmmss') + "." + $ext)
        }
        $parent = Split-Path -Parent $dest
        if ($parent -and -not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        $verify = Test-AuditLog -LogPath $lp -HeadPath $hp
        $entries = @(Get-AuditLogEntries -LogPath $lp -HeadPath $hp)
        $utf8 = [System.Text.UTF8Encoding]::new($false)
        if ($Format -eq 'Csv') {
            $rows = @(foreach ($e in $entries) {
                [PSCustomObject]@{
                    Seq       = (Get-AuditEntryField $e 'Seq')
                    Timestamp = (Get-AuditEntryField $e 'Timestamp')
                    Event     = (Get-AuditEntryField $e 'Event')
                    Result    = (Get-AuditEntryField $e 'Result')
                    Profile   = (Get-AuditEntryField $e 'Profile')
                    VaultId   = (Get-AuditEntryField $e 'VaultId')
                    VaultName = (Get-AuditEntryField $e 'VaultName')
                    Actor     = (Get-AuditEntryField $e 'Actor')
                    Machine   = (Get-AuditEntryField $e 'Machine')
                    Details   = (Get-AuditEntryField $e 'Details')
                    PrevHash  = (Get-AuditEntryField $e 'PrevHash')
                    Hash      = (Get-AuditEntryField $e 'Hash')
                }
            })
            $csv = if ($rows.Count -gt 0) {
                @($rows | ConvertTo-Csv -NoTypeInformation)
            } else {
                @('"Seq","Timestamp","Event","Result","Profile","VaultId","VaultName","Actor","Machine","Details","PrevHash","Hash"')
            }
            [System.IO.File]::WriteAllText($dest, (($csv -join "`r`n") + "`r`n"), $utf8)
        } elseif ($Format -eq 'Json') {
            $payload = [PSCustomObject]@{
                ExportedAt   = (Get-Date).ToUniversalTime().ToString('o')
                LogPath      = $lp
                Verification = $verify
                EntryCount   = $entries.Count
                Entries      = @($entries)
            }
            $json = $payload | ConvertTo-Json -Depth 8
            [System.IO.File]::WriteAllText($dest, $json, $utf8)
        } else {
            $lines = @($entries | ForEach-Object { $_ | ConvertTo-Json -Compress -Depth 4 })
            $outText = if ($lines.Count -gt 0) { (($lines -join "`r`n") + "`r`n") } else { "" }
            [System.IO.File]::WriteAllText($dest, $outText, $utf8)
        }
        $res.Success = $true
        $res.Path = $dest
        $res.EntryCount = $entries.Count
        $res.VerificationValid = [bool]$verify.Valid
        $res.Message = "Exported $($entries.Count) audit entries ($Format) to $dest"
        if (-not $verify.Valid) {
            $res.Message += " - WARNING: audit verification failed: $($verify.Message)"
        }
        return $res
    } catch {
        $res.Success = $false
        $res.Message = "Audit export failed: $($_.Exception.Message)"
        return $res
    }
}

function Get-BackupFiles {
    param([string]$RootPath)
    if ([string]::IsNullOrWhiteSpace($RootPath) -or -not (Test-Path -LiteralPath $RootPath)) { return @() }
    $metaNames = @("_backup_manifest_sha256.json", "_manifest_after.json", "_manifest_before.json", "_backup_sources.json")
    return @(Get-ChildItem -LiteralPath $RootPath -Recurse -File -Force -ErrorAction SilentlyContinue |
             Where-Object { $metaNames -notcontains $_.Name })
}

function Get-BackupPointManifest {
    param([string]$PointPath)
    $map = @{}
    if ([string]::IsNullOrWhiteSpace($PointPath) -or -not (Test-Path -LiteralPath $PointPath)) { return $map }

    $readManifest = {
        param([string]$FilePath)
        $out = @{}
        try {
            $raw = Get-Content -LiteralPath $FilePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($null -ne $raw) {
                foreach ($prop in $raw.PSObject.Properties) { $out[$prop.Name] = [string]$prop.Value }
            }
        } catch { }
        return $out
    }

    # Full point manifest: Backup_Current uses _backup_manifest_sha256.json; delta
    # snapshots store the pre-backup state in _manifest_before.json (when present).
    $directManifest = $null
    foreach ($cand in @("_backup_manifest_sha256.json", "_manifest_before.json")) {
        $p = Join-Path $PointPath $cand
        if (Test-Path -LiteralPath $p -PathType Leaf) { $directManifest = $p; break }
    }
    if ($directManifest) {
        return (& $readManifest $directManifest)
    }

    $rootItem = Get-Item -LiteralPath $PointPath -Force
    $rootNorm = $rootItem.FullName.TrimEnd('\')

    # Older snapshots only have _manifest_after.json (post-run full state). Rebuild
    # the pre-run point state by overlaying hashes of the old files stored in the
    # snapshot folder (changed + deleted files) on top of the after manifest.
    $afterPath = Join-Path $PointPath "_manifest_after.json"
    if (Test-Path -LiteralPath $afterPath -PathType Leaf) {
        $map = & $readManifest $afterPath
        foreach ($f in @(Get-BackupFiles -RootPath $PointPath)) {
            if ($f.FullName.Length -le $rootNorm.Length) { continue }
            $rel = $f.FullName.Substring($rootNorm.Length + 1)
            try { $map[$rel] = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash } catch { }
        }
        return $map
    }

    foreach ($f in @(Get-BackupFiles -RootPath $PointPath)) {
        if ($f.FullName.Length -le $rootNorm.Length) { continue }
        $rel = $f.FullName.Substring($rootNorm.Length + 1)
        try { $map[$rel] = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash } catch { }
    }
    return $map
}

function Test-FolderIntegrity {
    param(
        [string]$RootPath,
        [hashtable]$Manifest
    )
    if ($null -eq $Manifest) { $Manifest = @{} }
    $missing  = New-Object System.Collections.Generic.List[string]
    $modified = New-Object System.Collections.Generic.List[string]
    $extra    = New-Object System.Collections.Generic.List[string]
    $actual   = @{}

    if (Test-Path -LiteralPath $RootPath) {
        $rootNorm = (Get-Item -LiteralPath $RootPath -Force).FullName.TrimEnd('\')
        foreach ($f in @(Get-BackupFiles -RootPath $RootPath)) {
            if ($f.FullName.Length -le $rootNorm.Length) { continue }
            $rel = $f.FullName.Substring($rootNorm.Length + 1)
            $actual[$rel] = $f.FullName
        }
    }

    $total = 0
    foreach ($rel in @($Manifest.Keys)) {
        $total++
        if (-not $actual.ContainsKey($rel)) {
            $missing.Add([string]$rel) | Out-Null
            continue
        }
        try {
            $actualHash = (Get-FileHash -LiteralPath $actual[$rel] -Algorithm SHA256).Hash
            if ($actualHash -ne [string]$Manifest[$rel]) { $modified.Add([string]$rel) | Out-Null }
        } catch {
            $modified.Add([string]$rel) | Out-Null
        }
    }
    foreach ($rel in @($actual.Keys)) {
        if (-not $Manifest.ContainsKey($rel)) { $extra.Add([string]$rel) | Out-Null }
    }

    return [PSCustomObject]@{
        Total    = $total
        Missing  = @($missing)
        Modified = @($modified)
        Extra    = @($extra)
    }
}

function Test-VaultIntegrity {
    param([string]$VaultDrive)
    $start    = Get-Date
    $currentDir   = "${VaultDrive}:\Backup_Current"
    $manifestPath = Join-Path $currentDir "_backup_manifest_sha256.json"
    $result = [PSCustomObject]@{
        Verified       = $false
        ManifestExists = $false
        Total          = 0
        Missing        = @()
        Modified       = @()
        Extra          = @()
        ChainValid     = $false
        ChainCount     = 0
        ChainMessage   = ""
        ManifestSha256 = ""
        Duration       = 0
        Message        = ""
    }

    try {
        $chain = Test-ManifestChain -VaultDrive $VaultDrive
        $result.ChainValid   = [bool]$chain.Valid
        $result.ChainCount   = [int]$chain.Count
        $result.ChainMessage = [string]$chain.Message

        if (-not (Test-Path -LiteralPath $currentDir)) {
            $result.Message = "Backup_Current not found in vault."
            $result.Duration = [int][Math]::Round(((Get-Date) - $start).TotalSeconds)
            return $result
        }
        if (-not (Test-Path -LiteralPath $manifestPath)) {
            $result.Message = "Integrity manifest not found at $manifestPath."
            $result.Duration = [int][Math]::Round(((Get-Date) - $start).TotalSeconds)
            return $result
        }
        $result.ManifestExists = $true
        try { $result.ManifestSha256 = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash } catch { }

        # The current manifest must match the hash recorded in the latest chain entry.
        if ($chain.Exists -and $result.ChainValid -and
            (-not [string]::IsNullOrWhiteSpace([string]$chain.LatestManifestSha256)) -and
            $result.ManifestSha256 -and ([string]$chain.LatestManifestSha256 -ne $result.ManifestSha256)) {
            $result.ChainValid   = $false
            $result.ChainMessage = "Manifest does not match the latest hash-chain entry — manifest tampering suspected."
        }

        $manifest = Get-BackupPointManifest -PointPath $currentDir
        $scan = Test-FolderIntegrity -RootPath $currentDir -Manifest $manifest
        $result.Total    = [int]$scan.Total
        $result.Missing  = @($scan.Missing)
        $result.Modified = @($scan.Modified)
        $result.Extra    = @($scan.Extra)

        $result.Verified = (($result.Missing.Count -eq 0) -and ($result.Modified.Count -eq 0) -and
                            ($result.Extra.Count -eq 0) -and $result.ChainValid)
        if ($result.Verified) {
            $result.Message = "Integrity OK — $($result.Total) files verified; $($result.ChainMessage)"
        } else {
            $parts = @()
            if (-not $result.ChainValid) { $parts += $result.ChainMessage }
            if ($result.Missing.Count -gt 0)  { $parts += "$($result.Missing.Count) missing" }
            if ($result.Modified.Count -gt 0) { $parts += "$($result.Modified.Count) modified" }
            if ($result.Extra.Count -gt 0)    { $parts += "$($result.Extra.Count) extra/unexpected" }
            $result.Message = "Integrity FAILED — " + ($parts -join "; ")
        }
    } catch {
        $result.Verified = $false
        $result.Message  = "Integrity check error: $_"
    }
    $result.Duration = [int][Math]::Round(((Get-Date) - $start).TotalSeconds)
    return $result
}

function Invoke-VaultVerification {
    param(
        [string]$VaultDrive,
        [string]$Origin = "Manual"
    )
    $res = Test-VaultIntegrity -VaultDrive $VaultDrive
    if ($res.ManifestExists) {
        $manifestPath = Join-Path "${VaultDrive}:\Backup_Current" "_backup_manifest_sha256.json"
        $note = "verify:${Origin}:" + $(if ($res.Verified) { "OK" } else { "FAIL" })
        $null = Add-ManifestChainEntry -VaultDrive $VaultDrive -ManifestPath $manifestPath -Note $note
    }
    if ($res.Verified) {
        Write-Log "Vault integrity verification PASSED — $($res.Total) files verified; $($res.ChainMessage)" "OK"
    } else {
        Write-Log "Vault integrity verification FAILED — $($res.Message)" "ERR"
        if (@($res.Missing).Count -gt 0)  { Write-Log ("Missing: " + (@($res.Missing) -join ", ")) "WARN" }
        if (@($res.Modified).Count -gt 0) { Write-Log ("Modified: " + (@($res.Modified) -join ", ")) "WARN" }
        if (@($res.Extra).Count -gt 0)    { Write-Log ("Extra: " + (@($res.Extra) -join ", ")) "WARN" }
    }
    $status = if ($res.Verified) { "VERIFY" } else { "VERIFY-FAIL" }
    $details = if ($res.Verified) {
        "Integrity OK — $($res.Total) files verified; " + $res.ChainMessage
    } else {
        "Integrity FAIL — " + $res.Message
    }
    Add-BackupHistory -Status $status -Dest "Vault integrity ($Origin)" -FileCount $res.Total `
        -Duration "$($res.Duration)s" -Details $details
    if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
        try {
            Write-AuditEvent -Event "Verify" -Result $(if ($res.Verified) { "OK" } else { "FAIL" }) `
                -Details ("Vault verification ($Origin): " + $details) | Out-Null
        } catch { }
    }
    return $res
}

function Invoke-RestoreDrillFiles {
    param(
        [string]$RootPath,
        [hashtable]$Manifest,
        [string]$WorkDir,
        [int]$SampleCount = 5
    )
    if ($null -eq $Manifest) { $Manifest = @{} }
    $paths = @($Manifest.Keys | Sort-Object)
    if ($SampleCount -gt 0 -and $paths.Count -gt $SampleCount) {
        $step = [Math]::Max([int][Math]::Floor($paths.Count / $SampleCount), 1)
        $picked = @()
        for ($i = 0; $i -lt $paths.Count -and $picked.Count -lt $SampleCount; $i += $step) {
            $picked += [string]$paths[$i]
        }
        $paths = @($picked)
    }
    if (-not (Test-Path -LiteralPath $WorkDir)) {
        New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null
    }
    $failures = New-Object System.Collections.Generic.List[string]
    $checked = 0; $verified = 0
    $rootNorm = if (Test-Path -LiteralPath $RootPath) { (Get-Item -LiteralPath $RootPath -Force).FullName.TrimEnd('\') } else { $RootPath.TrimEnd('\') }
    foreach ($rel in $paths) {
        $checked++
        try {
            $src = Join-Path $rootNorm ([string]$rel)
            if (-not (Test-Path -LiteralPath $src -PathType Leaf)) {
                $failures.Add("$rel (missing in vault)") | Out-Null
                continue
            }
            $dst = Join-Path $WorkDir ([string]$rel)
            $dstDir = Split-Path -Parent $dst
            if ($dstDir -and -not (Test-Path -LiteralPath $dstDir)) {
                New-Item -ItemType Directory -Path $dstDir -Force | Out-Null
            }
            Copy-Item -LiteralPath $src -Destination $dst -Force -ErrorAction Stop
            $actualHash = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash
            if ($actualHash -eq [string]$Manifest[$rel]) {
                $verified++
            } else {
                $failures.Add("$rel (hash mismatch)") | Out-Null
            }
        } catch {
            $failures.Add("$rel ($($_.Exception.Message))") | Out-Null
        }
    }
    return [PSCustomObject]@{
        Checked  = $checked
        Verified = $verified
        Failed   = $failures.Count
        Failures = @($failures)
    }
}

function Start-RestoreDrill {
    param(
        [string]$VaultDrive,
        [int]$SampleCount = 5
    )
    $start = Get-Date
    $currentDir   = "${VaultDrive}:\Backup_Current"
    $manifestPath = Join-Path $currentDir "_backup_manifest_sha256.json"
    if (-not (Test-Path -LiteralPath $manifestPath)) {
        $msg = "No backup manifest found in vault — run a backup first."
        Write-Log "Restore drill FAILED — $msg" "ERR"
        Add-BackupHistory -Status "DRILL-FAIL" -Dest "Restore drill" -FileCount 0 -Duration "0s" -Details $msg
        if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
            try { Write-AuditEvent -Event "Verify" -Result "FAIL" -Details "Restore drill failed: $msg" | Out-Null } catch { }
        }
        return [PSCustomObject]@{
            Passed = $false; Checked = 0; VerifiedCount = 0; FailedCount = 0
            Failures = @("Manifest missing"); Details = $msg; Duration = 0
        }
    }
    $manifest = Get-BackupPointManifest -PointPath $currentDir
    $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("SecureVault_Drill_" + (Get-Date -Format 'yyyyMMdd_HHmmss') + "_" + [guid]::NewGuid().ToString('N').Substring(0,6))
    try {
        $res = Invoke-RestoreDrillFiles -RootPath $currentDir -Manifest $manifest -WorkDir $tempRoot -SampleCount $SampleCount
        $dur = [int][Math]::Round(((Get-Date) - $start).TotalSeconds)
        $passed = ($res.Checked -gt 0) -and ($res.Failed -eq 0) -and ($res.Verified -eq $res.Checked)
        $sampleLabel = if ($SampleCount -gt 0) { "$SampleCount-sample" } else { "full" }
        $details = "Restore drill: $($res.Verified)/$($res.Checked) files verified"
        if ($res.Failed -gt 0) { $details += " — FAILURES: " + (@($res.Failures) -join "; ") }
        if ($passed) {
            Write-Log "Restore drill PASSED — $details" "OK"
        } else {
            Write-Log "Restore drill FAILED — $details" "ERR"
        }
        $status = if ($passed) { "DRILL" } else { "DRILL-FAIL" }
        Add-BackupHistory -Status $status -Dest "Restore drill ($sampleLabel)" -FileCount $res.Checked `
            -Duration "${dur}s" -Details $details
        if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
            try {
                Write-AuditEvent -Event "Verify" -Result $(if ($passed) { "OK" } else { "FAIL" }) `
                    -Details ("Restore drill ($sampleLabel): " + $details) | Out-Null
            } catch { }
        }
        return [PSCustomObject]@{
            Passed = $passed; Checked = [int]$res.Checked; VerifiedCount = [int]$res.Verified
            FailedCount = [int]$res.Failed; Failures = @($res.Failures); Details = $details; Duration = $dur
        }
    } finally {
        try { if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue } } catch { }
    }
}

function Test-VhdFileSignature {
    param([string]$Path)
    try {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
        $fi = Get-Item -LiteralPath $Path -Force
        if ($fi.Length -lt 512) { return $false }
        $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open,
                                    [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            [void]$fs.Seek(-512, [System.IO.SeekOrigin]::End)
            $buf = New-Object byte[] 8
            $n = $fs.Read($buf, 0, 8)
            if ($n -lt 8) { return $false }
            return ([System.Text.Encoding]::ASCII.GetString($buf) -eq "conectix")
        } finally {
            $fs.Close()
        }
    } catch { return $false }
}

function Get-VaultRepairCandidates {
    param(
        [string]$VhdPath,
        [string]$SecondaryPath = ""
    )
    $list = New-Object System.Collections.Generic.List[PSCustomObject]
    if ([string]::IsNullOrWhiteSpace($VhdPath)) { return @() }
    $vhdLeaf = Split-Path $VhdPath -Leaf

    # 1. Secondary copy (if configured and present)
    if (-not [string]::IsNullOrWhiteSpace($SecondaryPath)) {
        try {
            $secFile = Join-Path $SecondaryPath $vhdLeaf
            if ((Test-Path -LiteralPath $secFile -PathType Leaf) -and
                ([System.IO.Path]::GetFullPath($secFile) -ine [System.IO.Path]::GetFullPath($VhdPath))) {
                $fi = Get-Item -LiteralPath $secFile -Force
                $list.Add([PSCustomObject]@{
                    SourceType = "Secondary copy"
                    Path       = $secFile
                    Timestamp  = $fi.LastWriteTimeUtc
                    Size       = $fi.Length
                })
            }
        } catch { Write-Log "Secondary repair candidate scan: $_" "WARN" }
    }

    # 2. VSS shadow copies of the drive hosting the vault
    try {
        $root = [System.IO.Path]::GetPathRoot($VhdPath)
        if ($root -match '^[A-Za-z]:\\$') {
            $relPath = $VhdPath.Substring($root.Length)
            $volName = $null
            try {
                $volOut = @(& mountvol $root /L 2>$null)
                if ($volOut.Count -gt 0) { $volName = (($volOut -join '').Trim()) }
            } catch { }
            if ($volName) {
                $shadows = @(Get-CimInstance -ClassName Win32_ShadowCopy -ErrorAction SilentlyContinue |
                             Where-Object { $_.VolumeName -and ([string]$_.VolumeName).Trim() -ieq $volName.Trim() })
                foreach ($sh in $shadows) {
                    $dev = [string]$sh.DeviceObject
                    if ([string]::IsNullOrWhiteSpace($dev)) { continue }
                    $candidate = $dev.TrimEnd('\') + '\' + $relPath
                    try {
                        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                            $fi = Get-Item -LiteralPath $candidate -Force -ErrorAction Stop
                            $ts = $fi.LastWriteTimeUtc
                            try {
                                if ($sh.InstallDate) {
                                    $ts = [System.Management.ManagementDateTimeConverter]::ToDateTime([string]$sh.InstallDate).ToUniversalTime()
                                }
                            } catch { }
                            $list.Add([PSCustomObject]@{
                                SourceType = "VSS snapshot"
                                Path       = $candidate
                                Timestamp  = $ts
                                Size       = $fi.Length
                            })
                        }
                    } catch { }
                }
            }
        }
    } catch {
        Write-Log "VSS repair candidate scan failed: $_" "WARN"
    }

    return @($list | Sort-Object Timestamp -Descending)
}

function Restore-VaultFromCandidate {
    param(
        [string]$VhdPath,
        [string]$CandidatePath
    )
    try {
        if ([string]::IsNullOrWhiteSpace($VhdPath)) {
            return [PSCustomObject]@{ Success = $false; Message = "No vault path specified."; ForensicPath = ""; Size = 0 }
        }
        if ([string]::IsNullOrWhiteSpace($CandidatePath) -or -not (Test-Path -LiteralPath $CandidatePath -PathType Leaf)) {
            return [PSCustomObject]@{ Success = $false; Message = "Repair source not found: $CandidatePath"; ForensicPath = ""; Size = 0 }
        }
        $attached = Test-VaultDiskAttached -VhdPath $VhdPath
        if ($attached -eq $true) {
            return [PSCustomObject]@{ Success = $false; Message = "Vault is still attached/mounted. Click LOCK VAULT before repairing."; ForensicPath = ""; Size = 0 }
        }
        if (-not (Test-VhdFileSignature -Path $CandidatePath)) {
            return [PSCustomObject]@{ Success = $false; Message = "Repair source is not a valid VHD file: $CandidatePath"; ForensicPath = ""; Size = 0 }
        }

        $forensic = ""
        if (Test-Path -LiteralPath $VhdPath -PathType Leaf) {
            $old = Get-Item -LiteralPath $VhdPath -Force
            if ($old.IsReadOnly) {
                try { $old.IsReadOnly = $false } catch { & attrib.exe -R $VhdPath | Out-Null }
            }
            $forensic = "$VhdPath.damaged_$(Get-Date -Format 'yyyyMMdd_HHmmss')"
            Copy-Item -LiteralPath $VhdPath -Destination $forensic -Force -ErrorAction Stop
        } else {
            $parent = Split-Path -Parent $VhdPath
            if ($parent -and -not (Test-Path -LiteralPath $parent)) {
                New-Item -ItemType Directory -Path $parent -Force | Out-Null
            }
        }

        if (Test-Path -LiteralPath $VhdPath -PathType Leaf) {
            $targetItem = Get-Item -LiteralPath $VhdPath -Force
            if ($targetItem.IsReadOnly) {
                try { $targetItem.IsReadOnly = $false } catch { & attrib.exe -R $VhdPath | Out-Null }
            }
        }
        Copy-Item -LiteralPath $CandidatePath -Destination $VhdPath -Force -ErrorAction Stop
        try {
            $newItem = Get-Item -LiteralPath $VhdPath -Force
            if (-not $newItem.IsReadOnly) { $newItem.IsReadOnly = $true }
        } catch { }

        $size = (Get-Item -LiteralPath $VhdPath -Force).Length
        $msg = "Vault restored from: $CandidatePath"
        if ($forensic) { $msg += "`nDamaged copy preserved at: $forensic" }
        Write-Log $msg "OK"
        if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
            try {
                $auditRepair = "Vault file restored from candidate: $CandidatePath -> $VhdPath"
                if ($forensic) { $auditRepair += "; damaged copy preserved at $forensic" }
                Write-AuditEvent -Event "Restore" -Result "OK" -Details $auditRepair | Out-Null
            } catch { }
        }
        return [PSCustomObject]@{ Success = $true; Message = $msg; ForensicPath = $forensic; Size = $size }
    } catch {
        if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
            try { Write-AuditEvent -Event "Restore" -Result "FAIL" -Details "Vault repair failed for ${VhdPath}: $($_.Exception.Message)" | Out-Null } catch { }
        }
        return [PSCustomObject]@{ Success = $false; Message = "Repair failed: $_"; ForensicPath = ""; Size = 0 }
    }
}

# ─── PRE-OPEN SOURCE CHANGE DETECTION ────────────────────────────────────────
# Fast metadata baseline (size + LastWriteTimeUtc) stored outside the vault so
# source changes can be checked BEFORE the vault is mounted or unlocked.
function Get-SourceBaselinePath {
    if ([string]::IsNullOrWhiteSpace($script:ConfigPath)) { return $null }
    $dir  = Split-Path -Path $script:ConfigPath -Parent
    $leaf = Split-Path -Path $script:ConfigPath -Leaf
    $basePath = $null
    if ($leaf -eq 'config.json') { $basePath = Join-Path $dir 'source_baseline.json' }
    elseif ($leaf -match '^config_(.+)\.json$') { $basePath = Join-Path $dir ("source_baseline_" + $Matches[1] + '.json') }
    else { $basePath = Join-Path $dir 'source_baseline.json' }
    # ADV-04: additional vaults in a profile get their own baseline file.
    $legacy = $false
    try { $legacy = [bool]$script:LegacyVaultConfig } catch { $legacy = $false }
    $vid = ""
    try { $vid = [string]$script:SelectedVaultId } catch { $vid = "" }
    if (-not $legacy -and -not [string]::IsNullOrWhiteSpace($vid) -and $vid -ne 'primary') {
        $safeId = $vid -replace '[^A-Za-z0-9_]', '_'
        $stem = [System.IO.Path]::GetFileNameWithoutExtension($basePath)
        return (Join-Path $dir ($stem + '_' + $safeId + '.json'))
    }
    return $basePath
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

# ─── CONTINUOUS RANSOMWARE MONITOR (ADV-03) ──────────────────────────────────
# A lightweight C# buffer receives FileSystemWatcher events directly on the
# watcher's own callback thread, so no PowerShell event processing or message
# pump is required for events to be captured. A WinForms timer drains the buffer
# on the UI thread while the app is open.
function Initialize-MonitorEventType {
    if ('SecureVaultMonitorBuffer' -as [type]) { return }
    Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;

public class SecureVaultMonitorEvent {
    public DateTime Time { get; set; }
    public string SourcePath { get; set; }
    public string FullPath { get; set; }
    public string ChangeType { get; set; }
    public string OldFullPath { get; set; }
}

public class SecureVaultMonitorBuffer {
    private readonly ConcurrentQueue<SecureVaultMonitorEvent> _queue = new ConcurrentQueue<SecureVaultMonitorEvent>();

    public void Enqueue(string sourcePath, string fullPath, string changeType) {
        Enqueue(sourcePath, fullPath, changeType, null);
    }

    public void Enqueue(string sourcePath, string fullPath, string changeType, string oldFullPath) {
        SecureVaultMonitorEvent item = new SecureVaultMonitorEvent();
        item.Time = DateTime.Now;
        item.SourcePath = sourcePath;
        item.FullPath = fullPath;
        item.ChangeType = changeType;
        item.OldFullPath = oldFullPath;
        _queue.Enqueue(item);
    }

    public void Attach(FileSystemWatcher watcher, string sourcePath) {
        watcher.Changed += delegate(object s, FileSystemEventArgs e) { Enqueue(sourcePath, e.FullPath, "Changed"); };
        watcher.Created += delegate(object s, FileSystemEventArgs e) { Enqueue(sourcePath, e.FullPath, "Created"); };
        watcher.Deleted += delegate(object s, FileSystemEventArgs e) { Enqueue(sourcePath, e.FullPath, "Deleted"); };
        watcher.Renamed += delegate(object s, RenamedEventArgs e) { Enqueue(sourcePath, e.FullPath, "Renamed", e.OldFullPath); };
        watcher.Error += delegate(object s, ErrorEventArgs e) {
            string msg = "";
            try { msg = e.GetException().Message; } catch { msg = "FileSystemWatcher error"; }
            Enqueue(sourcePath, "", "Error", msg);
        };
    }

    public SecureVaultMonitorEvent[] Drain() {
        List<SecureVaultMonitorEvent> list = new List<SecureVaultMonitorEvent>();
        SecureVaultMonitorEvent item;
        while (_queue.TryDequeue(out item)) { list.Add(item); }
        return list.ToArray();
    }

    public int PendingCount { get { return _queue.Count; } }
}
'@
}

function ConvertTo-MonitorProcessList {
    param([string]$Text = '')
    $list = [System.Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($Text)) { return $list.ToArray() }
    $seen = @{}
    foreach ($part in ($Text -split '[,;\r\n]+')) {
        $token = ([string]$part).Trim().Trim('"').Trim("'").Trim()
        if ([string]::IsNullOrWhiteSpace($token)) { continue }
        $key = $token.ToLowerInvariant()
        if (-not $seen.ContainsKey($key)) {
            $seen[$key] = $true
            $list.Add($token)
        }
    }
    return $list.ToArray()
}

function Test-MonitorBurstAnomaly {
    param(
        [object[]]$Events = @(),
        [DateTime]$Now = (Get-Date),
        [int]$WindowSeconds = 10,
        [int]$Threshold = 20
    )
    if ($WindowSeconds -lt 1) { $WindowSeconds = 10 }
    if ($Threshold -lt 1) { $Threshold = 20 }
    $cutoff = $Now.AddSeconds(-$WindowSeconds)
    $pathsSeen = @{}
    $sourcesSeen = @{}
    $samples = [System.Collections.Generic.List[string]]::new()
    $counts = @{ Changed = 0; Created = 0; Deleted = 0; Renamed = 0; Error = 0 }
    $eventCount = 0

    foreach ($e in @($Events)) {
        if ($null -eq $e) { continue }
        $timeProp = $e.PSObject.Properties['Time']
        if (-not $timeProp -or $null -eq $timeProp.Value) { continue }
        $eventTime = [DateTime]$timeProp.Value
        if ($eventTime -lt $cutoff -or $eventTime -gt $Now.AddSeconds(2)) { continue }

        $change = 'Other'
        $changeProp = $e.PSObject.Properties['ChangeType']
        if ($changeProp -and $changeProp.Value) { $change = [string]$changeProp.Value }
        if (-not $counts.ContainsKey($change)) { $counts[$change] = 0 }
        $counts[$change]++
        $eventCount++

        $full = ''
        $fullProp = $e.PSObject.Properties['FullPath']
        if ($fullProp -and $fullProp.Value) { $full = [string]$fullProp.Value }
        $src = ''
        $srcProp = $e.PSObject.Properties['SourcePath']
        if ($srcProp -and $srcProp.Value) { $src = [string]$srcProp.Value }
        if ([string]::IsNullOrWhiteSpace($full)) { $full = "$src|unknown" }
        $pk = $full.ToLowerInvariant()
        if (-not $pathsSeen.ContainsKey($pk)) {
            $pathsSeen[$pk] = $true
            if ($samples.Count -lt 5) { $samples.Add($full) }
        }
        if (-not [string]::IsNullOrWhiteSpace($src)) { $sourcesSeen[$src] = $true }
    }

    $distinct = $pathsSeen.Count
    $suspicious = ($distinct -ge $Threshold)
    $breakdown = (($counts.Keys | Sort-Object | ForEach-Object { "$_=$($counts[$_])" }) -join ', ')
    $message = ''
    if ($suspicious) {
        $message = "Mass file activity burst: $distinct files changed/renamed/deleted in $WindowSeconds s (threshold $Threshold) — possible ransomware activity!"
        if ($sourcesSeen.Count -gt 0) {
            $message += "`nSources: " + (($sourcesSeen.Keys | Sort-Object) -join ', ')
        }
        if ($breakdown) { $message += "`nEvents: $breakdown" }
        if ($samples.Count -gt 0) { $message += "`nExamples: " + ($samples -join ', ') }
    }

    return [PSCustomObject]@{
        Suspicious    = $suspicious
        DistinctFiles = $distinct
        EventCount    = $eventCount
        WindowSeconds = $WindowSeconds
        Threshold     = $Threshold
        Breakdown     = $breakdown
        Sources       = @($sourcesSeen.Keys | Sort-Object)
        Sample        = @($samples.ToArray())
        Message       = $message
    }
}

function Find-UnauthorizedVaultProcesses {
    param(
        [object[]]$Processes = @(),
        [string]$VaultDrive = '',
        [string[]]$AllowedProcesses = @(),
        [int]$CurrentPid = 0
    )
    $unauthorized = [System.Collections.Generic.List[object]]::new()
    if ([string]::IsNullOrWhiteSpace($VaultDrive)) { return $unauthorized.ToArray() }
    $driveMatch = [regex]::Match($VaultDrive.Trim(), '^([A-Za-z])')
    if (-not $driveMatch.Success) { return $unauthorized.ToArray() }
    $driveLetter = $driveMatch.Groups[1].Value.ToUpperInvariant()
    $drivePrefix = "${driveLetter}:\"

    $allowed = [System.Collections.Generic.List[string]]::new()
    foreach ($raw in @($AllowedProcesses)) {
        foreach ($token in @(ConvertTo-MonitorProcessList -Text ([string]$raw))) {
            $t = ([string]$token).Trim()
            if (-not [string]::IsNullOrWhiteSpace($t)) { $allowed.Add($t) }
        }
    }

    $cmdRegex = New-Object System.Text.RegularExpressions.Regex(
        ('(?i)(^|[^A-Za-z0-9_])' + [regex]::Escape($drivePrefix)),
        [System.Text.RegularExpressions.RegexOptions]::None)

    foreach ($proc in @($Processes)) {
        if ($null -eq $proc) { continue }
        $procId = 0
        $idProp = $proc.PSObject.Properties['Id']
        if (-not $idProp) { $idProp = $proc.PSObject.Properties['ProcessId'] }
        if ($idProp -and $idProp.Value) { $procId = [int]$idProp.Value }
        if ($CurrentPid -gt 0 -and $procId -eq $CurrentPid) { continue }
        if ($procId -le 4) { continue }

        $name = ''
        $nameProp = $proc.PSObject.Properties['Name']
        if (-not $nameProp) { $nameProp = $proc.PSObject.Properties['ProcessName'] }
        if ($nameProp -and $nameProp.Value) { $name = [string]$nameProp.Value }

        $path = ''
        $pathProp = $proc.PSObject.Properties['ExecutablePath']
        if (-not $pathProp) { $pathProp = $proc.PSObject.Properties['Path'] }
        if ($pathProp -and $pathProp.Value) { $path = ([string]$pathProp.Value).Trim().Trim('"') }

        $cmd = ''
        $cmdProp = $proc.PSObject.Properties['CommandLine']
        if ($cmdProp -and $cmdProp.Value) { $cmd = [string]$cmdProp.Value }

        $usesVault = $false
        $reason = ''
        if ($path -and $path.StartsWith($drivePrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            $usesVault = $true
            $reason = 'executable is located inside the vault drive'
        } elseif ($cmd -and $cmdRegex.IsMatch($cmd)) {
            $usesVault = $true
            $reason = 'command line references the vault drive'
        }
        if (-not $usesVault) { continue }

        $procNameLower = $name.ToLowerInvariant()
        $procNameBase = $procNameLower -replace '\.exe$', ''
        $pathLower = $path.ToLowerInvariant()
        $pathLeaf = ''
        if ($path) {
            try { $pathLeaf = (Split-Path -Path $path -Leaf).ToLowerInvariant() } catch { $pathLeaf = '' }
        }
        $pathLeafBase = $pathLeaf -replace '\.exe$', ''

        $isAllowed = $false
        foreach ($token in $allowed) {
            $tok = $token.Trim().Trim('"').ToLowerInvariant()
            if ([string]::IsNullOrWhiteSpace($tok)) { continue }
            if ($tok.Contains('\') -or $tok.Contains('/')) {
                $normTok = ($tok -replace '/', '\').TrimEnd('\')
                $normPath = ($pathLower -replace '/', '\').TrimEnd('\')
                if ($normPath -and $normPath -eq $normTok) { $isAllowed = $true; break }
            } else {
                $tokBase = $tok -replace '\.exe$', ''
                if ($procNameLower -eq $tok -or $procNameBase -eq $tokBase -or
                    $pathLeaf -eq $tok -or $pathLeafBase -eq $tokBase) {
                    $isAllowed = $true; break
                }
            }
        }
        if ($isAllowed) { continue }

        $unauthorized.Add([PSCustomObject]@{
            Id          = $procId
            Name        = $name
            Path        = $path
            CommandLine = $cmd
            Reason      = $reason
        })
    }
    return $unauthorized.ToArray()
}

function Start-DefenderQuickScan {
    param([string]$Reason = 'Suspicious ransomware activity detected', [switch]$DryRun)
    $cmd = Get-Command Start-MpScan -ErrorAction SilentlyContinue
    if (-not $cmd) {
        Write-Log "Defender quick scan skipped — Start-MpScan is not available on this system." "WARN"
        return $false
    }
    if ($DryRun) {
        Write-Log "Defender quick scan (dry run) would be triggered: $Reason" "INFO"
        return $true
    }
    try {
        $scriptText = "Start-MpScan -ScanType QuickScan -ErrorAction SilentlyContinue"
        $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($scriptText))
        Start-Process -FilePath 'powershell.exe' `
            -ArgumentList @('-NoProfile','-NonInteractive','-WindowStyle','Hidden','-EncodedCommand',$encoded) `
            -WindowStyle Hidden -ErrorAction Stop | Out-Null
        Write-Log "Windows Defender quick scan triggered: $Reason" "WARN"
        return $true
    } catch {
        Write-Log "Could not start Defender quick scan: $_" "WARN"
        return $false
    }
}

function Get-MonitorTrackedCanaryRoots {
    $tracked = @{}
    $path = Get-SourceBaselinePath
    if ([string]::IsNullOrWhiteSpace($path) -or -not (Test-Path -LiteralPath $path)) {
        $script:MonitorCanaryCacheStamp = $null
        $script:MonitorTrackedCanaryRoots = $tracked
        return $tracked
    }
    try {
        $stamp = "$path|$((Get-Item -LiteralPath $path).LastWriteTimeUtc.Ticks)"
        if ($null -eq $script:MonitorCanaryCacheStamp -or $script:MonitorCanaryCacheStamp -ne $stamp -or
            $null -eq $script:MonitorTrackedCanaryRoots) {
            $saved = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($saved -and $saved.Files) {
                foreach ($p in $saved.Files.PSObject.Properties) {
                    $name = [string]$p.Name
                    $idx = $name.IndexOf('\')
                    $rootKey = if ($idx -ge 0) { $name.Substring(0, $idx) } else { $name }
                    $tracked[$rootKey] = $true
                }
            }
            $script:MonitorCanaryCacheStamp = $stamp
            $script:MonitorTrackedCanaryRoots = $tracked
        }
    } catch { }
    if ($script:MonitorTrackedCanaryRoots) { return $script:MonitorTrackedCanaryRoots }
    return @{}
}

function Invoke-RansomwareAlert {
    param(
        [string]$Kind = 'Suspicious',
        [string]$Message,
        [string[]]$SourcePaths = @(),
        [int]$CooldownSeconds = -1,
        [switch]$DuringBackup
    )
    if ([string]::IsNullOrWhiteSpace($Kind)) { $Kind = 'Suspicious' }
    if ([string]::IsNullOrWhiteSpace($Message)) { return $false }
    if (-not (Get-Variable -Name MonitorAlertCooldown -Scope Script -ErrorAction SilentlyContinue)) {
        $script:MonitorAlertCooldown = @{}
    }
    if ($CooldownSeconds -lt 0) {
        $CooldownSeconds = 60
        $optsVar = Get-Variable -Name MonitorOptions -Scope Script -ErrorAction SilentlyContinue
        if ($optsVar -and $optsVar.Value -and $optsVar.Value.ContainsKey('AlertCooldownSeconds')) {
            $CooldownSeconds = [int]$optsVar.Value.AlertCooldownSeconds
        }
    }
    $backupActive = $false
    $backupVar = Get-Variable -Name BackupInProgress -Scope Script -ErrorAction SilentlyContinue
    if ($backupVar -and $backupVar.Value) { $backupActive = $true }

    $key = $Kind + '|' + $Message
    $now = Get-Date
    if ($script:MonitorAlertCooldown.ContainsKey($key)) {
        $last = [DateTime]$script:MonitorAlertCooldown[$key]
        if (($now - $last).TotalSeconds -lt $CooldownSeconds) {
            if ($backupActive -or $DuringBackup) {
                $script:MonitorBackupPaused = $true
                $script:MonitorPauseReason = $Message
            }
            return $false
        }
    }
    $script:MonitorAlertCooldown[$key] = $now

    Write-Log "RANSOMWARE MONITOR ALERT [$Kind]: $Message" "ERR"
    if (-not (Get-Variable -Name MonitorAlertCount -Scope Script -ErrorAction SilentlyContinue)) {
        $script:MonitorAlertCount = 0
    }
    $script:MonitorAlertCount = [int]$script:MonitorAlertCount + 1
    $script:MonitorLastAlert = [PSCustomObject]@{
        Time    = $now
        Kind    = $Kind
        Message = $Message
        Sources = @($SourcePaths)
    }
    if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
        try {
            $alertDetails = "Ransomware monitor alert [$Kind]: $Message"
            if (@($SourcePaths).Count -gt 0) { $alertDetails += " | sources: " + (@($SourcePaths) -join ", ") }
            Write-AuditEvent -Event "Alert" -Result "ALERT" -Details $alertDetails | Out-Null
        } catch { }
    }

    if ($backupActive -or $DuringBackup) {
        $script:MonitorBackupPaused = $true
        $script:MonitorPauseReason = $Message
        Write-Log "Active backup PAUSED by ransomware monitor — vault should be locked after review." "ERR"
    }

    if (Get-Command Add-BackupHistory -ErrorAction SilentlyContinue) {
        try {
            Add-BackupHistory -Status "ALERT" -Dest $Kind -FileCount 0 -Duration "0s" `
                -Details (($Message -replace "`r?`n", ' | '))
        } catch { }
    }
    if (Get-Command Update-HistoryList -ErrorAction SilentlyContinue) {
        try { Update-HistoryList } catch { }
    }
    if (Get-Command Write-EventNotification -ErrorAction SilentlyContinue) {
        try { Write-EventNotification "SecureVault ransomware monitor alert [$Kind]: $Message" "Warning" } catch { }
    }
    if (Get-Command Send-SecureVaultAlert -ErrorAction SilentlyContinue) {
        try {
            $null = Send-SecureVaultAlert -Severity "Critical" -Title "Ransomware monitor alert [$Kind]" -Message $Message -Config $null
        } catch { }
    } else {
        $url = ''
        $webVar = Get-Variable -Name txtWebhook -Scope Script -ErrorAction SilentlyContinue
        if ($webVar -and $webVar.Value) { $url = [string]$webVar.Value.Text.Trim() }
        if ($url -and (Get-Command Send-WebhookAlert -ErrorAction SilentlyContinue)) {
            try { Send-WebhookAlert -Url $url -Message "SecureVault ALERT [$Kind]: $Message" } catch { }
        }
    }
    if (Get-Command Show-BalloonTip -ErrorAction SilentlyContinue) {
        try { Show-BalloonTip "Ransomware Monitor Alert" $Message "Error" } catch { }
    }

    $defender = $false
    $optsVar = Get-Variable -Name MonitorOptions -Scope Script -ErrorAction SilentlyContinue
    if ($optsVar -and $optsVar.Value -and $optsVar.Value.ContainsKey('DefenderScan')) {
        $defender = [bool]$optsVar.Value.DefenderScan
    }
    if ($defender -and (Get-Command Start-DefenderQuickScan -ErrorAction SilentlyContinue)) {
        try { $null = Start-DefenderQuickScan -Reason $Kind } catch { }
    }

    $statusVar = Get-Variable -Name lblStatus -Scope Script -ErrorAction SilentlyContinue
    if ($statusVar -and $statusVar.Value) {
        try {
            $statusVar.Value.Text = "RANSOMWARE ALERT ($Kind) — review sources; LOCK VAULT when safe"
            $colorVar = Get-Variable -Name clrAccent2 -Scope Script -ErrorAction SilentlyContinue
            if ($colorVar -and $colorVar.Value) { $statusVar.Value.ForeColor = $colorVar.Value }
        } catch { }
    }

    $silent = $false
    $silentVar = Get-Variable -Name SilentMode -Scope Script -ErrorAction SilentlyContinue
    if ($silentVar -and $silentVar.Value) { $silent = $true }
    $formVar = Get-Variable -Name form -Scope Script -ErrorAction SilentlyContinue
    $formVisible = ($formVar -and $formVar.Value -and $formVar.Value.Visible)
    if (-not $silent -and -not $backupActive -and -not $DuringBackup -and $formVisible -and (Get-Command Show-MessageBox -ErrorAction SilentlyContinue)) {
        try {
            Show-MessageBox (
                "RANSOMWARE MONITOR ALERT [$Kind]`n`n$Message`n`n" +
                "The backup was paused/alerted for your protection. Review your source folders and lock the vault if suspicious activity continues.",
                "Ransomware Monitor Alert",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        } catch { }
    }
    return $true
}

function Get-RansomwareMonitorOptions {
    $enabled = $true
    $defender = $false
    $processPolicy = $false
    $allowedText = 'explorer.exe, powershell.exe, pwsh.exe'

    $v = Get-Variable -Name chkMonitor -Scope Script -ErrorAction SilentlyContinue
    if ($v -and $v.Value) { $enabled = [bool]$v.Value.Checked }
    $v = Get-Variable -Name chkMonitorDefender -Scope Script -ErrorAction SilentlyContinue
    if ($v -and $v.Value) { $defender = [bool]$v.Value.Checked }
    $v = Get-Variable -Name chkMonitorProcessPolicy -Scope Script -ErrorAction SilentlyContinue
    if ($v -and $v.Value) { $processPolicy = [bool]$v.Value.Checked }
    $v = Get-Variable -Name txtMonitorAllowed -Scope Script -ErrorAction SilentlyContinue
    if ($v -and $v.Value) {
        $allowedText = [string]$v.Value.Text
        if ([string]::IsNullOrWhiteSpace($allowedText)) { $allowedText = '' }
    }

    $threshold = 20
    $window = 10
    $v = Get-Variable -Name MonitorBurstThreshold -Scope Script -ErrorAction SilentlyContinue
    if ($v -and $v.Value -and [int]$v.Value -gt 0) { $threshold = [int]$v.Value }
    $v = Get-Variable -Name MonitorBurstWindowSeconds -Scope Script -ErrorAction SilentlyContinue
    if ($v -and $v.Value -and [int]$v.Value -gt 0) { $window = [int]$v.Value }

    return @{
        Enabled                = $enabled
        DefenderScan           = $defender
        ProcessPolicy          = $processPolicy
        AllowedProcesses       = @(ConvertTo-MonitorProcessList -Text $allowedText)
        BurstThreshold         = $threshold
        BurstWindowSeconds     = $window
        CanaryIntervalSeconds  = 2
        ProcessIntervalSeconds = 5
        AlertCooldownSeconds   = 60
    }
}

function Update-MonitorStatusLabel {
    $lblVar = Get-Variable -Name lblMonitor -Scope Script -ErrorAction SilentlyContinue
    if (-not $lblVar -or -not $lblVar.Value) { return }
    $lbl = $lblVar.Value
    $running = $false
    $runVar = Get-Variable -Name MonitorRunning -Scope Script -ErrorAction SilentlyContinue
    if ($runVar -and $runVar.Value) { $running = $true }
    $optsVar = Get-Variable -Name MonitorOptions -Scope Script -ErrorAction SilentlyContinue
    $opts = if ($optsVar -and $optsVar.Value) { $optsVar.Value } else { @{} }
    $color = $null
    $colorVar = Get-Variable -Name clrMuted -Scope Script -ErrorAction SilentlyContinue
    if ($colorVar) { $color = $colorVar.Value }
    if ($running) {
        $watchCount = 0
        $wVar = Get-Variable -Name MonitorWatchers -Scope Script -ErrorAction SilentlyContinue
        if ($wVar -and $wVar.Value) { $watchCount = @($wVar.Value).Count }
        $threshold = if ($opts.ContainsKey('BurstThreshold')) { $opts.BurstThreshold } else { 20 }
        $window = if ($opts.ContainsKey('BurstWindowSeconds')) { $opts.BurstWindowSeconds } else { 10 }
        $defOn = if ($opts.ContainsKey('DefenderScan') -and $opts.DefenderScan) { 'ON' } else { 'off' }
        $polOn = if ($opts.ContainsKey('ProcessPolicy') -and $opts.ProcessPolicy) { 'ON' } else { 'off' }
        $lbl.Text = "Monitor: ACTIVE — watching $watchCount source(s) | burst >= $threshold files/${window}s | Defender scan: $defOn | process policy: $polOn"
        $greenVar = Get-Variable -Name clrGreen -Scope Script -ErrorAction SilentlyContinue
        if ($greenVar) { $color = $greenVar.Value }
    } else {
        $lbl.Text = "Monitor: disabled — no live canary or burst monitoring"
    }
    if ($color) {
        try { $lbl.ForeColor = $color } catch { }
    }
}

function Update-RansomwareMonitorOptions {
    $suppressVar = Get-Variable -Name SuppressMonitorEvents -Scope Script -ErrorAction SilentlyContinue
    if ($suppressVar -and $suppressVar.Value) { return }
    $script:MonitorOptions = Get-RansomwareMonitorOptions
    Update-MonitorStatusLabel
}

function Stop-RansomwareMonitor {
    if (-not (Get-Variable -Name MonitorWatchers -Scope Script -ErrorAction SilentlyContinue)) {
        $script:MonitorWatchers = [System.Collections.Generic.List[object]]::new()
    }
    if (-not (Get-Variable -Name MonitorEvents -Scope Script -ErrorAction SilentlyContinue)) {
        $script:MonitorEvents = [System.Collections.Generic.List[object]]::new()
    }
    $timerVar = Get-Variable -Name MonitorTimer -Scope Script -ErrorAction SilentlyContinue
    if ($timerVar -and $timerVar.Value) {
        try { $timerVar.Value.Stop(); $timerVar.Value.Dispose() } catch { }
        $script:MonitorTimer = $null
    }
    if ($script:MonitorWatchers) {
        foreach ($entry in @($script:MonitorWatchers)) {
            if ($null -eq $entry) { continue }
            try { $entry.Watcher.EnableRaisingEvents = $false } catch { }
            try { $entry.Watcher.Dispose() } catch { }
        }
        $script:MonitorWatchers.Clear()
    }
    $script:MonitorBuffer = $null
    $script:MonitorRunning = $false
    $script:MonitorEvents = [System.Collections.Generic.List[object]]::new()
    $script:MonitorSourcePaths = @()
    $script:MonitorSourceRules = @{}
    $script:MonitorCanaryDirty = $true
    $script:MonitorCanaryCacheStamp = $null
    $script:MonitorTrackedCanaryRoots = $null
    $script:MonitorLastCanaryCheck = [DateTime]::MinValue
    $script:MonitorLastProcessCheck = [DateTime]::MinValue
}

function Start-RansomwareMonitor {
    param(
        [string[]]$SourcePaths = @(),
        [string[]]$ExcludePatterns = @(),
        [hashtable]$SourceExcludePatterns = @{},
        [hashtable]$Options = $null
    )
    Stop-RansomwareMonitor
    Initialize-MonitorEventType
    if ($null -eq $Options) { $Options = Get-RansomwareMonitorOptions }
    if ($null -eq $SourceExcludePatterns) { $SourceExcludePatterns = @{} }

    $defaultThreshold = 20
    $defaultWindow = 10
    $thVar = Get-Variable -Name MonitorBurstThreshold -Scope Script -ErrorAction SilentlyContinue
    if ($thVar -and $thVar.Value -and [int]$thVar.Value -gt 0) { $defaultThreshold = [int]$thVar.Value }
    $winVar = Get-Variable -Name MonitorBurstWindowSeconds -Scope Script -ErrorAction SilentlyContinue
    if ($winVar -and $winVar.Value -and [int]$winVar.Value -gt 0) { $defaultWindow = [int]$winVar.Value }

    $normalized = @{
        Enabled                = if ($Options.ContainsKey('Enabled')) { [bool]$Options.Enabled } else { $true }
        DefenderScan           = if ($Options.ContainsKey('DefenderScan')) { [bool]$Options.DefenderScan } else { $false }
        ProcessPolicy          = if ($Options.ContainsKey('ProcessPolicy')) { [bool]$Options.ProcessPolicy } else { $false }
        AllowedProcesses       = @()
        BurstThreshold         = if ($Options.ContainsKey('BurstThreshold') -and [int]$Options.BurstThreshold -gt 0) { [int]$Options.BurstThreshold } else { $defaultThreshold }
        BurstWindowSeconds     = if ($Options.ContainsKey('BurstWindowSeconds') -and [int]$Options.BurstWindowSeconds -gt 0) { [int]$Options.BurstWindowSeconds } else { $defaultWindow }
        CanaryIntervalSeconds  = if ($Options.ContainsKey('CanaryIntervalSeconds') -and [int]$Options.CanaryIntervalSeconds -gt 0) { [int]$Options.CanaryIntervalSeconds } else { 2 }
        ProcessIntervalSeconds = if ($Options.ContainsKey('ProcessIntervalSeconds') -and [int]$Options.ProcessIntervalSeconds -gt 0) { [int]$Options.ProcessIntervalSeconds } else { 5 }
        AlertCooldownSeconds   = if ($Options.ContainsKey('AlertCooldownSeconds') -and [int]$Options.AlertCooldownSeconds -ge 0) { [int]$Options.AlertCooldownSeconds } else { 60 }
    }
    if ($Options.ContainsKey('AllowedProcesses') -and $null -ne $Options.AllowedProcesses) {
        $rawAllowed = $Options.AllowedProcesses
        if ($rawAllowed -is [string]) {
            $normalized.AllowedProcesses = @(ConvertTo-MonitorProcessList -Text ([string]$rawAllowed))
        } else {
            $normalized.AllowedProcesses = @($rawAllowed | ForEach-Object { [string]$_ })
        }
    } else {
        $normalized.AllowedProcesses = @('explorer.exe', 'powershell.exe', 'pwsh.exe')
    }
    $script:MonitorOptions = $normalized

    $script:MonitorSourcePaths = @($SourcePaths | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { [string]$_ })
    $script:MonitorSourceRules = @{}
    $script:MonitorAlertCooldown = @{}
    $script:MonitorEvents = [System.Collections.Generic.List[object]]::new()
    $script:MonitorWatchers = [System.Collections.Generic.List[object]]::new()
    $script:MonitorCanaryDirty = $true
    $script:MonitorCanaryCacheStamp = $null
    $script:MonitorTrackedCanaryRoots = $null
    $script:MonitorLastCanaryCheck = [DateTime]::MinValue
    $script:MonitorLastProcessCheck = [DateTime]::MinValue
    $script:MonitorBackupPaused = $false
    $script:MonitorPauseReason = ""

    if (-not $normalized.Enabled) {
        $script:MonitorRunning = $false
        Update-MonitorStatusLabel
        return
    }

    foreach ($src in $script:MonitorSourcePaths) {
        $rules = @(Get-EffectiveExcludeRules -SourcePath $src -GlobalRules @($ExcludePatterns) -SourceExcludePatterns $SourceExcludePatterns)
        $script:MonitorSourceRules[$src] = $rules
    }

    $script:MonitorBuffer = New-Object SecureVaultMonitorBuffer
    $script:MonitorRunning = $true

    foreach ($src in $script:MonitorSourcePaths) {
        if (-not (Test-Path -LiteralPath $src)) { continue }
        $fsw = $null
        try {
            $fsw = New-Object System.IO.FileSystemWatcher
            if (Test-Path -LiteralPath $src -PathType Container) {
                $fsw.Path = $src
                $fsw.Filter = '*'
                $fsw.IncludeSubdirectories = $true
            } else {
                $parent = Split-Path -Path $src -Parent
                if ([string]::IsNullOrWhiteSpace($parent) -or -not (Test-Path -LiteralPath $parent -PathType Container)) { continue }
                $fsw.Path = $parent
                $fsw.Filter = Split-Path -Path $src -Leaf
                $fsw.IncludeSubdirectories = $false
            }
            $fsw.NotifyFilter = [System.IO.NotifyFilters]::FileName -bor
                                  [System.IO.NotifyFilters]::DirectoryName -bor
                                  [System.IO.NotifyFilters]::LastWrite -bor
                                  [System.IO.NotifyFilters]::Size
            $fsw.InternalBufferSize = 65536
            $script:MonitorBuffer.Attach($fsw, $src)
            $fsw.EnableRaisingEvents = $true
            $script:MonitorWatchers.Add([PSCustomObject]@{ Watcher = $fsw; SourcePath = $src })
        } catch {
            if ($fsw) { try { $fsw.Dispose() } catch { } }
            Write-Log "Ransomware monitor could not watch '$src': $_" "WARN"
        }
    }

    $formVar = Get-Variable -Name form -Scope Script -ErrorAction SilentlyContinue
    if ($formVar -and $formVar.Value) {
        try {
            $timer = New-Object System.Windows.Forms.Timer
            $timer.Interval = 750
            $timer.Add_Tick({ Invoke-RansomwareMonitorTick })
            $script:MonitorTimer = $timer
            $timer.Start()
        } catch {
            $script:MonitorTimer = $null
            Write-Log "Ransomware monitor timer could not start: $_" "WARN"
        }
    }

    Write-Log "Continuous ransomware monitor active — watching $($script:MonitorWatchers.Count) source(s); burst threshold $($normalized.BurstThreshold) files/$($normalized.BurstWindowSeconds)s." "OK"
    Update-MonitorStatusLabel
}

function Restart-RansomwareMonitor {
    $opts = Get-RansomwareMonitorOptions
    if (-not $opts.Enabled) {
        Stop-RansomwareMonitor
        $script:MonitorOptions = $opts
        Update-MonitorStatusLabel
        return
    }
    $sources = @()
    $srcVar = Get-Variable -Name lstSources -Scope Script -ErrorAction SilentlyContinue
    if ($srcVar -and $srcVar.Value) {
        $sources = @($srcVar.Value.Items | ForEach-Object { [string]$_ })
    }
    $excludes = @()
    $exVar = Get-Variable -Name txtExclude -Scope Script -ErrorAction SilentlyContinue
    if ($exVar -and $exVar.Value) {
        $excludes = @(ConvertTo-ExcludeRules -Text ([string]$exVar.Value.Text) -LogRejected)
    }
    $srcExMap = @{}
    $rulesVar = Get-Variable -Name SourceExcludeRules -Scope Script -ErrorAction SilentlyContinue
    if ($rulesVar -and $rulesVar.Value) {
        try { $srcExMap = ConvertTo-SourceExcludeMap -Entries $rulesVar.Value } catch { $srcExMap = @{} }
    }
    Start-RansomwareMonitor -SourcePaths $sources -ExcludePatterns $excludes `
        -SourceExcludePatterns $srcExMap -Options $opts
}

function Reset-MonitorBackupPause {
    $script:MonitorBackupPaused = $false
    $script:MonitorPauseReason = ""
}

function Test-MonitorBackupPausePoint {
    param([string]$Stage = 'backup')
    if (-not (Get-Variable -Name MonitorBackupPaused -Scope Script -ErrorAction SilentlyContinue)) {
        $script:MonitorBackupPaused = $false
        $script:MonitorPauseReason = ""
    }
    $runningVar = Get-Variable -Name MonitorRunning -Scope Script -ErrorAction SilentlyContinue
    $running = ($runningVar -and $runningVar.Value)
    if ($running -and -not $script:MonitorBackupPaused) {
        Invoke-RansomwareMonitorTick -DuringBackup -Force
    }
    if ($script:MonitorBackupPaused) {
        $reason = if (-not [string]::IsNullOrWhiteSpace($script:MonitorPauseReason)) { $script:MonitorPauseReason } else { 'Suspicious activity detected' }
        Write-Log "BACKUP PAUSED by ransomware monitor at $Stage`: $reason" "ERR"
        throw "Ransomware monitor paused backup ($Stage): $reason"
    }
}

function Invoke-RansomwareMonitorTick {
    param([switch]$DuringBackup, [switch]$Force)
    $runningVar = Get-Variable -Name MonitorRunning -Scope Script -ErrorAction SilentlyContinue
    if (-not $runningVar -or -not $runningVar.Value) { return }
    if (-not (Get-Variable -Name MonitorTickInProgress -Scope Script -ErrorAction SilentlyContinue)) {
        $script:MonitorTickInProgress = $false
    }
    if ($script:MonitorTickInProgress) { return }
    $script:MonitorTickInProgress = $true
    try {
        $now = Get-Date
        $opts = $script:MonitorOptions
        $window = 10
        if ($opts -and $opts.ContainsKey('BurstWindowSeconds') -and [int]$opts.BurstWindowSeconds -gt 0) { $window = [int]$opts.BurstWindowSeconds }
        $threshold = 20
        if ($opts -and $opts.ContainsKey('BurstThreshold') -and [int]$opts.BurstThreshold -gt 0) { $threshold = [int]$opts.BurstThreshold }
        $canaryInterval = 2
        if ($opts -and $opts.ContainsKey('CanaryIntervalSeconds') -and [int]$opts.CanaryIntervalSeconds -gt 0) { $canaryInterval = [int]$opts.CanaryIntervalSeconds }
        $processInterval = 5
        if ($opts -and $opts.ContainsKey('ProcessIntervalSeconds') -and [int]$opts.ProcessIntervalSeconds -gt 0) { $processInterval = [int]$opts.ProcessIntervalSeconds }

        $canaryEventSeen = $false
        if ($script:MonitorBuffer) {
            $events = @($script:MonitorBuffer.Drain())
            foreach ($ev in $events) {
                if ($null -eq $ev) { continue }
                $change = [string]$ev.ChangeType
                if ($change -eq 'Error') {
                    $errDetail = [string]$ev.OldFullPath
                    $null = Invoke-RansomwareAlert -Kind 'MonitorError' `
                        -Message "File watcher error/buffer overflow on '$($ev.SourcePath)': $errDetail" -CooldownSeconds 120 -DuringBackup:$DuringBackup
                    $script:MonitorCanaryDirty = $true
                    continue
                }
                $src = [string]$ev.SourcePath
                $full = [string]$ev.FullPath
                $leaf = ''
                if ($full) { try { $leaf = Split-Path -Path $full -Leaf -ErrorAction SilentlyContinue } catch { $leaf = '' } }
                if ($leaf -ieq $script:CanaryName) {
                    $canaryEventSeen = $true
                    continue
                }
                $rules = @()
                if ($script:MonitorSourceRules -and $script:MonitorSourceRules.ContainsKey($src)) {
                    $rules = @($script:MonitorSourceRules[$src])
                }
                $rel = ''
                if ($full -and $src) {
                    if ($full.StartsWith($src, [System.StringComparison]::OrdinalIgnoreCase)) {
                        if ($full.Length -le $src.Length) {
                            try { $rel = Split-Path -Path $full -Leaf } catch { $rel = $full }
                        } else {
                            $sep = $full[$src.Length]
                            if ($sep -eq '\' -or $sep -eq '/') { $rel = $full.Substring($src.Length + 1) }
                            else { $rel = $full }
                        }
                    } else {
                        try { $rel = Split-Path -Path $full -Leaf } catch { $rel = $full }
                    }
                }
                if ($rel -and (Test-PathExcluded -RelativePath $rel -ExcludeRules $rules)) { continue }
                $script:MonitorEvents.Add($ev)
            }
        }

        $pruneCutoff = $now.AddSeconds(-($window * 2))
        if ($script:MonitorEvents.Count -gt 0) {
            $kept = [System.Collections.Generic.List[object]]::new()
            foreach ($ev in $script:MonitorEvents) {
                if ($ev -and $ev.Time -ge $pruneCutoff) { $kept.Add($ev) }
            }
            $script:MonitorEvents = $kept
        }

        if ($Force -or $canaryEventSeen -or $script:MonitorCanaryDirty -or
            ($now - $script:MonitorLastCanaryCheck).TotalSeconds -ge $canaryInterval) {
            $script:MonitorLastCanaryCheck = $now
            $script:MonitorCanaryDirty = $false
            $tracked = Get-MonitorTrackedCanaryRoots
            $issues = Test-CanaryFiles -SourcePaths $script:MonitorSourcePaths -TrackedRoots $tracked
            if ($issues.Count -gt 0) {
                $null = Invoke-RansomwareAlert -Kind 'Canary' -Message (@($issues) -join "`n") -SourcePaths $script:MonitorSourcePaths -DuringBackup:$DuringBackup
            }
        }

        $burst = Test-MonitorBurstAnomaly -Events @($script:MonitorEvents.ToArray()) -Now (Get-Date) `
                    -WindowSeconds $window -Threshold $threshold
        if ($burst.Suspicious) {
            $null = Invoke-RansomwareAlert -Kind 'Burst' -Message $burst.Message -SourcePaths $burst.Sources -CooldownSeconds 30 -DuringBackup:$DuringBackup
        }

        if ($opts -and $opts.ContainsKey('ProcessPolicy') -and $opts.ProcessPolicy) {
            $letter = ''
            $letterVar = Get-Variable -Name VaultMountLetter -Scope Script -ErrorAction SilentlyContinue
            if ($letterVar -and $letterVar.Value) { $letter = [string]$letterVar.Value }
            if (-not [string]::IsNullOrWhiteSpace($letter) -and
                ($Force -or ((Get-Date) - $script:MonitorLastProcessCheck).TotalSeconds -ge $processInterval)) {
                $script:MonitorLastProcessCheck = Get-Date
                try {
                    $procs = @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop | ForEach-Object {
                        [PSCustomObject]@{
                            Id             = [int]$_.ProcessId
                            Name           = [string]$_.Name
                            ExecutablePath = [string]$_.ExecutablePath
                            CommandLine    = [string]$_.CommandLine
                        }
                    })
                    $allowed = @()
                    if ($opts.ContainsKey('AllowedProcesses')) { $allowed = @($opts.AllowedProcesses) }
                    $unauth = @(Find-UnauthorizedVaultProcesses -Processes $procs -VaultDrive $letter `
                                    -AllowedProcesses $allowed -CurrentPid $PID)
                    if ($unauth.Count -gt 0) {
                        $desc = (@($unauth | Select-Object -First 5 | ForEach-Object {
                            "$($_.Name) (PID $($_.Id)) - $($_.Reason)"
                        }) -join '; ')
                        $msg = "Allowed-process policy violation: $($unauth.Count) process(es) accessed the open vault ${letter}: without permission: $desc"
                        $null = Invoke-RansomwareAlert -Kind 'ProcessPolicy' -Message $msg -CooldownSeconds 30 -DuringBackup:$DuringBackup
                    }
                } catch {
                    Write-Log "Allowed-process policy check failed: $_" "WARN"
                }
            }
        }
    } catch {
        Write-Log "Ransomware monitor tick error: $_" "WARN"
    } finally {
        $script:MonitorTickInProgress = $false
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
function Invoke-BitLockerPasswordChange {
    param(
        [string]$DriveLetter,
        [string]$NewPassword
    )

    $res = [ordered]@{
        Success = $false
        Action = ""
        ProtectorId = ""
        OldProtectorId = ""
        ErrorCode = 0
        Message = ""
    }

    if ([string]::IsNullOrWhiteSpace($DriveLetter) -or [string]::IsNullOrWhiteSpace($NewPassword)) {
        $res.Message = "A drive letter and new password are required."
        return [PSCustomObject]$res
    }
    $letter = $DriveLetter.Trim().TrimEnd(':').ToUpperInvariant()
    if ($letter -notmatch '^[A-Z]$') {
        $res.Message = "Invalid drive letter: '$DriveLetter'."
        return [PSCustomObject]$res
    }

    if (Test-UsePrivilegeHelper) {
        $hr = Invoke-PrivilegedHelper -Operation "BitLockerChangePassword" -Arguments @{
            DriveLetter = $letter
            NewPassword = $NewPassword
        }
        if (-not $hr.Success) {
            $res.Message = "Could not change the password protector: $($hr.Error)"
            return [PSCustomObject]$res
        }
        $d = $hr.Data
        $res.Success = [bool](Get-AppProperty $d "Success" $false)
        $res.Action = [string](Get-AppProperty $d "Action" "")
        $res.ProtectorId = [string](Get-AppProperty $d "ProtectorId" "")
        $res.OldProtectorId = [string](Get-AppProperty $d "OldProtectorId" "")
        $res.ErrorCode = [int](Get-AppProperty $d "ErrorCode" 0)
        $res.Message = [string](Get-AppProperty $d "Message" "")
        return [PSCustomObject]$res
    }

    try {
        $vol = Get-BitLockerVolume -MountPoint "${letter}:" -ErrorAction Stop
        if ($vol.LockStatus -ne "Unlocked") {
            $res.Message = "The vault must be open and unlocked before its password can be changed."
            return [PSCustomObject]$res
        }

        $pwdProtectors = @($vol.KeyProtector | Where-Object { $_.KeyProtectorType -eq "Password" })
        if ($pwdProtectors.Count -gt 1) {
            $res.Message = "Windows reported more than one password protector on ${letter}:. Refusing to change the password while the protector state is inconsistent."
            return [PSCustomObject]$res
        }

        if ($pwdProtectors.Count -eq 0) {
            $secNew = ConvertTo-SecureString $NewPassword -AsPlainText -Force
            Add-BitLockerKeyProtector -MountPoint "${letter}:" -Password $secNew -PasswordProtector -ErrorAction Stop | Out-Null
            $volAdded = Get-BitLockerVolume -MountPoint "${letter}:" -ErrorAction Stop
            $addedPwds = @($volAdded.KeyProtector | Where-Object { $_.KeyProtectorType -eq "Password" })
            if ($addedPwds.Count -eq 0) {
                $res.Message = "Windows did not confirm the new password protector. The vault has no password protector."
                return [PSCustomObject]$res
            }
            $res.Success = $true
            $res.Action = "added"
            $res.ProtectorId = [string]$addedPwds[0].KeyProtectorId
            $res.Message = "Password protector added."
            return [PSCustomObject]$res
        }

        # BitLocker allows only one Password protector per volume (adding a second
        # fails with 0x80310031). ChangePassphrase updates the existing protector
        # in place, so there is no unprotected gap with no password protector.
        $oldId = [string]$pwdProtectors[0].KeyProtectorId
        $res.OldProtectorId = $oldId
        $instance = Get-CimInstance -Namespace 'root\CIMV2\Security\MicrosoftVolumeEncryption' `
            -ClassName 'Win32_EncryptableVolume' -Filter "DriveLetter='${letter}:'" -ErrorAction Stop
        if ($null -eq $instance) {
            $res.Message = "Could not open the BitLocker volume control for ${letter}:. The old password was left unchanged."
            return [PSCustomObject]$res
        }

        $change = Invoke-CimMethod -InputObject $instance -MethodName 'ChangePassphrase' `
            -Arguments @{ VolumeKeyProtectorID = $oldId; NewPassphrase = $NewPassword } -ErrorAction Stop
        if ($null -eq $change) {
            $res.Message = "Windows did not return a result while changing the password protector. The old password was left unchanged."
            return [PSCustomObject]$res
        }
        $rvRaw = $change.ReturnValue
        if ($null -eq $rvRaw) {
            $res.Message = "Windows did not return a result code while changing the password protector. The old password was left unchanged."
            return [PSCustomObject]$res
        }
        $rv64 = [int64]$rvRaw
        if ($rv64 -lt 0) { $rv64 += 4294967296 }
        $rv = [uint32]$rv64
        if ($rv -ne 0) {
            $res.ErrorCode = $rv
            $hrMsg = ""
            try {
                $hr = [BitConverter]::ToInt32([BitConverter]::GetBytes($rv), 0)
                $ex = [System.Runtime.InteropServices.Marshal]::GetExceptionForHR($hr)
                if ($null -ne $ex -and -not [string]::IsNullOrWhiteSpace($ex.Message)) { $hrMsg = " " + $ex.Message }
            } catch { }
            $res.Message = ("Windows could not change the password protector (0x{0:X8}).{1} The old password was left unchanged." -f $rv, $hrMsg)
            return [PSCustomObject]$res
        }

        $newId = ""
        if ($change.PSObject.Properties['NewProtectorID'] -and $null -ne $change.NewProtectorID) {
            $newId = [string]$change.NewProtectorID
        }
        $volAfter = Get-BitLockerVolume -MountPoint "${letter}:" -ErrorAction Stop
        $afterPwds = @($volAfter.KeyProtector | Where-Object { $_.KeyProtectorType -eq "Password" })
        if ($newId) {
            $confirmed = @($afterPwds | Where-Object { [string]$_.KeyProtectorId -eq $newId })
        } else {
            $confirmed = $afterPwds
        }
        if ($confirmed.Count -eq 0) {
            $res.Message = "Windows reported success but did not confirm the changed password protector. If the new password does not unlock the vault, use the recovery key."
            return [PSCustomObject]$res
        }

        $res.Success = $true
        $res.Action = "changed"
        $res.ProtectorId = if ($newId) { $newId } else { [string]$confirmed[0].KeyProtectorId }
        $res.Message = "Password protector updated."
        return [PSCustomObject]$res
    } catch {
        $res.Message = "Could not change the password protector: $_"
        return [PSCustomObject]$res
    }
}

function Change-VaultPassword {
    param([string]$DriveLetter)

    if ([string]::IsNullOrWhiteSpace($DriveLetter)) {
        Show-MessageBox "No open vault drive letter was provided." "Change Password Failed" `
            ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        return $false
    }

    try {
        $vol = Get-VaultBitLockerVolumeState -MountPoint "${DriveLetter}:"
    } catch {
        Write-Log "Change password error: $_" "ERR"
        Show-MessageBox ("Could not read BitLocker status for ${DriveLetter}:`n`n$_`n`nMake sure the vault is open and SecureVault can reach the privileged helper.") `
            "Change Password Failed" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        return $false
    }

    if ($vol.LockStatus -ne "Unlocked") {
        Write-Log "Vault must be unlocked to change password." "WARN"
        Show-MessageBox "The vault must be open and unlocked before its password can be changed." `
            "Change Password" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return $false
    }
    if ($vol.VolumeStatus -eq "FullyDecrypted") {
        Write-Log "Vault is not BitLocker-encrypted; cannot change password." "WARN"
        Show-MessageBox "This vault is not BitLocker-encrypted, so it has no vault password to change." `
            "Change Password" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return $false
    }

    # Build change-password dialog
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "Change Vault Password"
    $dlg.Size = New-Object System.Drawing.Size(420, 290)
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

    $lblStrength = New-Object System.Windows.Forms.Label; $lblStrength.Location=New-Object System.Drawing.Point(16,126);$lblStrength.Size=New-Object System.Drawing.Size(374,32);$lblStrength.Font=New-Object System.Drawing.Font("Segoe UI",7.5);$lblStrength.ForeColor=[System.Drawing.Color]::FromArgb(110,120,155);$dlg.Controls.Add($lblStrength)
    $txtNew.Add_TextChanged({
        $iss = Test-PasswordStrength $txtNew.Text
        if ($iss.Count -eq 0) {
            $lblStrength.Text = "Strong password"
            $lblStrength.ForeColor = [System.Drawing.Color]::FromArgb(0,210,120)
        } else {
            $lblStrength.Text = "Needs: " + ($iss -join ", ")
            $lblStrength.ForeColor = [System.Drawing.Color]::FromArgb(255,165,0)
        }
    })

    $chkSave = New-Object System.Windows.Forms.CheckBox; $chkSave.Text="Update saved password (DPAPI)";$chkSave.Location=New-Object System.Drawing.Point(16,164);$chkSave.Size=New-Object System.Drawing.Size(360,18);$chkSave.ForeColor=[System.Drawing.Color]::FromArgb(110,120,155);$chkSave.BackColor=[System.Drawing.Color]::Transparent;$chkSave.Checked=$true;$chkSave.Font=New-Object System.Drawing.Font("Segoe UI",8);$dlg.Controls.Add($chkSave)

    $btnOK=New-Object System.Windows.Forms.Button;$btnOK.Text="Change Password";$btnOK.Location=New-Object System.Drawing.Point(180,200);$btnOK.Size=New-Object System.Drawing.Size(130,28);$btnOK.BackColor=[System.Drawing.Color]::FromArgb(0,200,160);$btnOK.ForeColor=[System.Drawing.Color]::FromArgb(15,17,26);$btnOK.FlatStyle="Flat";$btnOK.FlatAppearance.BorderSize=0;$btnOK.Font=New-Object System.Drawing.Font("Segoe UI Semibold",9,[System.Drawing.FontStyle]::Bold);$dlg.AcceptButton=$btnOK;$dlg.Controls.Add($btnOK)
    $btnCx=New-Object System.Windows.Forms.Button;$btnCx.Text="Cancel";$btnCx.Location=New-Object System.Drawing.Point(320,200);$btnCx.Size=New-Object System.Drawing.Size(70,28);$btnCx.BackColor=[System.Drawing.Color]::FromArgb(45,52,80);$btnCx.ForeColor=[System.Drawing.Color]::FromArgb(220,225,240);$btnCx.FlatStyle="Flat";$btnCx.FlatAppearance.BorderSize=0;$btnCx.DialogResult=[System.Windows.Forms.DialogResult]::Cancel;$dlg.CancelButton=$btnCx;$dlg.Controls.Add($btnCx)

    # Validate inside the dialog so a weak/mismatched entry keeps the dialog open
    # and preserves what the user typed instead of closing the form.
    $btnOK.Add_Click({
        $pwd = $txtNew.Text
        $iss = Test-PasswordStrength $pwd
        if ($iss.Count -gt 0) {
            $lblStrength.Text = "Too weak. Needs: " + ($iss -join ", ")
            $lblStrength.ForeColor = [System.Drawing.Color]::FromArgb(255,80,100)
            $txtNew.Focus()
            return
        }
        if ($pwd -cne $txtCnf.Text) {
            $lblStrength.Text = "Passwords do not match."
            $lblStrength.ForeColor = [System.Drawing.Color]::FromArgb(255,80,100)
            $txtCnf.Focus()
            return
        }
        $dlg.DialogResult = [System.Windows.Forms.DialogResult]::OK
    })

    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return $false }
    $newPwd = $txtNew.Text
    $cnfPwd = $txtCnf.Text
    $updateSaved = [bool]$chkSave.Checked

    $issues = Test-PasswordStrength $newPwd
    if ($issues.Count -gt 0) {
        Show-MessageBox ("Password too weak:`n" + ($issues -join "`n")) "Weak" | Out-Null
        return $false
    }
    if ($newPwd -cne $cnfPwd) {
        Show-MessageBox "Passwords do not match." "Mismatch" | Out-Null
        return $false
    }

    try {
        $pwdChange = Invoke-BitLockerPasswordChange -DriveLetter $DriveLetter -NewPassword $newPwd
        if (-not $pwdChange.Success) {
            Write-Log "Change password error: $($pwdChange.Message)" "ERR"
            Show-MessageBox $pwdChange.Message "Change Password Failed" `
                ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
            return $false
        }
        Write-Log ("BitLocker password protector updated (" + $pwdChange.Action + ", id " + $pwdChange.ProtectorId + ").") "INFO"

        $savedOk = $true
        if ($updateSaved) { $savedOk = [bool](Save-VaultPassword -PlainPassword $newPwd) }

        if (-not $savedOk) {
            Show-MessageBox "The BitLocker password was changed, but the saved DPAPI password could not be updated. Enter the new password manually next time." `
                "Change Password — Warning" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        }

        if (Get-Command Set-VaultPasswordChangedAt -ErrorAction SilentlyContinue) {
            try { $null = Set-VaultPasswordChangedAt -DriveLetter $DriveLetter } catch { Write-Log "Could not record password change date: $_" "WARN" }
        }
        Write-Log "BitLocker password changed successfully on ${DriveLetter}:." "OK"
        return $true
    } catch {
        Write-Log "Change password error: $_" "ERR"
        Show-MessageBox ("Could not change the vault password:`n`n$_") `
            "Change Password Failed" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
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

# ─── RESTORE / COMPARE HELPERS ───────────────────────────────────────────────
function Test-IsVaultMetadataName {
    param([string]$Name)
    return (@("_backup_manifest_sha256.json", "_manifest_after.json", "_manifest_before.json", "_backup_sources.json") -contains $Name)
}

function Get-BackupSourceName {
    param([string]$SourcePath)
    $srcName = ($SourcePath -replace '^[A-Za-z]:\\', '' -replace '[\\/:*?"<>|]+', '_').TrimEnd('_')
    if ([string]::IsNullOrWhiteSpace($srcName)) { $srcName = Split-Path $SourcePath -Leaf }
    return $srcName
}

function Get-BackupSourceMap {
    param(
        [string]$VaultDrive = "",
        [string]$MetadataPath = ""
    )
    $map = @{}
    if ([string]::IsNullOrWhiteSpace($MetadataPath)) {
        if ([string]::IsNullOrWhiteSpace($VaultDrive)) { return $map }
        $MetadataPath = Join-Path "${VaultDrive}:\Backup_Current" "_backup_sources.json"
    }
    if (-not (Test-Path -LiteralPath $MetadataPath -PathType Leaf)) { return $map }
    try {
        $raw = Get-Content -LiteralPath $MetadataPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($null -ne $raw) {
            foreach ($p in $raw.PSObject.Properties) {
                $map[[string]$p.Name] = [string]$p.Value
            }
        }
    } catch { }
    return $map
}

function Resolve-OriginalRestorePath {
    param(
        [string]$RelativePath,
        [hashtable]$SourceMap
    )
    if ([string]::IsNullOrWhiteSpace($RelativePath) -or $null -eq $SourceMap) { return $null }
    $norm = $RelativePath -replace '/', '\'
    $parts = @($norm -split '\\' | Where-Object { $_ -ne '' })
    if ($parts.Count -eq 0) { return $null }
    foreach ($part in $parts) {
        if ($part -eq '.' -or $part -eq '..') { return $null }
    }
    $srcName = [string]$parts[0]
    if (-not $SourceMap.ContainsKey($srcName)) { return $null }
    $origRoot = [string]$SourceMap[$srcName]
    if ([string]::IsNullOrWhiteSpace($origRoot) -or -not [System.IO.Path]::IsPathRooted($origRoot)) { return $null }
    if ($parts.Count -eq 1) { return $origRoot }
    $sub = ($parts[1..($parts.Count - 1)] -join '\')
    return (Join-Path $origRoot $sub)
}

function Get-NonConflictingPath {
    param([string]$Path)
    $dir  = Split-Path -Parent $Path
    $base = [System.IO.Path]::GetFileNameWithoutExtension($Path)
    $ext  = [System.IO.Path]::GetExtension($Path)
    if ([string]::IsNullOrWhiteSpace($dir)) { $dir = "." }
    $candidate = Join-Path $dir ("$base (restored)$ext")
    $n = 2
    while (Test-Path -LiteralPath $candidate) {
        $candidate = Join-Path $dir ("$base (restored $n)$ext")
        $n++
    }
    return $candidate
}

function Test-RestoredFile {
    param(
        [string]$SourcePath,
        [string]$DestinationPath
    )
    try {
        if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) { return $false }
        if (-not (Test-Path -LiteralPath $DestinationPath -PathType Leaf)) { return $false }
        $s = Get-Item -LiteralPath $SourcePath -Force
        $d = Get-Item -LiteralPath $DestinationPath -Force
        if ($s.Length -ne $d.Length) { return $false }
        $sh = (Get-FileHash -LiteralPath $SourcePath -Algorithm SHA256).Hash
        $dh = (Get-FileHash -LiteralPath $DestinationPath -Algorithm SHA256).Hash
        return ($sh -eq $dh)
    } catch { return $false }
}

function Compare-BackupPoints {
    param(
        [string]$PathA,
        [string]$PathB
    )
    $mapA = Get-BackupPointManifest -PointPath $PathA
    $mapB = Get-BackupPointManifest -PointPath $PathB
    $keys = @(@($mapA.Keys) + @($mapB.Keys) | Sort-Object -Unique)
    $out = New-Object System.Collections.Generic.List[PSCustomObject]
    foreach ($rel in $keys) {
        $inA = $mapA.ContainsKey($rel)
        $inB = $mapB.ContainsKey($rel)
        $status = if ($inA -and $inB) {
            if ([string]$mapA[$rel] -eq [string]$mapB[$rel]) { "Unchanged" } else { "Changed" }
        } elseif ($inA) { "Removed" } else { "Added" }

        $sizeA = $null; $sizeB = $null
        if ($inA) {
            try {
                $fa = Join-Path $PathA ([string]$rel)
                if (Test-Path -LiteralPath $fa -PathType Leaf) { $sizeA = (Get-Item -LiteralPath $fa -Force).Length }
            } catch { }
        }
        if ($inB) {
            try {
                $fb = Join-Path $PathB ([string]$rel)
                if (Test-Path -LiteralPath $fb -PathType Leaf) { $sizeB = (Get-Item -LiteralPath $fb -Force).Length }
            } catch { }
        }
        $out.Add([PSCustomObject]@{
            Path   = [string]$rel
            Status = $status
            SizeA  = $sizeA
            SizeB  = $sizeB
            HashA  = if ($inA) { [string]$mapA[$rel] } else { "" }
            HashB  = if ($inB) { [string]$mapB[$rel] } else { "" }
        }) | Out-Null
    }
    return @($out | Sort-Object Path)
}

# ─── ONE-CLICK FILE RESTORE ───────────────────────────────────────────────────
function Show-RestoreDialog {
    param([string]$VaultDrive)

    $currentDir  = "${VaultDrive}:\Backup_Current"
    $versionsDir = "${VaultDrive}:\Backup_Versions"
    $snapList = [System.Collections.Generic.List[PSCustomObject]]::new()

    if (Test-Path -LiteralPath $currentDir) {
        $snapList.Add([PSCustomObject]@{ Label = "Latest (Backup_Current)"; Path = $currentDir })
    }
    if (Test-Path -LiteralPath $versionsDir) {
        @(Get-ChildItem -LiteralPath $versionsDir -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending) |
        ForEach-Object {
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

    $clrDialogBg   = [System.Drawing.Color]::FromArgb(15, 17, 26)
    $clrDialogPnl  = [System.Drawing.Color]::FromArgb(25, 29, 45)
    $clrDialogInp  = [System.Drawing.Color]::FromArgb(30, 35, 55)
    $clrDialogTxt  = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $clrDialogMut  = [System.Drawing.Color]::FromArgb(110, 120, 155)
    $clrDialogAcc  = [System.Drawing.Color]::FromArgb(0, 200, 160)

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "Restore Files from Vault — Complex To Easy"
    $dlg.ClientSize = New-Object System.Drawing.Size(1086, 680)
    $dlg.StartPosition = "CenterScreen"
    $dlg.BackColor = $clrDialogBg
    $dlg.ForeColor = $clrDialogTxt
    $dlg.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $dlg.FormBorderStyle = "FixedDialog"
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false

    $mkLbl = {
        param([string]$t, [int]$x, [int]$y, [int]$w = 200, [System.Drawing.Color]$c = $clrDialogMut, [float]$sz = 8.5)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $t
        $l.Location = New-Object System.Drawing.Point($x, $y)
        $l.Size = New-Object System.Drawing.Size($w, 18)
        $l.ForeColor = $c
        $l.Font = New-Object System.Drawing.Font("Segoe UI", $sz)
        $l.BackColor = [System.Drawing.Color]::Transparent
        return $l
    }

    # ── Top row: restore point selector ──────────────────────────────────────
    $dlg.Controls.Add((& $mkLbl "Restore point:" 12 12 120 $clrDialogAcc))
    $cmbSnap = New-Object System.Windows.Forms.ComboBox
    $cmbSnap.Location = New-Object System.Drawing.Point(12, 32)
    $cmbSnap.Size = New-Object System.Drawing.Size(800, 24)
    $cmbSnap.BackColor = $clrDialogInp; $cmbSnap.ForeColor = $clrDialogTxt
    $cmbSnap.DropDownStyle = "DropDownList"
    $dlg.Controls.Add($cmbSnap)
    foreach ($s in $snapList) { $cmbSnap.Items.Add($s.Label) | Out-Null }

    # ── Search row ───────────────────────────────────────────────────────────
    $dlg.Controls.Add((& $mkLbl "Search:" 12 66 60 $clrDialogTxt))
    $txtSearch = New-Object System.Windows.Forms.TextBox
    $txtSearch.Location = New-Object System.Drawing.Point(70, 62); $txtSearch.Size = New-Object System.Drawing.Size(320, 24)
    $txtSearch.BackColor = $clrDialogInp; $txtSearch.ForeColor = $clrDialogTxt; $txtSearch.BorderStyle = "FixedSingle"
    $dlg.Controls.Add($txtSearch)
    $lblCount = New-Object System.Windows.Forms.Label
    $lblCount.Location = New-Object System.Drawing.Point(402, 66); $lblCount.Size = New-Object System.Drawing.Size(180, 18)
    $lblCount.ForeColor = $clrDialogMut; $lblCount.BackColor = [System.Drawing.Color]::Transparent
    $dlg.Controls.Add($lblCount)

    $tv = New-Object System.Windows.Forms.TreeView
    $tv.Location = New-Object System.Drawing.Point(12, 90); $tv.Size = New-Object System.Drawing.Size(520, 398)
    $tv.BackColor = $clrDialogPnl; $tv.ForeColor = $clrDialogTxt; $tv.BorderStyle = "FixedSingle"
    $tv.CheckBoxes = $true; $tv.HideSelection = $false
    $dlg.Controls.Add($tv)

    # ── Destination / options ────────────────────────────────────────────────
    $dlg.Controls.Add((& $mkLbl "Restore to folder:" 544 88 200 $clrDialogMut))
    $txtDest = New-Object System.Windows.Forms.TextBox
    $txtDest.Location = New-Object System.Drawing.Point(544, 108); $txtDest.Size = New-Object System.Drawing.Size(430, 24)
    $txtDest.BackColor = $clrDialogInp; $txtDest.ForeColor = $clrDialogTxt; $txtDest.BorderStyle = "FixedSingle"
    $dlg.Controls.Add($txtDest)
    $btnDestBr = New-Object System.Windows.Forms.Button
    $btnDestBr.Text = "Browse"; $btnDestBr.Location = New-Object System.Drawing.Point(982, 106); $btnDestBr.Size = New-Object System.Drawing.Size(90, 26)
    $btnDestBr.BackColor = [System.Drawing.Color]::FromArgb(45, 52, 80); $btnDestBr.ForeColor = $clrDialogTxt
    $btnDestBr.FlatStyle = "Flat"; $btnDestBr.FlatAppearance.BorderSize = 0
    $dlg.Controls.Add($btnDestBr)
    $btnDestBr.Add_Click({
        $fb = New-Object System.Windows.Forms.FolderBrowserDialog
        if ($fb.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $txtDest.Text = $fb.SelectedPath }
    })

    $chkOrig = New-Object System.Windows.Forms.CheckBox
    $chkOrig.Text = "Restore to original location (uses stored source path metadata)"
    $chkOrig.Location = New-Object System.Drawing.Point(544, 138); $chkOrig.Size = New-Object System.Drawing.Size(520, 20)
    $chkOrig.ForeColor = $clrDialogMut; $chkOrig.BackColor = [System.Drawing.Color]::Transparent
    $dlg.Controls.Add($chkOrig)

    $dlg.Controls.Add((& $mkLbl "If file exists:" 544 166 100 $clrDialogMut))
    $cmbConflict = New-Object System.Windows.Forms.ComboBox
    $cmbConflict.Location = New-Object System.Drawing.Point(648, 162); $cmbConflict.Size = New-Object System.Drawing.Size(190, 24)
    $cmbConflict.BackColor = $clrDialogInp; $cmbConflict.ForeColor = $clrDialogTxt; $cmbConflict.DropDownStyle = "DropDownList"
    @("Ask each time", "Overwrite all", "Skip existing", "Keep both (rename)") | ForEach-Object { $cmbConflict.Items.Add($_) | Out-Null }
    $cmbConflict.SelectedIndex = 0
    $dlg.Controls.Add($cmbConflict)

    $chkVerify = New-Object System.Windows.Forms.CheckBox
    $chkVerify.Text = "Verify after restore (SHA-256)"
    $chkVerify.Location = New-Object System.Drawing.Point(856, 164); $chkVerify.Size = New-Object System.Drawing.Size(220, 20)
    $chkVerify.ForeColor = $clrDialogMut; $chkVerify.BackColor = [System.Drawing.Color]::Transparent
    $chkVerify.Checked = $true
    $dlg.Controls.Add($chkVerify)

    # ── Tabs: preview and point comparison ───────────────────────────────────
    $tabs = New-Object System.Windows.Forms.TabControl
    $tabs.Location = New-Object System.Drawing.Point(544, 194); $tabs.Size = New-Object System.Drawing.Size(530, 290)
    $tabPreview = New-Object System.Windows.Forms.TabPage
    $tabPreview.Text = "Preview"; $tabPreview.BackColor = $clrDialogPnl
    $tabCompare = New-Object System.Windows.Forms.TabPage
    $tabCompare.Text = "Compare Points"; $tabCompare.BackColor = $clrDialogPnl

    $picPreview = New-Object System.Windows.Forms.PictureBox
    $picPreview.Location = New-Object System.Drawing.Point(8, 8); $picPreview.Size = New-Object System.Drawing.Size(506, 128)
    $picPreview.BackColor = [System.Drawing.Color]::FromArgb(10, 12, 20); $picPreview.SizeMode = "Zoom"
    $picPreview.BorderStyle = "FixedSingle"; $picPreview.Visible = $false
    $tabPreview.Controls.Add($picPreview)

    $txtPreview = New-Object System.Windows.Forms.TextBox
    $txtPreview.Location = New-Object System.Drawing.Point(8, 8); $txtPreview.Size = New-Object System.Drawing.Size(506, 244)
    $txtPreview.Multiline = $true; $txtPreview.ReadOnly = $true; $txtPreview.ScrollBars = "Vertical"
    $txtPreview.BackColor = [System.Drawing.Color]::FromArgb(10, 12, 20); $txtPreview.ForeColor = $clrDialogAcc
    $txtPreview.Font = New-Object System.Drawing.Font("Consolas", 8)
    $tabPreview.Controls.Add($txtPreview)

    $cmbA = New-Object System.Windows.Forms.ComboBox
    $cmbA.Location = New-Object System.Drawing.Point(8, 10); $cmbA.Size = New-Object System.Drawing.Size(506, 24)
    $cmbA.BackColor = $clrDialogInp; $cmbA.ForeColor = $clrDialogTxt; $cmbA.DropDownStyle = "DropDownList"
    $tabCompare.Controls.Add($cmbA)
    $cmbB = New-Object System.Windows.Forms.ComboBox
    $cmbB.Location = New-Object System.Drawing.Point(8, 42); $cmbB.Size = New-Object System.Drawing.Size(506, 24)
    $cmbB.BackColor = $clrDialogInp; $cmbB.ForeColor = $clrDialogTxt; $cmbB.DropDownStyle = "DropDownList"
    $tabCompare.Controls.Add($cmbB)
    foreach ($s in $snapList) {
        $cmbA.Items.Add($s.Label) | Out-Null
        $cmbB.Items.Add($s.Label) | Out-Null
    }
    $cmbA.SelectedIndex = 0
    $cmbB.SelectedIndex = if ($snapList.Count -gt 1) { 1 } else { 0 }

    $btnComparePoints = New-Object System.Windows.Forms.Button
    $btnComparePoints.Text = "Compare"; $btnComparePoints.Location = New-Object System.Drawing.Point(8, 74)
    $btnComparePoints.Size = New-Object System.Drawing.Size(120, 26)
    $btnComparePoints.BackColor = $clrDialogAcc; $btnComparePoints.ForeColor = $clrDialogBg
    $btnComparePoints.FlatStyle = "Flat"; $btnComparePoints.FlatAppearance.BorderSize = 0
    $btnComparePoints.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 8.5, [System.Drawing.FontStyle]::Bold)
    $tabCompare.Controls.Add($btnComparePoints)
    $lblCompareSummary = New-Object System.Windows.Forms.Label
    $lblCompareSummary.Location = New-Object System.Drawing.Point(138, 78); $lblCompareSummary.Size = New-Object System.Drawing.Size(376, 18)
    $lblCompareSummary.ForeColor = $clrDialogMut; $lblCompareSummary.BackColor = [System.Drawing.Color]::Transparent
    $tabCompare.Controls.Add($lblCompareSummary)
    $lvCompare = New-Object System.Windows.Forms.ListView
    $lvCompare.Location = New-Object System.Drawing.Point(8, 106); $lvCompare.Size = New-Object System.Drawing.Size(506, 144)
    $lvCompare.BackColor = [System.Drawing.Color]::FromArgb(10, 12, 20); $lvCompare.ForeColor = $clrDialogTxt
    $lvCompare.Font = New-Object System.Drawing.Font("Consolas", 8); $lvCompare.FullRowSelect = $true
    $lvCompare.View = "Details"; $lvCompare.BorderStyle = "FixedSingle"; $lvCompare.HeaderStyle = "Nonclickable"
    foreach ($col in @(@("Status", 80), @("Path", 300), @("Size A", 58), @("Size B", 58))) {
        $c = New-Object System.Windows.Forms.ColumnHeader
        $c.Text = $col[0]; $c.Width = $col[1]
        $lvCompare.Columns.Add($c) | Out-Null
    }
    $tabCompare.Controls.Add($lvCompare)

    $tabs.TabPages.Add($tabPreview)
    $tabs.TabPages.Add($tabCompare)
    $dlg.Controls.Add($tabs)

    # ── Log + buttons ────────────────────────────────────────────────────────
    $lblLog = New-Object System.Windows.Forms.RichTextBox
    $lblLog.Location = New-Object System.Drawing.Point(12, 498); $lblLog.Size = New-Object System.Drawing.Size(1062, 122)
    $lblLog.BackColor = [System.Drawing.Color]::FromArgb(10, 12, 20); $lblLog.ForeColor = $clrDialogAcc
    $lblLog.Font = New-Object System.Drawing.Font("Consolas", 8); $lblLog.ReadOnly = $true
    $lblLog.BorderStyle = "FixedSingle"
    $dlg.Controls.Add($lblLog)

    $btnRestore = New-Object System.Windows.Forms.Button
    $btnRestore.Text = "Restore Selected"; $btnRestore.Location = New-Object System.Drawing.Point(12, 628)
    $btnRestore.Size = New-Object System.Drawing.Size(170, 34)
    $btnRestore.BackColor = $clrDialogAcc; $btnRestore.ForeColor = $clrDialogBg
    $btnRestore.FlatStyle = "Flat"; $btnRestore.FlatAppearance.BorderSize = 0
    $btnRestore.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 9, [System.Drawing.FontStyle]::Bold)
    $dlg.Controls.Add($btnRestore)

    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text = "Close"; $btnClose.Location = New-Object System.Drawing.Point(190, 628)
    $btnClose.Size = New-Object System.Drawing.Size(90, 34)
    $btnClose.BackColor = [System.Drawing.Color]::FromArgb(45, 52, 80); $btnClose.ForeColor = $clrDialogTxt
    $btnClose.FlatStyle = "Flat"; $btnClose.FlatAppearance.BorderSize = 0
    $btnClose.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.CancelButton = $btnClose
    $dlg.Controls.Add($btnClose)

    $lblRestoreSummary = New-Object System.Windows.Forms.Label
    $lblRestoreSummary.Location = New-Object System.Drawing.Point(292, 638); $lblRestoreSummary.Size = New-Object System.Drawing.Size(780, 18)
    $lblRestoreSummary.ForeColor = $clrDialogMut; $lblRestoreSummary.BackColor = [System.Drawing.Color]::Transparent
    $dlg.Controls.Add($lblRestoreSummary)

    $checkedStore = New-Object 'System.Collections.Generic.HashSet[string]'
    $matchCount   = [PSCustomObject]@{ Value = 0 }
    $buildNodes = $null
    $buildNodes = {
        param($dirPath, $nodes, [string]$relPrefix, [string]$term)
        $items = @(Get-ChildItem -LiteralPath $dirPath -Force -ErrorAction SilentlyContinue |
                   Where-Object { -not (Test-IsVaultMetadataName $_.Name) } |
                   Sort-Object @{Expression = { if ($_.PSIsContainer) { 0 } else { 1 } }}, Name)
        foreach ($item in $items) {
            $rel = if ($relPrefix) { $relPrefix + '\' + $item.Name } else { $item.Name }
            $childTerm = $term
            if ($term) {
                $selfMatch = ($item.Name.IndexOf($term, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or
                             ($rel.IndexOf($term, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
                $match = $selfMatch
                if (-not $match -and $item.PSIsContainer) {
                    $desc = @(Get-ChildItem -LiteralPath $item.FullName -Recurse -File -Force -ErrorAction SilentlyContinue |
                              Where-Object { -not (Test-IsVaultMetadataName $_.Name) })
                    foreach ($df in $desc) {
                        if ($df.Name.IndexOf($term, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $match = $true; break }
                        $relInside = $df.FullName.Substring($item.FullName.Length + 1)
                        $drel = $rel + '\' + $relInside
                        if ($drel.IndexOf($term, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $match = $true; break }
                    }
                }
                if (-not $match) { continue }
                if ($item.PSIsContainer -and $selfMatch) { $childTerm = "" }
            }
            $node = New-Object System.Windows.Forms.TreeNode($item.Name)
            $node.Tag = $rel
            $nodes.Add($node) | Out-Null
            if (-not $item.PSIsContainer) { $matchCount.Value++ }
            if ($checkedStore.Contains($rel)) { $node.Checked = $true }
            if ($item.PSIsContainer) { & $buildNodes $item.FullName $node.Nodes $rel $childTerm }
        }
    }

    $tv.Add_AfterCheck({
        param($sender, $e)
        if ($e.Node -and $e.Node.Tag) {
            $rel = [string]$e.Node.Tag
            if ($e.Node.Checked) { [void]$checkedStore.Add($rel) } else { [void]$checkedStore.Remove($rel) }
        }
    })

    $loadTree = {
        param([bool]$ClearChecks = $false)
        if ($ClearChecks) { $checkedStore.Clear() }
        $tv.Nodes.Clear()
        $idx = $cmbSnap.SelectedIndex
        if ($idx -lt 0 -or $idx -ge $snapList.Count) { return }
        $root = $snapList[$idx].Path
        if (-not (Test-Path -LiteralPath $root)) { return }
        $term = $txtSearch.Text.Trim()
        $matchCount.Value = 0
        & $buildNodes $root $tv.Nodes "" $term
        if ($term) { $tv.ExpandAll() }
        $fileCount = @(Get-BackupFiles -RootPath $root).Count
        if ($term) { $lblCount.Text = "Matches: $($matchCount.Value) of $fileCount files" }
        else { $lblCount.Text = "$fileCount files" }
    }

    $tv.Add_AfterSelect({
        param($sender, $e)
        if ($picPreview.Image) { try { $picPreview.Image.Dispose() } catch { } }
        $picPreview.Image = $null
        $picPreview.Visible = $false
        $txtPreview.Location = New-Object System.Drawing.Point(8, 8)
        $txtPreview.Size = New-Object System.Drawing.Size(506, 244)
        $node = $e.Node
        if ($null -eq $node -or $null -eq $node.Tag) { $txtPreview.Text = ""; return }
        $idx = $cmbSnap.SelectedIndex
        if ($idx -lt 0 -or $idx -ge $snapList.Count) { return }
        $root = $snapList[$idx].Path
        $rel = [string]$node.Tag
        $full = Join-Path $root $rel
        try {
            if (Test-Path -LiteralPath $full -PathType Container) {
                $files = @(Get-ChildItem -LiteralPath $full -Recurse -File -Force -ErrorAction SilentlyContinue |
                           Where-Object { -not (Test-IsVaultMetadataName $_.Name) })
                $totalBytes = ($files | Measure-Object -Property Length -Sum).Sum
                if ($null -eq $totalBytes) { $totalBytes = 0 }
                $txtPreview.Text = "Folder: $rel`r`nFiles: $($files.Count)`r`nTotal size: $([Math]::Round($totalBytes / 1KB, 1)) KB"
                return
            }
            $fi = Get-Item -LiteralPath $full -Force
            $pointManifest = Get-BackupPointManifest -PointPath $root
            $hash = if ($pointManifest.ContainsKey($rel)) { [string]$pointManifest[$rel] } else { "(not in point manifest)" }
            $info = "File: $($fi.Name)`r`nPath in point: $rel`r`nSize: $($fi.Length) bytes`r`nModified: $($fi.LastWriteTime)`r`nSHA-256: $hash"
            $ext = $fi.Extension.ToLowerInvariant()
            $imgExts = @('.png', '.jpg', '.jpeg', '.bmp', '.gif', '.ico', '.tif', '.tiff')
            $txtExts = @('.txt', '.log', '.md', '.json', '.xml', '.csv', '.ini', '.cfg', '.conf', '.ps1', '.bat', '.cmd', '.html', '.htm', '.css', '.js', '.ts', '.py', '.sql', '.yaml', '.yml')
            if (($imgExts -contains $ext) -and ($fi.Length -le 10MB)) {
                try {
                    $fs = [System.IO.File]::Open($full, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                    try {
                        $img = [System.Drawing.Image]::FromStream($fs)
                        $picPreview.Image = New-Object System.Drawing.Bitmap($img)
                        $img.Dispose()
                    } finally { $fs.Close() }
                    $picPreview.Visible = $true
                    $txtPreview.Location = New-Object System.Drawing.Point(8, 142)
                    $txtPreview.Size = New-Object System.Drawing.Size(506, 110)
                    $txtPreview.Text = $info
                    return
                } catch { }
            }
            if (($txtExts -contains $ext) -and ($fi.Length -le 512KB)) {
                $content = Get-Content -LiteralPath $full -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
                if ($null -eq $content) { $content = "" }
                if ($content.Length -gt 12000) { $content = $content.Substring(0, 12000) + "`r`n... (truncated preview)" }
                $txtPreview.Text = $content + "`r`n`r`n---`r`n$info"
                return
            }
            $txtPreview.Text = $info + "`r`n`r`n(Preview not available for this file type.)"
        } catch {
            $txtPreview.Text = "Preview error: $_"
        }
    })

    $btnComparePoints.Add_Click({
        $ia = $cmbA.SelectedIndex; $ib = $cmbB.SelectedIndex
        if ($ia -lt 0 -or $ib -lt 0) { return }
        $lblCompareSummary.Text = "Comparing..."
        [System.Windows.Forms.Application]::DoEvents()
        $cmp = @(Compare-BackupPoints -PathA $snapList[$ia].Path -PathB $snapList[$ib].Path)
        $lvCompare.Items.Clear()
        $added = 0; $removed = 0; $changed = 0; $same = 0
        foreach ($row in $cmp) {
            if ($row.Status -eq 'Added') { $added++ }
            elseif ($row.Status -eq 'Removed') { $removed++ }
            elseif ($row.Status -eq 'Changed') { $changed++ }
            else { $same++; continue }
            $sa = if ($null -ne $row.SizeA) { "$($row.SizeA)" } else { "—" }
            $sb = if ($null -ne $row.SizeB) { "$($row.SizeB)" } else { "—" }
            $item = New-Object System.Windows.Forms.ListViewItem([string]$row.Status)
            $item.SubItems.Add([string]$row.Path) | Out-Null
            $item.SubItems.Add($sa) | Out-Null
            $item.SubItems.Add($sb) | Out-Null
            $clrRow = if ($row.Status -eq 'Added') { [System.Drawing.Color]::FromArgb(0, 210, 140) }
                      elseif ($row.Status -eq 'Removed') { [System.Drawing.Color]::FromArgb(255, 90, 100) }
                      else { [System.Drawing.Color]::FromArgb(255, 180, 60) }
            $item.ForeColor = $clrRow
            $lvCompare.Items.Add($item) | Out-Null
        }
        $lblCompareSummary.Text = "Added $added · Removed $removed · Changed $changed · Unchanged $same"
    })

    $btnRestore.Add_Click({
        $idx = $cmbSnap.SelectedIndex
        if ($idx -lt 0 -or $idx -ge $snapList.Count) { return }
        $root = $snapList[$idx].Path

        $allChecked = New-Object System.Collections.Generic.List[string]
        $stack = New-Object System.Collections.Stack
        foreach ($n in $tv.Nodes) { $stack.Push($n) }
        while ($stack.Count -gt 0) {
            $n = $stack.Pop()
            if ($n.Checked -and $n.Tag) { $allChecked.Add([string]$n.Tag) }
            foreach ($c in $n.Nodes) { $stack.Push($c) }
        }
        foreach ($s in $checkedStore) {
            if (-not $allChecked.Contains($s)) { $allChecked.Add($s) }
        }
        $selected = New-Object System.Collections.Generic.List[string]
        $sortedSel = @($allChecked | Sort-Object { $_.Length })
        foreach ($rel in $sortedSel) {
            $covered = $false
            foreach ($existing in $selected) {
                if ($rel -eq $existing -or $rel.StartsWith($existing + '\', [System.StringComparison]::OrdinalIgnoreCase)) { $covered = $true; break }
            }
            if (-not $covered) { $selected.Add($rel) }
        }
        if ($selected.Count -eq 0) {
            Show-MessageBox ("Check at least one file or folder to restore.", "Nothing Selected") | Out-Null; return
        }

        $useOrig = $chkOrig.Checked
        $destRoot = $txtDest.Text.Trim()
        if (-not $useOrig -and [string]::IsNullOrWhiteSpace($destRoot)) {
            Show-MessageBox ("Choose a destination folder or tick 'Restore to original location'.", "No Destination") | Out-Null; return
        }
        $policy = "Ask"
        if ($cmbConflict.SelectedIndex -eq 1) { $policy = "Overwrite" }
        elseif ($cmbConflict.SelectedIndex -eq 2) { $policy = "Skip" }
        elseif ($cmbConflict.SelectedIndex -eq 3) { $policy = "KeepBoth" }
        $verify = $chkVerify.Checked

        $mapFile = Join-Path $root "_backup_sources.json"
        if (-not (Test-Path -LiteralPath $mapFile)) { $mapFile = Join-Path $currentDir "_backup_sources.json" }
        $sourceMap = Get-BackupSourceMap -MetadataPath $mapFile

        $restored = 0; $skipped = 0; $failed = 0; $verified = 0; $aborted = $false
        $startRestore = Get-Date
        $lblLog.Clear()
        $lblLog.AppendText("Restoring from: $($snapList[$idx].Label)`r`n")

        $tasks = New-Object System.Collections.Generic.List[PSCustomObject]
        $rootNorm = $root.TrimEnd('\')
        foreach ($rel in $selected) {
            $srcItem = Join-Path $root $rel
            if (-not (Test-Path -LiteralPath $srcItem)) {
                $lblLog.AppendText("MISSING in restore point: $rel`r`n"); $failed++; continue
            }
            if (Test-Path -LiteralPath $srcItem -PathType Container) {
                $files = @(Get-ChildItem -LiteralPath $srcItem -Recurse -File -Force -ErrorAction SilentlyContinue |
                           Where-Object { -not (Test-IsVaultMetadataName $_.Name) })
                if ($files.Count -eq 0) {
                    $targetDir = $null
                    if ($useOrig) { $targetDir = Resolve-OriginalRestorePath -RelativePath $rel -SourceMap $sourceMap }
                    else { $targetDir = Join-Path $destRoot $rel }
                    if ($targetDir) {
                        try {
                            if (-not (Test-Path -LiteralPath $targetDir)) { New-Item -ItemType Directory -Path $targetDir -Force | Out-Null }
                            $lblLog.AppendText("Created folder: $targetDir`r`n"); $restored++
                        } catch { $lblLog.AppendText("FAIL folder: $targetDir — $_`r`n"); $failed++ }
                    } else { $lblLog.AppendText("FAIL (no stored original path): $rel`r`n"); $failed++ }
                    continue
                }
                foreach ($f in $files) {
                    $fileRel = $f.FullName.Substring($rootNorm.Length + 1)
                    $tasks.Add([PSCustomObject]@{ Rel = $fileRel; Source = $f.FullName }) | Out-Null
                }
            } else {
                $tasks.Add([PSCustomObject]@{ Rel = $rel; Source = $srcItem }) | Out-Null
            }
        }

        # Hash manifest for the selected restore point (used for post-restore verification)
        $pointManifest = Get-BackupPointManifest -PointPath $root

        foreach ($t in $tasks) {
            if ($aborted) { break }
            $target = $null
            if ($useOrig) {
                $target = Resolve-OriginalRestorePath -RelativePath $t.Rel -SourceMap $sourceMap
                if (-not $target) {
                    $lblLog.AppendText("FAIL (no stored original path): $($t.Rel)`r`n")
                    $failed++
                    continue
                }
            } else {
                $target = Join-Path $destRoot ([string]$t.Rel)
            }

            if (Test-Path -LiteralPath $target -PathType Container) {
                $lblLog.AppendText("SKIP (target is a folder): $target`r`n"); $skipped++; continue
            }
            if (Test-Path -LiteralPath $target) {
                $action = $null
                if ($policy -eq 'Overwrite') { $action = 'Overwrite' }
                elseif ($policy -eq 'Skip') { $action = 'Skip' }
                elseif ($policy -eq 'KeepBoth') { $action = 'KeepBoth' }
                else {
                    $ans = Show-MessageBox (
                        "Destination already exists:`n$target`n`nYes = Overwrite   No = Skip   Cancel = Abort restore",
                        "Restore Conflict",
                        [System.Windows.Forms.MessageBoxButtons]::YesNoCancel,
                        [System.Windows.Forms.MessageBoxIcon]::Warning)
                    if ($ans -eq [System.Windows.Forms.DialogResult]::Cancel) { $aborted = $true; $action = 'Abort' }
                    elseif ($ans -eq [System.Windows.Forms.DialogResult]::No) { $action = 'Skip' }
                    else { $action = 'Overwrite' }
                }
                if ($action -eq 'Abort') {
                    $lblLog.AppendText("ABORTED by user at: $target`r`n"); break
                }
                if ($action -eq 'Skip') {
                    $lblLog.AppendText("Skipped (exists): $target`r`n"); $skipped++; continue
                }
                if ($action -eq 'KeepBoth') {
                    $target = Get-NonConflictingPath -Path $target
                } else {
                    try {
                        $existing = Get-Item -LiteralPath $target -Force
                        if ($existing.IsReadOnly) { $existing.IsReadOnly = $false }
                    } catch { }
                }
            }
            try {
                $parent = Split-Path -Parent $target
                if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
                Copy-Item -LiteralPath $t.Source -Destination $target -Force -ErrorAction Stop
                $restored++
                if ($verify) {
                    $ok = $false
                    if ($pointManifest.ContainsKey([string]$t.Rel)) {
                        try {
                            $got = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash
                            $ok = ($got -eq [string]$pointManifest[[string]$t.Rel])
                        } catch { $ok = $false }
                    } else {
                        $ok = Test-RestoredFile -SourcePath $t.Source -DestinationPath $target
                    }
                    if ($ok) {
                        $verified++
                        $lblLog.AppendText("Restored + verified (SHA-256): $target`r`n")
                    } else {
                        $failed++
                        $lblLog.AppendText("FAIL verify (SHA-256 mismatch): $target`r`n")
                    }
                } else {
                    $lblLog.AppendText("Restored: $target`r`n")
                }
            } catch {
                $failed++
                $lblLog.AppendText("FAIL: $target — $_`r`n")
            }
            [System.Windows.Forms.Application]::DoEvents()
        }

        $dur = [int][Math]::Round(((Get-Date) - $startRestore).TotalSeconds)
        $verifyText = if ($verify) { ", verified $verified" } else { "" }
        $summary = "Restored $restored, skipped $skipped, failed $failed$verifyText (${dur}s)"
        $lblRestoreSummary.Text = $summary
        $lblLog.AppendText("Done — $summary`r`n")
        Write-Log "Restore complete — $summary" $(if ($failed -gt 0) { "WARN" } else { "OK" })
        $status = if ($failed -gt 0) { "RESTORE-WARN" } else { "RESTORE" }
        $destLabel = if ($useOrig) { "Original locations" } else { $destRoot }
        try {
            Add-BackupHistory -Status $status -Dest $destLabel -FileCount $restored -Duration "${dur}s" -Details $summary
            if ($script:lvHistory) { Update-HistoryList }
        } catch { }
        if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
            try {
                $auditRestoreResult = if ($failed -gt 0) { "WARN" } elseif ($aborted) { "ABORT" } else { "OK" }
                $auditRestoreDetails = "Restore point '$($snapList[$idx].Label)' to $destLabel (conflict policy: $policy): $summary"
                Write-AuditEvent -Event "Restore" -Result $auditRestoreResult -Details $auditRestoreDetails | Out-Null
            } catch { }
        }
        $resIcon = if ($failed -gt 0) { [System.Windows.Forms.MessageBoxIcon]::Warning } else { [System.Windows.Forms.MessageBoxIcon]::Information }
        Show-MessageBox ("Restore finished.`n`n$summary", "Restore Complete",
            [System.Windows.Forms.MessageBoxButtons]::OK, $resIcon) | Out-Null
    })

    $cmbSnap.Add_SelectedIndexChanged({ & $loadTree $true })
    $txtSearch.Add_TextChanged({ & $loadTree $false })
    $cmbSnap.SelectedIndex = 0
    & $loadTree $false

    $dlg.ShowDialog() | Out-Null
    if ($picPreview.Image) { try { $picPreview.Image.Dispose() } catch { } }
    $dlg.Dispose()
}

# ─── BUILT-IN USER GUIDE (README READER) ───────────────────────────────────────
function ConvertFrom-ReadmeMarkdown {
    param([string]$Markdown)

    $blocks = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Markdown) { $Markdown = "" }
    $normalized = $Markdown -replace "`r`n", "`n" -replace "`r", "`n"
    $lines = @($normalized -split "`n")

    $isSpecialStart = {
        param([string]$ln)
        $t = $ln.Trim()
        if ($t.Length -eq 0) { return $true }
        if ($t.StartsWith('```')) { return $true }
        if ($t.StartsWith('|')) { return $true }
        if ($t.StartsWith('>')) { return $true }
        if ($t -match '^#{1,6}\s+') { return $true }
        if ($t -match '^(-{3,}|\*{3,}|_{3,})$') { return $true }
        if ($ln -match '^(\s*)[-*+]\s+') { return $true }
        if ($ln -match '^(\s*)\d+\.\s+') { return $true }
        return $false
    }
    $isTableRow = {
        param([string]$ln)
        $t = $ln.Trim()
        return ($t.StartsWith('|') -and $t.Length -gt 1)
    }
    $isTableSeparator = {
        param([string]$ln)
        $t = $ln.Trim()
        if ($t -notmatch '^[\|\s:\-]+$') { return $false }
        if ($t -notmatch '-') { return $false }
        if ($t -notmatch '\|') { return $false }
        return $true
    }
    $splitTableRow = {
        param([string]$ln)
        $t = $ln.Trim()
        if ($t.StartsWith('|')) { $t = $t.Substring(1) }
        if ($t.EndsWith('|')) { $t = $t.Substring(0, $t.Length - 1) }
        $cells = @()
        foreach ($part in ($t -split '\|')) { $cells += $part.Trim() }
        return ,$cells
    }

    $inCode = $false
    $codeLines = New-Object System.Collections.Generic.List[string]
    $i = 0
    while ($i -lt $lines.Count) {
        $line = $lines[$i]
        $trim = $line.Trim()

        if ($inCode) {
            if ($trim.StartsWith('```')) {
                $blocks.Add([PSCustomObject]@{ Kind = 'Code'; Text = ($codeLines -join "`n") }) | Out-Null
                $codeLines.Clear()
                $inCode = $false
            } else {
                $codeLines.Add($line)
            }
            $i++
            continue
        }

        if ($trim.StartsWith('```')) {
            $inCode = $true
            $codeLines.Clear()
            $i++
            continue
        }

        if ($trim.Length -eq 0) { $i++; continue }

        if (& $isTableRow $line) {
            if (& $isTableSeparator $line) { $i++; continue }
            $isHeader = $false
            if ($i + 1 -lt $lines.Count -and (& $isTableSeparator $lines[$i + 1])) { $isHeader = $true }
            $cells = & $splitTableRow $line
            $blocks.Add([PSCustomObject]@{ Kind = 'TableRow'; Header = $isHeader; Cells = @($cells) }) | Out-Null
            $i++
            continue
        }

        if ($trim -match '^(#{1,6})\s+(.+?)\s*#*\s*$') {
            $level = $Matches[1].Length
            $headingText = $Matches[2].Trim()
            $blocks.Add([PSCustomObject]@{ Kind = 'Heading'; Level = $level; Text = $headingText }) | Out-Null
            $i++
            continue
        }

        if ($trim -match '^(-{3,}|\*{3,}|_{3,})$') {
            $blocks.Add([PSCustomObject]@{ Kind = 'Rule'; Text = '' }) | Out-Null
            $i++
            continue
        }

        if ($trim -match '^>\s?(.*)$') {
            $blocks.Add([PSCustomObject]@{ Kind = 'Quote'; Text = $Matches[1].Trim() }) | Out-Null
            $i++
            continue
        }

        if ($line -match '^(\s*)[-*+]\s+(.*)$') {
            $indent = $Matches[1].Length
            $level = [int][Math]::Floor($indent / 2)
            $itemText = $Matches[2].Trim()
            $i++
            # Markdown list items may continue on indented following lines
            while ($i -lt $lines.Count -and $lines[$i] -match '^\s+' -and -not (& $isSpecialStart $lines[$i])) {
                $itemText = $itemText + ' ' + $lines[$i].Trim()
                $i++
            }
            $blocks.Add([PSCustomObject]@{ Kind = 'Bullet'; Level = $level; Text = $itemText }) | Out-Null
            continue
        }

        if ($line -match '^(\s*)(\d+)\.\s+(.*)$') {
            $indent = $Matches[1].Length
            $level = [int][Math]::Floor($indent / 2)
            $itemText = $Matches[3].Trim()
            $i++
            while ($i -lt $lines.Count -and $lines[$i] -match '^\s+' -and -not (& $isSpecialStart $lines[$i])) {
                $itemText = $itemText + ' ' + $lines[$i].Trim()
                $i++
            }
            $blocks.Add([PSCustomObject]@{ Kind = 'Number'; Level = $level; Marker = ($Matches[2] + '.'); Text = $itemText }) | Out-Null
            continue
        }

        # Paragraph: join consecutive normal lines into one wrapped block
        $para = New-Object System.Collections.Generic.List[string]
        $para.Add($trim)
        $i++
        while ($i -lt $lines.Count) {
            if (& $isSpecialStart $lines[$i]) { break }
            $para.Add($lines[$i].Trim())
            $i++
        }
        $blocks.Add([PSCustomObject]@{ Kind = 'Paragraph'; Text = ($para -join ' ') }) | Out-Null
    }

    if ($inCode) {
        $blocks.Add([PSCustomObject]@{ Kind = 'Code'; Text = ($codeLines -join "`n") }) | Out-Null
    }

    return $blocks.ToArray()
}

function Add-ReadmeBlocks {
    param(
        [System.Windows.Forms.RichTextBox]$Box,
        [object[]]$Blocks,
        [hashtable]$Style
    )

    $headings = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Box) { return @() }
    if ($null -eq $Blocks) { $Blocks = @() }

    $appendRun = {
        param([string]$Text, [System.Drawing.Font]$Font, [System.Drawing.Color]$Color)
        if ([string]::IsNullOrEmpty($Text)) { return }
        $Box.SelectionStart = $Box.TextLength
        $Box.SelectionLength = 0
        $Box.SelectionFont = $Font
        $Box.SelectionColor = $Color
        $Box.SelectedText = $Text
    }

    $appendInline = {
        param([string]$Text, [System.Drawing.Font]$Font, [System.Drawing.Font]$BoldFont,
              [System.Drawing.Font]$CodeFont, [System.Drawing.Color]$Color, [System.Drawing.Color]$CodeColor)
        if ([string]::IsNullOrEmpty($Text)) { return }
        $pos = 0
        foreach ($m in [regex]::Matches($Text, '\*\*([^*]+)\*\*|`([^`]+)`')) {
            if ($m.Index -gt $pos) {
                & $appendRun $Text.Substring($pos, $m.Index - $pos) $Font $Color
            }
            if ($m.Groups[1].Success) {
                # Bold text may itself contain inline code spans
                $boldText = $m.Groups[1].Value
                $cpos = 0
                foreach ($cm in [regex]::Matches($boldText, '`([^`]+)`')) {
                    if ($cm.Index -gt $cpos) {
                        & $appendRun $boldText.Substring($cpos, $cm.Index - $cpos) $BoldFont $Color
                    }
                    & $appendRun $cm.Groups[1].Value $CodeFont $CodeColor
                    $cpos = $cm.Index + $cm.Length
                }
                if ($cpos -lt $boldText.Length) {
                    & $appendRun $boldText.Substring($cpos) $BoldFont $Color
                }
            } elseif ($m.Groups[2].Success) {
                & $appendRun $m.Groups[2].Value $CodeFont $CodeColor
            }
            $pos = $m.Index + $m.Length
        }
        if ($pos -lt $Text.Length) {
            & $appendRun $Text.Substring($pos) $Font $Color
        }
    }

    $bulletChar = [string][char]0x2022
    $barChar = [string][char]0x2502
    $lineChar = [string][char]0x2500
    $ruleText = $lineChar * 60
    $tableUnderline = '  ' + ($lineChar * 40)

    for ($bi = 0; $bi -lt $Blocks.Count; $bi++) {
        $b = $Blocks[$bi]
        $kind = [string]$b.Kind
        $nextKind = ''
        if ($bi + 1 -lt $Blocks.Count) { $nextKind = [string]$Blocks[$bi + 1].Kind }

        if ($kind -eq 'Heading') {
            $level = [int]$b.Level
            $headings.Add([PSCustomObject]@{ Level = $level; Text = [string]$b.Text; Offset = $Box.TextLength }) | Out-Null
            if ($level -le 1) { $font = $Style.H1Font; $color = $Style.AccentColor }
            elseif ($level -eq 2) { $font = $Style.H2Font; $color = $Style.AccentColor }
            else { $font = $Style.H3Font; $color = $Style.BrandColor }
            & $appendInline ([string]$b.Text) $font $font $Style.CodeFont $color $Style.CodeColor
            & $appendRun "`n" $Style.BodyFont $Style.TextColor
            if ($level -le 2) { & $appendRun "`n" $Style.BodyFont $Style.TextColor }
        }
        elseif ($kind -eq 'Paragraph') {
            & $appendInline ([string]$b.Text) $Style.BodyFont $Style.BoldFont $Style.CodeFont $Style.TextColor $Style.CodeColor
            & $appendRun "`n`n" $Style.BodyFont $Style.TextColor
        }
        elseif ($kind -eq 'Bullet') {
            $indent = '  ' * [Math]::Max(0, [int]$b.Level)
            & $appendRun ($indent + $bulletChar + '  ') $Style.BodyFont $Style.AccentColor
            & $appendInline ([string]$b.Text) $Style.BodyFont $Style.BoldFont $Style.CodeFont $Style.TextColor $Style.CodeColor
            & $appendRun "`n" $Style.BodyFont $Style.TextColor
            if ($nextKind -ne 'Bullet' -and $nextKind -ne 'Number') { & $appendRun "`n" $Style.BodyFont $Style.TextColor }
        }
        elseif ($kind -eq 'Number') {
            $indent = '  ' * [Math]::Max(0, [int]$b.Level)
            & $appendRun ($indent + [string]$b.Marker + '  ') $Style.BodyFont $Style.AccentColor
            & $appendInline ([string]$b.Text) $Style.BodyFont $Style.BoldFont $Style.CodeFont $Style.TextColor $Style.CodeColor
            & $appendRun "`n" $Style.BodyFont $Style.TextColor
            if ($nextKind -ne 'Number' -and $nextKind -ne 'Bullet') { & $appendRun "`n" $Style.BodyFont $Style.TextColor }
        }
        elseif ($kind -eq 'Quote') {
            & $appendRun ('    ' + $barChar + ' ') $Style.BodyFont $Style.MutedColor
            & $appendInline ([string]$b.Text) $Style.ItalicFont $Style.BoldFont $Style.CodeFont $Style.MutedColor $Style.CodeColor
            & $appendRun "`n" $Style.BodyFont $Style.TextColor
            if ($nextKind -ne 'Quote') { & $appendRun "`n" $Style.BodyFont $Style.TextColor }
        }
        elseif ($kind -eq 'TableRow') {
            $cells = @($b.Cells)
            if ([bool]$b.Header) {
                & $appendRun '  ' $Style.BodyFont $Style.TextColor
                & $appendInline ($cells -join '  |  ') $Style.BoldFont $Style.BoldFont $Style.CodeFont $Style.AccentColor $Style.CodeColor
                & $appendRun "`n" $Style.BodyFont $Style.TextColor
                & $appendRun $tableUnderline $Style.BodyFont $Style.RuleColor
                & $appendRun "`n" $Style.BodyFont $Style.TextColor
            } else {
                & $appendRun ('  ' + $bulletChar + '  ') $Style.BodyFont $Style.AccentColor
                if ($cells.Count -ge 2) {
                    & $appendInline ([string]$cells[0]) $Style.BoldFont $Style.BoldFont $Style.CodeFont $Style.TextColor $Style.CodeColor
                    & $appendRun '  -  ' $Style.BodyFont $Style.MutedColor
                    $rest = @($cells[1..($cells.Count - 1)]) -join '  |  '
                    & $appendInline $rest $Style.BodyFont $Style.BoldFont $Style.CodeFont $Style.TextColor $Style.CodeColor
                } elseif ($cells.Count -eq 1) {
                    & $appendInline ([string]$cells[0]) $Style.BodyFont $Style.BoldFont $Style.CodeFont $Style.TextColor $Style.CodeColor
                }
                & $appendRun "`n" $Style.BodyFont $Style.TextColor
            }
            if ($nextKind -ne 'TableRow') { & $appendRun "`n" $Style.BodyFont $Style.TextColor }
        }
        elseif ($kind -eq 'Rule') {
            & $appendRun $ruleText $Style.BodyFont $Style.RuleColor
            & $appendRun "`n`n" $Style.BodyFont $Style.TextColor
        }
        elseif ($kind -eq 'Code') {
            $codeText = [string]$b.Text
            if (-not $codeText.EndsWith("`n")) { $codeText += "`n" }
            & $appendRun $codeText $Style.CodeFont $Style.CodeColor
            & $appendRun "`n" $Style.BodyFont $Style.TextColor
        }
    }

    return $headings.ToArray()
}

function Show-ReadmeDialog {
    param([string]$ReadmePath = "")

    if ([string]::IsNullOrWhiteSpace($ReadmePath)) {
        $baseDir = $PSScriptRoot
        if ([string]::IsNullOrWhiteSpace($baseDir)) { $baseDir = (Get-Location).Path }
        $ReadmePath = Join-Path $baseDir "README.md"
    }

    if (-not (Test-Path -LiteralPath $ReadmePath -PathType Leaf)) {
        $missing = "The user guide README.md was not found at:`n`n$ReadmePath`n`nKeep README.md in the same folder as SecureVaultBackup.ps1."
        if (Get-Command Show-MessageBox -ErrorAction SilentlyContinue) {
            Show-MessageBox $missing "User Guide Not Found" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        } else {
            [System.Windows.Forms.MessageBox]::Show($missing, "User Guide Not Found", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        }
        return $false
    }

    try {
        $markdownText = [System.IO.File]::ReadAllText($ReadmePath, [System.Text.Encoding]::UTF8)
    } catch {
        $errMsg = "The user guide could not be read:`n`n$ReadmePath`n`n$($_.Exception.Message)"
        if (Get-Command Show-MessageBox -ErrorAction SilentlyContinue) {
            Show-MessageBox $errMsg "User Guide Error" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        } else {
            [System.Windows.Forms.MessageBox]::Show($errMsg, "User Guide Error", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        }
        return $false
    }

    $blocks = @(ConvertFrom-ReadmeMarkdown -Markdown $markdownText)

    $cBg     = [System.Drawing.Color]::FromArgb(15, 17, 26)
    $cPanel  = [System.Drawing.Color]::FromArgb(25, 29, 45)
    $cBorder = [System.Drawing.Color]::FromArgb(52, 60, 92)
    $cAccent = [System.Drawing.Color]::FromArgb(0, 200, 160)
    $cText   = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $cMuted  = [System.Drawing.Color]::FromArgb(139, 149, 184)
    $cInput  = [System.Drawing.Color]::FromArgb(30, 35, 55)
    $cBrand  = [System.Drawing.Color]::FromArgb(245, 197, 81)
    $cCode   = [System.Drawing.Color]::FromArgb(120, 220, 240)

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = "SecureVault User Guide - README Reader"
    $dlg.ClientSize      = New-Object System.Drawing.Size(920, 680)
    $dlg.MinimumSize     = New-Object System.Drawing.Size(940, 560)
    $dlg.StartPosition   = "CenterScreen"
    $dlg.BackColor       = $cBg
    $dlg.ForeColor       = $cText
    $dlg.Font            = New-Object System.Drawing.Font("Segoe UI", 9)
    $dlg.FormBorderStyle = "Sizable"
    $dlg.MaximizeBox     = $true
    $dlg.MinimizeBox     = $false
    $dlg.ShowInTaskbar   = $false
    $dlg.KeyPreview      = $true
    $dlg.Icon            = [System.Drawing.SystemIcons]::Shield

    $bodyFont   = New-Object System.Drawing.Font("Segoe UI", 9.5)
    $boldFont   = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Bold)
    $italicFont = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Italic)
    $h1Font     = New-Object System.Drawing.Font("Segoe UI", 18, [System.Drawing.FontStyle]::Bold)
    $h2Font     = New-Object System.Drawing.Font("Segoe UI", 13, [System.Drawing.FontStyle]::Bold)
    $h3Font     = New-Object System.Drawing.Font("Segoe UI", 10.5, [System.Drawing.FontStyle]::Bold)
    $codeFont   = New-Object System.Drawing.Font("Consolas", 9)
    $style = @{
        BodyFont    = $bodyFont
        BoldFont    = $boldFont
        ItalicFont  = $italicFont
        H1Font      = $h1Font
        H2Font      = $h2Font
        H3Font      = $h3Font
        CodeFont    = $codeFont
        TextColor   = $cText
        MutedColor  = $cMuted
        AccentColor = $cAccent
        BrandColor  = $cBrand
        CodeColor   = $cCode
        RuleColor   = $cBorder
    }

    $makeButton = {
        param([string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H, [System.Drawing.Color]$BG, [System.Drawing.Color]$FG)
        $b = New-Object System.Windows.Forms.Button
        $b.Text      = $Text
        $b.Location  = New-Object System.Drawing.Point($X, $Y)
        $b.Size      = New-Object System.Drawing.Size($W, $H)
        $b.BackColor = $BG
        $b.ForeColor = $FG
        $b.FlatStyle = "Flat"
        $b.FlatAppearance.BorderSize = 0
        $b.Font      = New-Object System.Drawing.Font("Segoe UI Semibold", 8.5, [System.Drawing.FontStyle]::Bold)
        $b.Cursor    = [System.Windows.Forms.Cursors]::Hand
        return $b
    }

    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text      = "SecureVault User Guide"
    $lblTitle.Location  = New-Object System.Drawing.Point(16, 12)
    $lblTitle.AutoSize  = $true
    $lblTitle.Font      = New-Object System.Drawing.Font("Segoe UI", 14, [System.Drawing.FontStyle]::Bold)
    $lblTitle.ForeColor = $cAccent
    $dlg.Controls.Add($lblTitle)

    $lblSub = New-Object System.Windows.Forms.Label
    $lblSub.Text      = "What you can do and how to do it  -  loaded from README.md (read-only)"
    $lblSub.Location  = New-Object System.Drawing.Point(18, 40)
    $lblSub.AutoSize  = $true
    $lblSub.Font      = New-Object System.Drawing.Font("Segoe UI", 8.5)
    $lblSub.ForeColor = $cMuted
    $dlg.Controls.Add($lblSub)

    $lblJump = New-Object System.Windows.Forms.Label
    $lblJump.Text      = "Jump to section:"
    $lblJump.Location  = New-Object System.Drawing.Point(16, 72)
    $lblJump.Size      = New-Object System.Drawing.Size(104, 20)
    $lblJump.Font      = New-Object System.Drawing.Font("Segoe UI", 8.5)
    $lblJump.ForeColor = $cMuted
    $dlg.Controls.Add($lblJump)

    $cmbSections = New-Object System.Windows.Forms.ComboBox
    $cmbSections.Location      = New-Object System.Drawing.Point(124, 68)
    $cmbSections.Size          = New-Object System.Drawing.Size(330, 24)
    $cmbSections.DropDownStyle = "DropDownList"
    $cmbSections.FlatStyle     = "Flat"
    $cmbSections.BackColor     = $cInput
    $cmbSections.ForeColor     = $cText
    $cmbSections.Font          = New-Object System.Drawing.Font("Segoe UI", 8.5)
    if (Get-Command Enable-DarkCombo -ErrorAction SilentlyContinue) { Enable-DarkCombo $cmbSections }
    $dlg.Controls.Add($cmbSections)

    $lblFind = New-Object System.Windows.Forms.Label
    $lblFind.Text      = "Find:"
    $lblFind.Location  = New-Object System.Drawing.Point(468, 72)
    $lblFind.Size      = New-Object System.Drawing.Size(38, 20)
    $lblFind.Font      = New-Object System.Drawing.Font("Segoe UI", 8.5)
    $lblFind.ForeColor = $cMuted
    $dlg.Controls.Add($lblFind)

    $txtFind = New-Object System.Windows.Forms.TextBox
    $txtFind.Location    = New-Object System.Drawing.Point(512, 68)
    $txtFind.Size        = New-Object System.Drawing.Size(190, 24)
    $txtFind.BackColor   = $cInput
    $txtFind.ForeColor   = $cText
    $txtFind.BorderStyle = "FixedSingle"
    $txtFind.Font        = New-Object System.Drawing.Font("Segoe UI", 9)
    $dlg.Controls.Add($txtFind)

    $btnFind = & $makeButton "Find Next" 708 66 94 28 $cBorder $cAccent
    $btnFind.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
    $dlg.Controls.Add($btnFind)

    $btnTop = & $makeButton "Top" 810 66 94 28 $cBorder $cText
    $btnTop.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
    $dlg.Controls.Add($btnTop)

    $rtb = New-Object System.Windows.Forms.RichTextBox
    $rtb.Location    = New-Object System.Drawing.Point(16, 104)
    $rtb.Size        = New-Object System.Drawing.Size(888, 512)
    $rtb.Anchor      = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $rtb.BackColor   = [System.Drawing.Color]::FromArgb(16, 19, 30)
    $rtb.ForeColor   = $cText
    $rtb.BorderStyle = "FixedSingle"
    $rtb.Font        = $bodyFont
    $rtb.ReadOnly    = $true
    $rtb.WordWrap    = $true
    $rtb.ScrollBars  = [System.Windows.Forms.RichTextBoxScrollBars]::Vertical
    $rtb.DetectUrls  = $false
    $rtb.HideSelection = $false
    $dlg.Controls.Add($rtb)

    $lblReaderStatus = New-Object System.Windows.Forms.Label
    $lblReaderStatus.Location    = New-Object System.Drawing.Point(16, 632)
    $lblReaderStatus.Size        = New-Object System.Drawing.Size(610, 20)
    $lblReaderStatus.Anchor      = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left
    $lblReaderStatus.ForeColor   = $cMuted
    $lblReaderStatus.Font        = New-Object System.Drawing.Font("Segoe UI", 8)
    $lblReaderStatus.AutoEllipsis = $true
    $dlg.Controls.Add($lblReaderStatus)

    $btnNotepad = & $makeButton "Open in Notepad" 640 624 156 30 $cBorder $cText
    $btnNotepad.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Right
    $dlg.Controls.Add($btnNotepad)

    $btnClose = & $makeButton "Close" 804 624 100 30 $cAccent $cBg
    $btnClose.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Right
    $btnClose.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.CancelButton = $btnClose
    $dlg.Controls.Add($btnClose)

    try {
        $headingInfo = @(Add-ReadmeBlocks -Box $rtb -Blocks $blocks -Style $style)

        $loadingSections = $true
        foreach ($h in $headingInfo) {
            $labelText = [string]$h.Text
            $labelText = [regex]::Replace($labelText, '\*\*([^*]+)\*\*', '$1')
            $labelText = [regex]::Replace($labelText, '`([^`]+)`', '$1')
            if ([int]$h.Level -eq 2) { $labelText = "    " + $labelText }
            elseif ([int]$h.Level -ge 3) { $labelText = "        " + $labelText }
            [void]$cmbSections.Items.Add($labelText)
        }
        $loadingSections = $false
        if ($cmbSections.Items.Count -gt 0) { $cmbSections.SelectedIndex = -1 }

        $lblReaderStatus.Text = ("Loaded {0}  -  {1} sections  -  use Jump to section or Find (F3)" -f [System.IO.Path]::GetFileName($ReadmePath), $headingInfo.Count)

        $jumpToSection = {
            if ($loadingSections) { return }
            $idx = $cmbSections.SelectedIndex
            if ($idx -lt 0 -or $idx -ge $headingInfo.Count) { return }
            $offset = [int]$headingInfo[$idx].Offset
            if ($offset -gt $rtb.TextLength) { $offset = $rtb.TextLength }
            $rtb.SelectionStart = $offset
            $rtb.SelectionLength = 0
            $rtb.ScrollToCaret()
            $rtb.Focus()
        }
        $cmbSections.Add_SelectedIndexChanged({ & $jumpToSection })

        $findNext = {
            $query = $txtFind.Text
            if ([string]::IsNullOrWhiteSpace($query)) {
                $lblReaderStatus.Text = "Enter text to find in the user guide."
                $txtFind.Focus()
                return
            }
            $startPos = $rtb.SelectionStart + $rtb.SelectionLength
            if ($startPos -ge $rtb.TextLength) { $startPos = 0 }
            $found = $rtb.Find($query, $startPos, [System.Windows.Forms.RichTextBoxFinds]::None)
            $wrapped = $false
            if ($found -lt 0 -and $startPos -gt 0) {
                $found = $rtb.Find($query, 0, [System.Windows.Forms.RichTextBoxFinds]::None)
                $wrapped = ($found -ge 0)
            }
            if ($found -lt 0) {
                $lblReaderStatus.Text = "No matches for '$query'."
                return
            }
            $rtb.Select($found, $query.Length)
            $rtb.ScrollToCaret()
            if ($wrapped) { $lblReaderStatus.Text = "Found '$query' (wrapped to top)." }
            else { $lblReaderStatus.Text = "Found '$query'." }
        }

        $btnFind.Add_Click({ & $findNext })
        $txtFind.Add_KeyDown({
            param($s, $e)
            if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
                $e.SuppressKeyPress = $true
                & $findNext
            }
        })
        $dlg.Add_KeyDown({
            param($s, $e)
            if ($e.KeyCode -eq [System.Windows.Forms.Keys]::F3) {
                $e.SuppressKeyPress = $true
                & $findNext
            }
        })
        $btnTop.Add_Click({
            $rtb.SelectionStart = 0
            $rtb.SelectionLength = 0
            $rtb.ScrollToCaret()
            $rtb.Focus()
        })
        $btnNotepad.Add_Click({
            try {
                Start-Process -FilePath "notepad.exe" -ArgumentList ('"' + $ReadmePath + '"')
            } catch {
                $openMsg = "Could not open Notepad:`n`n$($_.Exception.Message)"
                if (Get-Command Show-MessageBox -ErrorAction SilentlyContinue) {
                    Show-MessageBox $openMsg "User Guide" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                } else {
                    [System.Windows.Forms.MessageBox]::Show($openMsg, "User Guide", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                }
            }
        })
        $dlg.Add_Shown({
            $rtb.SelectionStart = 0
            $rtb.SelectionLength = 0
            $rtb.Focus()
        })

        $dlg.ShowDialog() | Out-Null
    } finally {
        try { $dlg.Dispose() } catch { }
        foreach ($f in @($bodyFont, $boldFont, $italicFont, $h1Font, $h2Font, $h3Font, $codeFont)) {
            if ($f) { try { $f.Dispose() } catch { } }
        }
    }
    return $true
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
    if (Test-UsePrivilegeHelper) {
        $hr = Invoke-PrivilegedHelper -Operation "WormSet" -Arguments @{
            FolderPath = $FolderPath
            Enable = [bool]$Enable
        }
        if ($hr.Success) {
            $msg = [string](Get-AppProperty $hr.Data "Message" "WORM mode updated.")
            Write-Log $msg "OK"
            return $true
        }
        Write-Log "WORM mode error: $($hr.Error)" "WARN"
        return $false
    }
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
        [bool]$ApplyWorm = $false,
        [object]$OffsiteOptions = $null,
        [string]$OffsiteStatusPath = "",
        [int]$BandwidthLimitKBps = 0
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
        if (Get-Command Stop-AutoLockTimer -ErrorAction SilentlyContinue) { Stop-AutoLockTimer }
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
        if (-not (Copy-VaultToSecondary -VhdPath $VhdPath -Destination $SecondaryPath -LimitKBps $BandwidthLimitKBps)) {
            $warnings.Add("Secondary vault copy failed: $SecondaryPath")
        }
    }
    $offsiteResult = $null
    if ($null -ne $OffsiteOptions) {
        try {
            $offsiteResult = Invoke-OffsiteCopy -VhdPath $VhdPath -Options $OffsiteOptions -StatusPath $OffsiteStatusPath -LimitKBps $BandwidthLimitKBps
            if ($null -ne $offsiteResult -and -not [bool]$offsiteResult.Skipped) {
                if ([bool]$offsiteResult.Success -and [bool]$offsiteResult.Created) {
                    Write-Log ("Offsite copy #" + $offsiteResult.CopyNumber + " complete: " + $offsiteResult.Message) "OK"
                } elseif (-not [bool]$offsiteResult.Success) {
                    $warnings.Add("Offsite copy failed: " + [string]$offsiteResult.Message)
                    Write-Log ("Offsite copy failed: " + [string]$offsiteResult.Message) "WARN"
                }
            }
        } catch {
            $warnings.Add("Offsite copy failed: $($_.Exception.Message)")
            Write-Log "Offsite copy error: $_" "WARN"
        }
    }

    if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
        try {
            $auditLockResult = if ($warnings.Count -gt 0) { "WARN" } else { "OK" }
            $auditLockDetails = "Vault locked and dismounted: $VhdPath"
            if ($letter) { $auditLockDetails += " (drive ${letter}:)" }
            if ($warnings.Count -gt 0) { $auditLockDetails += "; warnings: " + (@($warnings.ToArray()) -join " | ") }
            if ($null -ne $offsiteResult -and -not [bool]$offsiteResult.Skipped) {
                $auditLockDetails += "; offsite: " + [string]$offsiteResult.Message
            }
            Write-AuditEvent -Event "Lock" -Result $auditLockResult -Details $auditLockDetails | Out-Null
        } catch { }
    }

    return [PSCustomObject]@{ Warnings = @($warnings.ToArray()); OffsiteResult = $offsiteResult }
}

# ─── WEBHOOK / EMAIL ALERT ─────────────────────────────────────────────────────
# ── ADV-11: notification templates, severity policy, quiet hours ─────────────
function Get-DefaultNotificationTemplates {
    return @{
        EmailSubject = '[SecureVault] {Severity}: {Title}'
        EmailBody    = "SecureVault Backup Tool notification`n`nSeverity: {Severity}`nEvent: {Title}`nProfile: {Profile}`nVault: {Vault}`nTime: {Timestamp}`n`n{Message}`n`n--`nComplex To Easy - SecureVault Backup Tool"
        Slack        = "*{Severity}* {Title}`n{Message}"
        Teams        = "**{Severity}** {Title}`n`n{Message}"
        Discord      = "**{Severity}** {Title}`n{Message}"
    }
}

function Normalize-AlertSeverity {
    param([string]$Severity)
    $s = if ($null -eq $Severity) { "" } else { $Severity.Trim().ToLowerInvariant() }
    if ($s -match '^(critical|crit|error|err|alert|high|fatal)$') { return 'Critical' }
    if ($s -match '^(warn|warning|medium)$') { return 'Warning' }
    return 'Info'
}

function Get-AlertSeverityRank {
    param([string]$Severity)
    $s = Normalize-AlertSeverity $Severity
    if ($s -eq 'Critical') { return 3 }
    if ($s -eq 'Warning') { return 2 }
    return 1
}

function Test-QuietTimeValue {
    param([string]$Value)
    if ($null -eq $Value) { return $false }
    return ($Value.Trim() -match '^([01]?\d|2[0-3]):[0-5]\d$')
}

function ConvertTo-MinutesOfDay {
    param([string]$Value)
    if (-not (Test-QuietTimeValue $Value)) { return $null }
    $parts = $Value.Trim().Split(':')
    return ([int]$parts[0] * 60 + [int]$parts[1])
}

function Test-QuietHours {
    param(
        [datetime]$Now = (Get-Date),
        [string]$Start = '22:00',
        [string]$End = '07:00',
        [bool]$Enabled = $true
    )
    if (-not $Enabled) { return $false }
    $s = ConvertTo-MinutesOfDay $Start
    $e = ConvertTo-MinutesOfDay $End
    if ($null -eq $s -or $null -eq $e -or $s -eq $e) { return $false }
    $m = ([int]$Now.Hour * 60 + [int]$Now.Minute)
    if ($s -lt $e) { return ($m -ge $s -and $m -lt $e) }
    return ($m -ge $s -or $m -lt $e)
}

function Get-AlertConfigValue {
    param($Config, [string]$Name, $Default = $null)
    if ($null -eq $Config) { return $Default }
    if ($Config -is [System.Collections.IDictionary]) {
        if ($Config.Contains($Name)) {
            $v = $Config[$Name]
            if ($null -ne $v) { return $v }
        }
        return $Default
    }
    $m = @($Config.PSObject.Properties.Match($Name))
    if ($m.Count -gt 0) {
        $v = $m[0].Value
        if ($null -ne $v) { return $v }
    }
    return $Default
}

function ConvertTo-AlertBool {
    param($Value, [bool]$Default = $false)
    if ($null -eq $Value) { return $Default }
    if ($Value -is [bool]) { return $Value }
    $s = ([string]$Value).Trim().ToLowerInvariant()
    if ($s -in @('true', '1', 'yes', 'on')) { return $true }
    if ($s -in @('false', '0', 'no', 'off', '')) { return $false }
    return [bool]$Value
}

function Get-NotificationSettings {
    param($Config = $null)
    $def = Get-DefaultNotificationTemplates
    $src = $Config
    if ($null -eq $src) {
        $activeVar = Get-Variable -Name ActiveNotificationConfig -Scope Script -ErrorAction SilentlyContinue
        if ($activeVar -and $null -ne $activeVar.Value) {
            $src = $activeVar.Value
        } elseif (-not $script:SilentMode) {
            try {
                $webVar = Get-Variable -Name txtWebhook -Scope Script -ErrorAction SilentlyContinue
                if ($webVar -and $webVar.Value -and (Get-Command Get-VaultSettingsFromUI -ErrorAction SilentlyContinue)) {
                    $src = Get-VaultSettingsFromUI
                }
            } catch { $src = $null }
        }
    }
    $sev = Normalize-AlertSeverity ([string](Get-AlertConfigValue $src 'AlertMinSeverity' 'Info'))
    $qStart = [string](Get-AlertConfigValue $src 'QuietHoursStart' '22:00')
    if (-not (Test-QuietTimeValue $qStart)) { $qStart = '22:00' }
    $qEnd = [string](Get-AlertConfigValue $src 'QuietHoursEnd' '07:00')
    if (-not (Test-QuietTimeValue $qEnd)) { $qEnd = '07:00' }
    $smtpPort = 587
    $rawPort = Get-AlertConfigValue $src 'EmailSmtpPort' 587
    if ("$rawPort" -match '^\d+$' -and [int]$rawPort -ge 1 -and [int]$rawPort -le 65535) { $smtpPort = [int]$rawPort }
    $dmDays = 3
    $rawDays = Get-AlertConfigValue $src 'DeadManSwitchDays' 3
    if ("$rawDays" -match '^\d+$') { $dmDays = [Math]::Min([Math]::Max([int]$rawDays, 1), 365) }
    $rf = ([string](Get-AlertConfigValue $src 'ReportFormat' 'HTML')).Trim()
    if ($rf -ieq 'PDF') { $rf = 'PDF' }
    elseif ($rf -ieq 'Both' -or $rf -ieq 'HTML + PDF' -or $rf -ieq 'HTML+PDF' -or $rf -ieq 'HTML/PDF') { $rf = 'Both' }
    else { $rf = 'HTML' }
    $tplES = [string](Get-AlertConfigValue $src 'EmailSubjectTemplate' $def.EmailSubject); if ([string]::IsNullOrWhiteSpace($tplES)) { $tplES = $def.EmailSubject }
    $tplEB = [string](Get-AlertConfigValue $src 'EmailBodyTemplate' $def.EmailBody); if ([string]::IsNullOrWhiteSpace($tplEB)) { $tplEB = $def.EmailBody }
    $tplSL = [string](Get-AlertConfigValue $src 'SlackTemplate' $def.Slack); if ([string]::IsNullOrWhiteSpace($tplSL)) { $tplSL = $def.Slack }
    $tplTE = [string](Get-AlertConfigValue $src 'TeamsTemplate' $def.Teams); if ([string]::IsNullOrWhiteSpace($tplTE)) { $tplTE = $def.Teams }
    $tplDI = [string](Get-AlertConfigValue $src 'DiscordTemplate' $def.Discord); if ([string]::IsNullOrWhiteSpace($tplDI)) { $tplDI = $def.Discord }
    return @{
        WebhookUrl                = ([string](Get-AlertConfigValue $src 'WebhookUrl' '')).Trim()
        AlertMinSeverity          = $sev
        QuietHoursEnabled         = ConvertTo-AlertBool (Get-AlertConfigValue $src 'QuietHoursEnabled' $false) $false
        QuietHoursStart           = $qStart
        QuietHoursEnd             = $qEnd
        EmailEnabled              = ConvertTo-AlertBool (Get-AlertConfigValue $src 'EmailEnabled' $false) $false
        EmailSmtpServer           = ([string](Get-AlertConfigValue $src 'EmailSmtpServer' '')).Trim()
        EmailSmtpPort             = $smtpPort
        EmailUseSsl               = ConvertTo-AlertBool (Get-AlertConfigValue $src 'EmailUseSsl' $true) $true
        EmailFrom                 = ([string](Get-AlertConfigValue $src 'EmailFrom' '')).Trim()
        EmailTo                   = ([string](Get-AlertConfigValue $src 'EmailTo' '')).Trim()
        EmailUsername             = ([string](Get-AlertConfigValue $src 'EmailUsername' '')).Trim()
        EmailPassword             = [string](Get-AlertConfigValue $src 'EmailPassword' '')
        EmailSubjectTemplate      = $tplES
        EmailBodyTemplate         = $tplEB
        SlackTemplate             = $tplSL
        TeamsTemplate             = $tplTE
        DiscordTemplate           = $tplDI
        DeadManSwitchEnabled      = ConvertTo-AlertBool (Get-AlertConfigValue $src 'DeadManSwitchEnabled' $false) $false
        DeadManSwitchDays         = $dmDays
        ReportFormat              = $rf
        ReportIncludeTrendSummary = ConvertTo-AlertBool (Get-AlertConfigValue $src 'ReportIncludeTrendSummary' $true) $true
    }
}

function Expand-NotificationTemplate {
    param([string]$Template, [hashtable]$Tokens = $null)
    if ($null -eq $Template) { return '' }
    $out = [string]$Template
    if ($null -eq $Tokens) { return $out }
    foreach ($k in @($Tokens.Keys)) {
        $out = $out.Replace(('{' + [string]$k + '}'), [string]$Tokens[$k])
    }
    return $out
}

function New-NotificationTokens {
    param(
        [string]$Title = '',
        [string]$Message = '',
        [string]$Severity = 'Info',
        [datetime]$Now = (Get-Date),
        [string]$Profile = '',
        [string]$Vault = '',
        [hashtable]$Extra = $null
    )
    $sev = Normalize-AlertSeverity $Severity
    if ([string]::IsNullOrWhiteSpace($Profile)) {
        $pv = Get-Variable -Name CurrentProfile -Scope Script -ErrorAction SilentlyContinue
        if ($pv -and $pv.Value) { $Profile = [string]$pv.Value } else { $Profile = 'Default' }
    }
    if ([string]::IsNullOrWhiteSpace($Vault)) {
        $vv = Get-Variable -Name SelectedVaultName -Scope Script -ErrorAction SilentlyContinue
        if ($vv -and $vv.Value) { $Vault = [string]$vv.Value } else { $Vault = 'Main Vault' }
    }
    $tokens = @{
        Severity  = $sev
        Title     = [string]$Title
        Message   = [string]$Message
        Timestamp = $Now.ToString('yyyy-MM-dd HH:mm:ss')
        Date      = $Now.ToString('yyyy-MM-dd')
        Time      = $Now.ToString('HH:mm:ss')
        Profile   = $Profile
        Vault     = $Vault
        Tool      = 'SecureVault Backup Tool'
    }
    if ($null -ne $Extra) {
        foreach ($k in @($Extra.Keys)) { $tokens[[string]$k] = [string]$Extra[$k] }
    }
    return $tokens
}

function Get-WebhookChannel {
    param([string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url)) { return 'Generic' }
    $u = $Url.ToLowerInvariant()
    if ($u -match 'hooks\.slack\.com') { return 'Slack' }
    if ($u -match '(discord|discordapp)\.com') { return 'Discord' }
    if ($u -match 'webhook\.office\.com|outlook\.office\.com|office\.com/webhook|teams\.microsoft\.com|logic\.azure\.com') { return 'Teams' }
    return 'Generic'
}

function New-WebhookPayload {
    param(
        [string]$Channel = 'Generic',
        [string]$Title = 'SecureVault Alert',
        [string]$Message = '',
        [string]$Severity = 'Info',
        [string]$Template = '',
        [hashtable]$Tokens = $null,
        [datetime]$Now = (Get-Date)
    )
    $ch = ([string]$Channel).Trim()
    if ($ch -ine 'Slack' -and $ch -ine 'Teams' -and $ch -ine 'Discord') { $ch = 'Generic' }
    $sev = Normalize-AlertSeverity $Severity
    $def = Get-DefaultNotificationTemplates
    $baseTokens = New-NotificationTokens -Title $Title -Message $Message -Severity $sev -Now $Now
    if ($null -ne $Tokens) {
        foreach ($k in @($Tokens.Keys)) { $baseTokens[[string]$k] = [string]$Tokens[$k] }
    }
    $tpl = $Template
    if ([string]::IsNullOrWhiteSpace($tpl)) {
        if ($ch -eq 'Slack') { $tpl = $def.Slack }
        elseif ($ch -eq 'Teams') { $tpl = $def.Teams }
        elseif ($ch -eq 'Discord') { $tpl = $def.Discord }
        else { $tpl = "{Severity}: {Title}`n{Message}" }
    }
    $rendered = Expand-NotificationTemplate -Template $tpl -Tokens $baseTokens
    if ($ch -eq 'Slack') {
        return @{ text = $rendered }
    }
    if ($ch -eq 'Discord') {
        return @{ content = $rendered; username = 'SecureVault' }
    }
    if ($ch -eq 'Teams') {
        $color = '00C8A0'
        if ($sev -eq 'Warning') { $color = 'FFB020' }
        elseif ($sev -eq 'Critical') { $color = 'FF5064' }
        return @{
            '@type'      = 'MessageCard'
            '@context'   = 'https://schema.org/extensions'
            summary      = [string]$Title
            themeColor   = $color
            title        = [string]$Title
            text         = $rendered
        }
    }
    return @{
        text     = $rendered
        content  = $rendered
        title    = [string]$Title
        severity = $sev
    }
}

function Send-WebhookAlert {
    param(
        [string]$Url,
        [string]$Message,
        [string]$Title = 'SecureVault Alert',
        [string]$Severity = 'Info',
        [string]$Channel = '',
        [string]$Template = '',
        [hashtable]$Tokens = $null,
        [datetime]$Now = (Get-Date)
    )
    if ([string]::IsNullOrWhiteSpace($Url)) { return $false }
    $ch = $Channel
    if ([string]::IsNullOrWhiteSpace($ch)) { $ch = Get-WebhookChannel $Url }
    try {
        $payload = New-WebhookPayload -Channel $ch -Title $Title -Message $Message -Severity $Severity -Template $Template -Tokens $Tokens -Now $Now
        $body = $payload | ConvertTo-Json -Depth 6
        Invoke-RestMethod -Uri $Url -Method Post -Body $body -ContentType "application/json" -TimeoutSec 15 -ErrorAction Stop
        Write-Log "Webhook alert sent ($ch)." "OK"
        return $true
    } catch {
        Write-Log "Webhook alert failed: $_" "WARN"
        return $false
    }
}

function Send-EmailAlert {
    param(
        [string]$To,
        [string]$SmtpServer,
        [string]$From,
        [string]$SmtpPwd,
        [string]$Subject,
        [string]$Body,
        [int]$Port = 587,
        [string]$Username = "",
        [bool]$UseSsl = $true,
        [int]$TimeoutMs = 15000
    )
    if ([string]::IsNullOrWhiteSpace($To) -or [string]::IsNullOrWhiteSpace($SmtpServer)) { return $false }
    $fromAddr = $From
    if ([string]::IsNullOrWhiteSpace($fromAddr)) { $fromAddr = $Username }
    if ([string]::IsNullOrWhiteSpace($fromAddr)) {
        Write-Log "Email alert skipped: no From address configured." "WARN"
        return $false
    }
    $msg = $null
    $cli = $null
    try {
        $msg = New-Object System.Net.Mail.MailMessage
        $msg.From = New-Object System.Net.Mail.MailAddress($fromAddr)
        $recipients = @(([string]$To -split '[,;]') | ForEach-Object { $_.Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        foreach ($r in $recipients) { $msg.To.Add((New-Object System.Net.Mail.MailAddress($r))) }
        if (@($msg.To).Count -eq 0) { throw "No valid recipients." }
        $msg.Subject = $Subject
        $msg.Body = $Body
        $msg.SubjectEncoding = [System.Text.Encoding]::UTF8
        $msg.BodyEncoding = [System.Text.Encoding]::UTF8
        $cli = New-Object System.Net.Mail.SmtpClient($SmtpServer, $Port)
        $cli.EnableSsl = $UseSsl
        if ($TimeoutMs -gt 0) { $cli.Timeout = $TimeoutMs }
        if (-not [string]::IsNullOrWhiteSpace($Username) -or -not [string]::IsNullOrWhiteSpace($SmtpPwd)) {
            $userName = if ([string]::IsNullOrWhiteSpace($Username)) { $fromAddr } else { $Username }
            $cli.Credentials = New-Object System.Net.NetworkCredential($userName, $SmtpPwd)
        }
        $cli.Send($msg)
        Write-Log "Email alert sent to $To." "OK"
        return $true
    } catch {
        Write-Log "Email alert failed: $_" "WARN"
        return $false
    } finally {
        if ($null -ne $msg) { try { $msg.Dispose() } catch { } }
        if ($null -ne $cli) { try { $cli.Dispose() } catch { } }
    }
}

function Send-SecureVaultAlert {
    param(
        [string]$Severity = 'Info',
        [string]$Title = 'SecureVault Alert',
        [string]$Message = '',
        $Config = $null,
        [datetime]$Now = (Get-Date),
        [switch]$Force,
        [switch]$NoWebhook,
        [switch]$NoEmail,
        [hashtable]$Tokens = $null
    )
    $sev = Normalize-AlertSeverity $Severity
    $settings = Get-NotificationSettings -Config $Config
    $rank = Get-AlertSeverityRank $sev
    $minRank = Get-AlertSeverityRank ([string]$settings.AlertMinSeverity)
    $result = [PSCustomObject]@{
        Sent = $false; Suppressed = $false; Reason = ''; Severity = $sev
        Channel = ''; WebhookSent = $false; EmailSent = $false; QuietHours = $false
    }
    if (-not $Force -and $rank -lt $minRank) {
        $result.Suppressed = $true
        $result.Reason = "Below configured minimum severity ($($settings.AlertMinSeverity))."
        if (Get-Command Write-Log -ErrorAction SilentlyContinue) { try { Write-Log ("Alert suppressed by severity policy: $Title ($($result.Reason))") "INFO" } catch { } }
        return $result
    }
    $quiet = Test-QuietHours -Now $Now -Start ([string]$settings.QuietHoursStart) -End ([string]$settings.QuietHoursEnd) -Enabled ([bool]$settings.QuietHoursEnabled)
    if ($quiet -and $rank -lt 3 -and -not $Force) {
        $result.Suppressed = $true
        $result.QuietHours = $true
        $result.Reason = "Quiet hours ($($settings.QuietHoursStart)-$($settings.QuietHoursEnd))."
        if (Get-Command Write-Log -ErrorAction SilentlyContinue) { try { Write-Log ("Alert suppressed by quiet hours: $Title ($($result.Reason))") "INFO" } catch { } }
        return $result
    }
    $allTokens = New-NotificationTokens -Title $Title -Message $Message -Severity $sev -Now $Now
    if ($null -ne $Tokens) {
        foreach ($k in @($Tokens.Keys)) { $allTokens[[string]$k] = [string]$Tokens[$k] }
    }
    $attempted = $false
    if (-not $NoWebhook -and -not [string]::IsNullOrWhiteSpace([string]$settings.WebhookUrl)) {
        $attempted = $true
        $channel = Get-WebhookChannel ([string]$settings.WebhookUrl)
        $result.Channel = $channel
        $tpl = [string]$settings.SlackTemplate
        if ($channel -eq 'Teams') { $tpl = [string]$settings.TeamsTemplate }
        elseif ($channel -eq 'Discord') { $tpl = [string]$settings.DiscordTemplate }
        elseif ($channel -eq 'Generic') { $tpl = [string]$settings.SlackTemplate }
        $result.WebhookSent = [bool](Send-WebhookAlert -Url ([string]$settings.WebhookUrl) -Message $Message -Title $Title -Severity $sev -Channel $channel -Template $tpl -Tokens $allTokens -Now $Now)
    }
    if (-not $NoEmail -and [bool]$settings.EmailEnabled -and -not [string]::IsNullOrWhiteSpace([string]$settings.EmailTo) -and -not [string]::IsNullOrWhiteSpace([string]$settings.EmailSmtpServer)) {
        $attempted = $true
        $subject = Expand-NotificationTemplate -Template ([string]$settings.EmailSubjectTemplate) -Tokens $allTokens
        $body = Expand-NotificationTemplate -Template ([string]$settings.EmailBodyTemplate) -Tokens $allTokens
        $result.EmailSent = [bool](Send-EmailAlert -To ([string]$settings.EmailTo) -SmtpServer ([string]$settings.EmailSmtpServer) -From ([string]$settings.EmailFrom) -SmtpPwd ([string]$settings.EmailPassword) -Subject $subject -Body $body -Port ([int]$settings.EmailSmtpPort) -Username ([string]$settings.EmailUsername) -UseSsl ([bool]$settings.EmailUseSsl))
    }
    $result.Sent = ([bool]$result.WebhookSent -or [bool]$result.EmailSent)
    if ($result.Sent) { $result.Reason = 'Delivered.' }
    elseif (-not $attempted) { $result.Reason = 'No notification channel configured.' }
    else { $result.Reason = 'Notification delivery failed.' }
    return $result
}

# ── ADV-11: backup trend summaries ───────────────────────────────────────────
function Get-TrendEntryProperty {
    param($Entry, [string]$Name, $Default = $null)
    if ($null -eq $Entry) { return $Default }
    if ($Entry -is [System.Collections.IDictionary]) {
        if ($Entry.Contains($Name)) {
            $v = $Entry[$Name]
            if ($null -ne $v) { return $v }
        }
        return $Default
    }
    $m = @($Entry.PSObject.Properties.Match($Name))
    if ($m.Count -gt 0) {
        $v = $m[0].Value
        if ($null -ne $v) { return $v }
    }
    return $Default
}

function ConvertTo-TrendDate {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    $dt = [datetime]::MinValue
    if ([datetime]::TryParse($Value, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$dt)) { return $dt }
    return $null
}

function ConvertTo-DurationSeconds {
    param($Value)
    if ($null -eq $Value) { return 0.0 }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]) { return [double]$Value }
    $s = ([string]$Value).Trim()
    if ([string]::IsNullOrWhiteSpace($s)) { return 0.0 }
    if ($s -match '^\d+(\.\d+)?$') { return [double]$s }
    if ($s -match '^(\d+):(\d{1,2}):(\d{1,2})$') { return ([double]$Matches[1] * 3600 + [double]$Matches[2] * 60 + [double]$Matches[3]) }
    if ($s -match '^(\d+):(\d{1,2})$') { return ([double]$Matches[1] * 60 + [double]$Matches[2]) }
    $total = 0.0
    $matched = $false
    if ($s -match '(?i)(\d+(?:\.\d+)?)\s*h') { $total += [double]$Matches[1] * 3600; $matched = $true }
    if ($s -match '(?i)(\d+(?:\.\d+)?)\s*m(?!s)') { $total += [double]$Matches[1] * 60; $matched = $true }
    if ($s -match '(?i)(\d+(?:\.\d+)?)\s*s') { $total += [double]$Matches[1]; $matched = $true }
    if ($matched) { return $total }
    return 0.0
}

function Get-BackupTrendSummary {
    param($History = $null, [int]$MaxEntries = 25)
    $entries = @()
    if ($null -eq $History) {
        if (Get-Command Get-BackupHistory -ErrorAction SilentlyContinue) { $entries = @(Get-BackupHistory) }
    } else { $entries = @($History) }
    $clean = New-Object System.Collections.Generic.List[object]
    foreach ($e in $entries) { if ($null -ne $e) { $clean.Add($e) | Out-Null } }
    if ($MaxEntries -gt 0 -and $clean.Count -gt $MaxEntries) {
        $trimmed = New-Object System.Collections.Generic.List[object]
        for ($i = 0; $i -lt $MaxEntries; $i++) { $trimmed.Add($clean[$i]) | Out-Null }
        $clean = $trimmed
    }
    $totalRuns = $clean.Count
    $okEntries = New-Object System.Collections.Generic.List[object]
    $warnings = 0
    $lastSuccessDate = $null
    $oldestDate = $null
    foreach ($e in $clean) {
        $status = ([string](Get-TrendEntryProperty $e 'Status' '')).Trim()
        $dt = ConvertTo-TrendDate ([string](Get-TrendEntryProperty $e 'Date' ''))
        if ($null -ne $dt) {
            if ($null -eq $oldestDate -or $dt -lt $oldestDate) { $oldestDate = $dt }
        }
        if ($status -ieq 'OK') {
            $okEntries.Add($e) | Out-Null
            if ($null -ne $dt -and ($null -eq $lastSuccessDate -or $dt -gt $lastSuccessDate)) { $lastSuccessDate = $dt }
        } elseif ($status -match '(?i)WARN|ERR|FAIL|ABORT|ALERT') {
            $warnings++
        }
    }
    $okCount = $okEntries.Count
    $durSum = 0.0
    $fileSum = 0.0
    $sizeSum = 0.0
    $sizeCount = 0
    $latestDur = $null
    $latestFiles = $null
    $latestSize = $null
    foreach ($e in $okEntries) {
        $dur = ConvertTo-DurationSeconds (Get-TrendEntryProperty $e 'Duration' '')
        $durSum += $dur
        if ($null -eq $latestDur) { $latestDur = $dur }
        $filesRaw = Get-TrendEntryProperty $e 'Files' 0
        $files = 0
        if ("$filesRaw" -match '^\d+$') { $files = [int]$filesRaw }
        $fileSum += $files
        if ($null -eq $latestFiles) { $latestFiles = $files }
        $size = $null
        $sizeRaw = Get-TrendEntryProperty $e 'SizeMB' $null
        if ($null -ne $sizeRaw -and "$sizeRaw" -match '^\d+(\.\d+)?$') {
            $size = [double]$sizeRaw
        } else {
            $sizeBytesRaw = Get-TrendEntryProperty $e 'SizeBytes' $null
            if ($null -ne $sizeBytesRaw -and "$sizeBytesRaw" -match '^\d+$') { $size = [Math]::Round(([double]$sizeBytesRaw / 1MB), 2) }
        }
        if ($null -ne $size) {
            $sizeSum += $size
            $sizeCount++
            if ($null -eq $latestSize) { $latestSize = $size }
        }
    }
    $avgDur = if ($okCount -gt 0) { [Math]::Round(($durSum / $okCount), 2) } else { 0 }
    $avgFiles = if ($okCount -gt 0) { [Math]::Round(($fileSum / $okCount), 2) } else { 0 }
    $avgSize = if ($sizeCount -gt 0) { [Math]::Round(($sizeSum / $sizeCount), 2) } else { 0 }
    $latestDurVal = if ($null -eq $latestDur) { 0 } else { [Math]::Round([double]$latestDur, 2) }
    $latestFilesVal = if ($null -eq $latestFiles) { 0 } else { [int]$latestFiles }
    $latestSizeVal = if ($null -eq $latestSize) { 0 } else { [Math]::Round([double]$latestSize, 2) }
    $summary = 'No backup history available.'
    if ($totalRuns -gt 0) {
        $parts = New-Object System.Collections.Generic.List[string]
        $parts.Add("$okCount successful backup(s)") | Out-Null
        if ($warnings -gt 0) { $parts.Add("$warnings warning/error event(s)") | Out-Null }
        if ($okCount -gt 0) {
            $parts.Add("avg ${avgDur}s / latest ${latestDurVal}s") | Out-Null
            $parts.Add("avg $avgFiles / latest $latestFilesVal changed files") | Out-Null
            if ($sizeCount -gt 0) { $parts.Add("avg $avgSize MB / latest $latestSizeVal MB") | Out-Null }
            else { $parts.Add("size data not recorded yet") | Out-Null }
        }
        $summary = @($parts.ToArray()) -join ' | '
    }
    return [PSCustomObject]@{
        TotalRuns             = $totalRuns
        SuccessfulBackups     = $okCount
        FailedOrWarningCount  = $warnings
        WarningCount          = $warnings
        AvgDurationSeconds    = $avgDur
        LatestDurationSeconds = $latestDurVal
        AvgChangedFiles       = $avgFiles
        LatestChangedFiles    = $latestFilesVal
        AvgFiles              = $avgFiles
        LatestFiles           = $latestFilesVal
        AvgSizeMB             = $avgSize
        LatestSizeMB          = $latestSizeVal
        SizeDataPoints        = $sizeCount
        LastSuccessDate       = if ($null -ne $lastSuccessDate) { $lastSuccessDate.ToString('yyyy-MM-dd HH:mm:ss') } else { '' }
        OldestDate            = if ($null -ne $oldestDate) { $oldestDate.ToString('yyyy-MM-dd HH:mm:ss') } else { '' }
        Summary               = $summary
    }
}

# ── ADV-11: dead-man's-switch ────────────────────────────────────────────────
function Get-DeadManSwitchStatePath {
    param([string]$HistoryPath = '')
    if ([string]::IsNullOrWhiteSpace($HistoryPath)) {
        $hv = Get-Variable -Name HistoryPath -Scope Script -ErrorAction SilentlyContinue
        if ($hv -and $hv.Value) { $HistoryPath = [string]$hv.Value }
        else { $HistoryPath = Join-Path $env:APPDATA "SecureVaultTool\backup_history.json" }
    }
    $dir = Split-Path -Parent $HistoryPath
    $leaf = Split-Path -Leaf $HistoryPath
    if ($leaf -match '^backup_history(.*)\.json$') { $leaf = 'deadman_alert' + $Matches[1] + '.json' }
    else { $leaf = 'deadman_alert.json' }
    return (Join-Path $dir $leaf)
}

function Test-DeadMansSwitch {
    param([int]$ThresholdDays = 3, [datetime]$Now = (Get-Date), $History = $null)
    if ($ThresholdDays -lt 1) { $ThresholdDays = 1 }
    $entries = @()
    if ($null -eq $History) {
        if (Get-Command Get-BackupHistory -ErrorAction SilentlyContinue) { $entries = @(Get-BackupHistory) }
    } else { $entries = @($History) }
    $last = $null
    foreach ($h in $entries) {
        if ($null -eq $h) { continue }
        $status = ([string](Get-TrendEntryProperty $h 'Status' '')).Trim()
        if ($status -ine 'OK') { continue }
        $dt = ConvertTo-TrendDate ([string](Get-TrendEntryProperty $h 'Date' ''))
        if ($null -ne $dt -and ($null -eq $last -or $dt -gt $last)) { $last = $dt }
    }
    if ($null -eq $last) {
        return [PSCustomObject]@{
            Overdue        = $true
            ThresholdDays  = $ThresholdDays
            LastBackup     = $null
            LastBackupText = 'Never'
            AgeDays        = $null
            Message        = "No successful backup has been recorded yet (dead-man's-switch threshold: $ThresholdDays day(s))."
        }
    }
    $age = ($Now - $last).TotalDays
    if ($age -lt 0) { $age = 0 }
    $ageRounded = [Math]::Round($age, 2)
    $overdue = ($age -ge $ThresholdDays)
    $lastText = $last.ToString('yyyy-MM-dd HH:mm:ss')
    $msg = if ($overdue) {
        "No successful backup for $([Math]::Round($age, 1)) day(s) (threshold: $ThresholdDays day(s)). Last successful backup: $lastText."
    } else {
        "Last successful backup was $([Math]::Round($age, 1)) day(s) ago (threshold: $ThresholdDays day(s))."
    }
    return [PSCustomObject]@{
        Overdue        = $overdue
        ThresholdDays  = $ThresholdDays
        LastBackup     = $last
        LastBackupText = $lastText
        AgeDays        = $ageRounded
        Message        = $msg
    }
}

function Invoke-DeadMansSwitchCheck {
    param(
        [int]$ThresholdDays = 3,
        [datetime]$Now = (Get-Date),
        [string]$StatePath = '',
        $History = $null,
        [bool]$Enabled = $true,
        $Config = $null,
        [switch]$WhatIf
    )
    if ($ThresholdDays -lt 1) { $ThresholdDays = 1 }
    if ([string]::IsNullOrWhiteSpace($StatePath)) { $StatePath = Get-DeadManSwitchStatePath }
    $check = Test-DeadMansSwitch -ThresholdDays $ThresholdDays -Now $Now -History $History
    $result = [PSCustomObject]@{
        Overdue = $check.Overdue; Alerted = $false; Duplicate = $false; Skipped = $false
        Reason = ''; ThresholdDays = $ThresholdDays; AgeDays = $check.AgeDays
        LastBackup = $check.LastBackup; LastBackupText = $check.LastBackupText
        Message = $check.Message; Dispatch = $null; StatePath = $StatePath
    }
    if (-not $Enabled) {
        $result.Skipped = $true
        $result.Reason = 'Dead-man''s-switch is disabled.'
        return $result
    }
    if (-not $check.Overdue) {
        try {
            if (Test-Path -LiteralPath $StatePath) { Remove-Item -LiteralPath $StatePath -Force -ErrorAction SilentlyContinue }
        } catch { }
        $result.Reason = 'Backups are arriving within the threshold.'
        return $result
    }
    $alertKey = if ($null -ne $check.LastBackup) { $check.LastBackup.ToString('yyyyMMddHHmmss') } else { 'never' }
    if ($WhatIf) {
        $result.Skipped = $true
        $result.Reason = 'WhatIf: would raise dead-man''s-switch alert.'
        return $result
    }
    $state = @{}
    try {
        if (Test-Path -LiteralPath $StatePath) {
            $rawState = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($null -ne $rawState) {
                foreach ($p in $rawState.PSObject.Properties) { $state[[string]$p.Name] = [string]$p.Value }
            }
        }
    } catch { $state = @{} }
    if ($state.ContainsKey('LastAlertFor') -and [string]$state['LastAlertFor'] -eq $alertKey) {
        $result.Duplicate = $true
        $result.Reason = 'Dead-man''s-switch already alerted for this last-successful-backup state.'
        return $result
    }
    $title = "Dead-man's-switch triggered"
    $msg = "SecureVault DEAD-MAN'S-SWITCH: $($check.Message)"
    if (Get-Command Write-Log -ErrorAction SilentlyContinue) { try { Write-Log $msg "WARN" } catch { } }
    if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
        try { Write-AuditEvent -Event "Alert" -Result "ALERT" -Details $msg | Out-Null } catch { }
    }
    if (Get-Command Add-BackupHistory -ErrorAction SilentlyContinue) {
        try { Add-BackupHistory -Status "ALERT" -Dest "Dead-man's-switch" -FileCount 0 -Duration "0s" -Details $check.Message } catch { }
    }
    if (Get-Command Write-EventNotification -ErrorAction SilentlyContinue) {
        try { Write-EventNotification $msg "Error" } catch { }
    }
    if (Get-Command Show-BalloonTip -ErrorAction SilentlyContinue) {
        try { Show-BalloonTip "Dead-man's-switch triggered" $check.Message "Error" } catch { }
    }
    $dispatch = $null
    if (Get-Command Send-SecureVaultAlert -ErrorAction SilentlyContinue) {
        try { $dispatch = Send-SecureVaultAlert -Severity "Critical" -Title $title -Message $msg -Config $Config -Now $Now } catch { $dispatch = $null }
    }
    $result.Dispatch = $dispatch
    $result.Alerted = $true
    $result.Reason = 'Dead-man''s-switch alert raised.'
    try {
        $dir = Split-Path -Parent $StatePath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $stateObj = [ordered]@{ LastAlertAt = $Now.ToString('o'); LastAlertFor = $alertKey }
        ($stateObj | ConvertTo-Json -Depth 3) | Set-Content -LiteralPath $StatePath -Encoding UTF8
    } catch { }
    return $result
}

function Invoke-StartupDeadManSwitchCheck {
    if ($script:SilentMode) { return $null }
    $settings = Get-NotificationSettings
    if (-not [bool]$settings.DeadManSwitchEnabled) { return $null }
    return Invoke-DeadMansSwitchCheck -ThresholdDays ([int]$settings.DeadManSwitchDays) -Enabled $true -Config $settings
}

# ── ADV-11: minimal dependency-free PDF report writer ────────────────────────
function ConvertTo-PdfSafeText {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in ([string]$Text).ToCharArray()) {
        $code = [int]$ch
        if ($ch -eq "`r") { continue }
        if ($ch -eq "`n") { $sb.Append(' ') | Out-Null; continue }
        if ($ch -eq '\') { $sb.Append('\\') | Out-Null }
        elseif ($ch -eq '(') { $sb.Append('\(') | Out-Null }
        elseif ($ch -eq ')') { $sb.Append('\)') | Out-Null }
        elseif ($code -lt 32 -or $code -gt 126) { $sb.Append('?') | Out-Null }
        else { $sb.Append($ch) | Out-Null }
    }
    return $sb.ToString()
}

function New-SimplePdf {
    param(
        [string]$Path,
        [string[]]$Lines = @(),
        [string]$Title = 'SecureVault Report',
        [string]$Subtitle = '',
        [int]$LinesPerPage = 54
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'PDF path is required.' }
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $allLines = New-Object System.Collections.Generic.List[object]
    if (-not [string]::IsNullOrWhiteSpace($Title)) {
        $allLines.Add([PSCustomObject]@{ Text = (ConvertTo-PdfSafeText $Title); Bold = $true; Size = 15 }) | Out-Null
        $allLines.Add([PSCustomObject]@{ Text = ''; Bold = $false; Size = 9 }) | Out-Null
    }
    if (-not [string]::IsNullOrWhiteSpace($Subtitle)) {
        $allLines.Add([PSCustomObject]@{ Text = (ConvertTo-PdfSafeText $Subtitle); Bold = $false; Size = 9 }) | Out-Null
        $allLines.Add([PSCustomObject]@{ Text = ''; Bold = $false; Size = 9 }) | Out-Null
    }
    if ($null -ne $Lines) {
        foreach ($ln in @($Lines)) {
            $raw = if ($null -eq $ln) { '' } else { [string]$ln }
            if ($raw.Length -eq 0) {
                $allLines.Add([PSCustomObject]@{ Text = ''; Bold = $false; Size = 9 }) | Out-Null
                continue
            }
            $remaining = $raw
            while ($remaining.Length -gt 96) {
                $chunk = $remaining.Substring(0, 96)
                $remaining = $remaining.Substring(96)
                $allLines.Add([PSCustomObject]@{ Text = (ConvertTo-PdfSafeText $chunk); Bold = $false; Size = 9 }) | Out-Null
            }
            $allLines.Add([PSCustomObject]@{ Text = (ConvertTo-PdfSafeText $remaining); Bold = $false; Size = 9 }) | Out-Null
        }
    }
    if ($allLines.Count -eq 0) {
        $allLines.Add([PSCustomObject]@{ Text = 'SecureVault report'; Bold = $false; Size = 9 }) | Out-Null
    }
    $perPage = [Math]::Max(20, $LinesPerPage)
    $pageCount = [int][Math]::Ceiling($allLines.Count / [double]$perPage)
    if ($pageCount -lt 1) { $pageCount = 1 }
    $pageNums = @()
    for ($p = 0; $p -lt $pageCount; $p++) { $pageNums += (5 + ($p * 2)) }
    $kids = (@($pageNums) | ForEach-Object { "$_ 0 R" }) -join ' '
    $objects = New-Object System.Collections.Generic.List[string]
    $objects.Add('<< /Type /Catalog /Pages 2 0 R >>') | Out-Null
    $objects.Add("<< /Type /Pages /Kids [$kids] /Count $pageCount >>") | Out-Null
    $objects.Add('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>') | Out-Null
    $objects.Add('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold >>') | Out-Null
    for ($p = 0; $p -lt $pageCount; $p++) {
        $pageNum = 5 + ($p * 2)
        $contentNum = $pageNum + 1
        $objects.Add("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> /Contents $contentNum 0 R >>") | Out-Null
        $csb = New-Object System.Text.StringBuilder
        $csb.Append("BT`n") | Out-Null
        $y = 756
        $startIdx = $p * $perPage
        $endIdx = [Math]::Min($startIdx + $perPage - 1, $allLines.Count - 1)
        for ($i = $startIdx; $i -le $endIdx; $i++) {
            $line = $allLines[$i]
            $font = if ([bool]$line.Bold) { '/F2' } else { '/F1' }
            $sz = [int]$line.Size
            $csb.Append("$font $sz Tf`n") | Out-Null
            $csb.Append("1 0 0 1 36 $y Tm`n") | Out-Null
            $csb.Append('(' + [string]$line.Text + ') Tj' + "`n") | Out-Null
            $y -= [int][Math]::Round($sz * 1.45)
        }
        $csb.Append('ET') | Out-Null
        $stream = $csb.ToString()
        $streamLen = [System.Text.Encoding]::ASCII.GetByteCount($stream)
        $objects.Add("<< /Length $streamLen >>`nstream`n$stream`nendstream") | Out-Null
    }
    $pdf = New-Object System.Text.StringBuilder
    $pdf.Append("%PDF-1.4`n") | Out-Null
    $offsets = @()
    $objIndex = 1
    foreach ($obj in $objects) {
        $offsets += [System.Text.Encoding]::ASCII.GetByteCount($pdf.ToString())
        $pdf.Append("$objIndex 0 obj`n") | Out-Null
        $pdf.Append($obj) | Out-Null
        $pdf.Append("`nendobj`n") | Out-Null
        $objIndex++
    }
    $xrefOffset = [System.Text.Encoding]::ASCII.GetByteCount($pdf.ToString())
    $pdf.Append("xref`n0 " + ($objects.Count + 1) + "`n") | Out-Null
    $pdf.Append("0000000000 65535 f `n") | Out-Null
    foreach ($off in $offsets) { $pdf.Append(('{0:D10} 00000 n ' -f [int]$off) + "`n") | Out-Null }
    $pdf.Append("trailer`n<< /Size " + ($objects.Count + 1) + " /Root 1 0 R >>`nstartxref`n$xrefOffset`n%%EOF`n") | Out-Null
    [System.IO.File]::WriteAllBytes($Path, [System.Text.Encoding]::ASCII.GetBytes($pdf.ToString()))
    return $Path
}

# ─── BACKUP REPORT (HTML) ─────────────────────────────────────────────────────
function New-BackupReport {
    param(
        [string]$SaveTo,
        [string]$Format = 'HTML',
        [bool]$IncludeTrend = $true,
        [switch]$NoOpen,
        [string]$BaseName = ''
    )
    $history = Get-BackupHistory
    $vhdPath = if ($script:VaultVhdPath) { $script:VaultVhdPath } else { "N/A" }
    if ($vhdPath -eq "N/A" -and $script:txtVhdPath) {
        $tv = $script:txtVhdPath.Text.Trim()
        if (-not [string]::IsNullOrWhiteSpace($tv)) { $vhdPath = $tv }
    }
    $task    = Get-BackupTaskStatus
    $selVaultId   = if (-not [string]::IsNullOrWhiteSpace($script:SelectedVaultId)) { [string]$script:SelectedVaultId } else { 'primary' }
    $selVaultName = if (-not [string]::IsNullOrWhiteSpace($script:SelectedVaultName)) { [string]$script:SelectedVaultName } else { 'Main Vault' }
    $enc = { param($v) [System.Net.WebUtility]::HtmlEncode([string]$v) }
    $encSelName = & $enc $selVaultName
    $encSelId = & $enc $selVaultId
    $encVhdPath = & $enc $vhdPath
    $encProfile = & $enc $script:CurrentProfile
    $vaultRowsHtml = ''
    $vaultPlainLines = New-Object System.Collections.Generic.List[string]
    try {
        $vaultStatuses = @(Get-ProfileVaultStatuses)
        if ($vaultStatuses.Count -gt 0) {
            $rowParts = foreach ($st in $vaultStatuses) {
                $mark = if ([string]$st.Id -eq $selVaultId) { ' *' } else { '' }
                $sName = & $enc ([string]$st.Name + $mark)
                $sPath = & $enc $st.VhdPath
                $sMount = & $enc $st.MountLetter
                $sStatus = & $enc $st.Status
                $sLast = & $enc $st.LastBackup
                $sSize = & $enc ("{0} GB" -f $st.SizeGB)
                $vaultPlainLines.Add(("{0}{1} | {2} | letter {3} | {4} | last backup {5} | {6} GB" -f [string]$st.Name, $mark, [string]$st.VhdPath, [string]$st.MountLetter, [string]$st.Status, [string]$st.LastBackup, $st.SizeGB)) | Out-Null
                "<tr><td>$sName</td><td style='font-size:11px'>$sPath</td><td>$sMount</td><td>$sStatus</td><td>$sLast</td><td>$sSize</td></tr>"
            }
            $vaultRowsHtml = ($rowParts -join "`n")
        } else {
            $vaultRowsHtml = "<tr><td colspan='6'>No vaults configured</td></tr>"
            $vaultPlainLines.Add('No vaults configured.') | Out-Null
        }
    } catch {
        $vaultRowsHtml = "<tr><td colspan='6'>Vault status unavailable</td></tr>"
        $vaultPlainLines.Add('Vault status unavailable.') | Out-Null
    }
    $trend = Get-BackupTrendSummary -History $history
    $trendSectionHtml = ''
    if ($IncludeTrend) {
        $tEnc = { param($v) [System.Net.WebUtility]::HtmlEncode([string]$v) }
        $tSummary = & $tEnc $trend.Summary
        $tSuccess = & $tEnc ("{0} of {1} run(s)" -f $trend.SuccessfulBackups, $trend.TotalRuns)
        $tWarnings = & $tEnc $trend.WarningCount
        $tAvgDur = & $tEnc ("{0}s (latest {1}s)" -f $trend.AvgDurationSeconds, $trend.LatestDurationSeconds)
        $tAvgFiles = & $tEnc ("{0} (latest {1})" -f $trend.AvgChangedFiles, $trend.LatestChangedFiles)
        if ($trend.SizeDataPoints -gt 0) {
            $tSize = & $tEnc ("{0} MB (latest {1} MB, {2} sample(s))" -f $trend.AvgSizeMB, $trend.LatestSizeMB, $trend.SizeDataPoints)
        } else {
            $tSize = 'No size data recorded yet'
        }
        $tRange = & $tEnc $(if ($trend.OldestDate -or $trend.LastSuccessDate) { "$($trend.OldestDate) -> $($trend.LastSuccessDate)" } else { 'N/A' })
        $trendSectionHtml = @"
<h2>Backup Trend Summary (ADV-11)</h2>
<table><tr><th>Metric</th><th>Value</th></tr>
<tr><td>Summary</td><td>$tSummary</td></tr>
<tr><td>Successful backups</td><td>$tSuccess</td></tr>
<tr><td>Warnings / errors</td><td class='$(if ($trend.WarningCount -gt 0) { 'warn' } else { 'ok' })'>$tWarnings</td></tr>
<tr><td>Duration (avg / latest)</td><td>$tAvgDur</td></tr>
<tr><td>Changed files (avg / latest)</td><td>$tAvgFiles</td></tr>
<tr><td>Backup size (avg / latest)</td><td>$tSize</td></tr>
<tr><td>History window</td><td>$tRange</td></tr>
</table>
"@
    }
    $rows = ($history | ForEach-Object {
        $clr = if ("$($_.Status)" -match 'FAIL|ERR|ABORT|WARN|ALERT') { "#ff5064" } else { "#00d278" }
        $props = $_.PSObject.Properties
        $det = if ($props.Match('Details').Count -gt 0) { [string]$_.Details } else { "" }
        "<tr><td>$($_.Date)</td><td style='color:$clr'>$($_.Status)</td><td>$($_.Files)</td><td>$($_.Duration)</td><td style='font-size:11px'>$($_.Dest)</td><td style='font-size:11px'>$det</td></tr>"
    }) -join "`n"
    $lastVerify = @($history | Where-Object { "$($_.Status)" -like 'VERIFY*' } | Select-Object -First 1)
    $lastDrill  = @($history | Where-Object { "$($_.Status)" -like 'DRILL*' }  | Select-Object -First 1)
    $lastAlert  = @($history | Where-Object { "$($_.Status)" -eq 'ALERT' } | Select-Object -First 1)
    $vSummary = if ($lastVerify.Count -gt 0) { "$($lastVerify[0].Status) — $($lastVerify[0].Date)" } else { "Not yet verified" }
    $dSummary = if ($lastDrill.Count -gt 0)  { "$($lastDrill[0].Status) — $($lastDrill[0].Date)" } else { "No restore drill yet" }
    $aSummary = if ($lastAlert.Count -gt 0)  { "$($lastAlert[0].Dest) — $($lastAlert[0].Date)" } else { "No ransomware monitor alerts" }

    $offSummary = $null
    try {
        $offOpts = Get-OffsiteOptionsFromCurrentContext
        $offSummary = Get-OffsiteStatusSummary -Options $offOpts
    } catch { $offSummary = $null }
    $offState = 'Status unavailable'
    $offPolicy = 'Not configured'
    $offTarget = 'N/A'
    $offProvider = 'Disabled'
    $offClass = ''
    if ($null -ne $offSummary) {
        $offState = & $enc $offSummary.StatusText
        $offPolicy = & $enc $offSummary.PolicyText
        $offProvider = & $enc $offSummary.ProviderLabel
        $targetRaw = [string]$offSummary.TargetText
        if (-not [string]::IsNullOrWhiteSpace($targetRaw)) { $offTarget = & $enc $targetRaw }
        if ($offSummary.Level -eq 'ok') { $offClass = 'ok' }
        elseif ($offSummary.Level -eq 'error') { $offClass = 'err' }
    }

    $auditSummary = $null
    try { $auditSummary = Get-AuditLogSummary } catch { $auditSummary = $null }
    $auditStatus = 'Unavailable'
    $auditClass = ''
    $auditEvents = 'N/A'
    $auditFailed = 0
    $auditLast = 'None'
    $auditLog = 'N/A'
    $auditHead = 'N/A'
    $auditMessage = 'Audit summary unavailable'
    if ($null -ne $auditSummary) {
        $auditStatus = & $enc $auditSummary.StatusText
        if ($auditSummary.Level -eq 'ok') { $auditClass = 'ok' }
        elseif ($auditSummary.Level -eq 'error') { $auditClass = 'err' }
        $auditEvents = & $enc $auditSummary.EventsText
        $auditFailed = [int]$auditSummary.FailedCount
        $auditLast = & $enc $auditSummary.LastText
        $auditLog = & $enc $auditSummary.LogPath
        $auditHead = & $enc $auditSummary.HeadPath
        $auditMessage = & $enc $auditSummary.Message
    }
    $healthReport = $null
    try {
        $healthReport = Get-ProtectionHealthReport -VaultPath $(if ($vhdPath -eq 'N/A') { '' } else { $vhdPath })
    } catch { $healthReport = $null }
    $healthOverall = 'Unavailable'
    $healthClass = ''
    $healthLive = 'N/A'
    $healthTimeline = 'N/A'
    $healthFlags = 'N/A'
    $healthRowsHtml = "<tr><td colspan='3'>Health report unavailable</td></tr>"
    if ($null -ne $healthReport) {
        $healthOverall = & $enc $healthReport.OverallText
        if ($healthReport.OverallLevel -eq 'ok') { $healthClass = 'ok' }
        elseif ($healthReport.OverallLevel -eq 'error') { $healthClass = 'err' }
        else { $healthClass = 'warn' }
        $healthLive = & $enc $healthReport.LiveLine
        $healthTimeline = & $enc $healthReport.TimelineLine
        $healthFlags = & $enc $healthReport.FlagsLine
        $layerRows = foreach ($ly in @($healthReport.Layers)) {
            $lyClass = if ($ly.Level -eq 'ok') { 'ok' } elseif ($ly.Level -eq 'error') { 'err' } elseif ($ly.Level -eq 'warn') { 'warn' } else { '' }
            $lyName = & $enc $ly.Name
            $lyStatus = & $enc $ly.Status
            $lyDetail = & $enc $ly.Detail
            "<tr><td>$lyName</td><td class='$lyClass'>$lyStatus</td><td style='font-size:11px'>$lyDetail</td></tr>"
        }
        if (@($layerRows).Count -gt 0) { $healthRowsHtml = (@($layerRows) -join "`n") }
    }
    $html = @"
<!DOCTYPE html><html><head><meta charset="UTF-8">
<title>SecureVault Backup Report</title>
<style>
body{font-family:'Segoe UI',sans-serif;background:#0f111a;color:#dce1f0;margin:30px}
h1{color:#00c8a0;font-size:22px}h2{color:#6e789b;font-size:14px;margin-top:24px}
table{border-collapse:collapse;width:100%;margin-top:8px}
th{background:#191d2d;color:#00c8a0;padding:8px 10px;text-align:left;font-size:12px}
td{padding:7px 10px;border-bottom:1px solid #2d3450;font-size:12px}
.ok{color:#00d278}.err{color:#ff5064}.warn{color:#ffb020}.badge{background:#191d2d;padding:4px 10px;border-radius:4px;display:inline-block;margin:4px}
</style></head><body>
<h1>SecureVault Backup Report</h1>
<span class='badge'>Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm')</span>
<span class='badge'>Vault: $encSelName ($encSelId)</span>
<span class='badge'>Vault file: $encVhdPath</span>
<span class='badge'>Profile: $encProfile</span>
<span class='badge'>Schedule: $task</span>
<span class='badge'>Complex To Easy — Aarif Rashid</span>
$trendSectionHtml
<h2>Backup History (last 25 runs)</h2>
<table><tr><th>Date/Time</th><th>Status</th><th>Files</th><th>Duration</th><th>Destination</th><th>Details</th></tr>
$rows
</table>
<h2>Protection Layers</h2>
<table><tr><th>Layer</th><th>Status</th></tr>
<tr><td>BitLocker AES-256</td><td class='ok'>Active</td></tr>
<tr><td>Read-Only attribute</td><td class='ok'>Active</td></tr>
<tr><td>Shadow Copies (VSS)</td><td class='ok'>Active</td></tr>
<tr><td>Controlled Folder Access</td><td class='ok'>Active</td></tr>
<tr><td>Secondary Copy</td><td>See config</td></tr>
<tr><td>Offsite Immutable Copy</td><td class='$offClass'>$offState</td></tr>
<tr><td>Offsite Provider</td><td>$offProvider</td></tr>
<tr><td>Offsite Policy</td><td>$offPolicy</td></tr>
<tr><td>Offsite Target</td><td>$offTarget</td></tr>
<tr><td>VHD Integrity Hash</td><td class='ok'>Active</td></tr>
<tr><td>Canary Files</td><td class='ok'>Active</td></tr>
<tr><td>Continuous ransomware monitor</td><td>Canary watch + burst detection</td></tr>
<tr><td>Last monitor alert</td><td>$aSummary</td></tr>
<tr><td>Manifest hash chain</td><td>Chained history (use Verify Vault)</td></tr>
<tr><td>Last verification</td><td>$vSummary</td></tr>
<tr><td>Last restore drill</td><td>$dSummary</td></tr>
<tr><td>Tamper-evident audit log</td><td class='$auditClass'>$auditStatus</td></tr>
</table>
<h2>Audit Log (ADV-07)</h2>
<table><tr><th>Property</th><th>Value</th></tr>
<tr><td>Verification</td><td class='$auditClass'>$auditStatus</td></tr>
<tr><td>Verification detail</td><td>$auditMessage</td></tr>
<tr><td>Event counts</td><td>$auditEvents</td></tr>
<tr><td>Failed / warning events</td><td>$auditFailed</td></tr>
<tr><td>Last event</td><td>$auditLast</td></tr>
<tr><td>Log file</td><td style='font-size:11px'>$auditLog</td></tr>
<tr><td>Head anchor</td><td style='font-size:11px'>$auditHead</td></tr>
</table>
<h2>Protection Health (ADV-08)</h2>
<table><tr><th>Property</th><th>Value</th></tr>
<tr><td>Overall health</td><td class='$healthClass'>$healthOverall</td></tr>
<tr><td>Live vault state and encryption</td><td>$healthLive</td></tr>
<tr><td>Last backup / verification / drill</td><td>$healthTimeline</td></tr>
<tr><td>Flags</td><td>$healthFlags</td></tr>
</table>
<h2>Protection Health Layers</h2>
<table><tr><th>Layer</th><th>Status</th><th>Detail / exact failure reason</th></tr>
$healthRowsHtml
</table>
<h2>Profile Vaults ($encProfile)</h2>
<table><tr><th>Name</th><th>VHD Path</th><th>Mount Letter</th><th>Status</th><th>Last Backup</th><th>Size</th></tr>
$vaultRowsHtml
</table>
</body></html>
"@
    if ([string]::IsNullOrWhiteSpace($SaveTo)) { $SaveTo = Join-Path $env:APPDATA "SecureVaultTool\Reports" }
    if (-not (Test-Path -LiteralPath $SaveTo)) { New-Item -ItemType Directory -Path $SaveTo -Force | Out-Null }
    $fmt = ([string]$Format).Trim()
    if ($fmt -ieq 'PDF') { $fmt = 'PDF' }
    elseif ($fmt -ieq 'Both' -or $fmt -ieq 'HTML + PDF' -or $fmt -ieq 'HTML+PDF') { $fmt = 'Both' }
    else { $fmt = 'HTML' }
    $stamp = if (-not [string]::IsNullOrWhiteSpace($BaseName)) { $BaseName } else { "SecureVault_Report_$(Get-Date -Format 'yyyyMMdd_HHmm')" }
    $htmlFile = Join-Path $SaveTo "$stamp.html"
    $pdfFile = Join-Path $SaveTo "$stamp.pdf"
    $reportFiles = New-Object System.Collections.Generic.List[string]
    if ($fmt -eq 'HTML' -or $fmt -eq 'Both') {
        $html | Set-Content -LiteralPath $htmlFile -Encoding UTF8
        $reportFiles.Add($htmlFile) | Out-Null
        Write-Log "HTML report saved: $htmlFile" "OK"
    }
    if ($fmt -eq 'PDF' -or $fmt -eq 'Both') {
        $pdfLines = New-Object System.Collections.Generic.List[string]
        $pdfLines.Add("Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm')") | Out-Null
        $pdfLines.Add("Profile: $($script:CurrentProfile) | Vault: $selVaultName ($selVaultId) | File: $vhdPath") | Out-Null
        $pdfLines.Add("Schedule: $task") | Out-Null
        $pdfLines.Add('') | Out-Null
        if ($IncludeTrend) {
            $pdfLines.Add('BACKUP TREND SUMMARY (ADV-11)') | Out-Null
            $pdfLines.Add("Summary: $($trend.Summary)") | Out-Null
            $pdfLines.Add(("Successful backups: {0} of {1} | Warnings/errors: {2}" -f $trend.SuccessfulBackups, $trend.TotalRuns, $trend.WarningCount)) | Out-Null
            $pdfLines.Add(("Duration: avg {0}s / latest {1}s" -f $trend.AvgDurationSeconds, $trend.LatestDurationSeconds)) | Out-Null
            $pdfLines.Add(("Changed files: avg {0} / latest {1}" -f $trend.AvgChangedFiles, $trend.LatestChangedFiles)) | Out-Null
            if ($trend.SizeDataPoints -gt 0) {
                $pdfLines.Add(("Size: avg {0} MB / latest {1} MB ({2} sample(s))" -f $trend.AvgSizeMB, $trend.LatestSizeMB, $trend.SizeDataPoints)) | Out-Null
            } else {
                $pdfLines.Add('Size: no size data recorded yet') | Out-Null
            }
            $pdfLines.Add('') | Out-Null
        }
        $pdfLines.Add('BACKUP HISTORY (last 25 runs)') | Out-Null
        foreach ($he in @($history)) {
            if ($null -eq $he) { continue }
            $hDate = [string](Get-TrendEntryProperty $he 'Date' '')
            $hStatus = [string](Get-TrendEntryProperty $he 'Status' '')
            $hFiles = [string](Get-TrendEntryProperty $he 'Files' '')
            $hDur = [string](Get-TrendEntryProperty $he 'Duration' '')
            $hDest = [string](Get-TrendEntryProperty $he 'Dest' '')
            $hDet = [string](Get-TrendEntryProperty $he 'Details' '')
            $pdfLines.Add(("{0} | {1} | files {2} | {3} | {4} | {5}" -f $hDate, $hStatus, $hFiles, $hDur, $hDest, $hDet)) | Out-Null
        }
        $pdfLines.Add('') | Out-Null
        $pdfLines.Add('PROTECTION HEALTH (ADV-08)') | Out-Null
        if ($null -ne $healthReport) {
            $pdfLines.Add("Overall: $($healthReport.OverallText)") | Out-Null
            $pdfLines.Add("Live: $($healthReport.LiveLine)") | Out-Null
            $pdfLines.Add("Timeline: $($healthReport.TimelineLine)") | Out-Null
            $pdfLines.Add("Flags: $($healthReport.FlagsLine)") | Out-Null
            foreach ($ly in @($healthReport.Layers)) {
                $pdfLines.Add(("  {0} | {1} | {2}" -f [string]$ly.Name, [string]$ly.Status, [string]$ly.Detail)) | Out-Null
            }
        } else {
            $pdfLines.Add('Health report unavailable.') | Out-Null
        }
        $pdfLines.Add('') | Out-Null
        $pdfLines.Add('TAMPER-EVIDENT AUDIT LOG (ADV-07)') | Out-Null
        if ($null -ne $auditSummary) {
            $pdfLines.Add("Verification: $($auditSummary.StatusText) | $($auditSummary.Message)") | Out-Null
            $pdfLines.Add("Events: $($auditSummary.EventsText) | Failed/warnings: $($auditSummary.FailedCount)") | Out-Null
            $pdfLines.Add("Last event: $($auditSummary.LastText)") | Out-Null
            $pdfLines.Add("Log: $($auditSummary.LogPath)") | Out-Null
        } else { $pdfLines.Add('Audit summary unavailable.') | Out-Null }
        $pdfLines.Add('') | Out-Null
        $pdfLines.Add("PROFILE VAULTS ($($script:CurrentProfile))") | Out-Null
        foreach ($vp in @($vaultPlainLines.ToArray())) { $pdfLines.Add([string]$vp) | Out-Null }
        $subtitle = "Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm') | Profile: $($script:CurrentProfile) | Vault: $selVaultName"
        $null = New-SimplePdf -Path $pdfFile -Lines @($pdfLines.ToArray()) -Title 'SecureVault Backup Report' -Subtitle $subtitle
        $reportFiles.Add($pdfFile) | Out-Null
        Write-Log "PDF report saved: $pdfFile" "OK"
    }
    if (-not $NoOpen -and ($fmt -eq 'HTML' -or $fmt -eq 'Both')) {
        try { Start-Process $htmlFile } catch { }
    }
    return @($reportFiles.ToArray())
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
    } else {
        $safeCfg = $NewProfile -replace '[^A-Za-z0-9_\-]', '_'
        $script:ConfigPath = Join-Path $baseDir "config_$safeCfg.json"
    }
    $script:ProfileVaults = @()
    $script:SelectedVaultId = "primary"
    $script:SelectedVaultName = "Main Vault"
    $script:LegacyVaultConfig = $false
    Update-VaultStoragePaths
}

# Reset all profile-scoped fields to their fresh-start defaults.
function Reset-ProfileFields {
    $script:ProfileVaults          = @()
    $script:SelectedVaultId        = "primary"
    $script:SelectedVaultName      = "Main Vault"
    $script:LegacyVaultConfig      = $false
    $script:VaultVhdPath           = $null
    Update-VaultStoragePaths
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
    if ($script:chkVerifyAfter) { $script:chkVerifyAfter.Checked = $false }
    $script:txtExclude.Text        = '*.tmp  *.log  ~$*  Thumbs.db'
    $script:txtWebhook.Text        = ""
    $script:chkWorm.Checked        = $false
    if ($script:chkGfs) { $script:chkGfs.Checked = $false }
    if ($script:numGfsDaily) { $script:numGfsDaily.Value = 7 }
    if ($script:numGfsWeekly) { $script:numGfsWeekly.Value = 4 }
    if ($script:numGfsMonthly) { $script:numGfsMonthly.Value = 12 }
    if ($script:numGfsYearly) { $script:numGfsYearly.Value = 3 }
    if ($script:chkCatchUp) { $script:chkCatchUp.Checked = $true }
    if ($script:chkACPower) { $script:chkACPower.Checked = $false }
    if ($script:chkRequireNetwork) { $script:chkRequireNetwork.Checked = $false }
    if ($script:chkBandwidth) { $script:chkBandwidth.Checked = $false }
    if ($script:numBandwidth) { $script:numBandwidth.Value = 1024 }
    Update-AdvancedScheduleOptionsUI
    # ADV-11: notifications, dead-man's-switch and reporting defaults
    if ($script:cmbAlertSeverity -and $script:cmbAlertSeverity.Items.Count -gt 0) { $script:cmbAlertSeverity.SelectedIndex = 0 }
    if ($script:chkQuietHours) { $script:chkQuietHours.Checked = $false }
    if ($script:txtQuietStart) { $script:txtQuietStart.Text = '22:00' }
    if ($script:txtQuietEnd) { $script:txtQuietEnd.Text = '07:00' }
    if ($script:chkEmailAlerts) { $script:chkEmailAlerts.Checked = $false }
    if ($script:txtSmtpServer) { $script:txtSmtpServer.Text = '' }
    if ($script:numSmtpPort) { $script:numSmtpPort.Value = 587 }
    if ($script:chkSmtpSsl) { $script:chkSmtpSsl.Checked = $true }
    if ($script:txtEmailFrom) { $script:txtEmailFrom.Text = '' }
    if ($script:txtEmailTo) { $script:txtEmailTo.Text = '' }
    if ($script:txtSmtpUser) { $script:txtSmtpUser.Text = '' }
    if ($script:txtSmtpPassword) { $script:txtSmtpPassword.Text = '' }
    $script:NotificationTemplates = Get-DefaultNotificationTemplates
    if ($script:chkDeadMan) { $script:chkDeadMan.Checked = $false }
    if ($script:numDeadManDays) { $script:numDeadManDays.Value = 3 }
    if ($script:cmbReportFormat -and $script:cmbReportFormat.Items.Count -gt 0) { $script:cmbReportFormat.SelectedIndex = 0 }
    if ($script:chkReportTrend) { $script:chkReportTrend.Checked = $true }
    $script:ActiveNotificationConfig = $null
    Update-NotifyPanelState
    $script:SuppressMonitorEvents  = $true
    try {
        if ($script:chkMonitor) { $script:chkMonitor.Checked = $true }
        if ($script:chkMonitorDefender) { $script:chkMonitorDefender.Checked = $false }
        if ($script:chkMonitorProcessPolicy) { $script:chkMonitorProcessPolicy.Checked = $false }
        if ($script:txtMonitorAllowed) {
            $script:txtMonitorAllowed.Text = 'explorer.exe, powershell.exe, pwsh.exe'
            $script:txtMonitorAllowed.Enabled = $false
        }
        $script:MonitorBurstThreshold = 20
        $script:MonitorBurstWindowSeconds = 10
    } finally {
        $script:SuppressMonitorEvents = $false
    }
    $script:numKeep.Value          = 5
    $script:txtPreScript.Text      = ""
    $script:txtPostScript.Text     = ""
    $script:txtPassword.Text       = ""
    $script:txtPassword2.Text      = ""
    $script:SuppressAuthEvents = $true
    try {
        if ($script:numPasswordDays) { $script:numPasswordDays.Value = 90 }
        if ($script:numAutoLock) { $script:numAutoLock.Value = 0 }
        if ($script:chkWindowsHello) { $script:chkWindowsHello.Checked = $false }
    } finally {
        $script:SuppressAuthEvents = $false
    }
    Update-PasswordAgeStatus
    $script:SuppressOffsiteEvents = $true
    try {
        if ($script:cmbOffsiteProvider) { $script:cmbOffsiteProvider.SelectedIndex = 0 }
        if ($script:numOffsiteRetentionDays) { $script:numOffsiteRetentionDays.Value = 30 }
        if ($script:numOffsiteKeepCopies) { $script:numOffsiteKeepCopies.Value = 5 }
        if ($script:txtOffsiteLocalPath) { $script:txtOffsiteLocalPath.Text = "" }
        if ($script:txtOffsiteS3Endpoint) { $script:txtOffsiteS3Endpoint.Text = "" }
        if ($script:txtOffsiteS3Region) { $script:txtOffsiteS3Region.Text = "us-east-1" }
        if ($script:txtOffsiteS3Bucket) { $script:txtOffsiteS3Bucket.Text = "" }
        if ($script:txtOffsiteS3Prefix) { $script:txtOffsiteS3Prefix.Text = "securevault/" }
        if ($script:txtOffsiteS3AccessKey) { $script:txtOffsiteS3AccessKey.Text = "" }
        if ($script:txtOffsiteS3SecretKey) { $script:txtOffsiteS3SecretKey.Text = "" }
        if ($script:cmbOffsiteS3Mode) { $script:cmbOffsiteS3Mode.SelectedIndex = 0 }
        if ($script:txtOffsiteAzureUrl) { $script:txtOffsiteAzureUrl.Text = "" }
        if ($script:txtOffsiteAzurePrefix) { $script:txtOffsiteAzurePrefix.Text = "securevault/" }
    } finally {
        $script:SuppressOffsiteEvents = $false
    }
    if (Get-Command Update-OffsiteUIState -ErrorAction SilentlyContinue) { Update-OffsiteUIState }
    Update-VaultSelector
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
function Get-BackupTaskMeta {
    param($Task)
    $profileLabel = 'Default'
    $vaultLabel = ''
    $vaultId = ''
    try {
        $desc = ''
        if ($Task -and (($Task.PSObject.Properties.Match('Description')).Count -gt 0)) {
            $desc = [string]$Task.Description
        }
        if ($desc -match '^SecureVault profile:\s*(.+?)\s*\|\s*vault:\s*(.+?)\s*\|\s*id:\s*([^\s|]+)\s*$') {
            $profileLabel = $Matches[1].Trim()
            $vaultLabel = $Matches[2].Trim()
            $vaultId = $Matches[3].Trim()
        } elseif ($desc -match '^SecureVault profile:\s*(.+)$') {
            $profileLabel = $Matches[1].Trim()
        }
    } catch { }
    $hasExplicitVault = -not [string]::IsNullOrWhiteSpace($vaultId)
    if (-not $hasExplicitVault) { $vaultId = 'primary' }
    if ($profileLabel -ieq [string]$script:CurrentProfile) {
        if ($hasExplicitVault) { $vaultLabel = '' }
        $ve = Find-VaultEntry -Id $vaultId
        if ($ve) {
            $vaultLabel = [string](Get-VaultEntryField $ve 'Name' $vaultLabel)
        } elseif (-not $hasExplicitVault) {
            $pvVar = Get-Variable -Name ProfileVaults -Scope Script -ErrorAction SilentlyContinue
            $profVaults = @()
            if ($pvVar -and $null -ne $pvVar.Value) { $profVaults = @($pvVar.Value) }
            if ($profVaults.Count -eq 1) {
                $vaultLabel = [string](Get-VaultEntryField $profVaults[0] 'Name' 'Main Vault')
            }
        }
    }
    if ([string]::IsNullOrWhiteSpace($vaultLabel)) {
        $vaultLabel = if ($hasExplicitVault) { 'Unknown vault' } else { 'Main Vault' }
    }
    return [PSCustomObject]@{
        Profile          = $profileLabel
        VaultId          = $vaultId
        VaultName        = $vaultLabel
        HasExplicitVault = $hasExplicitVault
    }
}

# ─── ADV-08: PROTECTION HEALTH DASHBOARD HELPERS ─────────────────────────────
function Get-HealthProperty {
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name) -and $null -ne $Object[$Name]) { return $Object[$Name] }
        return $Default
    }
    $m = @($Object.PSObject.Properties.Match($Name))
    if ($m.Count -gt 0) {
        $v = $Object.$Name
        if ($null -ne $v) { return $v }
    }
    return $Default
}

function ConvertTo-HealthDate {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    try {
        return [datetime]::Parse($Value,
            [System.Globalization.CultureInfo]::InvariantCulture,
            ([System.Globalization.DateTimeStyles]::RoundtripKind -bor [System.Globalization.DateTimeStyles]::AllowWhiteSpaces))
    } catch {
        try { return [datetime]::Parse($Value) } catch { return $null }
    }
}

function Format-HealthDateValue {
    param($Value)
    if ($null -eq $Value) { return "" }
    if ($Value -is [datetime]) {
        if ($Value -le [datetime]::MinValue.AddYears(1)) { return "" }
        return $Value.ToString('yyyy-MM-dd HH:mm')
    }
    $s = [string]$Value
    if ([string]::IsNullOrWhiteSpace($s)) { return "" }
    $d = ConvertTo-HealthDate $s
    if ($null -ne $d) { return $d.ToString('yyyy-MM-dd HH:mm') }
    return $s
}

function New-HealthLayer {
    param(
        [string]$Key,
        [string]$Name,
        [string]$Status,
        [string]$Level,
        [string]$Detail,
        [string]$Reason = ""
    )
    if ([string]::IsNullOrWhiteSpace($Reason) -and ($Level -eq 'error' -or $Level -eq 'warn')) {
        $Reason = $Detail
    }
    return [PSCustomObject]@{
        Key    = $Key
        Name   = $Name
        Status = $Status
        Level  = $Level
        Detail = $Detail
        Reason = $Reason
    }
}

function Get-HealthTaskRecords {
    $records = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($t in @(Get-AllBackupTasks)) {
            if ($null -eq $t) { continue }
            $meta = Get-BackupTaskMeta -Task $t
            $info = $null
            try { $info = Get-ScheduledTaskInfo -TaskName $t.TaskName -ErrorAction SilentlyContinue } catch { $info = $null }
            $lastResult = $null
            $lastRun = $null
            $nextRun = $null
            $missed = 0
            $intervalDays = 1
            $runTime = ''
            $startDate = $null
            $createdAt = $null
            try {
                $trig = @($t.Triggers) | Select-Object -First 1
                if ($null -ne $trig) {
                    $rawDays = Get-HealthProperty $trig 'DaysInterval' $null
                    if ($null -ne $rawDays -and "$rawDays" -match '^\d+$' -and [int]$rawDays -ge 1) {
                        $intervalDays = [int]$rawDays
                    }
                    $boundary = Get-HealthProperty $trig 'StartBoundary' $null
                    if ($boundary) {
                        try {
                            $startDate = [datetime]::Parse([string]$boundary)
                            $runTime = $startDate.ToString('HH:mm')
                        } catch { $runTime = [string]$boundary }
                    }
                }
                $taskDate = Get-HealthProperty $t 'Date' $null
                if ($taskDate) {
                    try { $createdAt = [datetime]::Parse([string]$taskDate) } catch { $createdAt = $null }
                }
            } catch { }
            if ($null -ne $info) {
                $lastResult = Get-HealthProperty $info 'LastTaskResult' $null
                $lastRun = Get-HealthProperty $info 'LastRunTime' $null
                $nextRun = Get-HealthProperty $info 'NextRunTime' $null
                $rawMissed = Get-HealthProperty $info 'NumberOfMissedRuns' 0
                if ("$rawMissed" -match '^\d+$') { $missed = [int]$rawMissed }
            }
            $records.Add([PSCustomObject]@{
                TaskName     = [string]$t.TaskName
                Profile      = [string]$meta.Profile
                VaultId      = [string]$meta.VaultId
                VaultName    = [string]$meta.VaultName
                State        = [string]$t.State
                LastResult   = $lastResult
                LastRunTime  = $lastRun
                NextRunTime  = $nextRun
                MissedRuns   = $missed
                IntervalDays = $intervalDays
                RunTime      = $runTime
                StartDate    = $startDate
                CreatedAt    = $createdAt
            }) | Out-Null
        }
    } catch { }
    return @($records.ToArray())
}

function Get-HealthLastLockInfo {
    param([string]$LogPath = "")
    $result = [PSCustomObject]@{
        Timestamp = ""
        Result    = ""
        Warnings  = @()
        Details   = ""
    }
    try {
        $lp = if ([string]::IsNullOrWhiteSpace($LogPath)) { $script:AuditLogPath } else { $LogPath }
        if ([string]::IsNullOrWhiteSpace($lp)) { return $result }
        $entries = @(Get-AuditLogEntries -LogPath $lp)
        for ($i = $entries.Count - 1; $i -ge 0; $i--) {
            $e = $entries[$i]
            if ($null -eq $e) { continue }
            if (([string](Get-HealthProperty $e 'Event' '')) -ine 'Lock') { continue }
            $details = [string](Get-HealthProperty $e 'Details' '')
            $warnings = New-Object System.Collections.Generic.List[string]
            $marker = '; warnings: '
            $idx = $details.IndexOf($marker)
            if ($idx -lt 0 -and $details.StartsWith('warnings: ')) {
                $idx = 0
                $marker = 'warnings: '
            }
            if ($idx -ge 0) {
                $rawWarn = $details.Substring($idx + $marker.Length)
                if (-not [string]::IsNullOrWhiteSpace($rawWarn)) {
                    foreach ($w in @($rawWarn -split ' \| ')) {
                        if (-not [string]::IsNullOrWhiteSpace($w)) { $warnings.Add([string]$w) | Out-Null }
                    }
                }
            }
            return [PSCustomObject]@{
                Timestamp = [string](Get-HealthProperty $e 'Timestamp' '')
                Result    = [string](Get-HealthProperty $e 'Result' '')
                Warnings  = @($warnings.ToArray())
                Details   = $details
            }
        }
    } catch { }
    return $result
}

function Get-ProtectionHealthReport {
    param(
        $Entry = $null,
        [string]$VaultPath = "",
        [string]$DriveLetter = "",
        [bool]$IsOpen = $false,
        $History = $null,
        $Tasks = $null,
        $BitLockerVolume = $null,
        $CfaPreference = $null,
        [string[]]$LockWarnings = $null,
        [string]$LastLockAt = "",
        [datetime]$Now = (Get-Date),
        [int]$StaleDays = 7,
        [string]$OffsiteStatusPath = ""
    )

    $entrySupplied = $null -ne $Entry
    if ($null -eq $Entry) {
        try { $Entry = Get-SelectedVaultEntry } catch { $Entry = $null }
    }
    if ($null -eq $Entry) {
        $fallback = @{}
        $defs = Get-DefaultVaultSettings
        foreach ($k in @($defs.Keys)) { $fallback[$k] = $defs[$k] }
        $tv = Get-Variable -Name txtVhdPath -Scope Script -ErrorAction SilentlyContinue
        if ($tv -and $tv.Value) { $fallback['VhdPath'] = [string]$tv.Value.Text.Trim() }
        $cl = Get-Variable -Name cmbLetter -Scope Script -ErrorAction SilentlyContinue
        if ($cl -and $cl.Value -and $cl.Value.SelectedIndex -ge 0) { $fallback['DriveLetterIdx'] = [int]$cl.Value.SelectedIndex }
        $Entry = $fallback
    }
    if ($StaleDays -lt 0) { $StaleDays = 0 }

    $selectedId = if ([string]::IsNullOrWhiteSpace($script:SelectedVaultId)) { 'primary' } else { [string]$script:SelectedVaultId }
    $selectedName = if ([string]::IsNullOrWhiteSpace($script:SelectedVaultName)) { 'Main Vault' } else { [string]$script:SelectedVaultName }
    $vaultId = [string](Get-VaultEntryField $Entry 'Id' $selectedId)
    if ([string]::IsNullOrWhiteSpace($vaultId)) { $vaultId = $selectedId }
    $vaultName = [string](Get-VaultEntryField $Entry 'Name' $selectedName)
    if ([string]::IsNullOrWhiteSpace($vaultName)) { $vaultName = $selectedName }

    $vhdPath = [string]$VaultPath
    if ([string]::IsNullOrWhiteSpace($vhdPath)) { $vhdPath = [string](Get-VaultEntryField $Entry 'VhdPath' '') }
    if ([string]::IsNullOrWhiteSpace($vhdPath) -and $vaultId -eq $selectedId) {
        $tv = Get-Variable -Name txtVhdPath -Scope Script -ErrorAction SilentlyContinue
        if ($tv -and $tv.Value) { $vhdPath = [string]$tv.Value.Text.Trim() }
    }

    $forceOpen = $false
    if ($PSBoundParameters.ContainsKey('IsOpen')) { $forceOpen = [bool]$PSBoundParameters['IsOpen'] }
    $isOpen = $forceOpen
    if (-not $isOpen -and $script:VaultMountLetter -and $vaultId -eq $selectedId) { $isOpen = $true }

    if ([string]::IsNullOrWhiteSpace($DriveLetter)) {
        if ($isOpen -and $script:VaultMountLetter) { $DriveLetter = [string]$script:VaultMountLetter }
        else { $DriveLetter = [string](Get-VaultEntryField $Entry 'MountLetter' '') }
    }
    $DriveLetter = $DriveLetter.Trim().TrimEnd(':').ToUpperInvariant()

    $chkEncrypt  = [bool](Get-VaultEntryField $Entry 'ChkEncrypt' $true)
    $chkReadOnly = [bool](Get-VaultEntryField $Entry 'ChkReadOnly' $true)
    $chkVSS      = [bool](Get-VaultEntryField $Entry 'ChkVSS' $true)
    $chkCFA      = [bool](Get-VaultEntryField $Entry 'ChkCFA' $true)
    $chkWorm     = [bool](Get-VaultEntryField $Entry 'ChkWorm' $false)
    $secondaryPath = [string](Get-VaultEntryField $Entry 'SecondaryPath' '')
    if ([string]::IsNullOrWhiteSpace($OffsiteStatusPath)) { $OffsiteStatusPath = Get-OffsiteStatusPath }

    if ($null -eq $History) {
        try { $History = @(Get-BackupHistory) } catch { $History = @() }
    }
    $histList = @($History)

    if ($null -eq $Tasks) {
        $taskRecords = @(Get-HealthTaskRecords)
    } else {
        $taskRecords = @($Tasks)
    }

    $lockInfo = $null
    if ($PSBoundParameters.ContainsKey('LockWarnings')) {
        $lw = @()
        if ($null -ne $LockWarnings) { $lw = @($LockWarnings) }
        $lockInfo = [PSCustomObject]@{
            Timestamp = $LastLockAt
            Result    = if ($lw.Count -gt 0) { 'WARN' } else { 'OK' }
            Warnings  = @($lw)
            Details   = ''
        }
    } else {
        $lockInfo = Get-HealthLastLockInfo
        if (-not [string]::IsNullOrWhiteSpace($LastLockAt)) { $lockInfo.Timestamp = $LastLockAt }
    }
    $lockWarningList = @()
    if ($null -ne $lockInfo) { $lockWarningList = @($lockInfo.Warnings) }
    $findLockWarning = {
        param([string]$Pattern)
        foreach ($w in $lockWarningList) {
            $text = [string]$w
            if ($text -match $Pattern) { return $text }
        }
        return ''
    }

    $flagCodes = New-Object System.Collections.Generic.List[string]
    $flagMessages = New-Object System.Collections.Generic.List[string]
    $addFlag = {
        param([string]$Code, [string]$Message)
        if (-not $flagCodes.Contains($Code)) {
            $flagCodes.Add($Code) | Out-Null
            $flagMessages.Add($Message) | Out-Null
        }
    }

    $layers = New-Object System.Collections.Generic.List[object]

    $vhdExists = $false
    if (-not [string]::IsNullOrWhiteSpace($vhdPath)) {
        try { $vhdExists = Test-Path -LiteralPath $vhdPath -PathType Leaf } catch { $vhdExists = $false }
    }
    $sizeGB = 0
    $vhdIsReadOnly = $false
    if ($vhdExists) {
        try {
            $vhdItem = Get-Item -LiteralPath $vhdPath -Force -ErrorAction Stop
            $sizeGB = [Math]::Round($vhdItem.Length / 1GB, 2)
            $vhdIsReadOnly = [bool]$vhdItem.IsReadOnly
        } catch { }
    }
    $vhdIsWritable = $vhdExists -and (-not $vhdIsReadOnly)

    # ── Live vault state and BitLocker encryption ──────────────────────────
    $liveState = 'Not configured'
    $liveLevel = 'error'
    $liveShort = 'NO VAULT'
    $liveDetail = ''
    $encryptionStatus = 'Unavailable'
    $blQueryError = ''
    $volume = $BitLockerVolume
    $volumeSupplied = $null -ne $BitLockerVolume

    if ([string]::IsNullOrWhiteSpace($vhdPath)) {
        $liveState = 'Not configured'
        $liveLevel = 'error'
        $liveShort = 'NO VAULT'
        $liveDetail = 'No vault file path is configured.'
        $encryptionStatus = 'Unavailable — no vault configured'
        $layers.Add((New-HealthLayer 'vault' 'Vault' 'FAIL' 'error' 'No vault file path is configured. Choose or create a vault in Section ①.')) | Out-Null
        $layers.Add((New-HealthLayer 'encryption' 'Encryption (BitLocker)' 'FAIL' 'error' 'BitLocker status unavailable — no vault is configured.')) | Out-Null
        & $addFlag 'VaultUnavailable' 'Vault not configured'
    } elseif (-not $vhdExists) {
        $liveState = 'VHD missing'
        $liveLevel = 'error'
        $liveShort = 'VHD MISSING'
        $liveDetail = "Vault file not found: $vhdPath"
        $encryptionStatus = 'Unavailable — vault file missing'
        $layers.Add((New-HealthLayer 'vault' 'Vault' 'FAIL' 'error' "Vault file not found: $vhdPath")) | Out-Null
        $layers.Add((New-HealthLayer 'encryption' 'Encryption (BitLocker)' 'FAIL' 'error' "Cannot verify BitLocker encryption: vault file not found at $vhdPath.")) | Out-Null
        & $addFlag 'VaultUnavailable' "Vault file not found: $vhdPath"
    } elseif ($isOpen) {
        $driveAccessible = $false
        if (-not [string]::IsNullOrWhiteSpace($DriveLetter)) {
            try { $driveAccessible = Test-Path -LiteralPath "${DriveLetter}:\" } catch { $driveAccessible = $false }
        }
        if ($null -eq $volume -and -not [string]::IsNullOrWhiteSpace($DriveLetter)) {
            try {
                $volume = Get-VaultBitLockerVolumeState -MountPoint "${DriveLetter}:"
            } catch {
                $blQueryError = $_.Exception.Message
            }
        }
        $lockStatus = ''
        if ($null -ne $volume) {
            $lockStatus = [string](Get-HealthProperty $volume 'LockStatus' '')
        }
        if ([string]::IsNullOrWhiteSpace($DriveLetter)) {
            $liveState = 'OPEN (drive letter unknown)'
            $liveLevel = 'warn'
            $liveShort = 'OPEN'
            $vaultDetail = 'Vault is open, but no drive letter is assigned.'
            $layers.Add((New-HealthLayer 'vault' 'Vault' 'WARN' 'warn' $vaultDetail)) | Out-Null
        } elseif ($null -ne $volume -and $lockStatus -ieq 'Locked') {
            $liveState = "OPEN — LOCKED on ${DriveLetter}:\"
            $liveLevel = 'error'
            $liveShort = "OPEN $DriveLetter`:"
            $vaultDetail = "Drive ${DriveLetter}:\ is attached but BitLocker reports Locked — unlock the vault before using it."
            $layers.Add((New-HealthLayer 'vault' 'Vault' 'FAIL' 'error' $vaultDetail)) | Out-Null
        } elseif ($null -ne $volume -and $lockStatus -ieq 'Unlocked') {
            if ($driveAccessible) {
                $liveState = "OPEN — UNLOCKED on ${DriveLetter}:\"
                $liveLevel = 'ok'
                $liveShort = "OPEN $DriveLetter`:"
                $vaultDetail = "Vault is OPEN and UNLOCKED on ${DriveLetter}:\ (VHD: $vhdPath)."
                $layers.Add((New-HealthLayer 'vault' 'Vault' 'OPEN' 'ok' $vaultDetail)) | Out-Null
            } else {
                $liveState = "OPEN — UNLOCKED on ${DriveLetter}:\ (drive path not accessible)"
                $liveLevel = 'warn'
                $liveShort = "OPEN $DriveLetter`:"
                $vaultDetail = "BitLocker reports Unlocked on ${DriveLetter}:\, but the filesystem path ${DriveLetter}:\ is not accessible."
                $layers.Add((New-HealthLayer 'vault' 'Vault' 'WARN' 'warn' $vaultDetail)) | Out-Null
            }
        } elseif ($null -ne $volume) {
            $liveState = "OPEN — $lockStatus on ${DriveLetter}:\"
            $liveLevel = 'warn'
            $liveShort = "OPEN $DriveLetter`:"
            $vaultDetail = "Drive ${DriveLetter}:\ reports BitLocker LockStatus '$lockStatus'."
            $layers.Add((New-HealthLayer 'vault' 'Vault' 'WARN' 'warn' $vaultDetail)) | Out-Null
        } elseif ($driveAccessible) {
            $liveState = "OPEN on ${DriveLetter}:\ (BitLocker status unknown)"
            $liveLevel = 'warn'
            $liveShort = "OPEN $DriveLetter`:"
            $vaultDetail = "Vault is open on ${DriveLetter}:\, but BitLocker status could not be queried: $blQueryError"
            $layers.Add((New-HealthLayer 'vault' 'Vault' 'WARN' 'warn' $vaultDetail)) | Out-Null
        } else {
            $liveState = "OPEN — drive ${DriveLetter}:\ not accessible"
            $liveLevel = 'error'
            $liveShort = "OPEN $DriveLetter`:"
            $vaultDetail = "Drive ${DriveLetter}:\ is not accessible; the vault may still be locked or detached."
            $layers.Add((New-HealthLayer 'vault' 'Vault' 'FAIL' 'error' $vaultDetail)) | Out-Null
        }

        # BitLocker status while open
        if ($null -ne $volume) {
            $volStatus = [string](Get-HealthProperty $volume 'VolumeStatus' '')
            $protStatus = [string](Get-HealthProperty $volume 'ProtectionStatus' '')
            $encMethod = [string](Get-HealthProperty $volume 'EncryptionMethod' '')
            $encPct = Get-HealthProperty $volume 'EncryptionPercentage' $null
            $methodLabel = if ([string]::IsNullOrWhiteSpace($encMethod)) { 'unknown method' } else { $encMethod }
            if ($lockStatus -ieq 'Locked') {
                $encryptionStatus = "BitLocker $methodLabel — Locked"
                $layers.Add((New-HealthLayer 'encryption' 'Encryption (BitLocker)' 'FAIL' 'error' "BitLocker reports volume ${DriveLetter}:\ is Locked ($methodLabel, ProtectionStatus: $protStatus).")) | Out-Null
            } elseif ($volStatus -ieq 'FullyDecrypted' -or $volStatus -ieq 'Decrypted') {
                $encryptionStatus = "NOT ENCRYPTED — $volStatus (ProtectionStatus: $protStatus)"
                $layers.Add((New-HealthLayer 'encryption' 'Encryption (BitLocker)' 'FAIL' 'error' "BitLocker reports volume ${DriveLetter}:\ is $volStatus (ProtectionStatus: $protStatus) — vault is not encrypted.")) | Out-Null
                & $addFlag 'EncryptionNotEnabled' 'Encryption not active: vault volume is not encrypted.'
            } elseif ($volStatus -match 'EncryptionInProgress|EncryptionSuspended') {
                $pctText = if ($null -ne $encPct) { " ($encPct%)" } else { '' }
                $encryptionStatus = "BitLocker $methodLabel — $volStatus$pctText"
                $layers.Add((New-HealthLayer 'encryption' 'Encryption (BitLocker)' 'WARN' 'warn' "BitLocker encryption is $volStatus$pctText on ${DriveLetter}:\.")) | Out-Null
            } elseif ($protStatus -ieq 'Off') {
                $encryptionStatus = "BitLocker $methodLabel — Protection OFF ($volStatus)"
                $layers.Add((New-HealthLayer 'encryption' 'Encryption (BitLocker)' 'WARN' 'warn' "BitLocker protection is OFF on ${DriveLetter}:\ (VolumeStatus: $volStatus).")) | Out-Null
            } else {
                $encryptionStatus = "BitLocker $methodLabel — Protection $protStatus — $volStatus"
                $layers.Add((New-HealthLayer 'encryption' 'Encryption (BitLocker)' 'OK' 'ok' "BitLocker $methodLabel is active on ${DriveLetter}:\ (ProtectionStatus: $protStatus, VolumeStatus: $volStatus).")) | Out-Null
            }
        } elseif (-not $chkEncrypt) {
            $encryptionStatus = 'Disabled in vault settings'
            $layers.Add((New-HealthLayer 'encryption' 'Encryption (BitLocker)' 'FAIL' 'error' 'BitLocker encryption is disabled in vault settings.')) | Out-Null
            & $addFlag 'EncryptionNotEnabled' 'Encryption disabled in vault settings.'
        } elseif (-not [string]::IsNullOrWhiteSpace($DriveLetter)) {
            $encryptionStatus = 'Unknown — BitLocker query failed'
            $layers.Add((New-HealthLayer 'encryption' 'Encryption (BitLocker)' 'UNKNOWN' 'warn' "Could not query BitLocker for ${DriveLetter}:\: $blQueryError")) | Out-Null
            & $addFlag 'EncryptionUnknown' "BitLocker status unknown: $blQueryError"
        } else {
            $encryptionStatus = 'Unknown — no drive letter'
            $layers.Add((New-HealthLayer 'encryption' 'Encryption (BitLocker)' 'UNKNOWN' 'warn' 'BitLocker status could not be determined because no drive letter is assigned.')) | Out-Null
        }
    } else {
        $attached = $null
        try {
            if (Get-Command Test-VaultDiskAttached -ErrorAction SilentlyContinue) {
                $attached = Test-VaultDiskAttached -VhdPath $vhdPath
            }
        } catch { $attached = $null }
        if ($attached -eq $true) {
            $liveState = 'ATTACHED (locked)'
            $liveLevel = 'warn'
            $liveShort = 'ATTACHED'
            $liveDetail = 'Vault disk is still attached but not open/unlocked.'
            $layers.Add((New-HealthLayer 'vault' 'Vault' 'WARN' 'warn' 'Vault .vhd is still attached as a disk — run LOCK VAULT to fully detach it.')) | Out-Null
        } else {
            $liveState = 'LOCKED (offline)'
            $liveLevel = 'ok'
            $liveShort = 'LOCKED'
            $liveDetail = "Vault is locked and detached (offline): $vhdPath"
            $layers.Add((New-HealthLayer 'vault' 'Vault' 'LOCKED' 'ok' $liveDetail)) | Out-Null
        }
        if ($chkEncrypt) {
            $encryptionStatus = 'BitLocker configured (verify while open)'
            $layers.Add((New-HealthLayer 'encryption' 'Encryption (BitLocker)' 'CONFIGURED' 'ok' 'BitLocker encryption is configured; live status is verified when the vault is opened.')) | Out-Null
        } else {
            $encryptionStatus = 'Disabled in vault settings'
            $layers.Add((New-HealthLayer 'encryption' 'Encryption (BitLocker)' 'FAIL' 'error' 'BitLocker encryption is disabled in vault settings.')) | Out-Null
            & $addFlag 'EncryptionNotEnabled' 'Encryption disabled in vault settings.'
        }
    }

    # ── Recovery key layer ─────────────────────────────────────────────────
    $exportedRaw = [string](Get-VaultEntryField $Entry 'RecoveryKeyExportedAt' '')
    $verifiedRaw = [string](Get-VaultEntryField $Entry 'RecoveryKeyVerifiedAt' '')
    $exportedDisplay = Format-HealthDateValue $exportedRaw
    $verifiedDisplay = Format-HealthDateValue $verifiedRaw
    $protectorPresent = $null
    if ($isOpen -and $null -ne $volume) {
        try {
            $prots = @(Get-HealthProperty $volume 'KeyProtector' @())
            $rp = @($prots | Where-Object {
                ([string](Get-HealthProperty $_ 'KeyProtectorType' '')) -ieq 'RecoveryPassword' -and
                -not [string]::IsNullOrWhiteSpace([string](Get-HealthProperty $_ 'RecoveryPassword' ''))
            })
            $protectorPresent = ($rp.Count -gt 0)
        } catch { $protectorPresent = $null }
    }
    if ([string]::IsNullOrWhiteSpace($vhdPath) -or -not $vhdExists) {
        $layers.Add((New-HealthLayer 'recoverykey' 'Recovery key' 'N/A' 'info' 'Not available — vault is not configured or the VHD file is missing.')) | Out-Null
    } elseif (-not $chkEncrypt -and -not ($isOpen -and $null -ne $volume -and $protectorPresent -eq $true)) {
        $layers.Add((New-HealthLayer 'recoverykey' 'Recovery key' 'N/A' 'info' 'Not applicable — BitLocker encryption is disabled.')) | Out-Null
    } elseif ($protectorPresent -eq $false) {
        $rkDetail = "No RecoveryPassword protector with a readable recovery key was found on ${DriveLetter}:\."
        if ($exportedDisplay) { $rkDetail += " Last recovery-key export recorded: $exportedDisplay." }
        $layers.Add((New-HealthLayer 'recoverykey' 'Recovery key' 'FAIL' 'error' $rkDetail)) | Out-Null
        & $addFlag 'RecoveryKeyMissing' "Missing recovery key: no RecoveryPassword protector was found on ${DriveLetter}:."
    } elseif ($protectorPresent -eq $true) {
        if ($exportedDisplay) {
            $verifiedText = if ($verifiedDisplay) { "; protector verified $verifiedDisplay" } else { "" }
            $layers.Add((New-HealthLayer 'recoverykey' 'Recovery key' 'OK' 'ok' "RecoveryPassword protector is present; recovery-key export recorded $exportedDisplay$verifiedText.")) | Out-Null
        } else {
            $rkDetail = 'RecoveryPassword protector is present, but no recovery-key export is recorded for this vault. Open the vault and click Key to export the key to offline media.'
            $layers.Add((New-HealthLayer 'recoverykey' 'Recovery key' 'MISSING' 'warn' $rkDetail)) | Out-Null
            & $addFlag 'RecoveryKeyMissing' 'Missing recovery key: no exported recovery key is recorded for this vault.'
        }
    } elseif ($isOpen -and [string]::IsNullOrWhiteSpace($blQueryError) -eq $false) {
        if ($exportedDisplay) {
            $verifiedText = if ($verifiedDisplay) { "; last verification $verifiedDisplay" } else { "" }
            $layers.Add((New-HealthLayer 'recoverykey' 'Recovery key' 'UNKNOWN' 'warn' "Recovery-key export recorded $exportedDisplay$verifiedText, but live protector verification failed: $blQueryError")) | Out-Null
        } else {
            $layers.Add((New-HealthLayer 'recoverykey' 'Recovery key' 'MISSING' 'warn' "No recovery-key export is recorded and live protector verification failed: $blQueryError")) | Out-Null
            & $addFlag 'RecoveryKeyMissing' 'Missing recovery key: no exported recovery key is recorded for this vault.'
        }
    } elseif ($exportedDisplay) {
        $verifiedText = if ($verifiedDisplay) { "; protector verified $verifiedDisplay" } else { "" }
        $layers.Add((New-HealthLayer 'recoverykey' 'Recovery key' 'OK' 'ok' "Recovery-key export recorded $exportedDisplay$verifiedText; live protector is verified when the vault is open.")) | Out-Null
    } else {
        $rkDetail = 'No recovery-key export is recorded for this vault — open the vault and click Key to export the recovery key to offline media.'
        $layers.Add((New-HealthLayer 'recoverykey' 'Recovery key' 'MISSING' 'warn' $rkDetail)) | Out-Null
        & $addFlag 'RecoveryKeyMissing' 'Missing recovery key: no exported recovery key is recorded for this vault.'
    }

    # ── Read-only protection layer ─────────────────────────────────────────
    $roWarn = & $findLockWarning 'read-only'
    if (-not $vhdExists) {
        if ([string]::IsNullOrWhiteSpace($vhdPath)) {
            $layers.Add((New-HealthLayer 'readonly' 'Read-only attribute' 'N/A' 'info' 'Not available — no vault configured.')) | Out-Null
        } else {
            $layers.Add((New-HealthLayer 'readonly' 'Read-only attribute' 'FAIL' 'error' "Cannot check read-only attribute — vault file not found: $vhdPath")) | Out-Null
        }
    } elseif (-not $chkReadOnly) {
        $layers.Add((New-HealthLayer 'readonly' 'Read-only attribute' 'OFF' 'warn' 'Read-only attribute protection is disabled in vault settings.')) | Out-Null
        & $addFlag 'ReadOnlyDisabled' 'Read-only attribute protection is disabled in vault settings.'
    } elseif ($isOpen) {
        if ($roWarn) {
            $layers.Add((New-HealthLayer 'readonly' 'Read-only attribute' 'WARN' 'warn' "Vault is open (read-only lifted while open). Last lock warning: $roWarn")) | Out-Null
        } else {
            $layers.Add((New-HealthLayer 'readonly' 'Read-only attribute' 'ARMED' 'info' 'Vault is open — the read-only attribute is applied automatically when locked.')) | Out-Null
        }
    } elseif ($vhdIsWritable -or $roWarn) {
        $roDetail = if ($roWarn) { $roWarn } else { 'Vault file is writable — the read-only attribute is not set (Controlled Folder Access or antivirus may have blocked it).' }
        $layers.Add((New-HealthLayer 'readonly' 'Read-only attribute' 'FAIL' 'error' $roDetail)) | Out-Null
        & $addFlag 'ReadOnlyInactive' "Read-only protection inactive: $roDetail"
    } else {
        $layers.Add((New-HealthLayer 'readonly' 'Read-only attribute' 'OK' 'ok' 'Vault file has the read-only attribute set.')) | Out-Null
    }

    # ── VSS layer ──────────────────────────────────────────────────────────
    $vssWarn = & $findLockWarning 'Shadow Copy|VSS'
    if (-not $chkVSS) {
        $layers.Add((New-HealthLayer 'vss' 'Shadow copy (VSS)' 'OFF' 'info' 'Shadow Copy (VSS) protection is disabled in vault settings.')) | Out-Null
    } elseif ($vssWarn) {
        $vssDetail = if ($isOpen) { "Last lock warning: $vssWarn" } else { $vssWarn }
        $layers.Add((New-HealthLayer 'vss' 'Shadow copy (VSS)' $(if ($isOpen) { 'WARN' } else { 'FAIL' }) $(if ($isOpen) { 'warn' } else { 'error' }) $vssDetail)) | Out-Null
        if (-not $isOpen) { & $addFlag 'VssFailed' "Shadow Copy (VSS) failed: $vssWarn" }
    } elseif ($isOpen) {
        $layers.Add((New-HealthLayer 'vss' 'Shadow copy (VSS)' 'ARMED' 'info' 'Vault is open — a VSS snapshot is created automatically when locked.')) | Out-Null
    } else {
        $lockStamp = if ($lockInfo -and -not [string]::IsNullOrWhiteSpace([string]$lockInfo.Timestamp)) { " Last lock: $(Format-HealthDateValue $lockInfo.Timestamp)." } else { "" }
        $layers.Add((New-HealthLayer 'vss' 'Shadow copy (VSS)' 'OK' 'ok' "VSS snapshot configured; no failure recorded on last lock.$lockStamp")) | Out-Null
    }

    # ── WORM layer ─────────────────────────────────────────────────────────
    $wormWarn = & $findLockWarning 'WORM'
    if (-not $chkWorm) {
        $layers.Add((New-HealthLayer 'worm' 'WORM deny-delete' 'OFF' 'info' 'WORM deny-delete protection is disabled in vault settings.')) | Out-Null
    } elseif ($wormWarn) {
        $wormDetail = if ($isOpen) { "Last lock warning: $wormWarn" } else { $wormWarn }
        $layers.Add((New-HealthLayer 'worm' 'WORM deny-delete' $(if ($isOpen) { 'WARN' } else { 'FAIL' }) $(if ($isOpen) { 'warn' } else { 'error' }) $wormDetail)) | Out-Null
        if (-not $isOpen) { & $addFlag 'WormFailed' "WORM protect failed: $wormWarn" }
    } elseif ($isOpen) {
        $layers.Add((New-HealthLayer 'worm' 'WORM deny-delete' 'ARMED' 'info' 'Vault is open — WORM deny-delete is applied automatically when locked.')) | Out-Null
    } else {
        $layers.Add((New-HealthLayer 'worm' 'WORM deny-delete' 'OK' 'ok' 'WORM deny-delete configured; no failure recorded on last lock.')) | Out-Null
    }

    # ── Controlled Folder Access layer ─────────────────────────────────────
    if (-not $chkCFA) {
        $layers.Add((New-HealthLayer 'cfa' 'Controlled Folder Access' 'OFF' 'info' 'Controlled Folder Access protection is disabled in vault settings.')) | Out-Null
    } else {
        $cfaObj = $CfaPreference
        $cfaError = ''
        if ($null -eq $cfaObj) {
            try {
                if (Get-Command Get-MpPreference -ErrorAction SilentlyContinue) {
                    $cfaObj = Get-MpPreference -ErrorAction Stop
                }
            } catch { $cfaError = $_.Exception.Message }
        }
        if ($null -eq $cfaObj) {
            $cfaDetail = if ($cfaError) { "Could not verify Controlled Folder Access: $cfaError" } else { 'Could not verify Controlled Folder Access: Get-MpPreference is not available.' }
            $layers.Add((New-HealthLayer 'cfa' 'Controlled Folder Access' 'UNKNOWN' 'warn' $cfaDetail)) | Out-Null
        } else {
            $cfaState = Get-HealthProperty $cfaObj 'EnableControlledFolderAccess' $null
            if ($null -eq $cfaState) {
                $layers.Add((New-HealthLayer 'cfa' 'Controlled Folder Access' 'UNKNOWN' 'warn' 'Controlled Folder Access preference is unavailable.')) | Out-Null
            } elseif ([int]$cfaState -eq 0) {
                $cfaDetail = 'Windows Defender Controlled Folder Access is OFF — the vault folder is not protected.'
                $layers.Add((New-HealthLayer 'cfa' 'Controlled Folder Access' 'FAIL' 'error' $cfaDetail)) | Out-Null
                & $addFlag 'CfaDisabled' $cfaDetail
            } elseif ([int]$cfaState -eq 1) {
                $layers.Add((New-HealthLayer 'cfa' 'Controlled Folder Access' 'OK' 'ok' 'Controlled Folder Access is enabled (block mode).')) | Out-Null
            } elseif ([int]$cfaState -eq 2) {
                $layers.Add((New-HealthLayer 'cfa' 'Controlled Folder Access' 'WARN' 'warn' 'Controlled Folder Access is in audit-only mode (events logged, writes not blocked).')) | Out-Null
            } else {
                $layers.Add((New-HealthLayer 'cfa' 'Controlled Folder Access' 'OK' 'ok' "Controlled Folder Access state: $cfaState.")) | Out-Null
            }
        }
    }

    # ── Secondary copy layer ───────────────────────────────────────────────
    $secWarn = & $findLockWarning 'Secondary vault copy|Secondary copy'
    if ([string]::IsNullOrWhiteSpace($secondaryPath)) {
        $layers.Add((New-HealthLayer 'secondary' 'Secondary copy' 'OFF' 'info' 'No secondary copy destination is configured.')) | Out-Null
    } elseif (-not $vhdExists) {
        $layers.Add((New-HealthLayer 'secondary' 'Secondary copy' 'UNKNOWN' 'warn' 'Cannot verify secondary copy because the vault file is missing.')) | Out-Null
    } elseif ($secWarn) {
        $layers.Add((New-HealthLayer 'secondary' 'Secondary copy' 'FAIL' 'error' $secWarn)) | Out-Null
        & $addFlag 'SecondaryCopyFailed' "Secondary copy failed: $secWarn"
    } else {
        try {
            $secLeaf = Split-Path -Path $vhdPath -Leaf
            $secFile = Join-Path $secondaryPath $secLeaf
            if (-not (Test-Path -LiteralPath $secFile -PathType Leaf)) {
                $secDetail = "Secondary copy not found: $secFile"
                $layers.Add((New-HealthLayer 'secondary' 'Secondary copy' 'FAIL' 'error' $secDetail)) | Out-Null
                & $addFlag 'SecondaryCopyFailed' "Secondary copy not found: $secFile"
            } else {
                $srcInfo = Get-Item -LiteralPath $vhdPath -Force -ErrorAction Stop
                $secInfo = Get-Item -LiteralPath $secFile -Force -ErrorAction Stop
                if ($srcInfo.LastWriteTimeUtc -gt $secInfo.LastWriteTimeUtc.AddSeconds(2)) {
                    $secDetail = "Secondary copy is older than vault: vault modified $($srcInfo.LastWriteTime.ToString('yyyy-MM-dd HH:mm')), copy modified $($secInfo.LastWriteTime.ToString('yyyy-MM-dd HH:mm'))."
                    $layers.Add((New-HealthLayer 'secondary' 'Secondary copy' 'STALE' 'warn' $secDetail)) | Out-Null
                    & $addFlag 'SecondaryCopyStale' $secDetail
                } else {
                    $layers.Add((New-HealthLayer 'secondary' 'Secondary copy' 'OK' 'ok' "Secondary copy is present and up to date: $secFile")) | Out-Null
                }
            }
        } catch {
            $secDetail = "Secondary copy check failed: $($_.Exception.Message)"
            $layers.Add((New-HealthLayer 'secondary' 'Secondary copy' 'UNKNOWN' 'warn' $secDetail)) | Out-Null
        }
    }

    # ── Offsite immutable copy layer ───────────────────────────────────────
    try {
        $offOpts = $null
        if (-not $entrySupplied) {
            try { $offOpts = Get-OffsiteOptionsFromCurrentContext } catch { $offOpts = $null }
        }
        if ($null -eq $offOpts) { $offOpts = Get-OffsiteOptionsFromSettings $Entry }
        $offSummary = Get-OffsiteStatusSummary -Options $offOpts -StatusPath $OffsiteStatusPath
    } catch {
        $offSummary = $null
        $offErr = $_.Exception.Message
    }
    if ($null -eq $offSummary) {
        $layers.Add((New-HealthLayer 'offsite' 'Offsite immutable copy' 'UNKNOWN' 'warn' "Offsite status unavailable: $offErr")) | Out-Null
    } elseif (-not $offSummary.Enabled) {
        $layers.Add((New-HealthLayer 'offsite' 'Offsite immutable copy' 'OFF' 'info' 'No offsite immutable copy is configured.')) | Out-Null
    } elseif ($offSummary.Level -eq 'error') {
        $layers.Add((New-HealthLayer 'offsite' 'Offsite immutable copy' 'FAIL' 'error' $offSummary.StatusText)) | Out-Null
        & $addFlag 'OffsiteFailed' "Offsite copy failed: $($offSummary.StatusText)"
    } elseif ($offSummary.Level -eq 'warn') {
        $layers.Add((New-HealthLayer 'offsite' 'Offsite immutable copy' 'WARN' 'warn' $offSummary.StatusText)) | Out-Null
    } else {
        $layers.Add((New-HealthLayer 'offsite' 'Offsite immutable copy' 'OK' 'ok' $offSummary.StatusText)) | Out-Null
    }

    # ── Backup / verification / restore drill history ──────────────────────
    $backupEntry = $null
    $backupAttempt = $null
    $verifyEntry = $null
    $drillEntry = $null
    foreach ($h in $histList) {
        if ($null -eq $h) { continue }
        $st = [string](Get-HealthProperty $h 'Status' '')
        if ($null -eq $backupAttempt -and ($st -ieq 'OK' -or $st -ieq 'ERR')) { $backupAttempt = $h }
        if ($null -eq $backupEntry -and $st -ieq 'OK') { $backupEntry = $h }
        if ($null -eq $verifyEntry -and ($st -ieq 'VERIFY' -or $st -ieq 'VERIFY-FAIL')) { $verifyEntry = $h }
        if ($null -eq $drillEntry -and ($st -ieq 'DRILL' -or $st -ieq 'DRILL-FAIL')) { $drillEntry = $h }
    }

    $backupDate = $null
    $backupDateRaw = if ($null -ne $backupEntry) { [string](Get-HealthProperty $backupEntry 'Date' '') } else { '' }
    if ($backupEntry) { $backupDate = ConvertTo-HealthDate $backupDateRaw }
    $backupDisplay = if ($backupDate) { $backupDate.ToString('yyyy-MM-dd HH:mm') } elseif ($backupDateRaw) { $backupDateRaw } else { 'Never' }
    $backupDetails = if ($null -ne $backupEntry) { [string](Get-HealthProperty $backupEntry 'Details' '') } else { '' }
    $backupAgeDays = $null
    $backupIsStale = $false
    $backupStaleReason = ''

    $attemptStatus = if ($null -ne $backupAttempt) { [string](Get-HealthProperty $backupAttempt 'Status' '') } else { '' }
    $attemptDateRaw = if ($null -ne $backupAttempt) { [string](Get-HealthProperty $backupAttempt 'Date' '') } else { '' }
    $attemptDate = if ($attemptDateRaw) { ConvertTo-HealthDate $attemptDateRaw } else { $null }
    $attemptDetails = if ($null -ne $backupAttempt) { [string](Get-HealthProperty $backupAttempt 'Details' '') } else { '' }
    $latestAttemptFailed = $false
    if ($attemptStatus -ieq 'ERR') {
        if ($null -eq $backupDate -or $null -eq $attemptDate -or $attemptDate -ge $backupDate) { $latestAttemptFailed = $true }
    }

    if ($null -eq $backupEntry) {
        $backupIsStale = $true
        $backupStaleReason = 'No successful backup is recorded for this vault.'
    } elseif ($null -eq $backupDate) {
        $backupIsStale = $true
        $backupStaleReason = "Last successful backup date could not be parsed: $backupDateRaw"
    } else {
        $ageTotal = ($Now.ToUniversalTime() - $backupDate.ToUniversalTime()).TotalDays
        if ($ageTotal -lt 0) { $ageTotal = 0 }
        $backupAgeDays = [int][Math]::Floor($ageTotal)
        if ($ageTotal -gt $StaleDays) {
            $backupIsStale = $true
            $backupStaleReason = "Last successful backup was $backupDisplay ($backupAgeDays day(s) ago) — older than $StaleDays day(s)."
        }
    }

    if ($latestAttemptFailed) {
        $attemptDisplay = Format-HealthDateValue $attemptDateRaw
        if (-not $attemptDisplay) { $attemptDisplay = $attemptDateRaw }
        $attemptReason = if (-not [string]::IsNullOrWhiteSpace($attemptDetails)) { $attemptDetails } else { 'No error detail was recorded.' }
        $backupLayerDetail = "Latest backup attempt FAILED on $attemptDisplay`: $attemptReason"
        if ($backupDate) { $backupLayerDetail += " Last successful backup: $backupDisplay." }
        else { $backupLayerDetail += ' No successful backup has been recorded.' }
        $layers.Add((New-HealthLayer 'backup' 'Last backup' 'FAIL' 'error' $backupLayerDetail)) | Out-Null
        & $addFlag 'LastBackupFailed' "Last backup failed: $attemptReason"
        if ($backupIsStale) {
            & $addFlag 'BackupStale' "Stale backup: $backupStaleReason"
        }
    } elseif ($backupIsStale) {
        $backupLayerDetail = $backupStaleReason
        if ($null -ne $backupEntry -and $backupDetails) { $backupLayerDetail += " Details: $backupDetails" }
        $layers.Add((New-HealthLayer 'backup' 'Last backup' $(if ($backupEntry) { 'STALE' } else { 'NEVER' }) 'warn' $backupLayerDetail)) | Out-Null
        & $addFlag 'BackupStale' "Stale backup: $backupStaleReason"
    } else {
        $parts = New-Object System.Collections.Generic.List[string]
        $parts.Add("Last successful backup: $backupDisplay ($backupAgeDays day(s) ago)") | Out-Null
        $filesCount = Get-HealthProperty $backupEntry 'Files' $null
        if ($null -ne $filesCount) { $parts.Add("$filesCount file(s)") | Out-Null }
        if ($backupDetails) { $parts.Add($backupDetails) | Out-Null }
        $layers.Add((New-HealthLayer 'backup' 'Last backup' 'OK' 'ok' ($parts -join '; '))) | Out-Null
    }
    $backupStatus = if ($latestAttemptFailed) { 'FAIL' } elseif ($backupIsStale) { if ($backupEntry) { 'STALE' } else { 'NEVER' } } else { 'OK' }

    # Verification history
    $verifyDateDisplay = 'Never'
    $verifyStatus = 'NEVER'
    $verifyLevel = 'info'
    $verifyDetails = ''
    if ($null -ne $verifyEntry) {
        $vDateRaw = [string](Get-HealthProperty $verifyEntry 'Date' '')
        $vDate = ConvertTo-HealthDate $vDateRaw
        $verifyDateDisplay = if ($vDate) { $vDate.ToString('yyyy-MM-dd HH:mm') } elseif ($vDateRaw) { $vDateRaw } else { 'Unknown date' }
        $vStatus = [string](Get-HealthProperty $verifyEntry 'Status' '')
        $verifyDetails = [string](Get-HealthProperty $verifyEntry 'Details' '')
        if ($vStatus -ieq 'VERIFY') {
            $verifyStatus = 'PASS'; $verifyLevel = 'ok'
            $vd = if ($verifyDetails) { $verifyDetails } else { 'Integrity verification passed.' }
            $layers.Add((New-HealthLayer 'verify' 'Last verification' 'PASS' 'ok' "Last verification on $verifyDateDisplay`: $vd")) | Out-Null
        } else {
            $verifyStatus = 'FAIL'; $verifyLevel = 'error'
            $vd = if ($verifyDetails) { $verifyDetails } else { 'Integrity verification failed with no detail recorded.' }
            $layers.Add((New-HealthLayer 'verify' 'Last verification' 'FAIL' 'error' "Last verification FAILED on $verifyDateDisplay`: $vd")) | Out-Null
            & $addFlag 'VerificationFailed' "Vault verification failed: $vd"
        }
    } else {
        $layers.Add((New-HealthLayer 'verify' 'Last verification' 'NEVER' 'info' 'No vault integrity verification has been recorded.')) | Out-Null
    }

    # Restore drill history
    $drillDateDisplay = 'Never'
    $drillStatus = 'NEVER'
    $drillLevel = 'info'
    $drillDetails = ''
    if ($null -ne $drillEntry) {
        $dDateRaw = [string](Get-HealthProperty $drillEntry 'Date' '')
        $dDate = ConvertTo-HealthDate $dDateRaw
        $drillDateDisplay = if ($dDate) { $dDate.ToString('yyyy-MM-dd HH:mm') } elseif ($dDateRaw) { $dDateRaw } else { 'Unknown date' }
        $dStatus = [string](Get-HealthProperty $drillEntry 'Status' '')
        $drillDetails = [string](Get-HealthProperty $drillEntry 'Details' '')
        if ($dStatus -ieq 'DRILL') {
            $drillStatus = 'PASS'; $drillLevel = 'ok'
            $dd = if ($drillDetails) { $drillDetails } else { 'Restore drill passed.' }
            $layers.Add((New-HealthLayer 'drill' 'Last restore drill' 'PASS' 'ok' "Last restore drill on $drillDateDisplay`: $dd")) | Out-Null
        } else {
            $drillStatus = 'FAIL'; $drillLevel = 'error'
            $dd = if ($drillDetails) { $drillDetails } else { 'Restore drill failed with no detail recorded.' }
            $layers.Add((New-HealthLayer 'drill' 'Last restore drill' 'FAIL' 'error' "Last restore drill FAILED on $drillDateDisplay`: $dd")) | Out-Null
            & $addFlag 'DrillFailed' "Restore drill failed: $dd"
        }
    } else {
        $layers.Add((New-HealthLayer 'drill' 'Last restore drill' 'NEVER' 'info' 'No restore drill has been recorded.')) | Out-Null
    }

    # Schedule layer
    $myTasks = @($taskRecords | Where-Object {
        if ($null -eq $_) { return $false }
        $p = [string](Get-HealthProperty $_ 'Profile' $script:CurrentProfile)
        $vid = [string](Get-HealthProperty $_ 'VaultId' $selectedId)
        ($p -ieq [string]$script:CurrentProfile) -and ($vid -eq $vaultId)
    })
    $scheduleStatus = 'OFF'
    $scheduleLevel = 'info'
    if ($myTasks.Count -eq 0) {
        $layers.Add((New-HealthLayer 'schedule' 'Schedule' 'OFF' 'info' 'No scheduled auto-backup is configured for this vault.')) | Out-Null
    } else {
        $scheduleProblems = New-Object System.Collections.Generic.List[string]
        $scheduleWarnings = New-Object System.Collections.Generic.List[string]
        $nextTimes = New-Object System.Collections.Generic.List[datetime]
        foreach ($task in $myTasks) {
            $taskName = [string](Get-HealthProperty $task 'TaskName' 'Scheduled task')
            $taskState = [string](Get-HealthProperty $task 'State' '')
            if ($taskState -ieq 'Disabled') {
                $scheduleProblems.Add("Scheduled task '$taskName' is disabled.") | Out-Null
            }
            $lastResultRaw = Get-HealthProperty $task 'LastResult' $null
            $lastResult = 0
            $hasResult = $false
            if ($null -ne $lastResultRaw -and [int]::TryParse([string]$lastResultRaw, [ref]$lastResult)) { $hasResult = $true }
            if ($hasResult -and (@(0, 267008, 267009, 267011) -notcontains $lastResult)) {
                $hexResult = '0x{0:X8}' -f $lastResult
                $lastRunRaw = Get-HealthProperty $task 'LastRunTime' $null
                $lastRunText = Format-HealthDateValue $lastRunRaw
                $runSuffix = if ($lastRunText) { " at $lastRunText" } else { "" }
                $scheduleProblems.Add("Scheduled task '$taskName' last run FAILED$runSuffix (result $lastResult / $hexResult).") | Out-Null
            }
            $missed = 0
            $rawMissed = Get-HealthProperty $task 'MissedRuns' 0
            if ("$rawMissed" -match '^\d+$') { $missed = [int]$rawMissed }
            if ($missed -gt 0) {
                $scheduleWarnings.Add("Scheduled task '$taskName' missed $missed scheduled run(s).") | Out-Null
            }
            $nextRaw = Get-HealthProperty $task 'NextRunTime' $null
            if ($nextRaw -is [datetime] -and $nextRaw -gt [datetime]::MinValue.AddYears(1)) {
                $nextTimes.Add($nextRaw) | Out-Null
            }
        }
        # ADV-10: surface missed runs and overlapping/conflicting schedules in the health layer
        try {
            $lastOkBackup = if ($backupDate) { $backupDate } else { [datetime]::MinValue }
            $missedReport = Get-MissedBackupReport -Tasks $myTasks -LastSuccessfulBackup $lastOkBackup
            foreach ($mm in @($missedReport.Missed)) {
                if ($mm.Reason -match '^Task Scheduler reports') { continue }
                $msg = "Scheduled task '$($mm.TaskName)' missed a run: $($mm.Reason)"
                if (-not $scheduleWarnings.Contains($msg)) { $scheduleWarnings.Add($msg) | Out-Null }
            }
            foreach ($ow in @(Get-ScheduleOverlapWarnings -Schedules $myTasks)) {
                $ows = [string]$ow
                if (-not [string]::IsNullOrWhiteSpace($ows) -and -not $scheduleWarnings.Contains($ows)) {
                    $scheduleWarnings.Add($ows) | Out-Null
                }
            }
        } catch { }
        if ($scheduleProblems.Count -gt 0) {
            $sDetail = @($scheduleProblems.ToArray()) -join ' '
            if ($scheduleWarnings.Count -gt 0) { $sDetail += ' ' + (@($scheduleWarnings.ToArray()) -join ' ') }
            $scheduleStatus = 'FAIL'; $scheduleLevel = 'error'
            $layers.Add((New-HealthLayer 'schedule' 'Schedule' 'FAIL' 'error' $sDetail)) | Out-Null
            & $addFlag 'ScheduleFailed' "Schedule failed: $sDetail"
        } elseif ($scheduleWarnings.Count -gt 0) {
            $sDetail = @($scheduleWarnings.ToArray()) -join ' '
            $scheduleStatus = 'WARN'; $scheduleLevel = 'warn'
            $layers.Add((New-HealthLayer 'schedule' 'Schedule' 'WARN' 'warn' $sDetail)) | Out-Null
            & $addFlag 'ScheduleFailed' "Schedule failed: $sDetail"
        } else {
            $sDetail = "$($myTasks.Count) scheduled task(s) healthy."
            if ($nextTimes.Count -gt 0) {
                $earliest = @($nextTimes | Sort-Object)[0]
                $sDetail += " Next run: $($earliest.ToString('yyyy-MM-dd HH:mm'))."
            }
            $scheduleStatus = 'OK'; $scheduleLevel = 'ok'
            $layers.Add((New-HealthLayer 'schedule' 'Schedule' 'OK' 'ok' $sDetail)) | Out-Null
        }
    }

    $layerArray = @($layers.ToArray())
    $errorLayers = @($layerArray | Where-Object { $_.Level -eq 'error' })
    $warnLayers  = @($layerArray | Where-Object { $_.Level -eq 'warn' })
    $okLayers    = @($layerArray | Where-Object { $_.Level -eq 'ok' })
    if ($errorLayers.Count -gt 0) {
        $overallLevel = 'error'; $overallStatus = 'AT RISK'
    } elseif ($warnLayers.Count -gt 0) {
        $overallLevel = 'warn'; $overallStatus = 'ATTENTION'
    } else {
        $overallLevel = 'ok'; $overallStatus = 'PROTECTED'
    }
    $overallSummary = "$($okLayers.Count) layer(s) OK, $($warnLayers.Count) warning(s), $($errorLayers.Count) error(s)"
    $flagArray = @($flagMessages.ToArray())
    $flagCodeArray = @($flagCodes.ToArray())
    $flagsLine = if ($flagArray.Count -gt 0) { "Flags: " + ($flagArray -join '; ') } else { 'Flags: none' }
    $timelineLine = "Last backup: $backupDisplay ($backupStatus)  |  Last verification: $verifyDateDisplay ($verifyStatus)  |  Last restore drill: $drillDateDisplay ($drillStatus)"
    $sizeText = if ($vhdExists) { "  |  VHD: ${sizeGB} GB" } else { '' }
    $liveLine = "Live state: $liveState  |  Encryption: $encryptionStatus$sizeText"

    $summaryLines = New-Object System.Collections.Generic.List[string]
    $summaryLines.Add("Health: $overallStatus — $overallSummary") | Out-Null
    $summaryLines.Add("Live state: $liveState") | Out-Null
    $summaryLines.Add("Encryption: $encryptionStatus") | Out-Null
    $summaryLines.Add("Last backup: $backupDisplay ($backupStatus)") | Out-Null
    $summaryLines.Add("Last verification: $verifyDateDisplay ($verifyStatus)") | Out-Null
    $summaryLines.Add("Last restore drill: $drillDateDisplay ($drillStatus)") | Out-Null
    $summaryLines.Add($flagsLine) | Out-Null
    $tooltipLines = New-Object System.Collections.Generic.List[string]
    foreach ($line in $summaryLines) { $tooltipLines.Add($line) | Out-Null }
    $tooltipLines.Add('') | Out-Null
    foreach ($layer in $layerArray) {
        $line = "$($layer.Name): $($layer.Status) — $($layer.Detail)"
        $tooltipLines.Add($line) | Out-Null
    }
    $tooltipText = ($tooltipLines -join "`n")
    $backupShort = if ($backupDate) { $backupDate.ToString('yyyy-MM-dd') } else { 'Never' }
    $trayText = "SecureVault: $overallStatus | $liveShort | Backup $backupShort"
    if ($flagArray.Count -gt 0) { $trayText += " | Flags: $($flagArray.Count)" }
    if ($trayText.Length -gt 63) { $trayText = $trayText.Substring(0, 63) }

    return [PSCustomObject]@{
        OverallLevel       = $overallLevel
        OverallStatus      = $overallStatus
        OverallSummary     = $overallSummary
        OverallText        = "Health: $overallStatus — $overallSummary"
        Profile            = [string]$script:CurrentProfile
        VaultId            = $vaultId
        VaultName          = $vaultName
        VhdPath            = $vhdPath
        SizeGB             = $sizeGB
        LiveState          = $liveState
        LiveLevel          = $liveLevel
        LiveShort          = $liveShort
        EncryptionStatus   = $encryptionStatus
        LiveLine           = $liveLine
        TimelineLine       = $timelineLine
        FlagsLine          = $flagsLine
        Flags              = @($flagArray)
        FlagCodes          = @($flagCodeArray)
        Layers             = @($layerArray)
        LastBackup         = [PSCustomObject]@{
            Date = if ($backupDate) { $backupDate.ToString('o') } else { '' }
            Display = $backupDisplay
            Status = $backupStatus
            Details = $backupDetails
            AgeDays = $backupAgeDays
            IsStale = $backupIsStale
        }
        LastVerification   = [PSCustomObject]@{
            Date = $verifyDateDisplay
            Status = $verifyStatus
            Level = $verifyLevel
            Details = $verifyDetails
        }
        LastRestoreDrill   = [PSCustomObject]@{
            Date = $drillDateDisplay
            Status = $drillStatus
            Level = $drillLevel
            Details = $drillDetails
        }
        ScheduleStatus     = $scheduleStatus
        ScheduleLevel      = $scheduleLevel
        SummaryLines       = @($summaryLines.ToArray())
        TooltipText        = $tooltipText
        TrayText           = $trayText
    }
}

function Update-HealthDashboard {
    param($Report = $null)
    $resolved = $false
    if ($null -eq $Report) {
        try {
            $Report = Get-ProtectionHealthReport
            $resolved = $true
        } catch {
            if ($script:lblHealthOverall) {
                $script:lblHealthOverall.Text = "Health: dashboard error — $($_.Exception.Message)"
                $script:lblHealthOverall.ForeColor = $script:clrAccent2
            }
            return
        }
    }
    if ($null -eq $Report) { return }
    $script:LastHealthReport = $Report
    $level = [string]$Report.OverallLevel
    $overallColor = if ($level -eq 'ok') { $script:clrGreen } elseif ($level -eq 'warn') { $script:clrOrange } else { $script:clrAccent2 }
    if ($script:lblHealthOverall) {
        $script:lblHealthOverall.Text = $Report.OverallText
        $script:lblHealthOverall.ForeColor = $overallColor
    }
    if ($script:lblHealthLive) {
        $script:lblHealthLive.Text = $Report.LiveLine
        $script:lblHealthLive.ForeColor = if ($Report.LiveLevel -eq 'ok') { $script:clrText } elseif ($Report.LiveLevel -eq 'warn') { $script:clrOrange } else { $script:clrAccent2 }
    }
    if ($script:lblHealthTimeline) {
        $script:lblHealthTimeline.Text = $Report.TimelineLine
        $script:lblHealthTimeline.ForeColor = $script:clrMuted
    }
    if ($script:lblHealthFlags) {
        $script:lblHealthFlags.Text = $Report.FlagsLine
        $script:lblHealthFlags.ForeColor = if (@($Report.Flags).Count -gt 0) { $script:clrOrange } else { $script:clrGreen }
    }
    if ($script:lvHealthLayers) {
        try {
            $script:lvHealthLayers.BeginUpdate()
            $script:lvHealthLayers.Items.Clear()
            foreach ($layer in @($Report.Layers)) {
                $item = New-Object System.Windows.Forms.ListViewItem([string]$layer.Name)
                $item.SubItems.Add([string]$layer.Status) | Out-Null
                $item.SubItems.Add([string]$layer.Detail) | Out-Null
                $item.ToolTipText = "$($layer.Name): $($layer.Status) — $($layer.Detail)"
                $item.ForeColor = if ($layer.Level -eq 'ok') { $script:clrGreen }
                                  elseif ($layer.Level -eq 'warn') { $script:clrOrange }
                                  elseif ($layer.Level -eq 'error') { $script:clrAccent2 }
                                  else { $script:clrMuted }
                $script:lvHealthLayers.Items.Add($item) | Out-Null
            }
        } catch { } finally {
            try { $script:lvHealthLayers.EndUpdate() } catch { }
        }
    }
    if ($script:healthTip) {
        foreach ($ctrl in @($script:lblHealthOverall, $script:lblHealthLive, $script:lblHealthTimeline, $script:lblHealthFlags, $script:lvHealthLayers)) {
            if ($ctrl) { try { $script:healthTip.SetToolTip($ctrl, $Report.TooltipText) } catch { } }
        }
    }

    # Tray tooltip, summary and quick-action state
    if ($script:trayIcon) {
        try { $script:trayIcon.Text = [string]$Report.TrayText } catch { }
    }
    if ($script:trayHealthHeader) {
        $script:trayHealthHeader.Text = "Protection: $($Report.OverallStatus)"
        $script:trayHealthHeader.ForeColor = $overallColor
    }
    if ($script:trayHealthSummary) {
        $script:trayHealthSummary.Text = "$($Report.LiveState) | Last backup: $($Report.LastBackup.Display)"
        $script:trayHealthSummary.ToolTipText = $Report.TooltipText
    }
    if ($script:trayHealthFlags) {
        if (@($Report.Flags).Count -gt 0) {
            $script:trayHealthFlags.Text = "Flags: " + (@($Report.Flags) -join '; ')
            $script:trayHealthFlags.ForeColor = $script:clrOrange
            $script:trayHealthFlags.Visible = $true
        } else {
            $script:trayHealthFlags.Text = "Flags: none"
            $script:trayHealthFlags.ForeColor = $script:clrGreen
            $script:trayHealthFlags.Visible = $false
        }
    }
    if ($script:trayHealthDetails) {
        try {
            $dd = $script:trayHealthDetails.DropDownItems
            while ($dd.Count -gt 0) {
                $old = $dd[0]
                $dd.RemoveAt(0)
                try { $old.Dispose() } catch { }
            }
            foreach ($line in @($Report.SummaryLines)) {
                $mi = New-Object System.Windows.Forms.ToolStripMenuItem([string]$line)
                $mi.Enabled = $false
                $dd.Add($mi) | Out-Null
            }
            $sep = New-Object System.Windows.Forms.ToolStripSeparator
            $dd.Add($sep) | Out-Null
            foreach ($layer in @($Report.Layers)) {
                $text = "$($layer.Name): $($layer.Status) — $($layer.Detail)"
                $mi = New-Object System.Windows.Forms.ToolStripMenuItem($text)
                $mi.Enabled = $false
                $mi.ForeColor = if ($layer.Level -eq 'ok') { $script:clrGreen }
                                elseif ($layer.Level -eq 'warn') { $script:clrOrange }
                                elseif ($layer.Level -eq 'error') { $script:clrAccent2 }
                                else { $script:clrMuted }
                $dd.Add($mi) | Out-Null
            }
        } catch { }
    }
    $isOpenNow = [bool]($script:VaultMountLetter)
    if ($script:trayOpenBack) { $script:trayOpenBack.Enabled = -not [bool]$script:BackupInProgress }
    if ($script:trayOpenOnly) { $script:trayOpenOnly.Enabled = -not [bool]$script:VaultMountLetter }
    if ($script:trayLock) { $script:trayLock.Enabled = $isOpenNow }
    if ($script:trayVerify) { $script:trayVerify.Enabled = $isOpenNow }
    if ($script:trayRestore) { $script:trayRestore.Enabled = $isOpenNow }
    if ($script:trayDrill) { $script:trayDrill.Enabled = $isOpenNow }
    if ($script:trayExportKey) { $script:trayExportKey.Enabled = $isOpenNow }
}

function Show-HealthDashboard {
    try {
        if ($form) {
            $form.Show()
            $form.WindowState = 'Normal'
            $form.BringToFront()
        }
        $sp = Get-Variable -Name scrollPanel -Scope Script -ErrorAction SilentlyContinue
        if ($sp -and $sp.Value) {
            $sp.Value.AutoScrollPosition = New-Object System.Drawing.Point(0, 0)
        }
        Update-Dashboard
    } catch { }
}

function Update-Dashboard {
    if (-not $script:lblDashboard) { return }
    try {
        $selId = if (-not [string]::IsNullOrWhiteSpace($script:SelectedVaultId)) { [string]$script:SelectedVaultId } else { 'primary' }
        $selName = if (-not [string]::IsNullOrWhiteSpace($script:SelectedVaultName)) { [string]$script:SelectedVaultName } else { 'Main Vault' }
        $statuses = @()
        try { $statuses = @(Get-ProfileVaultStatuses) } catch { $statuses = @() }
        $selIdx = 0
        for ($i = 0; $i -lt $statuses.Count; $i++) {
            if ([string]$statuses[$i].Id -eq $selId) { $selIdx = $i; $selName = [string]$statuses[$i].Name; break }
        }
        $vaultCount = [Math]::Max($statuses.Count, 1)
        $tipLines = New-Object System.Collections.Generic.List[string]
        [void]$tipLines.Add("Profile: $($script:CurrentProfile) ? $vaultCount vault(s)")
        foreach ($st in $statuses) {
            [void]$tipLines.Add("$($st.Name) [$($st.Id)] ? $($st.Status) ? mount $($st.MountLetter): ? $($st.VhdPath)")
        }
        $tipVar = Get-Variable -Name dashboardTip -Scope Script -ErrorAction SilentlyContinue
        if ($tipVar -and $tipVar.Value) { $tipVar.Value.SetToolTip($script:lblDashboard, ($tipLines -join "`n")) }

        $prefix = "Vault: $selName ($($selIdx + 1)/$vaultCount)"
        $vhdPath = $script:txtVhdPath.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($vhdPath) -or -not (Test-Path -LiteralPath $vhdPath)) {
            $stateTxt = if ([string]::IsNullOrWhiteSpace($vhdPath)) { "Not configured" } else { "VHD missing" }
            $script:lblDashboard.Text = "$prefix  |  Status: $stateTxt"
            return
        }
        $vhdSize = [Math]::Round((Get-Item -LiteralPath $vhdPath).Length / 1GB, 2)
        $lastH = Get-BackupHistory | Select-Object -First 1
        $lastStr = if ($lastH -and $lastH.PSObject.Properties.Match('Date').Count) { "$($lastH.Date)" } else { "Never" }
        $allTasks = @(Get-AllBackupTasks)
        $myTasks = @($allTasks | Where-Object {
            $m = Get-BackupTaskMeta -Task $_
            ($m.Profile -ieq [string]$script:CurrentProfile) -and ($m.VaultId -eq $selId)
        })
        $nextRun = "Not scheduled"
        if ($myTasks.Count -gt 0) {
            $nextRun = "$($myTasks.Count) schedule(s)"
            $earliest = $myTasks | ForEach-Object {
                $i = Get-ScheduledTaskInfo -TaskName $_.TaskName -ErrorAction SilentlyContinue
                if ($i -and $i.NextRunTime -gt [DateTime]::MinValue) { $i.NextRunTime }
            } | Sort-Object | Select-Object -First 1
            if ($earliest) { $nextRun = "Next: $($earliest.ToString('MM/dd HH:mm'))  ($($myTasks.Count) schedules)" }
        } elseif ($allTasks.Count -gt 0) {
            $nextRun = "Not scheduled for this vault"
        }
        $status = if ($script:VaultMountLetter) { "OPEN ($($script:VaultMountLetter):\)" } else { "LOCKED (offline)" }
        $script:lblDashboard.Text = "$prefix  |  VHD: ${vhdSize} GB  |  Status: $status  |  Last backup: $lastStr  |  Next: $nextRun"
    } catch {
        $script:lblDashboard.Text = "Dashboard update error"
    } finally {
        if (Get-Command Update-HealthDashboard -ErrorAction SilentlyContinue) {
            try { Update-HealthDashboard } catch { }
        }
    }
}

# ─── SCHEDULER: Register / Remove / Status ───────────────────────────────────
function Get-AllBackupTasks {
    return @(Get-ScheduledTask -TaskName "$($script:TaskName)_*" -ErrorAction SilentlyContinue)
}

function New-ScheduledTaskConditionSettings {
    param(
        [bool]$CatchUp = $true,
        [bool]$ACOnly = $false,
        [bool]$RequireNetwork = $false
    )
    $params = @{
        ExecutionTimeLimit  = (New-TimeSpan -Hours 2)
        MultipleInstances   = 'IgnoreNew'
    }
    if ($CatchUp) { $params['StartWhenAvailable'] = $true }
    if (-not $ACOnly) {
        $params['AllowStartIfOnBatteries'] = $true
        $params['DontStopIfGoingOnBatteries'] = $true
    }
    if ($RequireNetwork) { $params['RunOnlyIfNetworkAvailable'] = $true }
    return New-ScheduledTaskSettingsSet @params
}

function Register-BackupTask {
    param(
        [int]$IntervalDays,
        [string]$RunTime,
        [bool]$CatchUp = $true,
        [bool]$ACOnly = $false,
        [bool]$RequireNetwork = $false
    )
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
    $pvVar = Get-Variable -Name ProfileVaults -Scope Script -ErrorAction SilentlyContinue
    $profileVaults = @()
    if ($pvVar -and $null -ne $pvVar.Value) { $profileVaults = @($pvVar.Value) }
    $selId = 'primary'
    $sv = Get-Variable -Name SelectedVaultId -Scope Script -ErrorAction SilentlyContinue
    if ($sv -and -not [string]::IsNullOrWhiteSpace([string]$sv.Value)) { $selId = [string]$sv.Value }
    $selName = 'Main Vault'
    $sn = Get-Variable -Name SelectedVaultName -Scope Script -ErrorAction SilentlyContinue
    if ($sn -and -not [string]::IsNullOrWhiteSpace([string]$sn.Value)) { $selName = [string]$sn.Value }
    foreach ($vv in $profileVaults) {
        $vid = ''
        $vnm = ''
        if ($vv -is [System.Collections.IDictionary]) {
            if ($vv.Contains('Id')) { $vid = [string]$vv['Id'] }
            if ($vv.Contains('Name')) { $vnm = [string]$vv['Name'] }
        } else {
            if (($vv.PSObject.Properties.Match('Id')).Count -gt 0) { $vid = [string]$vv.Id }
            if (($vv.PSObject.Properties.Match('Name')).Count -gt 0) { $vnm = [string]$vv.Name }
        }
        if ($vid -eq $selId -and -not [string]::IsNullOrWhiteSpace($vnm)) { $selName = $vnm; break }
    }
    $includeVaultArgs = (($profileVaults.Count -gt 1) -or ($selId -ne 'primary'))
    $descArg = "SecureVault profile: $profileArg"
    $argText = "-ExecutionPolicy Bypass -WindowStyle Hidden -NonInteractive -File `"$scriptPath`" -AutoBackup -ProfileName `"$profileArg`""
    # Legacy/single-vault primary schedules keep the exact old task identity.
    # Once a profile has multiple vaults or a non-primary vault is selected,
    # pin the task to that vault by stable id (rename-safe) and name.
    if ($includeVaultArgs) {
        $argText += " -VaultName `"$selName`" -VaultId `"$selId`""
        $descArg += " | vault: $selName | id: $selId"
    }

    if (Test-UsePrivilegeHelper) {
        $hr = Invoke-PrivilegedHelper -Operation "ScheduleRegister" -Arguments @{
            TaskName = $taskName
            ScriptPath = $scriptPath
            ProfileName = $profileArg
            VaultName = $selName
            VaultId = $selId
            IncludeVault = [bool]$includeVaultArgs
            IntervalDays = [int]$IntervalDays
            RunTime = $RunTime
            Description = $descArg
            CatchUp = [bool]$CatchUp
            ACOnly = [bool]$ACOnly
            RequireNetwork = [bool]$RequireNetwork
        }
        if (-not $hr.Success) { throw [string]$hr.Error }
        Write-Log "Schedule '$taskName' created for profile '$profileArg' - every $IntervalDays day(s) at $RunTime." "OK"
        return
    }

    # The scheduled task remembers which profile/vault it belongs to
    $action   = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $argText
    $trigger  = New-ScheduledTaskTrigger -Daily -DaysInterval $IntervalDays -At $RunTime
    $settings = New-ScheduledTaskConditionSettings -CatchUp $CatchUp -ACOnly $ACOnly -RequireNetwork $RequireNetwork
    $principal = New-ScheduledTaskPrincipal `
                    -UserId ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name) `
                    -LogonType Interactive -RunLevel Highest

    Register-ScheduledTask -TaskName $taskName `
        -Action $action -Trigger $trigger -Settings $settings `
        -Description $descArg `
        -Principal $principal | Out-Null

    Write-Log "Schedule '$taskName' created for profile '$profileArg' — every $IntervalDays day(s) at $RunTime." "OK"
}

function Update-BackupTaskConditions {
    param(
        [string]$TaskName,
        [bool]$CatchUp = $true,
        [bool]$ACOnly = $false,
        [bool]$RequireNetwork = $false
    )
    if (Test-UsePrivilegeHelper) {
        $hr = Invoke-PrivilegedHelper -Operation "ScheduleRegister" -Arguments @{
            TaskName = $TaskName
            UpdateExisting = $true
            CatchUp = [bool]$CatchUp
            ACOnly = [bool]$ACOnly
            RequireNetwork = [bool]$RequireNetwork
        }
        if (-not $hr.Success) { throw [string]$hr.Error }
        return
    }
    $settings = New-ScheduledTaskConditionSettings -CatchUp $CatchUp -ACOnly $ACOnly -RequireNetwork $RequireNetwork
    Set-ScheduledTask -TaskName $TaskName -Settings $settings -ErrorAction Stop | Out-Null
}

function Remove-BackupTask {
    param([string]$TaskName)
    if (Test-UsePrivilegeHelper) {
        $hr = Invoke-PrivilegedHelper -Operation "ScheduleUnregister" -Arguments @{ TaskName = $TaskName }
        if ($hr.Success) {
            Write-Log "Scheduled task '$TaskName' removed." "OK"
        } else {
            Write-Log "Remove task: $($hr.Error)" "WARN"
        }
        return
    }
    try {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
        Write-Log "Scheduled task '$TaskName' removed." "OK"
    } catch {
        Write-Log "Remove task: $_" "WARN"
    }
}

function Start-BackupTask {
    param([string]$TaskName)
    if (Test-UsePrivilegeHelper) {
        $hr = Invoke-PrivilegedHelper -Operation "ScheduleStart" -Arguments @{ TaskName = $TaskName }
        if (-not $hr.Success) { throw [string]$hr.Error }
        return
    }
    Start-ScheduledTask -TaskName $TaskName -ErrorAction Stop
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
        $scheduleRecords = New-Object System.Collections.Generic.List[object]
        foreach ($task in @(Get-AllBackupTasks)) {
            $info  = Get-ScheduledTaskInfo -TaskName $task.TaskName -ErrorAction SilentlyContinue
            $trig  = @($task.Triggers) | Select-Object -First 1

            # Safe time parse — StartBoundary is ISO 8601, e.g. "2026-04-07T22:00:00"
            $time  = '—'
            $startDate = $null
            if ($trig -and ($trig.PSObject.Properties.Match('StartBoundary')).Count -gt 0 -and $trig.StartBoundary) {
                try {
                    $startDate = [DateTime]::Parse($trig.StartBoundary)
                    $time = $startDate.ToString('HH:mm')
                } catch { }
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

            # Profile (and optional vault/id) are stored in the task description
            $profileLabel = 'Default'
            $vaultLabel = ''
            $vaultId = ''
            try {
                $taskDesc = ''
                if (($task.PSObject.Properties.Match('Description')).Count -gt 0) { $taskDesc = [string]$task.Description }
                if ($taskDesc -match '^SecureVault profile:\s*(.+?)\s*\|\s*vault:\s*(.+?)\s*\|\s*id:\s*([^\s|]+)\s*$') {
                    $profileLabel = $Matches[1].Trim()
                    $vaultLabel = $Matches[2].Trim()
                    $vaultId = $Matches[3].Trim()
                } elseif ($taskDesc -match '^SecureVault profile:\s*(.+)$') {
                    $profileLabel = $Matches[1].Trim()
                }
            } catch { }
            $hasExplicitVault = -not [string]::IsNullOrWhiteSpace($vaultId)
            if (-not $hasExplicitVault) { $vaultId = 'primary' }
            $pvVar = Get-Variable -Name ProfileVaults -Scope Script -ErrorAction SilentlyContinue
            $profVaults = @()
            if ($pvVar -and $null -ne $pvVar.Value) { $profVaults = @($pvVar.Value) }
            if ($profileLabel -ieq [string]$script:CurrentProfile) {
                if ($hasExplicitVault) { $vaultLabel = '' }
                foreach ($vv in $profVaults) {
                    $vid = ''
                    $vnm = ''
                    if ($vv -is [System.Collections.IDictionary]) {
                        if ($vv.Contains('Id')) { $vid = [string]$vv['Id'] }
                        if ($vv.Contains('Name')) { $vnm = [string]$vv['Name'] }
                    } else {
                        if (($vv.PSObject.Properties.Match('Id')).Count -gt 0) { $vid = [string]$vv.Id }
                        if (($vv.PSObject.Properties.Match('Name')).Count -gt 0) { $vnm = [string]$vv.Name }
                    }
                    if ($vid -eq $vaultId -and -not [string]::IsNullOrWhiteSpace($vnm)) { $vaultLabel = $vnm; break }
                }
                if ([string]::IsNullOrWhiteSpace($vaultLabel) -and -not $hasExplicitVault -and $profVaults.Count -eq 1) {
                    $vv = $profVaults[0]
                    if ($vv -is [System.Collections.IDictionary]) {
                        if ($vv.Contains('Name')) { $vaultLabel = [string]$vv['Name'] }
                    } elseif (($vv.PSObject.Properties.Match('Name')).Count -gt 0) {
                        $vaultLabel = [string]$vv.Name
                    }
                }
            }
            if ([string]::IsNullOrWhiteSpace($vaultLabel)) {
                $vaultLabel = if ($hasExplicitVault) { 'Unknown vault' } else { 'Main Vault' }
            }

            $hasVaultCol = $false
            foreach ($col in $script:lvSchedules.Columns) {
                if ([string]$col.Text -eq 'Vault') { $hasVaultCol = $true; break }
            }

            $next  = if ($info -and $info.NextRunTime -gt [DateTime]::MinValue) {
                         $info.NextRunTime.ToString('MM/dd HH:mm') } else { '—' }
            $last  = if ($info -and $info.LastRunTime -gt [DateTime]::MinValue) {
                         $info.LastRunTime.ToString('MM/dd HH:mm') } else { 'Never' }

            $missedRuns = 0
            if ($info) {
                try {
                    if (($info.PSObject.Properties.Match('NumberOfMissedRuns')).Count -gt 0) {
                        $rawMissed = $info.NumberOfMissedRuns
                        if ($null -ne $rawMissed -and "$rawMissed" -match '^\d+$') { $missedRuns = [int]$rawMissed }
                    }
                } catch { }
            }
            $createdAt = $null
            try {
                if (($task.PSObject.Properties.Match('Date')).Count -gt 0 -and $task.Date) {
                    $createdAt = [datetime]::Parse([string]$task.Date)
                }
            } catch { $createdAt = $null }
            $scheduleRecords.Add([PSCustomObject]@{
                TaskName     = [string]$task.TaskName
                Profile      = [string]$profileLabel
                VaultId      = [string]$vaultId
                State        = [string]$task.State
                IntervalDays = $days
                RunTime      = if ($time -match '^\d{2}:\d{2}$') { $time } else { '' }
                LastRunTime  = if ($info) { $info.LastRunTime } else { $null }
                NextRunTime  = if ($info) { $info.NextRunTime } else { $null }
                MissedRuns   = $missedRuns
                StartDate    = $startDate
                CreatedAt    = $createdAt
            }) | Out-Null

            $item  = New-Object System.Windows.Forms.ListViewItem($intStr)
            $item.SubItems.Add($profileLabel)    | Out-Null
            if ($hasVaultCol) { $item.SubItems.Add($vaultLabel) | Out-Null }
            $item.SubItems.Add($time)            | Out-Null
            $item.SubItems.Add($next)            | Out-Null
            $item.SubItems.Add($last)            | Out-Null
            $item.SubItems.Add("$($task.State)") | Out-Null
            $item.Tag      = $task.TaskName
            $item.ForeColor = if ($task.State -eq 'Ready') { $clrGreen } else { $clrMuted }
            $script:lvSchedules.Items.Add($item) | Out-Null
        }

        # ADV-10: show overlap/conflict warnings and missed-backup status in the UI
        if ($script:lblSchedWarnings) {
            $lines = New-Object System.Collections.Generic.List[string]
            try {
                $records = @($scheduleRecords.ToArray())
                $missedReport = Get-MissedBackupReport -Tasks $records
                if ($missedReport -and $missedReport.AnyMissed) {
                    foreach ($missed in @($missedReport.Missed)) {
                        $lines.Add("Missed backup: '$($missed.TaskName)' - $($missed.Reason)") | Out-Null
                    }
                }
                foreach ($warn in @(Get-ScheduleOverlapWarnings -Schedules $records)) {
                    if (-not [string]::IsNullOrWhiteSpace([string]$warn)) {
                        $lines.Add([string]$warn) | Out-Null
                    }
                }
            } catch { }
            if ($lines.Count -gt 0) {
                $script:lblSchedWarnings.Text = ($lines.ToArray() -join "  |  ")
                $script:lblSchedWarnings.ForeColor = $clrOrange
            } else {
                $script:lblSchedWarnings.Text = "No schedule conflicts or missed backups detected."
                $script:lblSchedWarnings.ForeColor = $clrGreen
            }
        }
    } catch { }
}

# ═══════════════════════════════════════════════════════════════════════════════
#  GUI
# ═══════════════════════════════════════════════════════════════════════════════

$form = New-Object System.Windows.Forms.Form
$form.Text            = "SecureVault Backup Tool v$($script:AppVersion) - Complex To Easy"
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
$script:lblDashboard = New-Label "Vault: Not configured" 22 64 640 18 $clrOrange 7.5
$pnlHeader.Controls.Add($script:lblDashboard)
$script:dashboardTip = New-Object System.Windows.Forms.ToolTip
$script:dashboardTip.SetToolTip($script:lblDashboard, "Selected vault status")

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

# Built-in README reader (User Guide)
$btnUserGuide = New-Btn "User Guide" 676 62 130 22 $clrBorder $clrAccent
$btnUserGuide.Add_Click({ Show-ReadmeDialog | Out-Null })
$pnlHeader.Controls.Add($btnUserGuide)
$guideTip = New-Object System.Windows.Forms.ToolTip
$guideTip.SetToolTip($btnUserGuide, "Open the built-in README reader - what SecureVault can do and how to use it")

# ADV-09: version display and About / Updates entry in the header
$script:lblVersion = New-Label "v$($script:AppVersion)" 580 66 88 16 $clrMuted 7.5
$script:lblVersion.TextAlign = "MiddleRight"
$script:lblVersion.Cursor = [System.Windows.Forms.Cursors]::Hand
$script:lblVersion.Add_Click({ Show-AboutDialog | Out-Null })
$pnlHeader.Controls.Add($script:lblVersion)
$versionTip = New-Object System.Windows.Forms.ToolTip
$versionTip.SetToolTip($script:lblVersion, "About SecureVault Backup v$($script:AppVersion) - release notes and signed updates")

if (Test-IsAdministrator) {
    $lblAdmin.Text      = "Running as Administrator"
    $lblAdmin.ForeColor = $clrGreen
} elseif (Test-UsePrivilegeHelper) {
    $lblAdmin.Text      = "Least privilege - helper on demand"
    $lblAdmin.ForeColor = $clrAccent
} else {
    $lblAdmin.Text      = "NOT Administrator - restart with Launch_SecureVault.bat"
    $lblAdmin.ForeColor = $clrAccent2
}

# ─── Section 1: Vault Configuration ──────────────────────────────────────────
$pnlVault = New-Object System.Windows.Forms.Panel
$pnlVault.Location  = New-Object System.Drawing.Point(10, 10)
$pnlVault.Size      = New-Object System.Drawing.Size(790, 195)
$pnlVault.BackColor = $clrPanel
$scrollPanel.Controls.Add($pnlVault)

$pnlVault.Controls.Add((New-Label "① VAULT SETTINGS" 12 6 270 22 $clrAccent 10 Bold))

# ADV-04: vault selector and create/rename/remove actions for this profile
$pnlVault.Controls.Add((New-Label "Vault:" 300 6 42 18 $clrMuted 8))
$script:cmbVault = New-Object System.Windows.Forms.ComboBox
$script:cmbVault.Location      = New-Object System.Drawing.Point(344, 3)
$script:cmbVault.Size          = New-Object System.Drawing.Size(194, 22)
$script:cmbVault.BackColor     = $clrInput
$script:cmbVault.ForeColor     = $clrText
$script:cmbVault.FlatStyle     = "Flat"
$script:cmbVault.DropDownStyle = "DropDownList"
$script:cmbVault.Font          = New-Object System.Drawing.Font("Segoe UI", 8)
Enable-DarkCombo $script:cmbVault
$script:cmbVault.Items.Add("Main Vault") | Out-Null
$script:cmbVault.SelectedIndex = 0
$pnlVault.Controls.Add($script:cmbVault)
$btnNewVault    = New-Btn "+"      544 3 26 22 $clrAccent  $clrBg
$btnRenameVault = New-Btn "Rename" 574 3 66 22 $clrBorder  $clrText
$btnRemoveVault = New-Btn "Remove" 644 3 68 22 $clrBorder  $clrAccent2
$pnlVault.Controls.Add($btnNewVault)
$pnlVault.Controls.Add($btnRenameVault)
$pnlVault.Controls.Add($btnRemoveVault)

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

# Resize existing vault (offline) - only shown in Attach Existing Vault mode
$script:btnResizeVault = New-Btn "Resize Vault..." 595 126 100 26 $clrBorder $clrAccent
$script:btnResizeVault.Visible = $false
$pnlVault.Controls.Add($script:btnResizeVault)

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
    if ($script:btnResizeVault) { $script:btnResizeVault.Visible = (-not $isNew) }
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

# Resize target-size dialog with quick GB preset buttons that fill the MB field
function Show-ResizeVaultDialog {
    param(
        [Parameter(Mandatory = $true)][string]$VhdPath,
        [Parameter(Mandatory = $true)][int64]$CurrentMB,
        [Parameter(Mandatory = $true)][int64]$SuggestedMB
    )
    $maxMB = [int64]2097152
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = "Resize Vault"
    $dlg.ClientSize      = New-Object System.Drawing.Size(520, 360)
    $dlg.StartPosition   = "CenterParent"
    $dlg.FormBorderStyle = "FixedDialog"
    $dlg.MaximizeBox     = $false
    $dlg.MinimizeBox     = $false
    $dlg.ShowInTaskbar   = $false
    $dlg.TopMost         = $true
    $dlg.BackColor       = $clrPanel
    $dlg.ForeColor       = $clrText
    $dlg.Font            = New-Object System.Drawing.Font("Segoe UI", 9)

    $lblVault = New-Label "Vault: $VhdPath" 20 16 480 20 $clrText 8.5
    $lblVault.AutoEllipsis = $true
    $lblVault.Anchor = "Left,Right,Top"
    $dlg.Controls.Add($lblVault)

    $curGB = ([math]::Round($CurrentMB / 1024.0, 2)).ToString("0.##")
    $lblCurrent = New-Label "Current size: $CurrentMB MB ($curGB GB)" 20 40 480 20 $clrMuted 8.5
    $dlg.Controls.Add($lblCurrent)

    $dlg.Controls.Add((New-Label "Quick size presets (click to fill the MB box):" 20 76 480 18 $clrMuted 8.5))

    # Common GB presets; clicking one writes the equivalent MB value into the editable box.
    $presetX = 20
    foreach ($gb in @(5, 6, 8, 10, 12, 15, 20)) {
        $presetMB = [int64]$gb * 1024
        $btnPreset = New-Btn "$gb GB" $presetX 100 62 28 ([System.Drawing.Color]::FromArgb(45, 52, 80)) $clrText
        $btnPreset.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 8.5, [System.Drawing.FontStyle]::Bold)
        $btnPreset.Tag = $presetMB
        if ($presetMB -le $CurrentMB -or $presetMB -gt $maxMB) {
            $btnPreset.Enabled = $false
            $btnPreset.BackColor = [System.Drawing.Color]::FromArgb(30, 35, 55)
            $btnPreset.ForeColor = [System.Drawing.Color]::FromArgb(90, 98, 128)
            $btnPreset.Cursor = [System.Windows.Forms.Cursors]::Default
        }
        $btnPreset.Add_Click({
            param($sender, $e)
            $mb = [int64]$sender.Tag
            $txtTargetMB.Text = $mb.ToString()
            $txtTargetMB.Focus() | Out-Null
            $txtTargetMB.SelectionStart = 0
            $txtTargetMB.SelectionLength = $txtTargetMB.Text.Length
        })
        $dlg.Controls.Add($btnPreset)
        $presetX += 68
    }

    $dlg.Controls.Add((New-Label "New total size (MB):" 20 148 145 20 $clrText 9))
    $txtTargetMB = New-Input "$SuggestedMB" 172 144 130 28
    $txtTargetMB.MaxLength = 10
    $txtTargetMB.Add_KeyPress({
        param($sender, $e)
        if (-not [char]::IsControl($e.KeyChar) -and $e.KeyChar -notmatch '[0-9]') { $e.Handled = $true }
    })
    $dlg.Controls.Add($txtTargetMB)
    $dlg.Controls.Add((New-Label "MB" 310 148 30 20 $clrMuted 8.5))

    $lblPreview = New-Label "" 20 184 480 42 $clrAccent 8.5
    $dlg.Controls.Add($lblPreview)

    $lblHint = New-Label "Click a GB preset above or type a custom value in MB. The new size must be larger than the current size and at most 2 TB (2097152 MB); you can still edit the MB value before continuing." 20 232 480 52 $clrMuted 8
    $dlg.Controls.Add($lblHint)

    $updatePreview = {
        $val = [int64]0
        $text = $txtTargetMB.Text.Trim()
        if (-not [int64]::TryParse($text, [ref]$val)) {
            $lblPreview.ForeColor = $clrOrange
            $lblPreview.Text = "Enter a whole number of megabytes, or click a GB preset above."
            return
        }
        $gbText = ([math]::Round($val / 1024.0, 2)).ToString("0.##")
        if ($val -le $CurrentMB) {
            $lblPreview.ForeColor = $clrOrange
            $lblPreview.Text = "$val MB ($gbText GB) is not larger than the current $CurrentMB MB.`r`nChoose a larger size to continue."
        } elseif ($val -gt $maxMB) {
            $lblPreview.ForeColor = $clrAccent2
            $lblPreview.Text = "$val MB ($gbText GB) exceeds the maximum size of 2097152 MB (2 TB)."
        } else {
            $extraMB = $val - $CurrentMB
            $lblPreview.ForeColor = $clrAccent
            $lblPreview.Text = "New size: $val MB ($gbText GB)`r`nExtra disk space needed: $extraMB MB (+ 256 MB safety buffer)"
        }
    }
    $txtTargetMB.Add_TextChanged({ & $updatePreview })

    $btnContinue = New-Btn "Continue" 312 306 92 32 $clrAccent $clrBg
    $btnContinue.Add_Click({
        $val = [int64]0
        $text = $txtTargetMB.Text.Trim()
        if (-not [int64]::TryParse($text, [ref]$val)) {
            & $updatePreview
            $txtTargetMB.Focus() | Out-Null
            $txtTargetMB.SelectAll()
            return
        }
        if ($val -le $CurrentMB -or $val -gt $maxMB) {
            & $updatePreview
            $txtTargetMB.Focus() | Out-Null
            $txtTargetMB.SelectAll()
            return
        }
        $dlg.DialogResult = [System.Windows.Forms.DialogResult]::OK
    })
    $dlg.AcceptButton = $btnContinue
    $dlg.Controls.Add($btnContinue)

    $btnCancel = New-Btn "Cancel" 414 306 86 32 $clrBorder $clrText
    $btnCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.CancelButton = $btnCancel
    $dlg.Controls.Add($btnCancel)

    & $updatePreview

    $res = $dlg.ShowDialog()
    if ($res -ne [System.Windows.Forms.DialogResult]::OK) {
        $dlg.Dispose()
        return $null
    }
    $targetMB = [int64]0
    if (-not [int64]::TryParse($txtTargetMB.Text.Trim(), [ref]$targetMB)) {
        $dlg.Dispose()
        return $null
    }
    $dlg.Dispose()
    return $targetMB
}

# Resize an existing offline vault (Attach Existing Vault mode)
$script:btnResizeVault.Add_Click({
    if (Test-VaultOperationBlocked) {
        Show-MessageBox ("Lock and close the vault before resizing it.", "Vault In Use") | Out-Null; return
    }
    $vhdPath = $script:txtVhdPath.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($vhdPath)) {
        Show-MessageBox ("Enter the path of the existing vault file to resize.", "Missing Vault Path") | Out-Null; return
    }
    if ($vhdPath -notmatch '\.vhd$' -or -not (Test-Path -LiteralPath $vhdPath -PathType Leaf)) {
        Show-MessageBox ("Vault file not found or not a .vhd file:`n$vhdPath", "Vault Not Found") | Out-Null; return
    }
    if ((Test-VaultDiskAttached -VhdPath $vhdPath) -eq $true) {
        Show-MessageBox ("The vault disk is still attached to Windows.`n`nLock the vault and close any program using it before resizing.", "Vault Attached") | Out-Null; return
    }
    $currentMB = Get-VaultVHDCurrentSizeMB -VhdPath $vhdPath
    if ($currentMB -lt 1) {
        Show-MessageBox ("Could not determine the current size of the vault file.`n`nIf the vault is still attached or in use, lock it first and try again.", "Cannot Read Vault Size") | Out-Null; return
    }
    if ($currentMB -ge 2097152) {
        Show-MessageBox ("This vault is already at the maximum supported size (2097152 MB / 2 TB).", "Maximum Vault Size") | Out-Null; return
    }
    $suggestMB = [Math]::Min([int64]($currentMB + 1024), [int64]2097152)
    $targetMB = Show-ResizeVaultDialog -VhdPath $vhdPath -CurrentMB $currentMB -SuggestedMB $suggestMB
    if ($null -eq $targetMB) { return }
    $plan = Test-VaultResizeRequest -VhdPath $vhdPath -TargetSizeMB ([int]$targetMB)
    if (-not $plan.Ok) {
        Show-MessageBox ($plan.Error) "Cannot Resize Vault" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }
    if ($null -eq $script:cmbLetter.SelectedItem) {
        Show-MessageBox ("Select a Mount Letter to use temporarily while resizing the vault.", "Mount Letter Required") | Out-Null; return
    }
    $letter = $script:cmbLetter.SelectedItem.ToString()
    if (Test-DriveLetterInUse -DriveLetter $letter) {
        Show-MessageBox ("Drive letter ${letter}: is already in use.`n`nSelect a free Mount Letter before resizing the vault.", "Drive Letter In Use") | Out-Null; return
    }
    $msg = "Resize vault:`n$vhdPath`n`n" +
           "Current size: $($plan.CurrentMB) MB ($([math]::Round($plan.CurrentMB / 1024, 2)) GB)`n" +
           "New size: $($plan.TargetMB) MB ($([math]::Round($plan.TargetMB / 1024, 2)) GB)`n" +
           "Extra disk space needed: $($plan.AdditionalMB) MB (+ $($plan.BufferMB) MB safety buffer)`n" +
           "Available free space: $($plan.FreeMB) MB`n" +
           "Temporary drive letter while resizing: ${letter}:`n`n" +
           "The vault must stay locked/offline while resizing. Do not interrupt the resize or power off the PC.`n" +
           "Keep your BitLocker recovery key safe; if the vault is encrypted you will be asked to unlock it temporarily.`n`n" +
           "Continue?"
    $ans = Show-MessageBox ($msg) "Confirm Resize Vault" ([System.Windows.Forms.MessageBoxButtons]::YesNo) ([System.Windows.Forms.MessageBoxIcon]::Warning)
    if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }

    $script:btnResizeVault.Enabled = $false
    $script:lblStatus.Text = "Resizing vault..."
    $script:lblStatus.ForeColor = $clrOrange
    try {
        $result = Resize-VaultVHD -VhdPath $vhdPath -TargetSizeMB $targetMB -DriveLetter $letter
        $script:txtSize.Text = "$($result.NewMB)"
        Save-Config
        Update-VaultRelatedViews
        $warn = [string]$result.Warning
        if (-not [string]::IsNullOrWhiteSpace($warn)) {
            $script:lblStatus.Text = "Vault resized with warning - check READ-ONLY protection"
            $script:lblStatus.ForeColor = $clrOrange
            Show-MessageBox ("Vault resized from $($result.PreviousMB) MB to $($result.NewMB) MB.`n`nWarning: $warn") "Vault Resized - Warning" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        } else {
            $script:lblStatus.Text = "Vault resized to $($result.NewMB) MB - locked and offline"
            $script:lblStatus.ForeColor = $clrGreen
            Show-MessageBox ("Vault resized successfully!`n`nNew size: $($result.NewMB) MB ($([math]::Round($result.NewMB / 1024, 2)) GB)`nThe vault is locked and offline.") "Vault Resized" | Out-Null
        }
    } catch {
        Write-Log "Resize error: $_" "ERR"
        $script:lblStatus.Text = "Vault resize failed - see log"
        $script:lblStatus.ForeColor = $clrAccent2
        Show-MessageBox ("Could not resize vault:`n$($_.Exception.Message)") "Resize Failed" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    } finally {
        $script:btnResizeVault.Enabled = $true
    }
})

# ADV-04: vault selection and create/rename/remove actions
function Test-VaultOperationBlocked {
    if ($script:VaultMountLetter) { return $true }
    $bp = Get-Variable -Name BackupInProgress -Scope Script -ErrorAction SilentlyContinue
    if ($bp -and $bp.Value) { return $true }
    $lp = Get-Variable -Name LockInProgress -Scope Script -ErrorAction SilentlyContinue
    if ($lp -and $lp.Value) { return $true }
    return $false
}

$script:cmbVault.Add_SelectedIndexChanged({
    if ($script:SuppressVaultEvents) { return }
    $selected = [string]$script:cmbVault.SelectedItem
    if ([string]::IsNullOrWhiteSpace($selected)) { return }
    if ($selected -ieq [string]$script:SelectedVaultName) { return }
    if (Test-VaultOperationBlocked) {
        Show-MessageBox ("Lock and close the vault before switching to another vault.", "Vault In Use") | Out-Null
        Update-VaultSelector
        return
    }
    $ok = Select-ProfileVault -Name $selected
    if (-not $ok) { Update-VaultSelector; return }
    Save-Config
    Update-VaultRelatedViews
    Write-Log "Selected vault: $selected ($($script:SelectedVaultId))" "OK"
})

$btnNewVault.Add_Click({
    if (Test-VaultOperationBlocked) {
        Show-MessageBox ("Lock and close the vault before adding a vault.", "Vault In Use") | Out-Null; return
    }
    $name = [Microsoft.VisualBasic.Interaction]::InputBox("Enter a name for the new vault:", "New Vault", "")
    if ([string]::IsNullOrWhiteSpace($name)) { return }
    $name = $name.Trim()
    try {
        $rec = Add-ProfileVaultEntry -Name $name
        Save-Config
        Update-VaultRelatedViews
        Write-Log "Created vault '$name' ($($rec['Id'])) in profile '$($script:CurrentProfile)'." "OK"
    } catch {
        Show-MessageBox ("Could not create vault:`n$($_.Exception.Message)", "New Vault") | Out-Null
    }
})

$btnRenameVault.Add_Click({
    if (Test-VaultOperationBlocked) {
        Show-MessageBox ("Lock and close the vault before renaming it.", "Vault In Use") | Out-Null; return
    }
    $current = if (-not [string]::IsNullOrWhiteSpace($script:SelectedVaultName)) { [string]$script:SelectedVaultName } else { "Main Vault" }
    $name = [Microsoft.VisualBasic.Interaction]::InputBox("Enter a new name for vault '$current':", "Rename Vault", $current)
    if ([string]::IsNullOrWhiteSpace($name)) { return }
    $name = $name.Trim()
    try {
        $null = Rename-SelectedVaultEntry -NewName $name
        Save-Config
        Update-VaultRelatedViews
        Write-Log "Renamed vault '$current' to '$name' (id $($script:SelectedVaultId))." "OK"
    } catch {
        Show-MessageBox ("Could not rename vault:`n$($_.Exception.Message)", "Rename Vault") | Out-Null
    }
})

$btnRemoveVault.Add_Click({
    if (Test-VaultOperationBlocked) {
        Show-MessageBox ("Lock and close the vault before removing a vault.", "Vault In Use") | Out-Null; return
    }
    $vaults = @($script:ProfileVaults)
    if ($vaults.Count -le 1) {
        Show-MessageBox ("At least one vault must remain in this profile.", "Cannot Remove") | Out-Null; return
    }
    $current = if (-not [string]::IsNullOrWhiteSpace($script:SelectedVaultName)) { [string]$script:SelectedVaultName } else { "Main Vault" }
    $currentPath = $script:txtVhdPath.Text.Trim()
    $ans = Show-MessageBox (
        "Remove vault '$current' from this profile?`n`nVault file: $currentPath`n`nThe vault file, history and other files are NOT deleted ? only the vault entry is removed from this profile.",
        "Confirm Remove Vault",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    $oldId = $script:SelectedVaultId
    $removed = Remove-SelectedVaultEntry
    if (-not $removed) {
        Show-MessageBox ("Could not remove the selected vault.", "Remove Vault") | Out-Null; return
    }
    Save-Config
    Update-VaultRelatedViews
    Write-Log "Removed vault '$current' ($oldId) from profile '$($script:CurrentProfile)' (files kept)." "OK"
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
    if (Get-Command Restart-RansomwareMonitor -ErrorAction SilentlyContinue) {
        $monVar = Get-Variable -Name MonitorRunning -Scope Script -ErrorAction SilentlyContinue
        if ($monVar -and $monVar.Value) { Restart-RansomwareMonitor }
    }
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
$script:txtExclude.Add_Leave({
    if (Get-Command Restart-RansomwareMonitor -ErrorAction SilentlyContinue) {
        $monVar = Get-Variable -Name MonitorRunning -Scope Script -ErrorAction SilentlyContinue
        if ($monVar -and $monVar.Value) { Restart-RansomwareMonitor }
    }
})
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
$pnlProtect.Size      = New-Object System.Drawing.Size(790, 488)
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

# Continuous Ransomware Monitoring (ADV-03)
$pnlProtect.Controls.Add((New-Label "CONTINUOUS RANSOMWARE MONITOR  — active while SecureVault is running" 12 194 760 20 $clrAccent 9 Bold))
$script:chkMonitor = New-Check "Enable continuous monitoring (canary watch + mass file change/rename/delete burst detection)" 12 218 760 $true
$pnlProtect.Controls.Add($script:chkMonitor)
$script:chkMonitorDefender = New-Check "Trigger Windows Defender quick scan on detection (optional)" 12 242 380 $false
$pnlProtect.Controls.Add($script:chkMonitorDefender)
$script:chkMonitorProcessPolicy = New-Check "Allowed-process policy while vault is open (optional)" 12 266 380 $false
$pnlProtect.Controls.Add($script:chkMonitorProcessPolicy)
$pnlProtect.Controls.Add((New-Label "Allowed processes (comma-separated names or full paths):" 12 293 330 18 $clrMuted 7.5))
$script:txtMonitorAllowed = New-Input "explorer.exe, powershell.exe, pwsh.exe" 350 289 420 24
$script:txtMonitorAllowed.Font = New-Object System.Drawing.Font("Consolas", 7.5)
$script:txtMonitorAllowed.Enabled = $false
$pnlProtect.Controls.Add($script:txtMonitorAllowed)
$script:lblMonitor = New-Label "Monitor: disabled" 12 319 766 16 $clrMuted 7.5
$pnlProtect.Controls.Add($script:lblMonitor)

# Stronger Authentication (ADV-05)
$pnlProtect.Controls.Add((New-Label "STRONGER AUTHENTICATION  — password rotation · Windows Hello · smartcard/YubiKey · auto-lock" 12 342 760 20 $clrAccent 9 Bold))

$pnlProtect.Controls.Add((New-Label "Rotate password every:" 12 368 128 20))
$script:numPasswordDays = New-Object System.Windows.Forms.NumericUpDown
$script:numPasswordDays.Location    = New-Object System.Drawing.Point(142, 364)
$script:numPasswordDays.Size        = New-Object System.Drawing.Size(56, 24)
$script:numPasswordDays.Minimum     = 0
$script:numPasswordDays.Maximum     = 3650
$script:numPasswordDays.Value       = 90
$script:numPasswordDays.BackColor   = $clrInput
$script:numPasswordDays.ForeColor   = $clrText
$script:numPasswordDays.BorderStyle = "FixedSingle"
$pnlProtect.Controls.Add($script:numPasswordDays)
$pnlProtect.Controls.Add((New-Label "days (0 = off)" 204 368 100 20))
$script:lblPasswordAge = New-Label "Password: age not tracked yet" 308 368 468 20 $clrMuted 7.5
$pnlProtect.Controls.Add($script:lblPasswordAge)

$script:chkWindowsHello = New-Check "Require Windows Hello / TPM verification to unlock (where supported; uses saved DPAPI password)" 12 394 556 $false
$pnlProtect.Controls.Add($script:chkWindowsHello)
$btnCheckHello = New-Btn "Check Windows Hello" 578 391 198 24 $clrBorder $clrText
$pnlProtect.Controls.Add($btnCheckHello)

$pnlProtect.Controls.Add((New-Label "Auto-lock after:" 12 426 100 20))
$script:numAutoLock = New-Object System.Windows.Forms.NumericUpDown
$script:numAutoLock.Location    = New-Object System.Drawing.Point(114, 422)
$script:numAutoLock.Size        = New-Object System.Drawing.Size(56, 24)
$script:numAutoLock.Minimum     = 0
$script:numAutoLock.Maximum     = 1440
$script:numAutoLock.Value       = 0
$script:numAutoLock.BackColor   = $clrInput
$script:numAutoLock.ForeColor   = $clrText
$script:numAutoLock.BorderStyle = "FixedSingle"
$pnlProtect.Controls.Add($script:numAutoLock)
$pnlProtect.Controls.Add((New-Label "minutes open (0 = off)" 176 426 140 20))
$btnVerifyRecovery = New-Btn "Verify Recovery Key" 578 419 198 24 $clrBorder $clrText
$pnlProtect.Controls.Add($btnVerifyRecovery)

$btnSmartcard = New-Btn "Smartcard / YubiKey..." 12 448 198 24 $clrBorder $clrAccent
$pnlProtect.Controls.Add($btnSmartcard)
$pnlProtect.Controls.Add((New-Label "Add/remove a BitLocker certificate protector (PIV smartcard / YubiKey) while the vault is open" 220 452 560 18 $clrMuted 7.5))

$script:numPasswordDays.Add_ValueChanged({
    if ($script:SuppressAuthEvents) { return }
    Update-PasswordAgeStatus
})
$script:numAutoLock.Add_ValueChanged({
    if ($script:SuppressAuthEvents) { return }
    if ($script:VaultMountLetter) { Start-AutoLockTimer }
})
$script:chkWindowsHello.Add_CheckedChanged({
    if ($script:SuppressAuthEvents) { return }
    if (-not $script:chkWindowsHello.Checked) { return }
    $sup = Test-WindowsHelloSupport
    if (-not $sup.Available) {
        $script:SuppressAuthEvents = $true
        try { $script:chkWindowsHello.Checked = $false } finally { $script:SuppressAuthEvents = $false }
        Write-Log ("Windows Hello unlock not enabled: " + $sup.Message) "WARN"
        Show-MessageBox ($sup.Message + "`n`nThe vault will keep using the password prompt.") "Windows Hello Unavailable" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
    } elseif (-not (Load-VaultPassword)) {
        $script:SuppressAuthEvents = $true
        try { $script:chkWindowsHello.Checked = $false } finally { $script:SuppressAuthEvents = $false }
        Write-Log "Windows Hello unlock not enabled: no saved DPAPI password is available for this vault." "WARN"
        Show-MessageBox ("A saved DPAPI password is required for Windows Hello unlock, but none is stored for this vault.`n`nUse Change Password and enable updating the saved password (or create the vault with saving enabled), then tick Windows Hello again.") "Saved Password Required" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
    } else {
        Write-Log "Windows Hello unlock enabled for the selected vault." "OK"
    }
})
$btnCheckHello.Add_Click({
    $sup = Test-WindowsHelloSupport
    $advice = if ($sup.Available) {
        "To use it, tick 'Require Windows Hello / TPM verification to unlock' and keep a saved DPAPI password for the vault."
    } else {
        "Windows Hello cannot be enabled on this PC; the vault password prompt remains available."
    }
    Write-Log ("Windows Hello support check: " + $sup.Message) "INFO"
    Show-MessageBox ($sup.Message + "`n`n" + $advice) "Windows Hello" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
})
$btnVerifyRecovery.Add_Click({
    if (-not $script:VaultMountLetter) {
        Show-MessageBox "Open the vault first to verify its recovery-key protector." "Vault Not Open" | Out-Null; return
    }
    $rk = Test-VaultRecoveryKey -DriveLetter $script:VaultMountLetter
    if (-not $rk.Ok -and -not $rk.HasProtector) {
        $ans = Show-MessageBox ($rk.Message + "`n`nAdd a RecoveryPassword protector to this vault now?") "Verify Recovery Key" ([System.Windows.Forms.MessageBoxButtons]::YesNo) ([System.Windows.Forms.MessageBoxIcon]::Warning)
        if ($ans -eq [System.Windows.Forms.DialogResult]::Yes) {
            $rk = Test-VaultRecoveryKey -DriveLetter $script:VaultMountLetter -CreateIfMissing
        }
    }
    if ($rk.Ok) {
        Write-Log ("Recovery key verification PASSED: " + $rk.Message) "OK"
        Show-MessageBox $rk.Message "Recovery Key Verified" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
    } else {
        Write-Log ("Recovery key verification FAILED: " + $rk.Message) "WARN"
        Show-MessageBox ("Recovery key verification failed:`n`n" + $rk.Message) "Recovery Key Verification" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
    }
    try { Update-Dashboard } catch { }
})
$btnSmartcard.Add_Click({ Show-SmartcardDialog })

$script:chkMonitor.Add_CheckedChanged({
    if ($script:SuppressMonitorEvents) { return }
    Update-RansomwareMonitorOptions
    if ($script:chkMonitor.Checked) {
        Restart-RansomwareMonitor
    } else {
        Stop-RansomwareMonitor
        Update-RansomwareMonitorOptions
    }
})
$script:chkMonitorDefender.Add_CheckedChanged({ Update-RansomwareMonitorOptions })
$script:chkMonitorProcessPolicy.Add_CheckedChanged({
    if ($script:txtMonitorAllowed) { $script:txtMonitorAllowed.Enabled = [bool]$script:chkMonitorProcessPolicy.Checked }
    Update-RansomwareMonitorOptions
})
$script:txtMonitorAllowed.Add_TextChanged({ Update-RansomwareMonitorOptions })

$btnChangePwd.Add_Click({
    if (-not $script:VaultMountLetter) {
        Show-MessageBox ("Open the vault first to change its password.", "Vault Not Open") | Out-Null; return
    }
    if (Change-VaultPassword -DriveLetter $script:VaultMountLetter) {
        try { Save-Config } catch { }
        Update-PasswordAgeStatus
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

# Immutable offsite copies (ADV-06)
$script:pnlOffsite = New-Object System.Windows.Forms.Panel
$script:pnlOffsite.Location  = New-Object System.Drawing.Point(10, 1178)
$script:pnlOffsite.Size      = New-Object System.Drawing.Size(790, 280)
$script:pnlOffsite.BackColor = $clrPanel
$scrollPanel.Controls.Add($script:pnlOffsite)

$script:pnlOffsite.Controls.Add((New-Label "IMMUTABLE OFFSITE COPIES  (Copy 3 - applied after every lock)" 12 8 720 22 $clrAccent 10 Bold))
$script:pnlOffsite.Controls.Add((New-Label "Copies the locked encrypted vault offsite with retention. Credentials are stored only in your DPAPI-encrypted profile config." 12 28 760 14 $clrOrange 7.5))

$script:pnlOffsite.Controls.Add((New-Label "Offsite provider:" 12 54 100 20))
$script:cmbOffsiteProvider = New-Object System.Windows.Forms.ComboBox
$script:cmbOffsiteProvider.Location      = New-Object System.Drawing.Point(120, 51)
$script:cmbOffsiteProvider.Size          = New-Object System.Drawing.Size(240, 24)
$script:cmbOffsiteProvider.DropDownStyle = "DropDownList"
$script:cmbOffsiteProvider.FlatStyle     = "Flat"
$script:cmbOffsiteProvider.BackColor     = $clrInput
$script:cmbOffsiteProvider.ForeColor     = $clrText
foreach ($opt in @("Disabled (no offsite copy)", "Rotated USB / folder", "S3-compatible Object Lock", "Azure immutable blob")) {
    $script:cmbOffsiteProvider.Items.Add($opt) | Out-Null
}
$script:cmbOffsiteProvider.SelectedIndex = 0
$script:pnlOffsite.Controls.Add($script:cmbOffsiteProvider)

$script:pnlOffsite.Controls.Add((New-Label "Retention days:" 382 54 96 20))
$script:numOffsiteRetentionDays = New-Object System.Windows.Forms.NumericUpDown
$script:numOffsiteRetentionDays.Location    = New-Object System.Drawing.Point(478, 51)
$script:numOffsiteRetentionDays.Size        = New-Object System.Drawing.Size(64, 24)
$script:numOffsiteRetentionDays.Minimum     = 0
$script:numOffsiteRetentionDays.Maximum     = 36500
$script:numOffsiteRetentionDays.Value       = 30
$script:numOffsiteRetentionDays.BackColor   = $clrInput
$script:numOffsiteRetentionDays.ForeColor   = $clrText
$script:numOffsiteRetentionDays.BorderStyle = "FixedSingle"
$script:pnlOffsite.Controls.Add($script:numOffsiteRetentionDays)

$script:pnlOffsite.Controls.Add((New-Label "Keep last:" 562 54 68 20))
$script:numOffsiteKeepCopies = New-Object System.Windows.Forms.NumericUpDown
$script:numOffsiteKeepCopies.Location    = New-Object System.Drawing.Point(628, 51)
$script:numOffsiteKeepCopies.Size        = New-Object System.Drawing.Size(58, 24)
$script:numOffsiteKeepCopies.Minimum     = 1
$script:numOffsiteKeepCopies.Maximum     = 100
$script:numOffsiteKeepCopies.Value       = 5
$script:numOffsiteKeepCopies.BackColor   = $clrInput
$script:numOffsiteKeepCopies.ForeColor   = $clrText
$script:numOffsiteKeepCopies.BorderStyle = "FixedSingle"
$script:pnlOffsite.Controls.Add($script:numOffsiteKeepCopies)

# Folder / rotated USB copies sub-panel
$script:pnlOffsiteFolder = New-Object System.Windows.Forms.Panel
$script:pnlOffsiteFolder.Location  = New-Object System.Drawing.Point(4, 76)
$script:pnlOffsiteFolder.Size      = New-Object System.Drawing.Size(770, 62)
$script:pnlOffsiteFolder.BackColor = $clrInput
$script:pnlOffsite.Controls.Add($script:pnlOffsiteFolder)
$script:pnlOffsiteFolder.Controls.Add((New-Label "Folder path:" 8 8 84 20))
$script:txtOffsiteLocalPath = New-Input "" 96 5 590 24
$script:pnlOffsiteFolder.Controls.Add($script:txtOffsiteLocalPath)
$btnOffsiteBrowse = New-Btn "Browse" 694 5 68 24 $clrBorder $clrText
$script:pnlOffsiteFolder.Controls.Add($btnOffsiteBrowse)
$script:pnlOffsiteFolder.Controls.Add((New-Label "Read-only rotated copies named <Vault>_Offsite_0001_<timestamp>.vhd. Newest Keep last copies are always kept; older copies are pruned after Retention days (0 = prune by Keep last only)." 8 36 754 16 $clrMuted 7.5))

# S3 Object Lock sub-panel
$script:pnlOffsiteS3 = New-Object System.Windows.Forms.Panel
$script:pnlOffsiteS3.Location  = New-Object System.Drawing.Point(4, 76)
$script:pnlOffsiteS3.Size      = New-Object System.Drawing.Size(770, 148)
$script:pnlOffsiteS3.BackColor = $clrInput
$script:pnlOffsite.Controls.Add($script:pnlOffsiteS3)
$script:pnlOffsiteS3.Controls.Add((New-Label "Endpoint:" 8 8 58 20))
$script:txtOffsiteS3Endpoint = New-Input "" 70 5 310 24
$script:pnlOffsiteS3.Controls.Add($script:txtOffsiteS3Endpoint)
$script:pnlOffsiteS3.Controls.Add((New-Label "Region:" 390 8 48 20))
$script:txtOffsiteS3Region = New-Input "us-east-1" 444 5 108 24
$script:pnlOffsiteS3.Controls.Add($script:txtOffsiteS3Region)
$script:pnlOffsiteS3.Controls.Add((New-Label "Bucket:" 560 8 48 20))
$script:txtOffsiteS3Bucket = New-Input "" 614 5 146 24
$script:pnlOffsiteS3.Controls.Add($script:txtOffsiteS3Bucket)
$script:pnlOffsiteS3.Controls.Add((New-Label "Prefix:" 8 36 58 20))
$script:txtOffsiteS3Prefix = New-Input "securevault/" 70 33 174 24
$script:pnlOffsiteS3.Controls.Add($script:txtOffsiteS3Prefix)
$script:pnlOffsiteS3.Controls.Add((New-Label "Access key:" 254 36 72 20))
$script:txtOffsiteS3AccessKey = New-Input "" 334 33 180 24
$script:pnlOffsiteS3.Controls.Add($script:txtOffsiteS3AccessKey)
$script:pnlOffsiteS3.Controls.Add((New-Label "Secret key:" 524 36 70 20))
$script:txtOffsiteS3SecretKey = New-Input "" 598 33 162 24 $true
$script:pnlOffsiteS3.Controls.Add($script:txtOffsiteS3SecretKey)
$script:pnlOffsiteS3.Controls.Add((New-Label "Object Lock mode:" 8 64 108 20))
$script:cmbOffsiteS3Mode = New-Object System.Windows.Forms.ComboBox
$script:cmbOffsiteS3Mode.Location      = New-Object System.Drawing.Point(122, 61)
$script:cmbOffsiteS3Mode.Size          = New-Object System.Drawing.Size(140, 24)
$script:cmbOffsiteS3Mode.DropDownStyle = "DropDownList"
$script:cmbOffsiteS3Mode.FlatStyle     = "Flat"
$script:cmbOffsiteS3Mode.BackColor     = $clrInput
$script:cmbOffsiteS3Mode.ForeColor     = $clrText
$script:cmbOffsiteS3Mode.Items.Add("COMPLIANCE") | Out-Null
$script:cmbOffsiteS3Mode.Items.Add("GOVERNANCE") | Out-Null
$script:cmbOffsiteS3Mode.SelectedIndex = 0
$script:pnlOffsiteS3.Controls.Add($script:cmbOffsiteS3Mode)
$script:pnlOffsiteS3.Controls.Add((New-Label "Bucket must have Object Lock enabled. Uploads use AWS Signature V4 plus x-amz-object-lock-mode and retain-until headers." 274 64 488 16 $clrMuted 7.5))
$script:pnlOffsiteS3.Controls.Add((New-Label "Each copy is written to <Prefix>/<Vault>_Offsite_0001_<timestamp>.vhd. Retention days sets the locked retain-until date on every object." 8 92 754 16 $clrMuted 7.5))

# Azure immutable blob sub-panel
$script:pnlOffsiteAzure = New-Object System.Windows.Forms.Panel
$script:pnlOffsiteAzure.Location  = New-Object System.Drawing.Point(4, 76)
$script:pnlOffsiteAzure.Size      = New-Object System.Drawing.Size(770, 112)
$script:pnlOffsiteAzure.BackColor = $clrInput
$script:pnlOffsite.Controls.Add($script:pnlOffsiteAzure)
$script:pnlOffsiteAzure.Controls.Add((New-Label "Container SAS URL:" 8 8 112 20))
$script:txtOffsiteAzureUrl = New-Input "" 126 5 634 24 $true
$script:pnlOffsiteAzure.Controls.Add($script:txtOffsiteAzureUrl)
$script:pnlOffsiteAzure.Controls.Add((New-Label "Blob prefix:" 8 38 78 20))
$script:txtOffsiteAzurePrefix = New-Input "securevault/" 90 35 250 24
$script:pnlOffsiteAzure.Controls.Add($script:txtOffsiteAzurePrefix)
$script:pnlOffsiteAzure.Controls.Add((New-Label "Requires a storage container with version-level immutability policy enabled." 356 38 400 16 $clrMuted 7.5))
$script:pnlOffsiteAzure.Controls.Add((New-Label "Copies use Put Blob with x-ms-immutability-policy-mode: locked and x-ms-immutability-policy-until-date; Retention days sets the locked period." 8 66 754 16 $clrMuted 7.5))

$script:lblOffsiteStatus = New-Label "" 12 228 766 16 $clrMuted 8
$script:pnlOffsite.Controls.Add($script:lblOffsiteStatus)
$btnOffsiteSave     = New-Btn "Save Settings" 12 248 110 24 $clrBorder $clrText
$btnOffsiteValidate = New-Btn "Validate Config" 130 248 110 24 $clrBorder $clrAccent
$btnOffsiteCopyNow  = New-Btn "Copy Locked Vault Now" 248 248 170 24 $clrBorder $clrOrange
$script:pnlOffsite.Controls.Add($btnOffsiteSave)
$script:pnlOffsite.Controls.Add($btnOffsiteValidate)
$script:pnlOffsite.Controls.Add($btnOffsiteCopyNow)

$btnOffsiteBrowse.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Select USB drive or synced folder for rotated offsite copies"
    if ($dlg.ShowDialog() -eq "OK") { $script:txtOffsiteLocalPath.Text = $dlg.SelectedPath }
})
$btnOffsiteSave.Add_Click({
    try { Save-Config } catch { }
    try { Update-OffsiteUIState; Update-321Status } catch { }
    Write-Log "Offsite settings saved in encrypted profile config." "OK"
    Show-MessageBox ("Offsite settings saved in the DPAPI-encrypted profile configuration.`n`nPolicy: " + (Get-OffsiteRetentionPolicyText (Get-OffsiteOptionsFromCurrentContext)), "Offsite Settings Saved") | Out-Null
})
$btnOffsiteValidate.Add_Click({
    $opts = Get-OffsiteOptionsFromCurrentContext
    $validation = Test-OffsiteOptions $opts
    $icon = if ($validation.Valid) { [System.Windows.Forms.MessageBoxIcon]::Information } else { [System.Windows.Forms.MessageBoxIcon]::Warning }
    $title = if ($validation.Valid) { "Offsite Config Valid" } else { "Offsite Config Invalid" }
    Show-MessageBox ($validation.Message + "`n`nPolicy: " + (Get-OffsiteRetentionPolicyText $opts), $title,
        [System.Windows.Forms.MessageBoxButtons]::OK, $icon) | Out-Null
})
$btnOffsiteCopyNow.Add_Click({
    if ($script:LockInProgress) { return }
    if ($script:VaultMountLetter) {
        Show-MessageBox ("Lock and dismount the vault before running an offsite copy.`n`nOpen vaults are never copied offsite because the VHD may be in use.", "Vault Is Open") | Out-Null
        return
    }
    $vhdPath = if ($script:VaultVhdPath) { $script:VaultVhdPath } else { $script:txtVhdPath.Text.Trim() }
    if ([string]::IsNullOrWhiteSpace($vhdPath) -or -not (Test-Path -LiteralPath $vhdPath -PathType Leaf)) {
        Show-MessageBox ("No locked vault file found. Create or configure a vault first.", "No Vault File") | Out-Null
        return
    }
    $opts = Get-OffsiteOptionsFromCurrentContext
    $validation = Test-OffsiteOptions $opts
    if (-not $validation.Valid) {
        Show-MessageBox ("Offsite configuration is not valid:`n`n" + $validation.Message, "Offsite Config",
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }
    $btnOffsiteCopyNow.Enabled = $false
    try {
        $script:lblStatus.Text = "Copying locked vault offsite..."
        [System.Windows.Forms.Application]::DoEvents()
        $bandwidthLimitOffsite = if (Get-Command Get-BandwidthLimitFromUI -ErrorAction SilentlyContinue) { [int](Get-BandwidthLimitFromUI) } else { 0 }
        $res = Invoke-OffsiteCopy -VhdPath $vhdPath -Options $opts -LimitKBps $bandwidthLimitOffsite
        try { Update-OffsiteUIState; Update-321Status } catch { }
        if ($res.Skipped) {
            Write-Log $res.Message "INFO"
            Show-MessageBox $res.Message "Offsite Copy" | Out-Null
        } elseif ($res.Success) {
            Write-Log ("Offsite copy complete: " + $res.Message) "OK"
            Show-MessageBox ("Offsite copy complete.`n`n" + $res.Message, "Offsite Copy") | Out-Null
        } else {
            Write-Log ("Offsite copy failed: " + $res.Message) "WARN"
            Show-MessageBox ("Offsite copy failed:`n`n" + $res.Message, "Offsite Copy Failed",
                [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        }
    } catch {
        Write-Log "Offsite copy error: $_" "ERR"
        Show-MessageBox ("Offsite copy error:`n`n" + $_.Exception.Message, "Offsite Copy Error",
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    } finally {
        $btnOffsiteCopyNow.Enabled = $true
        $script:lblStatus.Text = "Ready"
    }
})

$script:cmbOffsiteProvider.Add_SelectedIndexChanged({ Update-OffsiteUiFromEvent })
$script:numOffsiteRetentionDays.Add_ValueChanged({ Update-OffsiteUiFromEvent })
$script:numOffsiteKeepCopies.Add_ValueChanged({ Update-OffsiteUiFromEvent })
$script:txtOffsiteLocalPath.Add_TextChanged({ Update-OffsiteUiFromEvent })
$script:txtOffsiteS3Endpoint.Add_TextChanged({ Update-OffsiteUiFromEvent })
$script:txtOffsiteS3Region.Add_TextChanged({ Update-OffsiteUiFromEvent })
$script:txtOffsiteS3Bucket.Add_TextChanged({ Update-OffsiteUiFromEvent })
$script:txtOffsiteS3Prefix.Add_TextChanged({ Update-OffsiteUiFromEvent })
$script:txtOffsiteS3AccessKey.Add_TextChanged({ Update-OffsiteUiFromEvent })
$script:txtOffsiteS3SecretKey.Add_TextChanged({ Update-OffsiteUiFromEvent })
$script:cmbOffsiteS3Mode.Add_SelectedIndexChanged({ Update-OffsiteUiFromEvent })
$script:txtOffsiteAzureUrl.Add_TextChanged({ Update-OffsiteUiFromEvent })
$script:txtOffsiteAzurePrefix.Add_TextChanged({ Update-OffsiteUiFromEvent })
Update-OffsiteUIState

# ─── Section 5: Scheduled Auto-Backup (multi-schedule) ───────────────────────
$pnlSched = New-Object System.Windows.Forms.Panel
$pnlSched.Location  = New-Object System.Drawing.Point(10, 1468)
$pnlSched.Size      = New-Object System.Drawing.Size(790, 436)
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
foreach ($col in @(@("Interval",85),@("Profile",85),@("Vault",130),@("Time",55),@("Next Run",85),@("Last Run",85),@("State",75))) {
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
$btnApplySched  = New-Btn "Apply Conditions"  540 132 140 26 $clrBorder  $clrText
$pnlSched.Controls.Add($btnAddSched)
$pnlSched.Controls.Add($btnRemoveSched)
$pnlSched.Controls.Add($btnRunNow)
$pnlSched.Controls.Add($btnRefreshSched)
$pnlSched.Controls.Add($btnApplySched)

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
$script:chkVerifyAfter = New-Check "Verify after backup (SHA-256)" 572 163 200 $false
$pnlSched.Controls.Add($script:chkVerifyAfter)

$pnlSched.Controls.Add((New-Label "Alert webhook URL  (Slack/Teams/Discord — optional):" 12 192 340 16 $clrMuted 7.5))
$script:txtWebhook = New-Input "" 350 189 350 22
$script:txtWebhook.Font = New-Object System.Drawing.Font("Consolas", 7.5)
$pnlSched.Controls.Add($script:txtWebhook)

# ADV-10: advanced retention and scheduling options
$pnlSched.Controls.Add((New-Label "ADVANCED RETENTION & SCHEDULING  (ADV-10)" 12 220 680 20 $clrAccent 9 Bold))

$script:chkGfs = New-Check "Enable Grandfather-Father-Son (GFS) snapshot retention (keep last N + daily/weekly/monthly/yearly)" 12 244 760 $false
$pnlSched.Controls.Add($script:chkGfs)

$pnlSched.Controls.Add((New-Label "Daily:" 12 271 36 18))
$script:numGfsDaily = New-Object System.Windows.Forms.NumericUpDown
$script:numGfsDaily.Location    = New-Object System.Drawing.Point(50, 267)
$script:numGfsDaily.Size        = New-Object System.Drawing.Size(48, 24)
$script:numGfsDaily.Minimum     = 0
$script:numGfsDaily.Maximum     = 365
$script:numGfsDaily.Value       = 7
$script:numGfsDaily.BackColor   = $clrInput
$script:numGfsDaily.ForeColor   = $clrText
$script:numGfsDaily.BorderStyle = "FixedSingle"
$pnlSched.Controls.Add($script:numGfsDaily)

$pnlSched.Controls.Add((New-Label "Weekly:" 108 271 48 18))
$script:numGfsWeekly = New-Object System.Windows.Forms.NumericUpDown
$script:numGfsWeekly.Location    = New-Object System.Drawing.Point(158, 267)
$script:numGfsWeekly.Size        = New-Object System.Drawing.Size(48, 24)
$script:numGfsWeekly.Minimum     = 0
$script:numGfsWeekly.Maximum     = 104
$script:numGfsWeekly.Value       = 4
$script:numGfsWeekly.BackColor   = $clrInput
$script:numGfsWeekly.ForeColor   = $clrText
$script:numGfsWeekly.BorderStyle = "FixedSingle"
$pnlSched.Controls.Add($script:numGfsWeekly)

$pnlSched.Controls.Add((New-Label "Monthly:" 216 271 52 18))
$script:numGfsMonthly = New-Object System.Windows.Forms.NumericUpDown
$script:numGfsMonthly.Location    = New-Object System.Drawing.Point(270, 267)
$script:numGfsMonthly.Size        = New-Object System.Drawing.Size(48, 24)
$script:numGfsMonthly.Minimum     = 0
$script:numGfsMonthly.Maximum     = 120
$script:numGfsMonthly.Value       = 12
$script:numGfsMonthly.BackColor   = $clrInput
$script:numGfsMonthly.ForeColor   = $clrText
$script:numGfsMonthly.BorderStyle = "FixedSingle"
$pnlSched.Controls.Add($script:numGfsMonthly)

$pnlSched.Controls.Add((New-Label "Yearly:" 328 271 44 18))
$script:numGfsYearly = New-Object System.Windows.Forms.NumericUpDown
$script:numGfsYearly.Location    = New-Object System.Drawing.Point(374, 267)
$script:numGfsYearly.Size        = New-Object System.Drawing.Size(48, 24)
$script:numGfsYearly.Minimum     = 0
$script:numGfsYearly.Maximum     = 50
$script:numGfsYearly.Value       = 3
$script:numGfsYearly.BackColor   = $clrInput
$script:numGfsYearly.ForeColor   = $clrText
$script:numGfsYearly.BorderStyle = "FixedSingle"
$pnlSched.Controls.Add($script:numGfsYearly)
$pnlSched.Controls.Add((New-Label "Keep last N is always preserved; 0 disables a bucket." 432 272 346 16 $clrMuted 7.5))

$script:chkCatchUp = New-Check "Catch up missed backups after boot (Task Scheduler StartWhenAvailable + startup catch-up for missed schedules)" 12 300 760 $true
$pnlSched.Controls.Add($script:chkCatchUp)
$script:chkACPower = New-Check "Run only on AC power (skip on battery)" 12 324 370 $false
$pnlSched.Controls.Add($script:chkACPower)
$script:chkRequireNetwork = New-Check "Run only when a network connection is available" 400 324 380 $false
$pnlSched.Controls.Add($script:chkRequireNetwork)

$script:chkBandwidth = New-Check "Limit transfer bandwidth to" 12 348 190 $false
$pnlSched.Controls.Add($script:chkBandwidth)
$script:numBandwidth = New-Object System.Windows.Forms.NumericUpDown
$script:numBandwidth.Location    = New-Object System.Drawing.Point(204, 344)
$script:numBandwidth.Size        = New-Object System.Drawing.Size(72, 24)
$script:numBandwidth.Minimum     = 0
$script:numBandwidth.Maximum     = 1048576
$script:numBandwidth.Value       = 1024
$script:numBandwidth.Increment   = 64
$script:numBandwidth.BackColor   = $clrInput
$script:numBandwidth.ForeColor   = $clrText
$script:numBandwidth.BorderStyle = "FixedSingle"
$pnlSched.Controls.Add($script:numBandwidth)
$pnlSched.Controls.Add((New-Label "KB/s for vault mirror, secondary copy and offsite uploads (0 = unlimited)" 284 349 490 16 $clrMuted 7.5))
$pnlSched.Controls.Add((New-Label "AC power and network conditions are applied when adding a schedule or with 'Apply Conditions'." 12 370 766 14 $clrMuted 7.5))

$script:lblSchedWarnings = New-Label "" 12 388 766 36 $clrMuted 8
$script:lblSchedWarnings.AutoEllipsis = $true
$pnlSched.Controls.Add($script:lblSchedWarnings)

$script:chkGfs.Add_CheckedChanged({ Update-AdvancedScheduleOptionsUI })
$script:chkBandwidth.Add_CheckedChanged({ Update-AdvancedScheduleOptionsUI })
Update-AdvancedScheduleOptionsUI

# ADV-11: Notifications & Reporting panel ─────────────────────────────────────
$script:NotificationTemplates = Get-DefaultNotificationTemplates
$pnlNotify = New-Object System.Windows.Forms.Panel
$pnlNotify.Location  = New-Object System.Drawing.Point(10, 1914)
$pnlNotify.Size      = New-Object System.Drawing.Size(790, 240)
$pnlNotify.BackColor = $clrPanel
$scrollPanel.Controls.Add($pnlNotify)
$pnlNotify.Controls.Add((New-Label "NOTIFICATIONS & REPORTING  (ADV-11)" 12 8 500 22 $clrAccent 10 Bold))
$pnlNotify.Controls.Add((New-Label "Minimum alert severity:" 12 34 142 18))
$script:cmbAlertSeverity = New-Object System.Windows.Forms.ComboBox
$script:cmbAlertSeverity.Location      = New-Object System.Drawing.Point(158, 30)
$script:cmbAlertSeverity.Size          = New-Object System.Drawing.Size(110, 24)
$script:cmbAlertSeverity.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$script:cmbAlertSeverity.BackColor     = $clrInput
$script:cmbAlertSeverity.ForeColor     = $clrText
foreach ($sevOpt in @('Info', 'Warning', 'Critical')) { $script:cmbAlertSeverity.Items.Add($sevOpt) | Out-Null }
$script:cmbAlertSeverity.SelectedIndex = 0
$pnlNotify.Controls.Add($script:cmbAlertSeverity)
$script:chkQuietHours = New-Check "Quiet hours" 282 30 104 $false
$pnlNotify.Controls.Add($script:chkQuietHours)
$pnlNotify.Controls.Add((New-Label "From" 390 34 32 16 $clrMuted 7.5))
$script:txtQuietStart = New-Input '22:00' 424 29 54 22
$pnlNotify.Controls.Add($script:txtQuietStart)
$pnlNotify.Controls.Add((New-Label "To" 484 34 18 16 $clrMuted 7.5))
$script:txtQuietEnd = New-Input '07:00' 504 29 54 22
$pnlNotify.Controls.Add($script:txtQuietEnd)
$pnlNotify.Controls.Add((New-Label "Critical alerts bypass quiet hours" 566 34 214 16 $clrMuted 7.5))

$script:chkEmailAlerts = New-Check "Email alerts" 12 60 112 $false
$pnlNotify.Controls.Add($script:chkEmailAlerts)
$pnlNotify.Controls.Add((New-Label "SMTP" 128 64 38 16 $clrMuted 7.5))
$script:txtSmtpServer = New-Input '' 166 59 170 22
$pnlNotify.Controls.Add($script:txtSmtpServer)
$pnlNotify.Controls.Add((New-Label "Port" 340 64 28 16 $clrMuted 7.5))
$script:numSmtpPort = New-Object System.Windows.Forms.NumericUpDown
$script:numSmtpPort.Location    = New-Object System.Drawing.Point(370, 59)
$script:numSmtpPort.Size        = New-Object System.Drawing.Size(52, 24)
$script:numSmtpPort.Minimum     = 1
$script:numSmtpPort.Maximum     = 65535
$script:numSmtpPort.Value       = 587
$script:numSmtpPort.BackColor   = $clrInput
$script:numSmtpPort.ForeColor   = $clrText
$script:numSmtpPort.BorderStyle = "FixedSingle"
$pnlNotify.Controls.Add($script:numSmtpPort)
$pnlNotify.Controls.Add((New-Label "From" 428 64 34 16 $clrMuted 7.5))
$script:txtEmailFrom = New-Input '' 462 59 140 22
$pnlNotify.Controls.Add($script:txtEmailFrom)
$pnlNotify.Controls.Add((New-Label "To" 606 64 16 16 $clrMuted 7.5))
$script:txtEmailTo = New-Input '' 622 59 156 22
$pnlNotify.Controls.Add($script:txtEmailTo)

$pnlNotify.Controls.Add((New-Label "SMTP password" 12 92 96 16 $clrMuted 7.5))
$script:txtSmtpPassword = New-Input '' 110 87 130 22 $true
$pnlNotify.Controls.Add($script:txtSmtpPassword)
$pnlNotify.Controls.Add((New-Label "SMTP user" 248 92 60 16 $clrMuted 7.5))
$script:txtSmtpUser = New-Input '' 312 87 140 22
$pnlNotify.Controls.Add($script:txtSmtpUser)
$script:chkSmtpSsl = New-Check "Use SSL/TLS" 460 88 110 $true
$pnlNotify.Controls.Add($script:chkSmtpSsl)
$pnlNotify.Controls.Add((New-Label "Password stored in DPAPI-encrypted config" 572 86 208 28 $clrMuted 7.5))

$script:chkDeadMan = New-Check "Dead-man's-switch" 12 116 138 $false
$pnlNotify.Controls.Add($script:chkDeadMan)
$pnlNotify.Controls.Add((New-Label "Alert if no successful backup for" 154 120 190 16 $clrMuted 7.5))
$script:numDeadManDays = New-Object System.Windows.Forms.NumericUpDown
$script:numDeadManDays.Location    = New-Object System.Drawing.Point(346, 115)
$script:numDeadManDays.Size        = New-Object System.Drawing.Size(52, 24)
$script:numDeadManDays.Minimum     = 1
$script:numDeadManDays.Maximum     = 365
$script:numDeadManDays.Value       = 3
$script:numDeadManDays.BackColor   = $clrInput
$script:numDeadManDays.ForeColor   = $clrText
$script:numDeadManDays.BorderStyle = "FixedSingle"
$pnlNotify.Controls.Add($script:numDeadManDays)
$pnlNotify.Controls.Add((New-Label "day(s)" 402 120 40 16 $clrMuted 7.5))
$script:btnNotifyTemplates = New-Btn "Notification Templates..." 456 113 158 26 $clrBorder $clrText
$pnlNotify.Controls.Add($script:btnNotifyTemplates)
$script:btnEmailTest = New-Btn "Send Test Email" 622 113 156 26 $clrBorder $clrText
$pnlNotify.Controls.Add($script:btnEmailTest)

$script:chkReportTrend = New-Check "Include trend summary in reports" 12 146 240 $true
$pnlNotify.Controls.Add($script:chkReportTrend)
$pnlNotify.Controls.Add((New-Label "Report format:" 262 150 85 16 $clrMuted 7.5))
$script:cmbReportFormat = New-Object System.Windows.Forms.ComboBox
$script:cmbReportFormat.Location      = New-Object System.Drawing.Point(350, 145)
$script:cmbReportFormat.Size          = New-Object System.Drawing.Size(130, 24)
$script:cmbReportFormat.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$script:cmbReportFormat.BackColor     = $clrInput
$script:cmbReportFormat.ForeColor     = $clrText
foreach ($fmtOpt in @('HTML', 'PDF', 'HTML + PDF')) { $script:cmbReportFormat.Items.Add($fmtOpt) | Out-Null }
$script:cmbReportFormat.SelectedIndex = 0
$pnlNotify.Controls.Add($script:cmbReportFormat)
$script:lblNotifyInfo = New-Label "Templates support {Severity} {Title} {Message} {Timestamp} {Profile} {Vault}. Dead-man's-switch alerts are Critical and bypass quiet hours." 12 176 766 30 $clrMuted 7.5
$pnlNotify.Controls.Add($script:lblNotifyInfo)
$pnlNotify.Controls.Add((New-Label "Reports are written to the selected folder; PDF export has no external dependencies." 12 208 766 16 $clrMuted 7.5))

$script:chkQuietHours.Add_CheckedChanged({ Update-NotifyPanelState })
$script:chkEmailAlerts.Add_CheckedChanged({ Update-NotifyPanelState })
$script:chkDeadMan.Add_CheckedChanged({ Update-NotifyPanelState })
Update-NotifyPanelState

$script:btnNotifyTemplates.Add_Click({
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = "Notification Templates (ADV-11)"
    $dlg.Size            = New-Object System.Drawing.Size(720, 640)
    $dlg.StartPosition   = "CenterScreen"
    $dlg.BackColor       = [System.Drawing.Color]::FromArgb(25, 29, 45)
    $dlg.ForeColor       = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $dlg.FormBorderStyle = "FixedDialog"
    $dlg.MaximizeBox     = $false
    $dlg.MinimizeBox     = $false
    $dlg.TopMost         = $true
    $mkLbl = {
        param($text, $x, $y)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $text
        $l.Location = New-Object System.Drawing.Point($x, $y)
        $l.Size = New-Object System.Drawing.Size(660, 16)
        $l.ForeColor = [System.Drawing.Color]::FromArgb(110, 120, 155)
        $l.Font = New-Object System.Drawing.Font("Segoe UI", 8)
        $dlg.Controls.Add($l)
    }
    $mkBox = {
        param($text, $x, $y, $w, $h)
        $t = New-Object System.Windows.Forms.TextBox
        $t.Text = [string]$text
        $t.Location = New-Object System.Drawing.Point($x, $y)
        $t.Size = New-Object System.Drawing.Size($w, $h)
        $t.Multiline = $true
        $t.ScrollBars = "Vertical"
        $t.BackColor = [System.Drawing.Color]::FromArgb(30, 35, 55)
        $t.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
        $t.Font = New-Object System.Drawing.Font("Consolas", 8.5)
        $dlg.Controls.Add($t)
        return $t
    }
    & $mkLbl "Email subject template:" 12 8
    $txtTplSubject = & $mkBox $script:NotificationTemplates['EmailSubject'] 12 26 680 24
    & $mkLbl "Email body template:" 12 56
    $txtTplBody = & $mkBox $script:NotificationTemplates['EmailBody'] 12 74 680 118
    & $mkLbl "Slack template:" 12 198
    $txtTplSlack = & $mkBox $script:NotificationTemplates['Slack'] 12 216 680 66
    & $mkLbl "Teams template:" 12 288
    $txtTplTeams = & $mkBox $script:NotificationTemplates['Teams'] 12 306 680 66
    & $mkLbl "Discord template:" 12 378
    $txtTplDiscord = & $mkBox $script:NotificationTemplates['Discord'] 12 396 680 66
    $btnTplDefaults = New-Btn "Restore Defaults" 12 478 140 28 $clrBorder $clrText
    $dlg.Controls.Add($btnTplDefaults)
    $btnTplDefaults.Add_Click({
        $def = Get-DefaultNotificationTemplates
        $txtTplSubject.Text = [string]$def.EmailSubject
        $txtTplBody.Text    = [string]$def.EmailBody
        $txtTplSlack.Text   = [string]$def.Slack
        $txtTplTeams.Text   = [string]$def.Teams
        $txtTplDiscord.Text = [string]$def.Discord
    })
    $btnTplCancel = New-Object System.Windows.Forms.Button
    $btnTplCancel.Text = "Cancel"
    $btnTplCancel.Location = New-Object System.Drawing.Point(494, 478)
    $btnTplCancel.Size = New-Object System.Drawing.Size(94, 28)
    $btnTplCancel.BackColor = [System.Drawing.Color]::FromArgb(45, 52, 80)
    $btnTplCancel.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $btnTplCancel.FlatStyle = "Flat"
    $btnTplCancel.FlatAppearance.BorderSize = 0
    $btnTplCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.CancelButton = $btnTplCancel
    $dlg.Controls.Add($btnTplCancel)
    $btnTplSave = New-Object System.Windows.Forms.Button
    $btnTplSave.Text = "Save Templates"
    $btnTplSave.Location = New-Object System.Drawing.Point(596, 478)
    $btnTplSave.Size = New-Object System.Drawing.Size(96, 28)
    $btnTplSave.BackColor = [System.Drawing.Color]::FromArgb(0, 200, 160)
    $btnTplSave.ForeColor = [System.Drawing.Color]::FromArgb(15, 17, 26)
    $btnTplSave.FlatStyle = "Flat"
    $btnTplSave.FlatAppearance.BorderSize = 0
    $btnTplSave.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.AcceptButton = $btnTplSave
    $dlg.Controls.Add($btnTplSave)
    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $script:NotificationTemplates = @{
        EmailSubject = $txtTplSubject.Text
        EmailBody    = $txtTplBody.Text
        Slack        = $txtTplSlack.Text
        Teams        = $txtTplTeams.Text
        Discord      = $txtTplDiscord.Text
    }
    try { Save-Config } catch { }
})

$script:btnEmailTest.Add_Click({
    try {
        $testSettings = Get-VaultSettingsFromUI
        $testCfg = Get-NotificationSettings -Config $testSettings
        if ([string]::IsNullOrWhiteSpace([string]$testCfg.EmailTo) -or [string]::IsNullOrWhiteSpace([string]$testCfg.EmailSmtpServer)) {
            Show-MessageBox ("Enter SMTP server and recipient email address first.") "Test Email" | Out-Null
            return
        }
        $testCfg['EmailEnabled'] = $true
        $res = Send-SecureVaultAlert -Config $testCfg -Severity "Info" -Title "SecureVault test email" -Message "This is a test notification from SecureVault Backup Tool." -Force -NoWebhook
        if ($res.EmailSent) {
            Show-MessageBox ("Test email sent to " + [string]$testCfg.EmailTo + ".") "Test Email" | Out-Null
        } else {
            Show-MessageBox ("Test email failed - check the activity log and SMTP settings.`n`n" + [string]$res.Reason) "Test Email" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        }
    } catch {
        Write-Log "Test email error: $_" "ERR"
        Show-MessageBox ("Test email error:`n" + $_.Exception.Message) "Test Email" | Out-Null
    }
})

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
    $catchUp = if ($script:chkCatchUp) { [bool]$script:chkCatchUp.Checked } else { $true }
    $acOnly = if ($script:chkACPower) { [bool]$script:chkACPower.Checked } else { $false }
    $requireNet = if ($script:chkRequireNetwork) { [bool]$script:chkRequireNetwork.Checked } else { $false }
    Save-Config
    try {
        Register-BackupTask -IntervalDays $days -RunTime $timeStr -CatchUp $catchUp -ACOnly $acOnly -RequireNetwork $requireNet
        Update-ScheduleList
        $schedWarnText = ""
        if ($script:lblSchedWarnings -and $script:lblSchedWarnings.Text -notmatch '^No schedule conflicts') {
            $schedWarnText = "`n`nSchedule warnings:`n$($script:lblSchedWarnings.Text)"
        }
        Show-MessageBox (
            "Schedule added!`n`nInterval: $($cmbInt.SelectedItem)  at $timeStr`nConditions: catch-up=$(if($catchUp){'on'}else{'off'}), AC-only=$(if($acOnly){'on'}else{'off'}), network-required=$(if($requireNet){'on'}else{'off'})$schedWarnText`n`nThe vault will open silently, back up, then lock - no action needed.",
            "Schedule Added") | Out-Null
    } catch {
        $errMsg = $_.Exception.Message
        if ($errMsg -match 'Access is denied|denied|0x80070005|not authorized|requires elevation') {
            $errMsg += "`n`nAdministrator rights are required to register a scheduled task.`nStart the app with Launch_SecureVault.bat (least privilege + privileged helper) or enable privilege separation, then try again."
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
        Start-BackupTask -TaskName $name
        Write-Log "Triggered schedule '$name' manually." "OK"
        Start-Sleep -Seconds 2
        Update-ScheduleList
    } catch {
        Show-MessageBox ("Could not trigger task:`n$_", "Error") | Out-Null
    }
})

# ── Refresh ────────────────────────────────────────────────────────────────────
$btnRefreshSched.Add_Click({ Update-ScheduleList })

# ADV-10: apply catch-up / AC-power / network conditions to existing schedules
$btnApplySched.Add_Click({
    $tasks = @(Get-AllBackupTasks)
    if ($tasks.Count -eq 0) {
        Show-MessageBox ("No schedules configured.") "Apply Conditions" | Out-Null
        return
    }
    $catchUp = if ($script:chkCatchUp) { [bool]$script:chkCatchUp.Checked } else { $true }
    $acOnly = if ($script:chkACPower) { [bool]$script:chkACPower.Checked } else { $false }
    $requireNet = if ($script:chkRequireNetwork) { [bool]$script:chkRequireNetwork.Checked } else { $false }
    $okCount = 0
    $failed = New-Object System.Collections.Generic.List[string]
    foreach ($t in $tasks) {
        try {
            Update-BackupTaskConditions -TaskName $t.TaskName -CatchUp $catchUp -ACOnly $acOnly -RequireNetwork $requireNet
            $okCount++
        } catch {
            $failed.Add("$($t.TaskName): $($_.Exception.Message)") | Out-Null
        }
    }
    try { Save-Config } catch { }
    Update-ScheduleList
    if ($failed.Count -gt 0) {
        Show-MessageBox (
            "Applied conditions to $okCount schedule(s).`n`nFailed:`n - " + ($failed.ToArray() -join "`n - "),
            "Apply Conditions",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
    } else {
        Show-MessageBox (
            "Applied catch-up, AC-power and network conditions to $okCount schedule(s).",
            "Apply Conditions",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
    }
})

# ─── Section 6: Pre/Post Scripts ─────────────────────────────────────────────
$pnlScripts = New-Object System.Windows.Forms.Panel
$pnlScripts.Location  = New-Object System.Drawing.Point(10, 2164)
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
$pnl321.Location  = New-Object System.Drawing.Point(10, 2254)
$pnl321.Size      = New-Object System.Drawing.Size(790, 110)
$pnl321.BackColor = $clrPanel
$scrollPanel.Controls.Add($pnl321)
$pnl321.Controls.Add((New-Label "⑦ 3-2-1 BACKUP STATUS" 12 8 400 22 $clrAccent 10 Bold))
$script:lbl321_1 = New-Label "" 12 32 760 18 $clrGreen 8.5
$script:lbl321_2 = New-Label "" 12 52 760 18 $clrMuted 8.5
$script:lbl321_3 = New-Label "" 12 70 760 18 $clrOrange 8.5
$script:lbl321_4 = New-Label "" 12 88 760 16 $clrMuted 7.5
$pnl321.Controls.Add($script:lbl321_1)
$pnl321.Controls.Add($script:lbl321_2)
$pnl321.Controls.Add($script:lbl321_3)
$pnl321.Controls.Add($script:lbl321_4)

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
        try {
            $offSummary = Get-OffsiteStatusSummary -Options (Get-OffsiteOptionsFromCurrentContext)
            $script:lbl321_3.Text = $offSummary.PanelText
            if ($offSummary.Level -eq 'ok') { $script:lbl321_3.ForeColor = $clrGreen }
            elseif ($offSummary.Level -eq 'error') { $script:lbl321_3.ForeColor = $clrAccent2 }
            else { $script:lbl321_3.ForeColor = $clrOrange }
            if ($script:lbl321_4) {
                $script:lbl321_4.Text = $offSummary.DetailText
                if ($offSummary.Level -eq 'ok') { $script:lbl321_4.ForeColor = $clrMuted }
                elseif ($offSummary.Level -eq 'error') { $script:lbl321_4.ForeColor = $clrAccent2 }
                else { $script:lbl321_4.ForeColor = $clrOrange }
            }
        } catch { }
    } catch { }
}
$script:txtSecondary.Add_TextChanged({ Update-321Status })

# ─── Section 8: Tamper-Evident Audit Log (ADV-07) ────────────────────────────
$pnlAudit = New-Object System.Windows.Forms.Panel
$pnlAudit.Location  = New-Object System.Drawing.Point(10, 2374)
$pnlAudit.Size      = New-Object System.Drawing.Size(790, 108)
$pnlAudit.BackColor = $clrPanel
$scrollPanel.Controls.Add($pnlAudit)
$pnlAudit.Controls.Add((New-Label "⑧ TAMPER-EVIDENT AUDIT LOG" 12 8 400 22 $clrAccent 10 Bold))
$script:lblAuditStatus = New-Label "Audit: loading..." 12 32 490 42 $clrMuted 8.5
$script:lblAuditStatus.AutoEllipsis = $true
$pnlAudit.Controls.Add($script:lblAuditStatus)
$script:auditTip = New-Object System.Windows.Forms.ToolTip
$script:auditTip.AutoPopDelay = 18000
$script:auditTip.InitialDelay = 250
$script:auditTip.ReshowDelay = 100
$script:auditTip.ShowAlways = $true
$btnVerifyAudit = New-Btn "Verify Audit Log" 512 34 132 30 $clrBorder $clrAccent
$btnExportAudit = New-Btn "Export Audit Log" 652 34 126 30 $clrBorder $clrText
$pnlAudit.Controls.Add($btnVerifyAudit)
$pnlAudit.Controls.Add($btnExportAudit)
$pnlAudit.Controls.Add((New-Label "Append-only JSONL log with SHA-256 hash chain and head anchor; create, open, backup, lock, resize, restore, alert, verify and repair events are recorded." 12 84 760 16 $clrMuted 7.5))

$btnVerifyAudit.Add_Click({
    try {
        $res = Test-AuditLog
        Update-AuditStatus
        if ($res.Valid -and $res.Exists) {
            Write-Log "Audit log verified: $($res.Message)" "OK"
            $anchorTxt = if ($res.AnchorChecked) { "verified" } else { "not present" }
            $msg = "Audit log VERIFIED.`n`n$($res.Message)`nEntries: $($res.EntryCount)`nLast sequence: $($res.LastSeq)`nHead anchor: $anchorTxt`n`nLog: $($res.LogPath)`nHead: $($res.HeadPath)"
            Show-MessageBox ($msg) "Audit Log Verified" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        } elseif ($res.Valid) {
            Show-MessageBox ("No audit log exists yet.`n`nVault actions (create, open, backup, lock, resize, restore, alert, verify) will create it automatically.`n`nExpected location: $($res.LogPath)") "Audit Log Empty" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        } else {
            Write-Log "Audit log verification FAILED: $($res.Error)" "ERR"
            $msg = "Audit log verification FAILED.`n`n$($res.Error)`n`nEntries found: $($res.EntryCount)`nBroken at: $($res.BrokenAt)`nAnchor checked: $($res.AnchorChecked)`nAnchor mismatch: $($res.AnchorMismatch)`n`nLog: $($res.LogPath)`nHead: $($res.HeadPath)`n`nThe log may have been edited, truncated or deleted. New audit writes are refused until this is reviewed."
            Show-MessageBox ($msg) "Audit Log Verification FAILED" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        }
    } catch {
        Write-Log "Audit log verification error: $_" "ERR"
        Show-MessageBox ("Audit log verification error:`n$_") "Audit Log Error" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    }
})

$btnExportAudit.Add_Click({
    try {
        $dlg = New-Object System.Windows.Forms.SaveFileDialog
        $dlg.Title = "Export Audit Log"
        $dlg.FileName = "SecureVault_Audit_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"
        $dlg.Filter = "CSV file (*.csv)|*.csv|JSON file (*.json)|*.json|JSON Lines (*.jsonl)|*.jsonl"
        $dlg.FilterIndex = 1
        $dlg.AddExtension = $true
        if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $ext = [System.IO.Path]::GetExtension($dlg.FileName).ToLowerInvariant()
        $fmt = if ($ext -eq '.json') { 'Json' } elseif ($ext -eq '.jsonl') { 'Jsonl' } else { 'Csv' }
        $res = Export-AuditLog -Destination $dlg.FileName -Format $fmt
        if ($res.Success) {
            Write-Log $res.Message "OK"
            $chainTxt = if ($res.VerificationValid) { "Audit chain: VALID" } else { "Audit chain: VERIFICATION FAILED" }
            Show-MessageBox ("$($res.Message)`n$chainTxt") "Audit Log Exported" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        } else {
            Write-Log "Audit export failed: $($res.Message)" "ERR"
            Show-MessageBox ($res.Message) "Audit Export Failed" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        }
    } catch {
        Write-Log "Audit export error: $_" "ERR"
        Show-MessageBox ("Audit export error:`n$_") "Audit Export Error" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    } finally {
        try { Update-AuditStatus } catch { }
    }
})

# ─── Section 9: Action Buttons ────────────────────────────────────────────────
$pnlActions = New-Object System.Windows.Forms.Panel
$pnlActions.Location  = New-Object System.Drawing.Point(10, 2490)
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

# Second row: Report + Secure Delete + Integrity tools
$btnReport   = New-Btn "HTML/PDF Report" 10 42 150 30 $clrBorder $clrText
$btnSecDel   = New-Btn "Secure Delete" 168 42 150 30 $clrBorder $clrAccent2
$btnVerify   = New-Btn "Verify Vault"  326 42 130 30 $clrBorder $clrAccent
$btnDrill    = New-Btn "Restore Drill" 464 42 130 30 $clrBorder $clrAccent
$btnRepair   = New-Btn "Repair Vault"  602 42 156 30 $clrBorder $clrAccent2
$pnlActions.Controls.Add($btnReport)
$pnlActions.Controls.Add($btnSecDel)
$pnlActions.Controls.Add($btnVerify)
$pnlActions.Controls.Add($btnDrill)
$pnlActions.Controls.Add($btnRepair)

# ─── Section 10: Progress Bar ─────────────────────────────────────────────────
$script:lblProgress = New-Label "Backing up..." 10 2578 400 18 $clrAccent 8
$script:lblProgress.Visible = $false
$scrollPanel.Controls.Add($script:lblProgress)

$script:ProgressBar = New-Object System.Windows.Forms.ProgressBar
$script:ProgressBar.Location  = New-Object System.Drawing.Point(10, 2600)
$script:ProgressBar.Size      = New-Object System.Drawing.Size(786, 16)
$script:ProgressBar.Style     = "Continuous"
$script:ProgressBar.ForeColor = $clrAccent
$script:ProgressBar.BackColor = $clrInput
$script:ProgressBar.Visible   = $false
$scrollPanel.Controls.Add($script:ProgressBar)

# ─── Section 11: Activity Log ─────────────────────────────────────────────────
$scrollPanel.Controls.Add((New-Label "  ACTIVITY LOG" 10 2628 200 18 $clrMuted 8 Bold))

$script:LogBox = New-Object System.Windows.Forms.RichTextBox
$script:LogBox.Location    = New-Object System.Drawing.Point(10, 2648)
$script:LogBox.Size        = New-Object System.Drawing.Size(786, 110)
$script:LogBox.BackColor   = [System.Drawing.Color]::FromArgb(10, 12, 20)
$script:LogBox.ForeColor   = $clrAccent
$script:LogBox.Font        = New-Object System.Drawing.Font("Consolas", 8)
$script:LogBox.ReadOnly    = $true
$script:LogBox.BorderStyle = "FixedSingle"
$script:LogBox.ScrollBars  = "Vertical"
$scrollPanel.Controls.Add($script:LogBox)

# ─── Section 12: Backup History ───────────────────────────────────────────────
$scrollPanel.Controls.Add((New-Label "  BACKUP HISTORY  (last 25 runs)" 10 2770 400 18 $clrMuted 8 Bold))

$script:lvHistory = New-Object System.Windows.Forms.ListView
$script:lvHistory.Location      = New-Object System.Drawing.Point(10, 2790)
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
        $eDtl  = if ($props.Match('Details').Count)  { "$($entry.Details)" }  else { '' }
        if ($eDtl) { $eDest = if ($eDest) { "$eDest — $eDtl" } else { $eDtl } }
        $item  = New-Object System.Windows.Forms.ListViewItem($eDate)
        $item.SubItems.Add($eStat) | Out-Null
        $item.SubItems.Add($eFils) | Out-Null
        $item.SubItems.Add($eDur)  | Out-Null
        $item.SubItems.Add($eDest) | Out-Null
        $item.ForeColor = if ($eStat -match 'FAIL|ERR|ABORT|WARN|ALERT') { $clrAccent2 } else { $clrGreen }
        $script:lvHistory.Items.Add($item) | Out-Null
    }
}

# ─── Status bar ───────────────────────────────────────────────────────────────
# ADV-08: Protection Health Dashboard (top of the scroll area)
# Shift every existing section down to make room for the health panel.
$healthPanelOffset = 310
foreach ($ctrl in @($scrollPanel.Controls)) {
    $ctrl.Location = New-Object System.Drawing.Point($ctrl.Location.X, ($ctrl.Location.Y + $healthPanelOffset))
}

$pnlHealth = New-Object System.Windows.Forms.Panel
$pnlHealth.Location  = New-Object System.Drawing.Point(10, 10)
$pnlHealth.Size      = New-Object System.Drawing.Size(790, 300)
$pnlHealth.BackColor = $clrPanel
$scrollPanel.Controls.Add($pnlHealth)

$pnlHealth.Controls.Add((New-Label "PROTECTION HEALTH" 12 6 300 22 $clrAccent 10 Bold))
$btnHealthRefresh = New-Btn "Refresh" 690 5 88 24 $clrBorder $clrText
$btnHealthRefresh.Font = New-Object System.Drawing.Font("Segoe UI", 8)
$pnlHealth.Controls.Add($btnHealthRefresh)
$btnHealthRefresh.Add_Click({
    try {
        $r = Get-ProtectionHealthReport
        Update-HealthDashboard -Report $r
        if ($script:lblStatus) {
            $script:lblStatus.Text = "Protection health refreshed: $($r.OverallStatus) - $($r.OverallSummary)"
            $script:lblStatus.ForeColor = if ($r.OverallLevel -eq 'ok') { $clrGreen } elseif ($r.OverallLevel -eq 'warn') { $clrOrange } else { $clrAccent2 }
        }
    } catch {
        Write-Log "Protection health refresh failed: $_" "WARN"
    }
})

$script:lblHealthOverall = New-Label "Health: loading..." 12 30 760 22 $clrMuted 10 Bold
$script:lblHealthOverall.AutoEllipsis = $true
$pnlHealth.Controls.Add($script:lblHealthOverall)

$script:lblHealthLive = New-Label "" 12 56 760 18 $clrText 8.5
$script:lblHealthLive.AutoEllipsis = $true
$pnlHealth.Controls.Add($script:lblHealthLive)

$script:lblHealthTimeline = New-Label "" 12 76 760 18 $clrMuted 8
$script:lblHealthTimeline.AutoEllipsis = $true
$pnlHealth.Controls.Add($script:lblHealthTimeline)

$script:lblHealthFlags = New-Label "" 12 96 760 18 $clrMuted 8
$script:lblHealthFlags.AutoEllipsis = $true
$pnlHealth.Controls.Add($script:lblHealthFlags)

$script:lvHealthLayers = New-Object System.Windows.Forms.ListView
$script:lvHealthLayers.Location      = New-Object System.Drawing.Point(12, 122)
$script:lvHealthLayers.Size          = New-Object System.Drawing.Size(764, 166)
$script:lvHealthLayers.BackColor     = $clrInput
$script:lvHealthLayers.ForeColor     = $clrText
$script:lvHealthLayers.Font          = New-Object System.Drawing.Font("Segoe UI", 8)
$script:lvHealthLayers.BorderStyle   = "FixedSingle"
$script:lvHealthLayers.View          = "Details"
$script:lvHealthLayers.FullRowSelect = $true
$script:lvHealthLayers.GridLines     = $false
$script:lvHealthLayers.HeaderStyle   = "Nonclickable"
$script:lvHealthLayers.ShowItemToolTips = $true
foreach ($col in @(
    @("Layer",       175),
    @("Status",       92),
    @("Detail / exact failure reason", 485)
)) {
    $c = New-Object System.Windows.Forms.ColumnHeader
    $c.Text = $col[0]; $c.Width = $col[1]
    $script:lvHealthLayers.Columns.Add($c) | Out-Null
}
$pnlHealth.Controls.Add($script:lvHealthLayers)

$script:healthTip = New-Object System.Windows.Forms.ToolTip
$script:healthTip.AutoPopDelay = 24000
$script:healthTip.InitialDelay = 200
$script:healthTip.ReshowDelay = 80
$script:healthTip.ShowAlways = $true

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
foreach ($cardPanel in @($pnlHealth, $pnlVault, $pnlEnc, $pnlSrc, $pnlProtect, $pnlOffsite, $pnlSched, $pnlNotify, $pnlScripts, $pnl321, $pnlAudit)) {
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
                $null = Save-VaultPassword -PlainPassword $script:txtPassword.Text
                $null = Set-VaultPasswordChangedAt

                # Force recovery key export - vault is inaccessible without it if password is lost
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
                        Write-Log "WARNING: Recovery key NOT exported - vault may be unrecoverable if password is lost!" "WARN"
                    }
                }

                # ADV-05: recovery-key verification test during setup
                $rkSetup = Test-VaultRecoveryKey -DriveLetter $letter
                if ($rkSetup.Ok) {
                    Write-Log ("Recovery key verification PASSED during setup: " + $rkSetup.Message) "OK"
                } else {
                    Write-Log ("Recovery key verification FAILED during setup: " + $rkSetup.Message) "ERR"
                    Show-MessageBox (
                        "Recovery-key verification failed during setup:`n`n" + $rkSetup.Message +
                        "`n`nThe vault is open. Use Verify Recovery Key in Protection Layers after fixing the protector so you have a working recovery key.") `
                        "Recovery Key Verification Failed" ([System.Windows.Forms.MessageBoxButtons]::OK) ([System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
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

        if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
            try {
                $createAuditResult = if ($encryptionFailed) { "WARN" } else { "OK" }
                $encLabel = if ($script:chkEncrypt.Checked) { if ($encryptionFailed) { "BitLocker FAILED" } else { "BitLocker enabled" } } else { "encryption not requested" }
                Write-AuditEvent -Event "Create" -Result $createAuditResult `
                    -Details "Vault created: $vhdPath (${sizeMB} MB, drive ${letter}:, label '$label', $encLabel)" | Out-Null
            } catch { }
        }

        Save-Config   # remember this vault for next session
        Update-PasswordAgeStatus
        Start-AutoLockTimer
        Update-Dashboard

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
        if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
            try { Write-AuditEvent -Event "Create" -Result "FAIL" -Details "Vault creation failed for ${vhdPath}: $($_.Exception.Message)" | Out-Null } catch { }
        }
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
            if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                try { Write-AuditEvent -Event "Alert" -Result "ALERT" -Details ("Pre-open canary anomaly detected: " + ($canaryIssues -join "; ")) | Out-Null } catch { }
            }
            $msg = "RANSOMWARE ALERT — canary file anomaly detected:`n`n" +
                   ($canaryIssues -join "`n") +
                   "`n`n⚠ This may indicate ransomware activity in your backup sources." +
                   "`n`nAbort backup to protect the vault, or continue anyway (RISKY)?"
            $ca = Show-MessageBox ($msg, "Canary Alert",
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Stop)
            if ($ca -eq [System.Windows.Forms.DialogResult]::Yes) {
                if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                    try { Write-AuditEvent -Event "Backup" -Result "ABORT" -Details "Backup aborted before vault open: canary anomaly detected" | Out-Null } catch { }
                }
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
            if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                try { Write-AuditEvent -Event "Alert" -Result "ALERT" -Details ("Pre-open source change anomaly detected: " + $srcChangeAlert) | Out-Null } catch { }
            }
            Write-Log $srcChangeAlert "WARN"
            $sa = Show-MessageBox (
                "$srcChangeAlert`n`nThe vault has NOT been opened.`n`nAbort backup to protect the vault, or continue anyway (RISKY)?",
                "Source Change Alert",
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Stop)
            if ($sa -eq [System.Windows.Forms.DialogResult]::Yes) {
                if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                    try { Write-AuditEvent -Event "Backup" -Result "ABORT" -Details "Backup aborted before vault open: source change anomaly detected" | Out-Null } catch { }
                }
                Write-Log "Backup ABORTED by user before vault was opened (source change alert)." "WARN"
                $script:lblStatus.Text      = "Backup ABORTED — source change alert (vault stays closed)"
                $script:lblStatus.ForeColor = $clrAccent2
                return
            }
        }

        $script:lblStatus.Text = "Mounting and backing up..."
        $drvTest           = "${letter}:\"
        $wasAlreadyMounted = Test-Path $drvTest
        $wasDiskAttached   = $false
        if (-not $wasAlreadyMounted) {
            $wasDiskAttached = ((Test-VaultDiskAttached -VhdPath $vhdPath) -eq $true)
        }

        if (-not $wasAlreadyMounted) {
            if ($wasDiskAttached) {
                # Vault disk is already attached (often BitLocker-locked). The VHD file
                # is in use by Windows, so the offline hash check cannot read it safely.
                Write-Log "Vault disk is already attached to Windows — skipping offline hash check (file in use)." "INFO"
            } elseif (-not (Test-VhdHash -VhdPath $vhdPath)) {
                # ── Hash check BEFORE mounting — file is offline, readable, not locked ──
                if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                    try { Write-AuditEvent -Event "Alert" -Result "ALERT" -Details "Offline VHD hash mismatch before opening vault for backup: $vhdPath" | Out-Null } catch { }
                }
                $ans = Show-MessageBox "VHD INTEGRITY ALERT: The vault file hash does not match the stored baseline.`n`nThe vault may have been tampered with while offline.`n`nProceed anyway (RISKY) or abort?" "Integrity Violation" ([System.Windows.Forms.MessageBoxButtons]::YesNo) ([System.Windows.Forms.MessageBoxIcon]::Stop)
                if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) {
                    if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                        try { Write-AuditEvent -Event "Backup" -Result "ABORT" -Details "Backup aborted by user: offline VHD hash mismatch for $vhdPath" | Out-Null } catch { }
                    }
                    return
                }
            }
            # Mount-VaultVHD is idempotent: it skips attach/assign when already done
            # and accepts a locked BitLocker volume that has its drive letter assigned.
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
            if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                try { Write-AuditEvent -Event "Open" -Result "ABORT" -Details "Unlock cancelled or failed for $vhdPath (drive ${letter}:); vault remains locked" | Out-Null } catch { }
            }
            $script:lblStatus.Text      = "Unlock cancelled — vault remains locked."
            $script:lblStatus.ForeColor = $clrAccent2
            return
        }

        $script:VaultVhdPath     = $vhdPath
        $script:VaultMountLetter = $letter
        if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
            try { Write-AuditEvent -Event "Open" -Result "OK" -Details "Vault opened for backup: $vhdPath (drive ${letter}:)" | Out-Null } catch { }
        }
        Start-AutoLockTimer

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

        $gfsEnabledUi = if ($script:chkGfs) { [bool]$script:chkGfs.Checked } else { $false }
        $gfsDailyUi = if ($script:numGfsDaily) { [int]$script:numGfsDaily.Value } else { 7 }
        $gfsWeeklyUi = if ($script:numGfsWeekly) { [int]$script:numGfsWeekly.Value } else { 4 }
        $gfsMonthlyUi = if ($script:numGfsMonthly) { [int]$script:numGfsMonthly.Value } else { 12 }
        $gfsYearlyUi = if ($script:numGfsYearly) { [int]$script:numGfsYearly.Value } else { 3 }
        $bandwidthLimitUi = if (Get-Command Get-BandwidthLimitFromUI -ErrorAction SilentlyContinue) { [int](Get-BandwidthLimitFromUI) } else { 0 }
        $dest = Start-VaultBackup -SourcePaths $sources -VaultDrive $letter `
                    -KeepCount ([int]$script:numKeep.Value) `
                    -Incremental $script:chkIncremental.Checked `
                    -ExcludePatterns $excludes `
                    -SourceExcludePatterns $sourceExcludes `
                    -GfsEnabled $gfsEnabledUi -GfsDaily $gfsDailyUi -GfsWeekly $gfsWeeklyUi `
                    -GfsMonthly $gfsMonthlyUi -GfsYearly $gfsYearlyUi `
                    -BandwidthLimitKBps $bandwidthLimitUi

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
        Start-AutoLockTimer
        Update-PasswordAgeStatus
        Show-PasswordRotationReminder

        $script:lblStatus.Text      = "Backup done! Vault still OPEN on ${letter}:\"
        $script:lblStatus.ForeColor = $clrOrange
        Show-MessageBox (
            "Backup complete!`nFiles copied to: $dest`n`n⚠ Click LOCK VAULT to protect your backup now.",
            "Backup Complete") | Out-Null
    }
    catch {
        if ($script:MonitorBackupPaused) {
            $pauseReason = if ($script:MonitorPauseReason) { $script:MonitorPauseReason } else { [string]$_ }
            if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                try { Write-AuditEvent -Event "Backup" -Result "ABORT" -Details "Backup paused/aborted by ransomware monitor for ${vhdPath}: $pauseReason" | Out-Null } catch { }
            }
            Write-Log "Backup PAUSED/ABORTED by ransomware monitor: $pauseReason" "ERR"
            $script:lblStatus.Text = "Backup PAUSED - suspicious ransomware activity detected"
            $script:lblStatus.ForeColor = $clrAccent2
            Show-MessageBox (
                "BACKUP PAUSED — ransomware monitor detected suspicious activity:`n`n$pauseReason`n`n" +
                "The active backup was stopped. Review your source folders, then lock the vault (LOCK VAULT) as soon as practical.",
                "Ransomware Monitor Alert",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Stop) | Out-Null
        } else {
            if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                try { Write-AuditEvent -Event "Backup" -Result "FAIL" -Details "Backup failed for ${vhdPath}: $($_.Exception.Message)" | Out-Null } catch { }
            }
            Write-Log "ERROR: $_" "ERR"
            Show-MessageBox ("Backup error:`n$_", "Error") | Out-Null
        }
    }
    finally {
        # Re-arm WORM deny-delete as soon as the backup run ends (if enabled and the vault is still mounted)
        if ($script:chkWorm.Checked -and (Test-Path -LiteralPath "${letter}:\")) {
            try { $null = Set-VaultWormProtection -DriveLetter $letter -Enable $true } catch { }
        }
        $btnOpenBack.Enabled = $true
        $script:BackupInProgress = $false
        try { Update-Dashboard } catch { }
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
        $offsiteOpts = $null
        try { $offsiteOpts = Get-OffsiteOptionsFromCurrentContext } catch { $offsiteOpts = $null }

        $bandwidthLimitLock = if (Get-Command Get-BandwidthLimitFromUI -ErrorAction SilentlyContinue) { [int](Get-BandwidthLimitFromUI) } else { 0 }
        $lockRes = Lock-VaultVHD -VhdPath $vhdPath -DriveLetter $driveLetter `
                    -ApplyReadOnly ([bool]$script:chkReadOnly.Checked) `
                    -ApplyVSS ([bool]$script:chkVSS.Checked) `
                    -SecondaryPath $secPath `
                    -ApplyWorm ([bool]$script:chkWorm.Checked) `
                    -OffsiteOptions $offsiteOpts `
                    -BandwidthLimitKBps $bandwidthLimitLock

        try { Update-OffsiteUiFromEvent } catch { }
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
        if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
            try { Write-AuditEvent -Event "Lock" -Result "FAIL" -Details "Lock failed for ${vhdPath}: $($_.Exception.Message)" | Out-Null } catch { }
        }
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
        $wasDiskAttached   = $false
        if (-not $wasAlreadyMounted) {
            $wasDiskAttached = ((Test-VaultDiskAttached -VhdPath $vhdPath) -eq $true)
        }

        if (-not $wasAlreadyMounted) {
            if ($wasDiskAttached) {
                Write-Log "Vault disk is already attached to Windows — skipping offline hash check (file in use)." "INFO"
            } elseif (-not (Test-VhdHash -VhdPath $vhdPath)) {
                # ── Hash check BEFORE mounting — file is offline, readable, not locked ──
                if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                    try { Write-AuditEvent -Event "Alert" -Result "ALERT" -Details "Offline VHD hash mismatch before opening vault: $vhdPath" | Out-Null } catch { }
                }
                $ans = Show-MessageBox "VHD INTEGRITY ALERT: The vault file hash does not match the stored baseline.`n`nThe vault may have been tampered with while offline.`n`nProceed anyway (RISKY) or abort?" "Integrity Violation" ([System.Windows.Forms.MessageBoxButtons]::YesNo) ([System.Windows.Forms.MessageBoxIcon]::Stop)
                if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) {
                    if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                        try { Write-AuditEvent -Event "Open" -Result "ABORT" -Details "Vault open aborted by user: offline VHD hash mismatch for $vhdPath" | Out-Null } catch { }
                    }
                    return
                }
            }
            # Mount-VaultVHD is idempotent: it skips attach/assign when already done
            # and accepts a locked BitLocker volume that has its drive letter assigned.
            Mount-VaultVHD -VhdPath $vhdPath -DriveLetter $letter
        } else {
            Write-Log "Drive ${letter}:\ already mounted — skipping hash check (file in use)." "INFO"
        }

        # Unlock BitLocker if needed
        $unlocked = Unlock-VaultBitLocker -DriveLetter $letter
        if (-not $unlocked) {
            if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                try { Write-AuditEvent -Event "Open" -Result "ABORT" -Details "Unlock cancelled or failed for $vhdPath (drive ${letter}:); vault remains locked" | Out-Null } catch { }
            }
            $script:lblStatus.Text      = "Unlock cancelled — vault remains locked."
            $script:lblStatus.ForeColor = $clrAccent2
            return
        }

        $script:VaultVhdPath     = $vhdPath
        $script:VaultMountLetter = $letter
        if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
            try { Write-AuditEvent -Event "Open" -Result "OK" -Details "Vault opened for restore/browse: $vhdPath (drive ${letter}:)" | Out-Null } catch { }
        }
        Start-AutoLockTimer
        Update-PasswordAgeStatus
        $script:lblStatus.Text      = "Vault OPEN on ${letter}:\ - remember to LOCK after restoring!"
        $script:lblStatus.ForeColor = $clrOrange
        try { Update-Dashboard } catch { }

        Start-Process "explorer.exe" -ArgumentList "${letter}:\"
        Show-PasswordRotationReminder
        Show-MessageBox (
            "Vault mounted at ${letter}:\`nExplorer opened.`n`n⚠ LOCK the vault again when done!",
            "Vault Open") | Out-Null
    }
    catch {
        if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
            try { Write-AuditEvent -Event "Open" -Result "FAIL" -Details "Vault open failed for ${vhdPath}: $($_.Exception.Message)" | Out-Null } catch { }
        }
        Write-Log "ERROR: $_" "ERR"
        Show-MessageBox ("Error opening vault:`n$_", "Error") | Out-Null
    }
    finally {
        try { Update-Dashboard } catch { }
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
    try { Update-Dashboard } catch { }
})

# ─── RESTORE FILES ───────────────────────────────────────────────────────────
$btnRestore.Add_Click({
    if (-not $script:VaultMountLetter) {
        Show-MessageBox (
            "Open the vault first (OPEN VAULT button), then click Restore to browse backup snapshots.",
            "Vault Not Open") | Out-Null; return
    }
    Show-RestoreDialog -VaultDrive $script:VaultMountLetter
    try { Update-Dashboard } catch { }
})

# ─── HTML REPORT ─────────────────────────────────────────────────────────────
$btnReport.Add_Click({
    $cfgNow = $null
    try { $cfgNow = Get-NotificationSettings -Config (Get-VaultSettingsFromUI) } catch { $cfgNow = $null }
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = "Export Backup Report"
    $dlg.Size            = New-Object System.Drawing.Size(390, 210)
    $dlg.StartPosition   = "CenterScreen"
    $dlg.BackColor       = [System.Drawing.Color]::FromArgb(25, 29, 45)
    $dlg.ForeColor       = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $dlg.FormBorderStyle = "FixedDialog"
    $dlg.MaximizeBox     = $false
    $dlg.MinimizeBox     = $false
    $dlg.TopMost         = $true
    $lblFmt = New-Object System.Windows.Forms.Label
    $lblFmt.Text = "Report format:"
    $lblFmt.Location = New-Object System.Drawing.Point(18, 22)
    $lblFmt.Size = New-Object System.Drawing.Size(100, 18)
    $dlg.Controls.Add($lblFmt)
    $cmbFmt = New-Object System.Windows.Forms.ComboBox
    $cmbFmt.Location = New-Object System.Drawing.Point(126, 18)
    $cmbFmt.Size = New-Object System.Drawing.Size(150, 24)
    $cmbFmt.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbFmt.BackColor = [System.Drawing.Color]::FromArgb(30, 35, 55)
    $cmbFmt.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $cmbFmt.Items.Add("HTML") | Out-Null
    $cmbFmt.Items.Add("PDF") | Out-Null
    $cmbFmt.Items.Add("HTML + PDF") | Out-Null
    $fmtIdx = 0
    if ($cfgNow -and $cfgNow.ReportFormat -eq "PDF") { $fmtIdx = 1 }
    elseif ($cfgNow -and $cfgNow.ReportFormat -eq "Both") { $fmtIdx = 2 }
    $cmbFmt.SelectedIndex = $fmtIdx
    $dlg.Controls.Add($cmbFmt)
    $chkTrend = New-Object System.Windows.Forms.CheckBox
    $chkTrend.Text = "Include backup trend summary (size, duration, changed files, warnings)"
    $chkTrend.Location = New-Object System.Drawing.Point(18, 58)
    $chkTrend.Size = New-Object System.Drawing.Size(350, 22)
    $chkTrend.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $chkTrend.Checked = if ($cfgNow) { [bool]$cfgNow.ReportIncludeTrendSummary } else { $true }
    $dlg.Controls.Add($chkTrend)
    $lblInfo = New-Object System.Windows.Forms.Label
    $lblInfo.Text = "PDF export is built in and requires no external tools."
    $lblInfo.Location = New-Object System.Drawing.Point(18, 86)
    $lblInfo.Size = New-Object System.Drawing.Size(350, 18)
    $lblInfo.ForeColor = [System.Drawing.Color]::FromArgb(110, 120, 155)
    $dlg.Controls.Add($lblInfo)
    $btnRepCancel = New-Object System.Windows.Forms.Button
    $btnRepCancel.Text = "Cancel"
    $btnRepCancel.Location = New-Object System.Drawing.Point(186, 126)
    $btnRepCancel.Size = New-Object System.Drawing.Size(84, 28)
    $btnRepCancel.BackColor = [System.Drawing.Color]::FromArgb(45, 52, 80)
    $btnRepCancel.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $btnRepCancel.FlatStyle = "Flat"; $btnRepCancel.FlatAppearance.BorderSize = 0
    $btnRepCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.CancelButton = $btnRepCancel
    $dlg.Controls.Add($btnRepCancel)
    $btnRepOk = New-Object System.Windows.Forms.Button
    $btnRepOk.Text = "Choose Folder..."
    $btnRepOk.Location = New-Object System.Drawing.Point(276, 126)
    $btnRepOk.Size = New-Object System.Drawing.Size(98, 28)
    $btnRepOk.BackColor = [System.Drawing.Color]::FromArgb(0, 200, 160)
    $btnRepOk.ForeColor = [System.Drawing.Color]::FromArgb(15, 17, 26)
    $btnRepOk.FlatStyle = "Flat"; $btnRepOk.FlatAppearance.BorderSize = 0
    $btnRepOk.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.AcceptButton = $btnRepOk
    $dlg.Controls.Add($btnRepOk)
    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $fmtChoice = switch ($cmbFmt.SelectedIndex) { 1 { "PDF" } 2 { "Both" } default { "HTML" } }
    $includeTrend = [bool]$chkTrend.Checked
    $fdlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $fdlg.Description = "Select folder to save the report"
    if ($fdlg.ShowDialog() -eq "OK") {
        $files = @(New-BackupReport -SaveTo $fdlg.SelectedPath -Format $fmtChoice -IncludeTrend $includeTrend)
        Show-MessageBox (
            "Report generated:`n" + ($files -join "`n"), "Report Ready") | Out-Null
    }
})

# ─── VERIFY VAULT INTEGRITY ──────────────────────────────────────────────────
$btnVerify.Add_Click({
    if (-not $script:VaultMountLetter) {
        Show-MessageBox (
            "Open the vault first (OPEN VAULT button), then click Verify Vault.`n`nVerification compares every file in Backup_Current with its SHA-256 manifest and checks the manifest hash chain.",
            "Vault Not Open") | Out-Null; return
    }
    $drv = $script:VaultMountLetter
    $script:lblStatus.Text = "Verifying vault integrity..."
    try {
        $res = Invoke-VaultVerification -VaultDrive $drv -Origin "Manual"
        if ($res.Verified) {
            $script:lblStatus.Text      = "Vault integrity VERIFIED — $($res.Total) files OK"
            $script:lblStatus.ForeColor = $clrGreen
            Show-MessageBox (
                "Vault integrity verification PASSED.`n`nFiles verified: $($res.Total)`nManifest chain: $($res.ChainMessage)`nDuration: $($res.Duration)s",
                "Integrity Verified",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        } else {
            $script:lblStatus.Text      = "Vault integrity FAILED — see log or use Repair Vault"
            $script:lblStatus.ForeColor = $clrAccent2
            $lines = New-Object System.Collections.Generic.List[string]
            $lines.Add("Vault integrity verification FAILED.") | Out-Null
            $lines.Add("") | Out-Null
            $lines.Add($res.Message) | Out-Null
            if (@($res.Missing).Count -gt 0)  { $lines.Add("Missing: "  + ((@($res.Missing)  | Select-Object -First 5) -join ", ")) | Out-Null }
            if (@($res.Modified).Count -gt 0) { $lines.Add("Modified: " + ((@($res.Modified) | Select-Object -First 5) -join ", ")) | Out-Null }
            if (@($res.Extra).Count -gt 0)    { $lines.Add("Extra: "    + ((@($res.Extra)    | Select-Object -First 5) -join ", ")) | Out-Null }
            $lines.Add("") | Out-Null
            $lines.Add("Use Repair Vault to restore the .vhd from the secondary copy or a VSS snapshot, or inspect the vault contents before continuing.") | Out-Null
            Show-MessageBox (($lines -join "`n"), "Integrity Failed",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        }
        Update-Dashboard
    } catch {
        Write-Log "Integrity verification error: $_" "ERR"
        $script:lblStatus.Text = "Integrity verification error — see log"
        Show-MessageBox ("Integrity verification error:`n$_", "Error") | Out-Null
    }
})

# ─── GUIDED RESTORE DRILL ────────────────────────────────────────────────────
$btnDrill.Add_Click({
    if (-not $script:VaultMountLetter) {
        Show-MessageBox (
            "Open the vault first (OPEN VAULT button), then run a Restore Drill.",
            "Vault Not Open") | Out-Null; return
    }
    $ans = Show-MessageBox (
        "Run a guided restore drill?`n`nSecureVault will restore up to 5 sample files from Backup_Current to a temporary folder, verify each file's SHA-256 hash against the integrity manifest, remove the temporary files, and record the result in backup history.",
        "Restore Drill",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }

    $script:lblStatus.Text = "Running restore drill..."
    try {
        $res = Start-RestoreDrill -VaultDrive $script:VaultMountLetter -SampleCount 5
        if ($res.Passed) {
            $script:lblStatus.Text      = "Restore drill PASSED — $($res.VerifiedCount)/$($res.Checked) files verified"
            $script:lblStatus.ForeColor = $clrGreen
            Show-MessageBox (
                "Restore drill PASSED.`n`n$($res.Details)`nDuration: $($res.Duration)s`n`nBackup files are readable and match the integrity manifest.",
                "Restore Drill Passed",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        } else {
            $script:lblStatus.Text      = "Restore drill FAILED — see log"
            $script:lblStatus.ForeColor = $clrAccent2
            Show-MessageBox (
                "Restore drill FAILED.`n`n$($res.Details)`n`nRun Verify Vault for a full integrity check or use Repair Vault if the vault is damaged.",
                "Restore Drill Failed",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        }
        Update-Dashboard
    } catch {
        Write-Log "Restore drill error: $_" "ERR"
        $script:lblStatus.Text = "Restore drill error — see log"
        Show-MessageBox ("Restore drill error:`n$_", "Error") | Out-Null
    }
})

# ─── REPAIR VAULT FROM SECONDARY COPY / VSS SNAPSHOT ─────────────────────────
$btnRepair.Add_Click({
    $vhdPath = if ($script:VaultVhdPath) { $script:VaultVhdPath } else { $script:txtVhdPath.Text.Trim() }
    if ([string]::IsNullOrWhiteSpace($vhdPath)) {
        Show-MessageBox ("No vault path specified.", "No Vault") | Out-Null; return
    }
    if (-not (Test-Path -LiteralPath $vhdPath)) {
        Show-MessageBox ("Vault file not found:`n$vhdPath", "Not Found") | Out-Null; return
    }
    $letter = if ($script:cmbLetter.SelectedItem) { $script:cmbLetter.SelectedItem.ToString() } else { "" }
    $isOpen = ($script:VaultMountLetter -ne $null) -or
              ($letter -and (Test-Path -LiteralPath "${letter}:\")) -or
              ((Test-VaultDiskAttached -VhdPath $vhdPath) -eq $true)
    if ($isOpen) {
        Show-MessageBox (
            "The vault is currently open or attached.`n`nClick LOCK VAULT first so the .vhd is offline, then run Repair Vault.",
            "Vault Open") | Out-Null; return
    }

    $cands = @(Get-VaultRepairCandidates -VhdPath $vhdPath -SecondaryPath $script:txtSecondary.Text.Trim())
    if ($cands.Count -eq 0) {
        Show-MessageBox (
            "No repair source found.`n`nConfigure a secondary copy path in Section ④ (the vault .vhd copy must exist there) or make sure a VSS snapshot exists, then try again.",
            "No Repair Source",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null; return
    }

    $rd = New-Object System.Windows.Forms.Form
    $rd.Text = "Repair Vault — Choose Source"
    $rd.ClientSize = New-Object System.Drawing.Size(760, 320)
    $rd.StartPosition = "CenterScreen"
    $rd.BackColor = [System.Drawing.Color]::FromArgb(15, 17, 26)
    $rd.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $rd.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $rd.FormBorderStyle = "FixedDialog"
    $rd.MaximizeBox = $false; $rd.MinimizeBox = $false

    $lblRD = New-Object System.Windows.Forms.Label
    $lblRD.Text = "Select a backup copy of the vault .vhd to restore from. The damaged file is preserved beside it as *.damaged_<timestamp>."
    $lblRD.Location = New-Object System.Drawing.Point(12, 12); $lblRD.Size = New-Object System.Drawing.Size(736, 36)
    $lblRD.ForeColor = [System.Drawing.Color]::FromArgb(110, 120, 155)
    $rd.Controls.Add($lblRD)

    $lbRD = New-Object System.Windows.Forms.ListBox
    $lbRD.Location = New-Object System.Drawing.Point(12, 52); $lbRD.Size = New-Object System.Drawing.Size(736, 206)
    $lbRD.BackColor = [System.Drawing.Color]::FromArgb(25, 29, 45); $lbRD.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $lbRD.Font = New-Object System.Drawing.Font("Consolas", 8)
    foreach ($c in $cands) {
        $ts = ""
        try { $ts = ([datetime]$c.Timestamp).ToString('yyyy-MM-dd HH:mm') } catch { $ts = [string]$c.Timestamp }
        $mb = [Math]::Round(([double]$c.Size / 1MB), 1)
        $lbRD.Items.Add("$($c.SourceType)  |  $ts  |  $mb MB  |  $($c.Path)") | Out-Null
    }
    $lbRD.SelectedIndex = 0
    $rd.Controls.Add($lbRD)

    $btnRDOk = New-Object System.Windows.Forms.Button
    $btnRDOk.Text = "Repair from Selected"; $btnRDOk.Location = New-Object System.Drawing.Point(470, 274); $btnRDOk.Size = New-Object System.Drawing.Size(170, 32)
    $btnRDOk.BackColor = [System.Drawing.Color]::FromArgb(0, 200, 160); $btnRDOk.ForeColor = [System.Drawing.Color]::FromArgb(15, 17, 26)
    $btnRDOk.FlatStyle = "Flat"; $btnRDOk.FlatAppearance.BorderSize = 0
    $btnRDOk.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $rd.AcceptButton = $btnRDOk; $rd.Controls.Add($btnRDOk)

    $btnRDCx = New-Object System.Windows.Forms.Button
    $btnRDCx.Text = "Cancel"; $btnRDCx.Location = New-Object System.Drawing.Point(650, 274); $btnRDCx.Size = New-Object System.Drawing.Size(98, 32)
    $btnRDCx.BackColor = [System.Drawing.Color]::FromArgb(45, 52, 80); $btnRDCx.ForeColor = [System.Drawing.Color]::FromArgb(220, 225, 240)
    $btnRDCx.FlatStyle = "Flat"; $btnRDCx.FlatAppearance.BorderSize = 0
    $btnRDCx.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $rd.CancelButton = $btnRDCx; $rd.Controls.Add($btnRDCx)

    if ($rd.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) {
        $rd.Dispose(); return
    }
    $selIdx = $lbRD.SelectedIndex
    $rd.Dispose()
    if ($selIdx -lt 0 -or $selIdx -ge $cands.Count) { return }
    $chosen = $cands[$selIdx]

    $confirm = Show-MessageBox (
        "Repair the vault file from this source?`n`nSource: $($chosen.SourceType)`n$($chosen.Path)`n`nThe current vault file will be copied to *.damaged_<timestamp> first, then replaced by the chosen copy. The vault must be locked and offline (it is).",
        "Confirm Vault Repair",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Warning)
    if ($confirm -ne [System.Windows.Forms.DialogResult]::Yes) { return }

    $script:lblStatus.Text = "Repairing vault..."
    $repairRes = Restore-VaultFromCandidate -VhdPath $vhdPath -CandidatePath $chosen.Path
    if ($repairRes.Success) {
        $script:lblStatus.Text      = "Vault repaired from $($chosen.SourceType) — open and verify"
        $script:lblStatus.ForeColor = $clrOrange
        Update-Dashboard
        Show-MessageBox (
            "Vault repaired successfully.`n`n$($repairRes.Message)`n`nNext: open the vault and run Verify Vault / Restore Drill to confirm it is healthy.",
            "Vault Repaired",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
    } else {
        $script:lblStatus.Text      = "Vault repair failed — see log"
        $script:lblStatus.ForeColor = $clrAccent2
        Show-MessageBox ("Repair failed:`n`n$($repairRes.Message)", "Repair Failed",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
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
    Update-VaultSelector
    Update-HistoryList
    Update-Dashboard
    Update-ScheduleList
    Update-321Status
    Update-AuditStatus
    Restart-RansomwareMonitor
    Write-Log "Profile '$name' created — configure vault path and sources." "OK"
})

$script:cmbProfile.Add_SelectedIndexChanged({
    $selected = $script:cmbProfile.SelectedItem
    if ($selected -and $selected -ne $script:CurrentProfile) {
        Save-Config   # save current profile before switching
        Set-ProfileContext -NewProfile ([string]$selected)
        Load-Config
        Save-Profile -ProfileName ([string]$selected)   # remember as the active profile
        Update-VaultSelector
        Update-HistoryList
        Update-Dashboard
        Update-ScheduleList
        Update-321Status
        Update-AuditStatus
        Restart-RansomwareMonitor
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
Update-AuditStatus
Update-HistoryList
Update-Dashboard
if (-not $AutoBackup) {
    try { $null = Invoke-StartupMissedBackupCatchUp } catch { Write-Log "Startup missed-backup check failed: $_" "WARN" }
    try { $null = Invoke-StartupDeadManSwitchCheck } catch { Write-Log "Startup dead-man's-switch check failed: $_" "WARN" }
}
Register-UsbWatcher
if (-not $AutoBackup) {
    Restart-RansomwareMonitor
    Update-RansomwareMonitorOptions
}
Write-Log "SecureVault Backup Tool started. (Complex To Easy — developed by Aarif Rashid)"
Write-Log "Version v$($script:AppVersion) (build $($script:AppBuildDate)) | Privilege separation: $(if (Test-UsePrivilegeHelper) { 'ON (least privilege helper)' } else { 'off' })"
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
            if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                try { Write-AuditEvent -Event "Backup" -Result "FAIL" -Details "Auto-backup aborted: config not found at $($script:ConfigPath)" | Out-Null } catch { }
            }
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

        # ADV-04: resolve the vault targeted by this scheduled run and scope
        # history/hash/password/baseline files to it.
        $rootCfg = $cfg
        $hasVaultsProp = ($rootCfg.PSObject.Properties.Match('Vaults')).Count -gt 0
        $rawVaults = @()
        if ($hasVaultsProp -and $null -ne $rootCfg.Vaults) {
            $rawVaults = @($rootCfg.Vaults | Where-Object { $null -ne $_ })
        }
        $isLegacyConfig = ($rawVaults.Count -eq 0)
        if ($isLegacyConfig) {
            $allVaults = @(Get-NormalizedVaultList -RawVaults $null -LegacyConfig $rootCfg)
        } else {
            $allVaults = @(Get-NormalizedVaultList -RawVaults $rawVaults)
        }
        $selVault = $null
        $reqId = [string]$VaultId
        $reqName = [string]$VaultName
        if (-not [string]::IsNullOrWhiteSpace($reqId)) {
            # Stable id is authoritative: a renamed vault keeps working, a
            # removed vault must fail even if another vault reuses its name.
            foreach ($vv in $allVaults) {
                if ([string](Get-VaultEntryField $vv 'Id' '') -eq $reqId) { $selVault = $vv; break }
            }
        } elseif (-not [string]::IsNullOrWhiteSpace($reqName)) {
            foreach ($vv in $allVaults) {
                if ([string](Get-VaultEntryField $vv 'Name' '') -ieq $reqName) { $selVault = $vv; break }
            }
        }
        if ($null -eq $selVault) {
            if (-not [string]::IsNullOrWhiteSpace($reqId) -or -not [string]::IsNullOrWhiteSpace($reqName)) {
                $wantLabel = if ($reqId -and $reqName) { "$reqName ($reqId)" } elseif ($reqId) { $reqId } else { $reqName }
                if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                    try { Write-AuditEvent -Event "Backup" -Result "FAIL" -Details "Auto-backup aborted: vault '$wantLabel' was not found in profile '$($script:CurrentProfile)'" | Out-Null } catch { }
                }
                Write-Log "AUTO-BACKUP ABORTED - vault '$wantLabel' was not found in profile '$($script:CurrentProfile)'." "ERR"
                exit 1
            }
            # Legacy tasks without vault args always bind the primary vault.
            foreach ($vv in $allVaults) {
                if ([string](Get-VaultEntryField $vv 'Id' '') -eq 'primary') { $selVault = $vv; break }
            }
        }
        if ($null -eq $selVault) {
            if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                try { Write-AuditEvent -Event "Backup" -Result "FAIL" -Details "Auto-backup aborted: target vault is not configured for profile '$($script:CurrentProfile)'" | Out-Null } catch { }
            }
            Write-Log "AUTO-BACKUP ABORTED - target vault is not configured for profile '$($script:CurrentProfile)'." "ERR"
            exit 1
        }
        $selVaultId = [string](Get-VaultEntryField $selVault 'Id' 'primary')
        $selVaultName = [string](Get-VaultEntryField $selVault 'Name' 'Main Vault')
        $script:ProfileVaults = @($allVaults)
        $script:SelectedVaultId = $selVaultId
        $script:SelectedVaultName = $selVaultName
        $script:LegacyVaultConfig = $isLegacyConfig
        Update-VaultStoragePaths -Legacy:$isLegacyConfig
        $cfg = Merge-VaultIntoConfig -Config $rootCfg -Entry $selVault
        Write-Log "AUTO-BACKUP vault: $selVaultName ($selVaultId)  |  Legacy storage: $isLegacyConfig"

        $vhdPath    = $cfg.VhdPath
        if ([string]::IsNullOrWhiteSpace([string]$vhdPath)) {
            if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                try { Write-AuditEvent -Event "Backup" -Result "FAIL" -Details "Auto-backup aborted: vault '$selVaultName' has no VHD path configured" | Out-Null } catch { }
            }
            Write-Log "AUTO-BACKUP ABORTED - vault '$selVaultName' has no VHD path configured." "ERR"
            exit 1
        }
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
        $verifyAfterBackup = $false
        if (($cfg.PSObject.Properties.Match('VerifyAfterBackup')).Count -gt 0) {
            $verifyAfterBackup = [bool]$cfg.VerifyAfterBackup
        }
        $verifyFailed = $false
        $dest = ""
        # ADV-10: GFS retention and bandwidth throttling from saved config
        $gfsEnabled = $false
        $gfsDaily = 7
        $gfsWeekly = 4
        $gfsMonthly = 12
        $gfsYearly = 3
        if (($cfg.PSObject.Properties.Match('GfsEnabled')).Count -gt 0) { $gfsEnabled = [bool]$cfg.GfsEnabled }
        if (($cfg.PSObject.Properties.Match('GfsDaily')).Count -gt 0 -and "$($cfg.GfsDaily)" -match '^\d+$') { $gfsDaily = [Math]::Min([Math]::Max([int]$cfg.GfsDaily, 0), 365) }
        if (($cfg.PSObject.Properties.Match('GfsWeekly')).Count -gt 0 -and "$($cfg.GfsWeekly)" -match '^\d+$') { $gfsWeekly = [Math]::Min([Math]::Max([int]$cfg.GfsWeekly, 0), 104) }
        if (($cfg.PSObject.Properties.Match('GfsMonthly')).Count -gt 0 -and "$($cfg.GfsMonthly)" -match '^\d+$') { $gfsMonthly = [Math]::Min([Math]::Max([int]$cfg.GfsMonthly, 0), 120) }
        if (($cfg.PSObject.Properties.Match('GfsYearly')).Count -gt 0 -and "$($cfg.GfsYearly)" -match '^\d+$') { $gfsYearly = [Math]::Min([Math]::Max([int]$cfg.GfsYearly, 0), 50) }
        $bandwidthLimit = Get-BandwidthLimitFromConfig $cfg

        # ADV-10: honor AC-power and network conditions even for manual/catch-up starts
        $runOnAcOnly = $false
        $requireNetwork = $false
        if (($cfg.PSObject.Properties.Match('RunOnACPowerOnly')).Count -gt 0) { $runOnAcOnly = [bool]$cfg.RunOnACPowerOnly }
        if (($cfg.PSObject.Properties.Match('RequireNetwork')).Count -gt 0) { $requireNetwork = [bool]$cfg.RequireNetwork }
        if ($runOnAcOnly -or $requireNetwork) {
            $condCheck = Test-RuntimeBackupConditions -RequireACPower $runOnAcOnly -RequireNetwork $requireNetwork
            if (-not $condCheck.Met) {
                Write-Log "AUTO-BACKUP SKIPPED - $($condCheck.Reason)." "WARN"
                if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                    try { Write-AuditEvent -Event "Backup" -Result "WARN" -Details ("Auto-backup skipped: " + $condCheck.Reason) | Out-Null } catch { }
                }
                exit 0
            }
        }

        Write-Log "Vault: $vhdPath  Drive: ${letter}:  Sources: $($sources.Count)"

        # ── Pre-open source checks ──────────────────────────────────────────
        # Run BEFORE the vault is mounted or unlocked so ransomware-modified
        # sources can never touch the vault while it is open.
        $canaryIssues = Test-CanaryFiles -SourcePaths $sources
        if ($canaryIssues.Count -gt 0) {
            if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                try {
                    Write-AuditEvent -Event "Alert" -Result "ALERT" -Details ("Auto-backup pre-open canary anomaly detected: " + ($canaryIssues -join "; ")) | Out-Null
                    Write-AuditEvent -Event "Backup" -Result "ABORT" -Details "Auto-backup aborted before vault open: canary anomaly detected" | Out-Null
                } catch { }
            }
            foreach ($ci in $canaryIssues) { Write-Log "CANARY ALERT: $ci" "ERR" }
            Write-Log "AUTO-BACKUP ABORTED — canary alert before vault open (vault stays closed)." "ERR"
            Write-EventNotification "SecureVault AUTO-BACKUP ABORTED:`n$($canaryIssues -join '; ')" "Error"
            $null = Send-SecureVaultAlert -Config $cfg -Severity "Critical" -Title "Auto-backup aborted (canary alert)" -Message ("SecureVault auto-backup ABORTED: canary alert (vault not opened): " + ($canaryIssues -join '; '))
            exit 2
        }
        if ($sources.Count -gt 0) {
            $srcChangeAlert = Test-SourceChangeAnomaly -SourcePaths $sources `
                                -ExcludePatterns $excludes `
                                -SourceExcludePatterns $sourceExcludes
            if ($srcChangeAlert) {
                if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                    try {
                        Write-AuditEvent -Event "Alert" -Result "ALERT" -Details ("Auto-backup pre-open source change anomaly detected: " + $srcChangeAlert) | Out-Null
                        Write-AuditEvent -Event "Backup" -Result "ABORT" -Details "Auto-backup aborted before vault open: source change anomaly detected" | Out-Null
                    } catch { }
                }
                Write-Log $srcChangeAlert "ERR"
                Write-Log "AUTO-BACKUP ABORTED — source change alert before vault open (vault stays closed)." "ERR"
                Write-EventNotification "SecureVault AUTO-BACKUP ABORTED — source change alert:`n$srcChangeAlert" "Error"
                $null = Send-SecureVaultAlert -Config $cfg -Severity "Critical" -Title "Auto-backup aborted (source change alert)" -Message "SecureVault auto-backup ABORTED: source change alert (vault not opened): $srcChangeAlert"
                exit 4
            }
        }

        # ── Continuous ransomware monitor (ADV-03) for this scheduled run ──
        $monEnabled = $true
        $monDefender = $false
        $monProcessPolicy = $false
        $monAllowed = @('explorer.exe', 'powershell.exe', 'pwsh.exe')
        $monThreshold = 20
        $monWindow = 10
        if (($cfg.PSObject.Properties.Match('MonitorEnabled')).Count -gt 0) { $monEnabled = [bool]$cfg.MonitorEnabled }
        if (($cfg.PSObject.Properties.Match('MonitorDefenderScan')).Count -gt 0) { $monDefender = [bool]$cfg.MonitorDefenderScan }
        if (($cfg.PSObject.Properties.Match('MonitorProcessPolicy')).Count -gt 0) { $monProcessPolicy = [bool]$cfg.MonitorProcessPolicy }
        if (($cfg.PSObject.Properties.Match('MonitorAllowedProcesses')).Count -gt 0) {
            $monAllowedRaw = [string]$cfg.MonitorAllowedProcesses
            if (-not [string]::IsNullOrWhiteSpace($monAllowedRaw)) {
                $monAllowed = @(ConvertTo-MonitorProcessList -Text $monAllowedRaw)
            }
        }
        if (($cfg.PSObject.Properties.Match('MonitorBurstThreshold')).Count -gt 0 -and [int]$cfg.MonitorBurstThreshold -gt 0) {
            $monThreshold = [int]$cfg.MonitorBurstThreshold
        }
        if (($cfg.PSObject.Properties.Match('MonitorBurstWindowSeconds')).Count -gt 0 -and [int]$cfg.MonitorBurstWindowSeconds -gt 0) {
            $monWindow = [int]$cfg.MonitorBurstWindowSeconds
        }
        Start-RansomwareMonitor -SourcePaths $sources -ExcludePatterns $excludes `
            -SourceExcludePatterns $sourceExcludes -Options @{
                Enabled = $monEnabled
                DefenderScan = $monDefender
                ProcessPolicy = $monProcessPolicy
                AllowedProcesses = $monAllowed
                BurstThreshold = $monThreshold
                BurstWindowSeconds = $monWindow
            }

        # ── Hash check BEFORE mounting — file is offline, readable, not locked ──
        $drvTest           = "${letter}:\"
        $wasAlreadyMounted = Test-Path $drvTest
        $wasDiskAttached   = $false
        if (-not $wasAlreadyMounted) {
            $wasDiskAttached = ((Test-VaultDiskAttached -VhdPath $vhdPath) -eq $true)
        }
        if (-not $wasAlreadyMounted) {
            if ($wasDiskAttached) {
                Write-Log "Vault disk is already attached to Windows — skipping offline hash check (file in use)." "INFO"
            } elseif (-not (Test-VhdHash -VhdPath $vhdPath)) {
                if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                    try {
                        Write-AuditEvent -Event "Alert" -Result "ALERT" -Details "Auto-backup offline VHD hash mismatch: $vhdPath" | Out-Null
                        Write-AuditEvent -Event "Backup" -Result "ABORT" -Details "Auto-backup aborted: offline VHD hash mismatch for $vhdPath (possible tampering)" | Out-Null
                    } catch { }
                }
                Write-Log "AUTO-BACKUP ABORTED — VHD integrity check FAILED. Hash mismatch detected; vault may have been tampered with." "ERR"
                Write-EventNotification "SecureVault AUTO-BACKUP ABORTED: VHD hash mismatch — possible tampering detected." "Error"
                $null = Send-SecureVaultAlert -Config $cfg -Severity "Critical" -Title "Auto-backup aborted (VHD integrity check failed)" -Message "SecureVault auto-backup ABORTED: VHD hash mismatch - possible tampering detected."
                exit 10
            }
            # Mount-VaultVHD is idempotent and accepts a locked BitLocker volume
            # that already has its drive letter assigned.
            Mount-VaultVHD -VhdPath $vhdPath -DriveLetter $letter
        } else {
            Write-Log "Drive ${letter}:\ already mounted — skipping hash check (file in use)." "INFO"
        }

        # Unlock BitLocker silently using saved DPAPI password
        try {
            $vol = $null
            try { $vol = Get-VaultBitLockerVolumeState -MountPoint "${letter}:" } catch { $vol = $null }
            if ($vol -and $vol.LockStatus -eq "Locked") {
                $savedPwd = Load-VaultPassword
                if ($savedPwd) {
                    $unlockRes = Invoke-VaultBitLockerUnlock -DriveLetter $letter -Password $savedPwd
                    if (-not $unlockRes.Success) { throw $unlockRes.Error }
                    if (-not (Wait-VaultDrivePath -DriveLetter $letter -TimeoutSeconds 20)) {
                        throw "BitLocker unlocked but drive ${letter}:\ did not become accessible."
                    }
                    Write-Log "BitLocker unlocked (auto-backup)." "OK"
                } else {
                    if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                        try { Write-AuditEvent -Event "Open" -Result "FAIL" -Details "Auto-backup unlock failed for ${vhdPath}: vault is BitLocker-locked but no saved password was found" | Out-Null } catch { }
                    }
                    Write-Log "ERROR: Vault is BitLocker-locked but no saved password found. Run GUI once to save password." "ERR"
                    exit 1
                }
            }
        } catch {
            if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                try { Write-AuditEvent -Event "Open" -Result "FAIL" -Details "Auto-backup BitLocker unlock failed for ${vhdPath}: $($_.Exception.Message)" | Out-Null } catch { }
            }
            Write-Log "BitLocker unlock failed in auto-backup: $_" "ERR"
            exit 1
        }

        # Never continue into backup against an inaccessible (still locked) volume
        if (-not (Test-Path -LiteralPath "${letter}:\")) {
            throw "Vault drive ${letter}:\ is not accessible after mount/unlock. BitLocker may still be locked."
        }
        $script:VaultMountLetter = $letter
        if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
            try { Write-AuditEvent -Event "Open" -Result "OK" -Details "Vault opened for scheduled backup: $vhdPath (drive ${letter}:)" | Out-Null } catch { }
        }

        # Lift WORM deny-delete while the vault is mounted for this backup (mirror/prune need delete rights)
        try { $null = Set-VaultWormProtection -DriveLetter $letter -Enable $false } catch { Write-Log "Could not lift WORM mode: $_" "WARN" }

        # Space check
        if ($sources.Count -gt 0 -and -not (Test-VaultSpace -DriveLetter $letter -SourcePaths $sources -ExcludePatterns $excludes -SourceExcludePatterns $sourceExcludes)) {
            if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                try { Write-AuditEvent -Event "Backup" -Result "ABORT" -Details "Auto-backup aborted: insufficient space in vault $vhdPath" | Out-Null } catch { }
            }
            Write-Log "AUTO-BACKUP ABORTED — insufficient space in vault." "ERR"
            Write-EventNotification "SecureVault AUTO-BACKUP ABORTED: insufficient vault space." "Error"
            $null = Send-SecureVaultAlert -Config $cfg -Severity "Critical" -Title "Auto-backup aborted (insufficient space)" -Message "SecureVault auto-backup ABORTED: insufficient vault space."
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
                        -SourceExcludePatterns $sourceExcludes `
                        -GfsEnabled $gfsEnabled -GfsDaily $gfsDaily -GfsWeekly $gfsWeekly `
                        -GfsMonthly $gfsMonthly -GfsYearly $gfsYearly `
                        -BandwidthLimitKBps $bandwidthLimit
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
            if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                try { Write-AuditEvent -Event "Backup" -Result "WARN" -Details "Scheduled backup completed with no sources configured" | Out-Null } catch { }
            }
            Write-Log "No sources configured — skipping file copy." "WARN"
        }

        # ── Optional scheduled full-vault integrity scrub ───────────────────
        if ($verifyAfterBackup -and (Test-Path -LiteralPath "${letter}:\Backup_Current")) {
            $vRes = Invoke-VaultVerification -VaultDrive $letter -Origin "Scheduled"
            if (-not $vRes.Verified) {
                $verifyFailed = $true
                $vMsg = "Vault integrity verification FAILED: $($vRes.Message)"
                Write-Log $vMsg "ERR"
                Write-EventNotification "SecureVault AUTO-BACKUP integrity alert: $vMsg" "Error"
                $null = Send-SecureVaultAlert -Config $cfg -Severity "Critical" -Title "Integrity verification failed" -Message "SecureVault integrity verification FAILED: $($vRes.Message)"
            }
        }

        # Do not overwrite a known-good secondary copy with a vault that just failed
        # integrity verification — keep the last good copy available for repair.
        $secondaryToUpdate = [string]$secPath
        if ($verifyFailed -and -not [string]::IsNullOrWhiteSpace($secondaryToUpdate)) {
            Write-Log "Integrity failed — keeping existing secondary copy unchanged for repair." "WARN"
            $secondaryToUpdate = ""
        }
        $offsiteToUpdate = $null
        if (-not $verifyFailed) { $offsiteToUpdate = Get-OffsiteOptionsFromSettings $cfg }
        $lockRes = Lock-VaultVHD -VhdPath $vhdPath -DriveLetter $letter `
                    -ApplyReadOnly ([bool]$cfg.ChkReadOnly) `
                    -ApplyVSS ([bool]$cfg.ChkVSS) `
                    -SecondaryPath $secondaryToUpdate `
                    -ApplyWorm ([bool]$cfg.ChkWorm) `
                    -OffsiteOptions $offsiteToUpdate `
                    -BandwidthLimitKBps $bandwidthLimit
        $lockWarnings = @($lockRes.Warnings)
        foreach ($lw in $lockWarnings) { Write-Log "PROTECTION WARNING: $lw" "WARN" }

        if ($verifyFailed) {
            Write-Log "AUTO-BACKUP finished with INTEGRITY FAILURE — vault locked; review integrity alert." "WARN"
        } else {
            $doneLevel = if ($lockWarnings.Count -gt 0) { "WARN" } else { "OK" }
            Write-Log "AUTO-BACKUP finished successfully." $doneLevel
        }
        $eventMsg = "SecureVault AUTO-BACKUP completed.`nVault: $vhdPath`nDestination: $dest"
        if ($verifyFailed) { $eventMsg += "`nIntegrity verification FAILED — see log." }
        if ($lockWarnings.Count -gt 0) { $eventMsg += "`nProtection warnings: " + ($lockWarnings -join '; ') }
        Write-EventNotification $eventMsg $(if ($verifyFailed) { "Warning" } else { "Information" })
        $completionSeverity = if ($verifyFailed -or $lockWarnings.Count -gt 0) { "Warning" } else { "Info" }
        $completionMsg = if ($verifyFailed) { "SecureVault auto-backup completed but integrity verification FAILED" } elseif ($lockWarnings.Count -gt 0) { "SecureVault auto-backup completed with protection warnings: " + ($lockWarnings -join '; ') } else { "SecureVault auto-backup completed: $dest" }
        $null = Send-SecureVaultAlert -Config $cfg -Severity $completionSeverity -Title "Auto-backup completed" -Message $completionMsg
        try {
            $notifySettings = Get-NotificationSettings -Config $cfg
            if ([bool]$notifySettings.DeadManSwitchEnabled) {
                $null = Invoke-DeadMansSwitchCheck -ThresholdDays ([int]$notifySettings.DeadManSwitchDays) -Enabled $true -Config $cfg
            }
        } catch { Write-Log "Dead-man's-switch check failed: $_" "WARN" }
    } catch {
        $autoErr = $_.Exception.Message
        $monitorPause = [bool]$script:MonitorBackupPaused
        $monitorReason = if ($script:MonitorPauseReason) { [string]$script:MonitorPauseReason } else { $autoErr }
        if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
            try {
                $autoAuditResult = if ($monitorPause) { "ABORT" } else { "FAIL" }
                $autoAuditDetails = if ($monitorPause) { "Auto-backup paused/aborted by ransomware monitor: $monitorReason" } else { "Auto-backup failed: $autoErr" }
                if ($vhdPath) { $autoAuditDetails += " (vault: $vhdPath)" }
                Write-AuditEvent -Event "Backup" -Result $autoAuditResult -Details $autoAuditDetails | Out-Null
            } catch { }
        }
        if ($monitorPause) {
            Write-Log "AUTO-BACKUP PAUSED/ABORTED by ransomware monitor: $monitorReason" "ERR"
            $autoErr = "Ransomware monitor paused backup: $monitorReason"
        } else {
            Write-Log "AUTO-BACKUP ERROR: $autoErr" "ERR"
        }
        try {
            if ($cfg -and $letter -and $vhdPath -and ((Test-Path -LiteralPath "${letter}:\") -or ((Test-VaultDiskAttached -VhdPath $vhdPath) -eq $true))) {
                $null = Lock-VaultVHD -VhdPath $vhdPath -DriveLetter $letter -ApplyReadOnly ([bool]$cfg.ChkReadOnly) -ApplyWorm ([bool]$cfg.ChkWorm) -BandwidthLimitKBps $bandwidthLimit
            }
        } catch {
            Write-Log "Could not lock/dismount vault after auto-backup error: $_" "WARN"
        }
        if (-not $monitorPause) {
            Add-BackupHistory -Status "ERR" -Dest "" -FileCount 0 -Duration "0s"
        }
        Write-EventNotification "SecureVault AUTO-BACKUP FAILED: $autoErr" "Error"
        $null = Send-SecureVaultAlert -Config $cfg -Severity "Critical" -Title "Auto-backup failed" -Message "SecureVault auto-backup FAILED: $autoErr"
        try {
            if ($cfg) {
                $notifySettings = Get-NotificationSettings -Config $cfg
                if ([bool]$notifySettings.DeadManSwitchEnabled) {
                    $null = Invoke-DeadMansSwitchCheck -ThresholdDays ([int]$notifySettings.DeadManSwitchDays) -Enabled $true -Config $cfg
                }
            }
        } catch { Write-Log "Dead-man's-switch check failed: $_" "WARN" }
        if ($monitorPause) { exit 5 }
        exit 1
    }
    if ($verifyFailed) { exit 6 }
    exit 0
}

# ─── ADV-05: AUTO-LOCK TIMER ─────────────────────────────────────────────────
$script:AutoLockTimer = New-Object System.Windows.Forms.Timer
$script:AutoLockTimer.Interval = 15000
$script:AutoLockTimer.Add_Tick({
    if (-not $script:VaultMountLetter) { Stop-AutoLockTimer; return }
    $mins = Get-VaultAutoLockMinutes
    if ($mins -le 0) { Stop-AutoLockTimer; return }
    if ($script:BackupInProgress -or $script:LockInProgress) { return }
    if ($null -eq $script:AutoLockOpenedAt) { $script:AutoLockOpenedAt = Get-Date; return }
    $elapsed = ((Get-Date) - $script:AutoLockOpenedAt).TotalMinutes
    if ($elapsed -ge $mins) { $null = Invoke-VaultAutoLock }
})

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

# ADV-08: live protection health summary and layer details in the tray menu
$script:trayHealthDash = New-Object System.Windows.Forms.ToolStripMenuItem("Show Protection Health")
$script:trayHealthDash.Add_Click({ Show-HealthDashboard })
$trayMenu.Items.Add($script:trayHealthDash) | Out-Null

$script:trayRefreshHealth = New-Object System.Windows.Forms.ToolStripMenuItem("Refresh Health")
$script:trayRefreshHealth.Add_Click({
    try {
        $r = Get-ProtectionHealthReport
        Update-HealthDashboard -Report $r
    } catch { }
})
$trayMenu.Items.Add($script:trayRefreshHealth) | Out-Null
$trayMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

$script:trayHealthHeader = New-Object System.Windows.Forms.ToolStripMenuItem("Protection: loading...")
$script:trayHealthHeader.Enabled = $false
$script:trayHealthHeader.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 9, [System.Drawing.FontStyle]::Bold)
$trayMenu.Items.Add($script:trayHealthHeader) | Out-Null

$script:trayHealthSummary = New-Object System.Windows.Forms.ToolStripMenuItem("Health summary loading...")
$script:trayHealthSummary.Enabled = $false
$trayMenu.Items.Add($script:trayHealthSummary) | Out-Null

$script:trayHealthFlags = New-Object System.Windows.Forms.ToolStripMenuItem("Flags: none")
$script:trayHealthFlags.Enabled = $false
$trayMenu.Items.Add($script:trayHealthFlags) | Out-Null

$script:trayHealthDetails = New-Object System.Windows.Forms.ToolStripMenuItem("Layer details")
$trayMenu.Items.Add($script:trayHealthDetails) | Out-Null
$trayMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

# ADV-08: quick actions
$script:trayOpenBack = New-Object System.Windows.Forms.ToolStripMenuItem("Open + Backup")
$script:trayOpenBack.Add_Click({ Show-HealthDashboard; if ($btnOpenBack -and $btnOpenBack.Enabled) { $btnOpenBack.PerformClick() } })
$trayMenu.Items.Add($script:trayOpenBack) | Out-Null

$script:trayOpenOnly = New-Object System.Windows.Forms.ToolStripMenuItem("Open Vault")
$script:trayOpenOnly.Add_Click({ Show-HealthDashboard; if ($btnOpenOnly) { $btnOpenOnly.PerformClick() } })
$trayMenu.Items.Add($script:trayOpenOnly) | Out-Null

$menuLockTray = New-Object System.Windows.Forms.ToolStripMenuItem("Lock Vault Now")
$menuLockTray.Add_Click({ Show-HealthDashboard; if ($btnLock) { $btnLock.PerformClick() } })
$trayMenu.Items.Add($menuLockTray) | Out-Null
$script:trayLock = $menuLockTray

$script:trayVerify = New-Object System.Windows.Forms.ToolStripMenuItem("Verify Vault")
$script:trayVerify.Add_Click({ Show-HealthDashboard; if ($btnVerify) { $btnVerify.PerformClick() } })
$trayMenu.Items.Add($script:trayVerify) | Out-Null

$script:trayRestore = New-Object System.Windows.Forms.ToolStripMenuItem("Restore Files")
$script:trayRestore.Add_Click({ Show-HealthDashboard; if ($btnRestore) { $btnRestore.PerformClick() } })
$trayMenu.Items.Add($script:trayRestore) | Out-Null

$script:trayDrill = New-Object System.Windows.Forms.ToolStripMenuItem("Restore Drill")
$script:trayDrill.Add_Click({ Show-HealthDashboard; if ($btnDrill) { $btnDrill.PerformClick() } })
$trayMenu.Items.Add($script:trayDrill) | Out-Null

$script:trayExportKey = New-Object System.Windows.Forms.ToolStripMenuItem("Export Recovery Key")
$script:trayExportKey.Add_Click({ Show-HealthDashboard; if ($btnExportKey) { $btnExportKey.PerformClick() } })
$trayMenu.Items.Add($script:trayExportKey) | Out-Null
$trayMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

$menuAbout = New-Object System.Windows.Forms.ToolStripMenuItem("About / Updates (v$($script:AppVersion))")
$menuAbout.Add_Click({
    Show-AboutDialog | Out-Null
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

$trayMenu.Add_Opening({
    try { if (Get-Command Update-HealthDashboard -ErrorAction SilentlyContinue) { Update-HealthDashboard } } catch { }
})
try { if (Get-Command Update-HealthDashboard -ErrorAction SilentlyContinue) { Update-HealthDashboard } } catch { }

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
    if ($script:AutoLockTimer) { try { $script:AutoLockTimer.Stop(); $script:AutoLockTimer.Dispose() } catch { } }
    if ($script:trayIcon) { $script:trayIcon.Visible = $false; $script:trayIcon.Dispose() }
    Unregister-UsbWatcher
    Stop-RansomwareMonitor
})

# ─── AUTO-LOCK ON CLOSE ──────────────────────────────────────────────────────
$form.Add_FormClosing({
    $closingArgs = $_   # keep the FormClosingEventArgs — inner catch blocks reuse $_
    if ($script:AutoLockTimer) { try { $script:AutoLockTimer.Stop() } catch { } }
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
        if ($script:VaultMountLetter) { Start-AutoLockTimer }
        return
    }

    if ($r -eq [System.Windows.Forms.DialogResult]::Yes) {
        $vhdPath = if ($script:VaultVhdPath) { $script:VaultVhdPath } else { $script:txtVhdPath.Text.Trim() }
        $secPath = $script:txtSecondary.Text.Trim()
        $offsiteOpts = $null
        try { $offsiteOpts = Get-OffsiteOptionsFromCurrentContext } catch { $offsiteOpts = $null }
        try {
            $bandwidthLimitClose = if (Get-Command Get-BandwidthLimitFromUI -ErrorAction SilentlyContinue) { [int](Get-BandwidthLimitFromUI) } else { 0 }
            $lockRes = Lock-VaultVHD -VhdPath $vhdPath -DriveLetter $script:VaultMountLetter `
                        -ApplyReadOnly ([bool]$script:chkReadOnly.Checked) `
                        -ApplyVSS ([bool]$script:chkVSS.Checked) `
                        -SecondaryPath $secPath `
                        -ApplyWorm ([bool]$script:chkWorm.Checked) `
                        -OffsiteOptions $offsiteOpts `
                        -BandwidthLimitKBps $bandwidthLimitClose
            foreach ($w in @($lockRes.Warnings)) { Write-Log "Auto-lock on close warning: $w" "WARN" }
            Write-Log "Vault auto-locked on program close." "OK"
        } catch {
            $errText = $_.Exception.Message
            if (Get-Command Write-AuditEvent -ErrorAction SilentlyContinue) {
                try { Write-AuditEvent -Event "Lock" -Result "FAIL" -Details "Auto-lock on close failed for ${vhdPath}: $errText" | Out-Null } catch { }
            }
            Write-Log "Auto-lock on close error: $errText" "WARN"
            $closingArgs.Cancel = $true   # keep app open so the vault is not left mounted silently
            if ($script:VaultMountLetter) { Start-AutoLockTimer }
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






