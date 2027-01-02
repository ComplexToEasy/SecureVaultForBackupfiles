#Requires -Version 5.1
<#
.SYNOPSIS
    Narrow, allowlisted privileged helper for SecureVault Backup Tool (ADV-09).
.DESCRIPTION
    Runs as Administrator (or is launched elevated by SecureVaultBackup.ps1) and
    performs only the disk, BitLocker, VSS, file-attribute, CFA, WORM and scheduler
    operations in the allowlist below. A request is read from a JSON file and a
    single JSON response is written back; arbitrary commands or scripts are never
    accepted. Passwords are read from the request and never echoed in responses.
    With -Persistent the helper stays elevated for one GUI session (single UAC
    prompt) and processes only req_<SessionId>_<id>.json messages until the parent
    process exits or a stop sentinel is written.
.PARAMETER RequestPath
    Path to the JSON request file written by SecureVaultBackup.ps1 (one-shot mode).
.PARAMETER ResponsePath
    Path where the JSON response object is written (one-shot mode).
.PARAMETER Persistent
    Run as a session helper, processing multiple requests without another UAC prompt.
.PARAMETER SessionId
    32-hex session id used to isolate persistent request/response files.
.PARAMETER ParentProcessId
    GUI process id; the persistent helper exits automatically when that process ends.
.PARAMETER BaseDir
    Helper message directory used in persistent mode (defaults to %LOCALAPPDATA%\SecureVaultTool\helper).
#>
param(
    [string]$RequestPath = "",
    [string]$ResponsePath = "",
    [switch]$Persistent,
    [string]$SessionId = "",
    [int]$ParentProcessId = 0,
    [string]$BaseDir = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$script:HelperVersion = "1.0.0"
$script:HelperOperations = @(
    "Ping",
    "Diskpart",
    "ReadOnly",
    "BitLockerStatus",
    "BitLockerEnable",
    "BitLockerUnlock",
    "BitLockerLock",
    "BitLockerRecoveryKey",
    "BitLockerChangePassword",
    "BitLockerSmartcardAdd",
    "BitLockerSmartcardRemove",
    "ShadowCopy",
    "CfaEnable",
    "CfaAllowAttrib",
    "WormSet",
    "ScheduleRegister",
    "ScheduleUnregister",
    "ScheduleStart"
)

function Get-HelperProp {
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) {
            $v = $Object[$Name]
            if ($null -ne $v) { return $v }
        }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop -and $null -ne $prop.Value) { return $prop.Value }
    return $Default
}

function New-HelperScheduledTaskSettings {
    param(
        [bool]$CatchUp = $true,
        [bool]$ACOnly = $false,
        [bool]$RequireNetwork = $false
    )
    $params = @{
        ExecutionTimeLimit = (New-TimeSpan -Hours 2)
        MultipleInstances  = 'IgnoreNew'
    }
    if ($CatchUp) { $params['StartWhenAvailable'] = $true }
    if (-not $ACOnly) {
        $params['AllowStartIfOnBatteries'] = $true
        $params['DontStopIfGoingOnBatteries'] = $true
    }
    if ($RequireNetwork) { $params['RunOnlyIfNetworkAvailable'] = $true }
    return New-ScheduledTaskSettingsSet @params
}

function Test-HelperIsAdministrator {
    try {
        $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object System.Security.Principal.WindowsPrincipal($id)
        return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Write-HelperResponse {
    param([bool]$Success, $Data = $null, [string]$ErrorText = "", [string]$Path = "")
    $target = if (-not [string]::IsNullOrWhiteSpace($Path)) { $Path } else { $ResponsePath }
    if ([string]::IsNullOrWhiteSpace($target)) { return }
    $payload = [ordered]@{
        Success = [bool]$Success
        Data    = $Data
        Error   = [string]$ErrorText
    }
    $json = ""
    $tmp = ""
    try {
        $json = $payload | ConvertTo-Json -Depth 10 -Compress
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        # Write atomically so a polling client never reads a partially-written response.
        $tmp = $target + "." + [guid]::NewGuid().ToString("N") + ".tmp"
        [System.IO.File]::WriteAllText($tmp, $json, $utf8)
        if (Test-Path -LiteralPath $target) {
            Remove-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue
        }
        [System.IO.File]::Move($tmp, $target)
    } catch {
        if ($tmp -and (Test-Path -LiteralPath $tmp)) {
            try { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } catch { }
        }
        try {
            $fallback = if ([string]::IsNullOrWhiteSpace($json)) { '{"Success":false,"Data":null,"Error":"Could not write helper response."}' } else { $json }
            [System.IO.File]::WriteAllText($target, $fallback, (New-Object System.Text.UTF8Encoding($false)))
        } catch { }
    }
}

function Test-HelperDriveLetter {
    param([string]$DriveLetter)
    if ([string]::IsNullOrWhiteSpace($DriveLetter)) { return $false }
    $l = $DriveLetter.Trim().TrimEnd(":").ToUpperInvariant()
    return ($l -match "^[A-Z]$")
}

function ConvertTo-HelperMountPoint {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return "" }
    $v = $Value.Trim().ToUpperInvariant()
    if ($v -match "^([A-Z]):?$") { return ($Matches[1] + ":") }
    return ""
}

function Test-HelperPath {
    param([string]$Path, [string]$RequiredExtension = "")
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if ($Path.Length -gt 300) { return $false }
    if ($Path -match '["<>|?*\r\n]') { return $false }
    if ($Path -notmatch '^(?:[A-Za-z]:\\|\\\\[^\\]+\\[^\\]+)') { return $false }
    if ($Path -notmatch '\S') { return $false }
    if ($RequiredExtension -and ($Path -notmatch ([regex]::Escape($RequiredExtension) + "$"))) { return $false }
    try {
        $full = [System.IO.Path]::GetFullPath($Path)
        if ([string]::IsNullOrWhiteSpace($full)) { return $false }
    } catch { return $false }
    return $true
}

function Test-HelperMessagePath {
    param([string]$Path, [string]$Prefix, [string]$SessionId = "")
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if ($Path -match '["<>|?*\r\n]') { return $false }
    if ($Prefix -ne "req" -and $Prefix -ne "resp") { return $false }
    if (-not [string]::IsNullOrWhiteSpace($SessionId) -and $SessionId -notmatch '^[0-9a-fA-F]{32}$') { return $false }
    try {
        $full = [System.IO.Path]::GetFullPath($Path)
        if ([string]::IsNullOrWhiteSpace($full)) { return $false }
        $dir = [System.IO.Path]::GetDirectoryName($full)
        if ([string]::IsNullOrWhiteSpace($dir)) { return $false }
        $leafDir = [System.IO.Path]::GetFileName($dir)
        $parentDir = [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($dir))
        if ($leafDir -ine "helper" -or $parentDir -ine "SecureVaultTool") { return $false }
        $leaf = [System.IO.Path]::GetFileName($full)
        if (-not [string]::IsNullOrWhiteSpace($SessionId)) {
            return ($leaf -match ("^" + $Prefix + "_" + $SessionId + "_[0-9a-fA-F]{32}\.json$"))
        }
        return ($leaf -match ("^" + $Prefix + "_[0-9a-fA-F]{32}\.json$"))
    } catch {
        return $false
    }
}

function Get-HelperVolumeSummary {
    param($Volume, [bool]$IncludeRecoveryKey = $false)
    if ($null -eq $Volume) { return $null }
    $protectors = @()
    foreach ($p in @(Get-HelperProp $Volume "KeyProtector" @())) {
        if ($null -eq $p) { continue }
        $entry = [ordered]@{
            KeyProtectorId   = [string](Get-HelperProp $p "KeyProtectorId" "")
            KeyProtectorType = [string](Get-HelperProp $p "KeyProtectorType" "")
            Thumbprint       = [string](Get-HelperProp $p "Thumbprint" "")
        }
        if ($IncludeRecoveryKey) {
            $entry["RecoveryPassword"] = [string](Get-HelperProp $p "RecoveryPassword" "")
        }
        $protectors += [PSCustomObject]$entry
    }
    return [PSCustomObject]@{
        MountPoint           = [string](Get-HelperProp $Volume "MountPoint" "")
        ProtectionStatus     = [string](Get-HelperProp $Volume "ProtectionStatus" "")
        LockStatus           = [string](Get-HelperProp $Volume "LockStatus" "")
        EncryptionMethod     = [string](Get-HelperProp $Volume "EncryptionMethod" "")
        VolumeStatus         = [string](Get-HelperProp $Volume "VolumeStatus" "")
        EncryptionPercentage = (Get-HelperProp $Volume "EncryptionPercentage" 0)
        KeyProtector         = @($protectors)
    }
}

function Get-HelperBitLockerVolume {
    param([string]$MountPoint)
    return (Get-BitLockerVolume -MountPoint $MountPoint -ErrorAction Stop)
}

function Test-HelperDiskpartScript {
    param([string]$ScriptText)
    if ([string]::IsNullOrWhiteSpace($ScriptText)) {
        return [PSCustomObject]@{ Ok = $false; Error = "Diskpart script is empty."; Lines = @() }
    }
    if ($ScriptText.Length -gt 8192) {
        return [PSCustomObject]@{ Ok = $false; Error = "Diskpart script is too large."; Lines = @() }
    }
    $lines = @($ScriptText -split "\r?\n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" })
    if ($lines.Count -eq 0 -or $lines.Count -gt 32) {
        return [PSCustomObject]@{ Ok = $false; Error = "Diskpart script has an invalid number of lines."; Lines = @() }
    }
    $clean = New-Object System.Collections.Generic.List[string]
    foreach ($line in $lines) {
        if ($line -match '^create vdisk file="([^"]+)" maximum=(\d+) type=fixed$') {
            $p = $Matches[1]; $size = [int64]0
            if (-not (Test-HelperPath -Path $p -RequiredExtension ".vhd")) {
                return [PSCustomObject]@{ Ok = $false; Error = "Diskpart create path is invalid."; Lines = @() }
            }
            if ($Matches[2].Length -gt 10 -or -not [int64]::TryParse($Matches[2], [ref]$size) -or $size -lt 1 -or $size -gt 2097152) {
                return [PSCustomObject]@{ Ok = $false; Error = "Diskpart create maximum size is out of range."; Lines = @() }
            }
            $clean.Add($line) | Out-Null
        }
        elseif ($line -match '^select vdisk file="([^"]+)"$') {
            $p = $Matches[1]
            if (-not (Test-HelperPath -Path $p -RequiredExtension ".vhd")) {
                return [PSCustomObject]@{ Ok = $false; Error = "Diskpart select path is invalid."; Lines = @() }
            }
            $clean.Add($line) | Out-Null
        }
        elseif ($line -match '^expand vdisk maximum=(\d+)$') {
            $size = [int64]0
            if ($Matches[1].Length -gt 10 -or -not [int64]::TryParse($Matches[1], [ref]$size) -or $size -lt 1 -or $size -gt 2097152) {
                return [PSCustomObject]@{ Ok = $false; Error = "Diskpart expand maximum size is out of range."; Lines = @() }
            }
            $clean.Add($line) | Out-Null
        }
        elseif ($line -eq "attach vdisk" -or $line -eq "detach vdisk" -or $line -eq "select partition 1" -or $line -eq "create partition primary" -or $line -eq "extend" -or $line -eq "extend filesystem" -or $line -eq "exit") {
            $clean.Add($line) | Out-Null
        }
        elseif ($line -match '^format fs=ntfs label="([^"\r\n]*)" quick$') {
            $label = $Matches[1]
            if ($label.Length -gt 32) {
                return [PSCustomObject]@{ Ok = $false; Error = "Diskpart volume label is too long."; Lines = @() }
            }
            $clean.Add($line) | Out-Null
        }
        elseif ($line -match '^assign letter=([A-Z])$') {
            $clean.Add($line) | Out-Null
        }
        else {
            return [PSCustomObject]@{ Ok = $false; Error = "Diskpart command is not allowed: $line"; Lines = @() }
        }
    }
    return [PSCustomObject]@{ Ok = $true; Error = ""; Lines = @($clean.ToArray()) }
}

function Test-HelperWormDenyAce {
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
    return ($idVal -eq "Everyone" -or $idVal -eq $SidValue)
}

function Invoke-HelperCfaAllowAttrib {
    $exe = Join-Path $env:SystemRoot "System32\attrib.exe"
    try {
        $mp = Get-MpPreference -ErrorAction Stop
        if ([int](Get-HelperProp $mp "EnableControlledFolderAccess" 0) -eq 0) {
            return [PSCustomObject]@{ Success = $true; Changed = $false; Message = "Controlled Folder Access is not enabled." }
        }
        if (-not (Test-Path -LiteralPath $exe)) {
            return [PSCustomObject]@{ Success = $false; Changed = $false; Message = "attrib.exe was not found." }
        }
        $allowed = @(Get-HelperProp $mp "ControlledFolderAccessAllowedApplications" @())
        if ($allowed -contains $exe) {
            return [PSCustomObject]@{ Success = $true; Changed = $false; Message = "attrib.exe is already allowed through Controlled Folder Access." }
        }
        Add-MpPreference -ControlledFolderAccessAllowedApplications $exe -ErrorAction Stop
        return [PSCustomObject]@{ Success = $true; Changed = $true; Message = "CFA: allowed attrib.exe for vault read-only management." }
    } catch {
        return [PSCustomObject]@{ Success = $false; Changed = $false; Message = "CFA: $_" }
    }
}

function Invoke-HelperReadOnly {
    param([string]$VhdPath, [bool]$ReadOnly)
    $state = if ($ReadOnly) { "READ-ONLY" } else { "writable" }
    if (-not (Test-HelperPath -Path $VhdPath -RequiredExtension ".vhd")) {
        return [PSCustomObject]@{ Success = $false; Message = "Invalid or unsupported vault path." }
    }
    try {
        $cur = Get-Item -LiteralPath $VhdPath -Force -ErrorAction Stop
        if ([bool]$cur.IsReadOnly -eq $ReadOnly) {
            return [PSCustomObject]@{ Success = $true; Message = "Vault file attribute already ${state}." }
        }
    } catch {
        return [PSCustomObject]@{ Success = $false; Message = "Could not inspect vault file attribute: $_" }
    }
    $attribOp = if ($ReadOnly) { "+R" } else { "-R" }
    $attribExe = Join-Path $env:SystemRoot "System32\attrib.exe"
    $lastErr = ""
    for ($i = 1; $i -le 3; $i++) {
        try { Set-ItemProperty -LiteralPath $VhdPath -Name IsReadOnly -Value $ReadOnly -ErrorAction Stop } catch { $lastErr = $_.Exception.Message }
        try {
            if ([bool](Get-Item -LiteralPath $VhdPath -Force -ErrorAction Stop).IsReadOnly -eq $ReadOnly) {
                return [PSCustomObject]@{ Success = $true; Message = "Vault file attribute set ${state}." }
            }
        } catch { $lastErr = $_.Exception.Message }
        try { $null = & $attribExe $attribOp $VhdPath 2>&1 } catch { $lastErr = $_.Exception.Message }
        try {
            if ([bool](Get-Item -LiteralPath $VhdPath -Force -ErrorAction Stop).IsReadOnly -eq $ReadOnly) {
                return [PSCustomObject]@{ Success = $true; Message = "Vault file attribute set $state via attrib.exe." }
            }
        } catch { $lastErr = $_.Exception.Message }
        if ($i -lt 3) { Start-Sleep -Seconds 1 }
    }
    $cfa = Invoke-HelperCfaAllowAttrib
    if ($cfa.Changed) {
        Start-Sleep -Seconds 4
        try { $null = & $attribExe $attribOp $VhdPath 2>&1 } catch { $lastErr = $_.Exception.Message }
        try {
            if ([bool](Get-Item -LiteralPath $VhdPath -Force -ErrorAction Stop).IsReadOnly -eq $ReadOnly) {
                return [PSCustomObject]@{ Success = $true; Message = "Vault file attribute set $state after CFA allowlist update." }
            }
        } catch { $lastErr = $_.Exception.Message }
    }
    if (-not $lastErr) { $lastErr = "attribute did not change" }
    return [PSCustomObject]@{ Success = $false; Message = "Could not set vault file attribute ${state}: $lastErr" }
}

function Invoke-HelperOperation {
    param([string]$Operation, $Arguments)
    switch ($Operation) {
        "Ping" {
            return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                HelperVersion = $script:HelperVersion
                IsAdministrator = (Test-HelperIsAdministrator)
                Operations = @($script:HelperOperations)
            }; Error = "" }
        }

        "Diskpart" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required for diskpart." }
            }
            $scriptText = [string](Get-HelperProp $Arguments "ScriptText" "")
            $check = Test-HelperDiskpartScript -ScriptText $scriptText
            if (-not $check.Ok) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = $check.Error }
            }
            $tmpScript = Join-Path ([System.IO.Path]::GetTempPath()) ("sv_helper_dp_" + [guid]::NewGuid().ToString("N") + ".txt")
            try {
                [System.IO.File]::WriteAllLines($tmpScript, [string[]]$check.Lines, (New-Object System.Text.ASCIIEncoding))
                $lines = @(& diskpart.exe /s $tmpScript 2>&1 | ForEach-Object { [string]$_ })
                $code = $LASTEXITCODE
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{ ExitCode = [int]$code; Output = ($lines -join "`n") }; Error = "" }
            } finally {
                Remove-Item -LiteralPath $tmpScript -Force -ErrorAction SilentlyContinue
            }
        }

        "ReadOnly" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to change the vault file attribute." }
            }
            $path = [string](Get-HelperProp $Arguments "VhdPath" "")
            $ro = [bool](Get-HelperProp $Arguments "ReadOnly" $false)
            $r = Invoke-HelperReadOnly -VhdPath $path -ReadOnly $ro
            if ($r.Success) {
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{ Success = $true; Message = $r.Message }; Error = "" }
            }
            return [PSCustomObject]@{ Success = $false; Data = [PSCustomObject]@{ Success = $false; Message = $r.Message }; Error = $r.Message }
        }

        "BitLockerStatus" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to query BitLocker." }
            }
            $mount = ConvertTo-HelperMountPoint ([string](Get-HelperProp $Arguments "MountPoint" ""))
            if ([string]::IsNullOrWhiteSpace($mount)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "A valid mount point such as W: is required." }
            }
            try {
                $vol = Get-HelperBitLockerVolume -MountPoint $mount
                $include = [bool](Get-HelperProp $Arguments "IncludeRecoveryKey" $false)
                $summary = Get-HelperVolumeSummary -Volume $vol -IncludeRecoveryKey $include
                return [PSCustomObject]@{ Success = $true; Data = $summary; Error = "" }
            } catch {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Could not query BitLocker for ${mount}: $_" }
            }
        }

        "BitLockerEnable" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to enable BitLocker." }
            }
            $drive = [string](Get-HelperProp $Arguments "DriveLetter" "")
            $pwd = [string](Get-HelperProp $Arguments "Password" "")
            if (-not (Test-HelperDriveLetter $drive)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Invalid drive letter." }
            }
            if ([string]::IsNullOrWhiteSpace($pwd) -or $pwd.Length -gt 256) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "A vault password is required." }
            }
            $letter = $drive.Trim().TrimEnd(":").ToUpperInvariant()
            $mount = "${letter}:"
            $messages = New-Object System.Collections.Generic.List[string]
            $warnings = New-Object System.Collections.Generic.List[string]
            try {
                $secPwd = ConvertTo-SecureString $pwd -AsPlainText -Force
                Enable-BitLocker -MountPoint $mount -EncryptionMethod XtsAes256 -Password $secPwd -PasswordProtector -UsedSpaceOnly -ErrorAction Stop | Out-Null
                $messages.Add("BitLocker enabled with AES-256. Encryption running in background.") | Out-Null
                try {
                    Add-BitLockerKeyProtector -MountPoint $mount -RecoveryPasswordProtector -ErrorAction Stop | Out-Null
                    $messages.Add("Recovery password protector added.") | Out-Null
                } catch {
                    $warnings.Add("Could not add recovery password protector: $_") | Out-Null
                }
                $messages.Add("IMPORTANT: Save your recovery key before closing the vault.") | Out-Null
                $vol = $null
                try { $vol = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop } catch { $vol = $null }
                $summary = Get-HelperVolumeSummary -Volume $vol
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                    Messages = @($messages.ToArray())
                    Warnings = @($warnings.ToArray())
                    Volume   = $summary
                }; Error = "" }
            } catch {
                return [PSCustomObject]@{ Success = $false; Data = [PSCustomObject]@{
                    Messages = @($messages.ToArray())
                    Warnings = @($warnings.ToArray())
                }; Error = "BitLocker failed: $_" }
            }
        }

        "BitLockerUnlock" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to unlock BitLocker." }
            }
            $drive = [string](Get-HelperProp $Arguments "DriveLetter" "")
            $pwd = [string](Get-HelperProp $Arguments "Password" "")
            if (-not (Test-HelperDriveLetter $drive)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Invalid drive letter." }
            }
            if ([string]::IsNullOrWhiteSpace($pwd) -or $pwd.Length -gt 256) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "A vault password is required." }
            }
            $letter = $drive.Trim().TrimEnd(":").ToUpperInvariant()
            $mount = "${letter}:"
            try {
                $secPwd = ConvertTo-SecureString $pwd -AsPlainText -Force
                Unlock-BitLocker -MountPoint $mount -Password $secPwd -ErrorAction Stop | Out-Null
                $vol = $null
                try { $vol = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop } catch { $vol = $null }
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                    Message = "BitLocker drive ${letter}: unlocked."
                    Volume  = (Get-HelperVolumeSummary -Volume $vol)
                }; Error = "" }
            } catch {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "BitLocker unlock failed for ${letter}: $_" }
            }
        }

        "BitLockerLock" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to lock BitLocker." }
            }
            $drive = [string](Get-HelperProp $Arguments "DriveLetter" "")
            if (-not (Test-HelperDriveLetter $drive)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Invalid drive letter." }
            }
            $letter = $drive.Trim().TrimEnd(":").ToUpperInvariant()
            $mount = "${letter}:"
            try {
                $vol = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
                if ($vol.ProtectionStatus -eq "Off" -or $vol.EncryptionMethod -eq "None") {
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                        Action = "Skipped"; Level = "INFO"
                        Message = "BitLocker encryption is not active on ${letter}: - skipping BitLocker lock."
                        Volume = (Get-HelperVolumeSummary -Volume $vol)
                    }; Error = "" }
                }
                if ($vol.LockStatus -eq "Locked") {
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                        Action = "AlreadyLocked"; Level = "INFO"
                        Message = "BitLocker drive ${letter}: already locked."
                        Volume = (Get-HelperVolumeSummary -Volume $vol)
                    }; Error = "" }
                }
                $locked = $false
                $lastErr = ""
                for ($i = 1; $i -le 3 -and -not $locked; $i++) {
                    try {
                        Lock-BitLocker -MountPoint $mount -ForceDismount -ErrorAction Stop | Out-Null
                        $locked = $true
                    } catch {
                        $lastErr = $_.Exception.Message
                        if ($i -lt 3) { Start-Sleep -Seconds 2 }
                    }
                }
                if (-not $locked) {
                    return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Could not lock BitLocker on ${letter}: $lastErr" }
                }
                $volAfter = $null
                try { $volAfter = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop } catch { $volAfter = $null }
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                    Action = "Locked"; Level = "OK"
                    Message = "BitLocker drive ${letter}: locked."
                    Volume = (Get-HelperVolumeSummary -Volume $volAfter)
                }; Error = "" }
            } catch {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Could not lock BitLocker on ${letter}: $_" }
            }
        }

        "BitLockerRecoveryKey" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to read the BitLocker recovery key." }
            }
            $drive = [string](Get-HelperProp $Arguments "DriveLetter" "")
            $create = [bool](Get-HelperProp $Arguments "CreateIfMissing" $false)
            $includeKey = [bool](Get-HelperProp $Arguments "IncludeKey" $false)
            if (-not (Test-HelperDriveLetter $drive)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Invalid drive letter." }
            }
            $letter = $drive.Trim().TrimEnd(":").ToUpperInvariant()
            $mount = "${letter}:"
            $checkedAt = (Get-Date).ToString("o")
            try {
                $vol = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
                $findKey = {
                    param($Volume)
                    $prot = @($Volume.KeyProtector | Where-Object {
                        $_.KeyProtectorType -eq "RecoveryPassword" -and
                        -not [string]::IsNullOrWhiteSpace([string]$_.RecoveryPassword)
                    } | Select-Object -First 1)
                    if ($prot.Count -gt 0) { return $prot[0] }
                    return $null
                }
                $key = & $findKey $vol
                if ($null -eq $key -and $create) {
                    if ($vol.LockStatus -ne "Unlocked") {
                        return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                            Ok = $false; HasProtector = $false; KeyId = ""
                            Message = "Vault must be unlocked to add a recovery password protector."
                            CheckedAt = $checkedAt; RecoveryPassword = ""
                            Volume = (Get-HelperVolumeSummary -Volume $vol)
                        }; Error = "" }
                    }
                    Add-BitLockerKeyProtector -MountPoint $mount -RecoveryPasswordProtector -ErrorAction Stop | Out-Null
                    $vol = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
                    $key = & $findKey $vol
                }
                if ($null -eq $key) {
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                        Ok = $false; HasProtector = $false; KeyId = ""
                        Message = "No RecoveryPassword protector with a readable recovery key was found."
                        CheckedAt = $checkedAt; RecoveryPassword = ""
                        Volume = (Get-HelperVolumeSummary -Volume $vol)
                    }; Error = "" }
                }
                $raw = ([string]$key.RecoveryPassword) -replace "\s", ""
                $compact = $raw -replace "-", ""
                if ($compact -notmatch "^\d{48}$") {
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                        Ok = $false; HasProtector = $true; KeyId = [string]$key.KeyProtectorId
                        Message = "Recovery key format is invalid (expected 48 digits)."
                        CheckedAt = $checkedAt; RecoveryPassword = ""
                        Volume = (Get-HelperVolumeSummary -Volume $vol)
                    }; Error = "" }
                }
                $outKey = if ($includeKey) { [string]$key.RecoveryPassword } else { "" }
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                    Ok = $true; HasProtector = $true; KeyId = [string]$key.KeyProtectorId
                    Message = "RecoveryPassword protector is present and the recovery key has a valid 48-digit format."
                    CheckedAt = $checkedAt; RecoveryPassword = $outKey
                    Volume = (Get-HelperVolumeSummary -Volume $vol)
                }; Error = "" }
            } catch {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Recovery key verification error: $_" }
            }
        }

        "BitLockerChangePassword" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to change the BitLocker password." }
            }
            $drive = [string](Get-HelperProp $Arguments "DriveLetter" "")
            $newPassword = [string](Get-HelperProp $Arguments "NewPassword" "")
            $res = [ordered]@{
                Success = $false; Action = ""; ProtectorId = ""; OldProtectorId = ""
                ErrorCode = 0; Message = ""
            }
            if (-not (Test-HelperDriveLetter $drive) -or [string]::IsNullOrWhiteSpace($newPassword)) {
                $res.Message = "A drive letter and new password are required."
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]$res; Error = "" }
            }
            if ($newPassword.Length -gt 256) {
                $res.Message = "New password is too long."
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]$res; Error = "" }
            }
            $letter = $drive.Trim().TrimEnd(":").ToUpperInvariant()
            $mount = "${letter}:"
            try {
                $vol = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
                if ($vol.LockStatus -ne "Unlocked") {
                    $res.Message = "The vault must be open and unlocked before its password can be changed."
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]$res; Error = "" }
                }
                $pwdProtectors = @($vol.KeyProtector | Where-Object { $_.KeyProtectorType -eq "Password" })
                if ($pwdProtectors.Count -gt 1) {
                    $res.Message = "Windows reported more than one password protector on ${letter}:. Refusing to change the password while the protector state is inconsistent."
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]$res; Error = "" }
                }
                if ($pwdProtectors.Count -eq 0) {
                    $secNew = ConvertTo-SecureString $newPassword -AsPlainText -Force
                    Add-BitLockerKeyProtector -MountPoint $mount -Password $secNew -PasswordProtector -ErrorAction Stop | Out-Null
                    $volAdded = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
                    $addedPwds = @($volAdded.KeyProtector | Where-Object { $_.KeyProtectorType -eq "Password" })
                    if ($addedPwds.Count -eq 0) {
                        $res.Message = "Windows did not confirm the new password protector. The vault has no password protector."
                        return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]$res; Error = "" }
                    }
                    $res.Success = $true
                    $res.Action = "added"
                    $res.ProtectorId = [string]$addedPwds[0].KeyProtectorId
                    $res.Message = "Password protector added."
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]$res; Error = "" }
                }
                $oldId = [string]$pwdProtectors[0].KeyProtectorId
                $res.OldProtectorId = $oldId
                $instance = Get-CimInstance -Namespace "root\CIMV2\Security\MicrosoftVolumeEncryption" `
                    -ClassName "Win32_EncryptableVolume" -Filter "DriveLetter='${letter}:'" -ErrorAction Stop
                if ($null -eq $instance) {
                    $res.Message = "Could not open the BitLocker volume control for ${letter}:. The old password was left unchanged."
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]$res; Error = "" }
                }
                $change = Invoke-CimMethod -InputObject $instance -MethodName "ChangePassphrase" `
                    -Arguments @{ VolumeKeyProtectorID = $oldId; NewPassphrase = $newPassword } -ErrorAction Stop
                if ($null -eq $change) {
                    $res.Message = "Windows did not return a result while changing the password protector. The old password was left unchanged."
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]$res; Error = "" }
                }
                $rvRaw = $change.ReturnValue
                if ($null -eq $rvRaw) {
                    $res.Message = "Windows did not return a result code while changing the password protector. The old password was left unchanged."
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]$res; Error = "" }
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
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]$res; Error = "" }
                }
                $newId = ""
                $newIdProp = $change.PSObject.Properties["NewProtectorID"]
                if ($null -ne $newIdProp -and $null -ne $newIdProp.Value) { $newId = [string]$newIdProp.Value }
                $volAfter = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
                $afterPwds = @($volAfter.KeyProtector | Where-Object { $_.KeyProtectorType -eq "Password" })
                if ($newId) {
                    $confirmed = @($afterPwds | Where-Object { [string]$_.KeyProtectorId -eq $newId })
                } else {
                    $confirmed = $afterPwds
                }
                if ($confirmed.Count -eq 0) {
                    $res.Message = "Windows reported success but did not confirm the changed password protector. If the new password does not unlock the vault, use the recovery key."
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]$res; Error = "" }
                }
                $res.Success = $true
                $res.Action = "changed"
                $res.ProtectorId = if ($newId) { $newId } else { [string]$confirmed[0].KeyProtectorId }
                $res.Message = "Password protector updated."
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]$res; Error = "" }
            } catch {
                $res.Message = "Could not change the password protector: $_"
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]$res; Error = "" }
            }
        }

        "BitLockerSmartcardAdd" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to add a smartcard protector." }
            }
            $drive = [string](Get-HelperProp $Arguments "DriveLetter" "")
            $thumb = (([string](Get-HelperProp $Arguments "Thumbprint" "")).Trim().ToUpperInvariant()) -replace "\s", ""
            if (-not (Test-HelperDriveLetter $drive) -or $thumb -notmatch "^[0-9A-F]{40}$") {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "A valid drive letter and certificate thumbprint (40 hex characters) are required." }
            }
            $letter = $drive.Trim().TrimEnd(":").ToUpperInvariant()
            $mount = "${letter}:"
            try {
                $vol = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
                if ($vol.LockStatus -ne "Unlocked") {
                    return [PSCustomObject]@{ Success = $false; Data = $null; Error = "The vault must be open and unlocked to add a smartcard/YubiKey protector." }
                }
                $existing = @($vol.KeyProtector | Where-Object {
                    $_.KeyProtectorType -eq "PublicKey" -and ((([string]$_.Thumbprint) -replace "\s", "") -ieq $thumb)
                } | Select-Object -First 1)
                if ($existing.Count -gt 0) {
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                        Success = $true
                        KeyProtectorId = [string]$existing[0].KeyProtectorId
                        Message = "A smartcard/YubiKey certificate protector for this certificate is already present."
                    }; Error = "" }
                }
                $bde = Join-Path $env:SystemRoot "System32\manage-bde.exe"
                if (-not (Test-Path -LiteralPath $bde)) {
                    return [PSCustomObject]@{ Success = $false; Data = $null; Error = "manage-bde.exe was not found." }
                }
                $oldIds = @($vol.KeyProtector | ForEach-Object { [string]$_.KeyProtectorId })
                $outText = ""
                $code = -1
                try {
                    $outText = (& $bde -protectors -add $mount -Certificate -ct $thumb 2>&1 | Out-String).Trim()
                    $code = $LASTEXITCODE
                } catch {
                    return [PSCustomObject]@{ Success = $false; Data = $null; Error = "manage-bde could not add the certificate protector: $_" }
                }
                if ($code -ne 0) {
                    return [PSCustomObject]@{ Success = $false; Data = $null; Error = "manage-bde could not add the certificate protector (exit $code): $outText" }
                }
                $volAfter = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
                $added = @($volAfter.KeyProtector | Where-Object {
                    $_.KeyProtectorType -eq "PublicKey" -and ($oldIds -notcontains [string]$_.KeyProtectorId)
                } | Select-Object -First 1)
                if ($added.Count -eq 0) {
                    return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Windows did not confirm a new certificate protector; no protector was added." }
                }
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                    Success = $true
                    KeyProtectorId = [string]$added[0].KeyProtectorId
                    Message = "Smartcard/YubiKey certificate protector added (thumbprint $thumb)."
                }; Error = "" }
            } catch {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Could not add smartcard/YubiKey protector: $_" }
            }
        }

        "BitLockerSmartcardRemove" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to remove a smartcard protector." }
            }
            $drive = [string](Get-HelperProp $Arguments "DriveLetter" "")
            $id = ([string](Get-HelperProp $Arguments "KeyProtectorId" "")).Trim()
            if (-not (Test-HelperDriveLetter $drive) -or [string]::IsNullOrWhiteSpace($id) -or $id.Length -gt 128 -or ($id -notmatch "^[A-Za-z0-9_{}-]+$")) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "A valid drive letter and protector id are required." }
            }
            $letter = $drive.Trim().TrimEnd(":").ToUpperInvariant()
            $mount = "${letter}:"
            try {
                $vol = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
                if ($vol.LockStatus -ne "Unlocked") {
                    return [PSCustomObject]@{ Success = $false; Data = $null; Error = "The vault must be open and unlocked to remove a smartcard/YubiKey protector." }
                }
                $target = @($vol.KeyProtector | Where-Object { [string]$_.KeyProtectorId -eq $id } | Select-Object -First 1)
                if ($target.Count -eq 0) {
                    return [PSCustomObject]@{ Success = $false; Data = $null; Error = "That key protector was not found on the vault." }
                }
                if ([string]$target[0].KeyProtectorType -ne "PublicKey") {
                    return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Only smartcard/certificate (PublicKey) protectors can be removed here." }
                }
                $pwdCount = @($vol.KeyProtector | Where-Object { $_.KeyProtectorType -eq "Password" }).Count
                if ($pwdCount -eq 0) {
                    return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Refusing to remove the smartcard protector because no password protector remains." }
                }
                Remove-BitLockerKeyProtector -MountPoint $mount -KeyProtectorId $id -ErrorAction Stop | Out-Null
                $volAfter = Get-BitLockerVolume -MountPoint $mount -ErrorAction Stop
                if (@($volAfter.KeyProtector | Where-Object { [string]$_.KeyProtectorId -eq $id }).Count -gt 0) {
                    return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Windows did not confirm removal of the smartcard protector." }
                }
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                    Success = $true
                    Message = "Smartcard/YubiKey protector removed."
                }; Error = "" }
            } catch {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Could not remove smartcard/YubiKey protector: $_" }
            }
        }

        "ShadowCopy" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to create a Shadow Copy." }
            }
            $vhdPath = [string](Get-HelperProp $Arguments "VhdPath" "")
            if (-not (Test-HelperPath -Path $vhdPath -RequiredExtension ".vhd")) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Invalid vault path." }
            }
            try {
                $drive = Split-Path -Qualifier $vhdPath
                if ([string]::IsNullOrWhiteSpace($drive) -or ($drive -notmatch "^[A-Za-z]:$")) {
                    return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Could not determine the vault drive for Shadow Copy." }
                }
                & vssadmin.exe add shadowstorage /for=$drive /on=$drive /maxsize=10% 2>&1 | Out-Null
                $class = [WMICLASS]"root\cimv2:Win32_ShadowCopy"
                $result = $class.Create("$drive\", "ClientAccessible")
                $rv = 0
                try { $rv = [int]$result.ReturnValue } catch { $rv = -1 }
                if ($rv -eq 0) {
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                        ReturnCode = $rv
                        Message = "VSS snapshot created on ${drive} - use Previous Versions to restore."
                    }; Error = "" }
                }
                return [PSCustomObject]@{ Success = $false; Data = [PSCustomObject]@{
                    ReturnCode = $rv
                    Message = "VSS snapshot failed (return code $rv)."
                }; Error = "VSS snapshot failed (return code $rv)." }
            } catch {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Shadow Copy: $_" }
            }
        }

        "CfaEnable" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to change Controlled Folder Access." }
            }
            $folder = [string](Get-HelperProp $Arguments "VaultFolder" "")
            if (-not (Test-HelperPath -Path $folder)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Invalid vault folder path." }
            }
            try {
                Set-MpPreference -EnableControlledFolderAccess Enabled -ErrorAction Stop
                Add-MpPreference -ControlledFolderAccessProtectedFolders $folder -ErrorAction Stop
                $allow = Invoke-HelperCfaAllowAttrib
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                    Message = "CFA ON - Windows Defender now blocks unauthorised writes to '$folder'."
                    AllowAttribMessage = [string]$allow.Message
                    AllowAttribChanged = [bool]$allow.Changed
                }; Error = "" }
            } catch {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "CFA: $_" }
            }
        }

        "CfaAllowAttrib" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to change Controlled Folder Access." }
            }
            $r = Invoke-HelperCfaAllowAttrib
            return [PSCustomObject]@{ Success = [bool]$r.Success; Data = $r; Error = if ($r.Success) { "" } else { [string]$r.Message } }
        }

        "WormSet" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to change WORM ACLs." }
            }
            $folder = [string](Get-HelperProp $Arguments "FolderPath" "")
            $enable = [bool](Get-HelperProp $Arguments "Enable" $false)
            if (-not (Test-HelperPath -Path $folder)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Invalid folder path." }
            }
            try {
                $acl = Get-Acl $folder
                $sid = [System.Security.Principal.SecurityIdentifier]"S-1-1-0"
                $sidValue = $sid.Value
                if ($enable) {
                    $already = @($acl.Access | Where-Object { Test-HelperWormDenyAce -Rule $_ -SidValue $sidValue })
                    if ($already.Count -gt 0) {
                        return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                            Message = "WORM mode already ON - '$folder' is deny-delete."
                        }; Error = "" }
                    }
                    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
                        $sid, "Delete,DeleteSubdirectoriesAndFiles",
                        "ContainerInherit,ObjectInherit", "None", "Deny")
                    $acl.AddAccessRule($rule)
                    Set-Acl $folder $acl
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                        Message = "WORM mode ON - '$folder' is now deny-delete."
                    }; Error = "" }
                } else {
                    $toRemove = @($acl.Access | Where-Object { Test-HelperWormDenyAce -Rule $_ -SidValue $sidValue })
                    foreach ($r in $toRemove) { $acl.RemoveAccessRule($r) | Out-Null }
                    Set-Acl $folder $acl
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                        Message = "WORM mode OFF - '$folder' delete access restored."
                    }; Error = "" }
                }
            } catch {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "WORM mode error: $_" }
            }
        }

        "ScheduleRegister" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to register a scheduled task." }
            }
            $taskName = [string](Get-HelperProp $Arguments "TaskName" "")
            $scriptPath = [string](Get-HelperProp $Arguments "ScriptPath" "")
            $profileName = [string](Get-HelperProp $Arguments "ProfileName" "Default")
            $vaultName = [string](Get-HelperProp $Arguments "VaultName" "")
            $vaultId = [string](Get-HelperProp $Arguments "VaultId" "")
            $includeVault = [bool](Get-HelperProp $Arguments "IncludeVault" $false)
            $intervalDays = [int](Get-HelperProp $Arguments "IntervalDays" 1)
            $runTime = [string](Get-HelperProp $Arguments "RunTime" "20:00")
            $description = [string](Get-HelperProp $Arguments "Description" "")
            $updateExisting = [bool](Get-HelperProp $Arguments "UpdateExisting" $false)
            $catchUp = [bool](Get-HelperProp $Arguments "CatchUp" $true)
            $acOnly = [bool](Get-HelperProp $Arguments "ACOnly" $false)
            $requireNetwork = [bool](Get-HelperProp $Arguments "RequireNetwork" $false)
            if ($taskName -notmatch "^[A-Za-z0-9_]+_\d+$") {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Invalid scheduled task name." }
            }
            if ($updateExisting) {
                try {
                    $settings = New-HelperScheduledTaskSettings -CatchUp $catchUp -ACOnly $acOnly -RequireNetwork $requireNetwork
                    Set-ScheduledTask -TaskName $taskName -Settings $settings -ErrorAction Stop | Out-Null
                    return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                        TaskName = $taskName
                        Message = "Schedule '$taskName' conditions updated."
                    }; Error = "" }
                } catch {
                    return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Update schedule failed: $_" }
                }
            }
            if (-not (Test-HelperPath -Path $scriptPath -RequiredExtension ".ps1")) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Invalid script path for scheduled task." }
            }
            if ([System.IO.Path]::GetFileName($scriptPath) -ine "SecureVaultBackup.ps1") {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Scheduled task script must be SecureVaultBackup.ps1." }
            }
            if ([string]::IsNullOrWhiteSpace($profileName) -or ($profileName -notmatch "^[A-Za-z0-9_]+$")) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Invalid profile name for scheduled task." }
            }
            if ($vaultName -match '["\r\n]' -or $vaultName.Length -gt 128) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Invalid vault name for scheduled task." }
            }
            if ($includeVault -and ($vaultId -notmatch "^[A-Za-z0-9_\-]+$")) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Invalid vault id for scheduled task." }
            }
            if ($intervalDays -lt 1 -or $intervalDays -gt 365) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Schedule interval must be between 1 and 365 days." }
            }
            if ($runTime -notmatch "^([01]?\d|2[0-3]):[0-5]\d$") {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Schedule time must be HH:mm." }
            }
            if ($description.Length -gt 512) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Schedule description is too long." }
            }
            try {
                $argText = "-ExecutionPolicy Bypass -WindowStyle Hidden -NonInteractive -File `"$scriptPath`" -AutoBackup -ProfileName `"$profileName`""
                if ($includeVault) {
                    $argText += " -VaultName `"$vaultName`" -VaultId `"$vaultId`""
                }
                $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $argText
                $trigger = New-ScheduledTaskTrigger -Daily -DaysInterval $intervalDays -At $runTime
                $settings = New-HelperScheduledTaskSettings -CatchUp $catchUp -ACOnly $acOnly -RequireNetwork $requireNetwork
                $principal = New-ScheduledTaskPrincipal -UserId ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Highest
                Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -Description $description -Principal $principal -Force | Out-Null
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                    TaskName = $taskName
                    Message = "Schedule '$taskName' created."
                }; Error = "" }
            } catch {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Register schedule failed: $_" }
            }
        }

        "ScheduleUnregister" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to remove a scheduled task." }
            }
            $taskName = [string](Get-HelperProp $Arguments "TaskName" "")
            if ($taskName -notmatch "^[A-Za-z0-9_]+_\d+$") {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Invalid scheduled task name." }
            }
            try {
                Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction Stop
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                    TaskName = $taskName; Message = "Scheduled task '$taskName' removed."
                }; Error = "" }
            } catch {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Remove task: $_" }
            }
        }

        "ScheduleStart" {
            if (-not (Test-HelperIsAdministrator)) {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Administrator privileges are required to start a scheduled task." }
            }
            $taskName = [string](Get-HelperProp $Arguments "TaskName" "")
            if ($taskName -notmatch "^[A-Za-z0-9_]+_\d+$") {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Invalid scheduled task name." }
            }
            try {
                Start-ScheduledTask -TaskName $taskName -ErrorAction Stop
                return [PSCustomObject]@{ Success = $true; Data = [PSCustomObject]@{
                    TaskName = $taskName; Message = "Triggered schedule '$taskName'."
                }; Error = "" }
            } catch {
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Could not trigger task: $_" }
            }
        }

        default {
            return [PSCustomObject]@{ Success = $false; Data = $null; Error = "Operation is not allowed: $Operation" }
        }
    }
}

function Invoke-HelperValidatedRequest {
    param([string]$RequestPath, [string]$ResponsePath)
    try {
        if (-not (Test-Path -LiteralPath $RequestPath -PathType Leaf)) {
            Write-HelperResponse -Path $ResponsePath -Success $false -ErrorText "Request file was not found."
            return
        }
        $fileInfo = Get-Item -LiteralPath $RequestPath -Force
        if ($fileInfo.Length -gt 65536) {
            Write-HelperResponse -Path $ResponsePath -Success $false -ErrorText "Request file is too large."
            return
        }
        $request = [System.IO.File]::ReadAllText($RequestPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $operation = [string](Get-HelperProp $request "Operation" "")
        $arguments = Get-HelperProp $request "Arguments" $null
        $format = [string](Get-HelperProp $request "Format" "")
        if ($format -ne "SecureVaultHelper/1") {
            Write-HelperResponse -Path $ResponsePath -Success $false -ErrorText "Unsupported helper request format."
            return
        }
        if ([string]::IsNullOrWhiteSpace($operation) -or ($script:HelperOperations -notcontains $operation)) {
            Write-HelperResponse -Path $ResponsePath -Success $false -ErrorText "Operation is not allowed: $operation"
            return
        }
        $result = Invoke-HelperOperation -Operation $operation -Arguments $arguments
        Write-HelperResponse -Path $ResponsePath -Success ([bool]$result.Success) -Data $result.Data -ErrorText ([string]$result.Error)
    } catch {
        Write-HelperResponse -Path $ResponsePath -Success $false -ErrorText ("Helper error: " + $_.Exception.Message)
    }
}

if ($Persistent) {
    if ($SessionId -notmatch '^[0-9a-fA-F]{32}$') { exit 1 }
    if (-not [string]::IsNullOrWhiteSpace($BaseDir)) {
        try { $baseDir = [System.IO.Path]::GetFullPath($BaseDir).TrimEnd('\') } catch { exit 1 }
    } else {
        $baseDir = Join-Path $env:LOCALAPPDATA "SecureVaultTool\helper"
    }
    if ([string]::IsNullOrWhiteSpace($baseDir)) { exit 1 }
    $baseLeaf = [System.IO.Path]::GetFileName($baseDir)
    $baseParent = [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($baseDir))
    if ($baseLeaf -ine "helper" -or $baseParent -ine "SecureVaultTool") { exit 1 }
    if (-not (Test-Path -LiteralPath $baseDir -PathType Container)) { exit 1 }
    $stopPath = Join-Path $baseDir ("stop_" + $SessionId + ".flag")
    $sessionPrefix = "req_" + $SessionId + "_"
    try {
        while ($true) {
            if ($ParentProcessId -gt 0) {
                $parentProc = Get-Process -Id $ParentProcessId -ErrorAction SilentlyContinue
                if ($null -eq $parentProc) { break }
            }
            if (Test-Path -LiteralPath $stopPath) { break }
            $requests = @(Get-ChildItem -LiteralPath $baseDir -Filter ($sessionPrefix + "*.json") -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime)
            if ($requests.Count -eq 0) {
                Start-Sleep -Milliseconds 75
                continue
            }
            foreach ($rf in $requests) {
                if (Test-Path -LiteralPath $stopPath) { break }
                $leaf = [System.IO.Path]::GetFileName($rf.FullName)
                $m = [regex]::Match($leaf, '^req_([0-9a-fA-F]{32})_([0-9a-fA-F]{32})\.json$')
                if (-not $m.Success -or $m.Groups[1].Value -ine $SessionId) { continue }
                $reqId = $m.Groups[2].Value
                $respPath = Join-Path $baseDir ("resp_" + $SessionId + "_" + $reqId + ".json")
                if (-not (Test-HelperMessagePath -Path $rf.FullName -Prefix "req" -SessionId $SessionId) -or
                    -not (Test-HelperMessagePath -Path $respPath -Prefix "resp" -SessionId $SessionId)) {
                    continue
                }
                Invoke-HelperValidatedRequest -RequestPath $rf.FullName -ResponsePath $respPath
                Remove-Item -LiteralPath $rf.FullName -Force -ErrorAction SilentlyContinue
            }
        }
    } finally {
        try { Remove-Item -LiteralPath $stopPath -Force -ErrorAction SilentlyContinue } catch { }
        try {
            Get-ChildItem -LiteralPath $baseDir -Filter ("req_" + $SessionId + "_*") -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
            Get-ChildItem -LiteralPath $baseDir -Filter ("resp_" + $SessionId + "_*") -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
        } catch { }
    }
    exit 0
}

try {
    $requestPathOk = Test-HelperMessagePath -Path $RequestPath -Prefix "req"
    $responsePathOk = Test-HelperMessagePath -Path $ResponsePath -Prefix "resp"
    if (-not $requestPathOk -or -not $responsePathOk) {
        if ($responsePathOk) {
            Write-HelperResponse -Path $ResponsePath -Success $false -ErrorText "Invalid or unsafe request/response path."
        }
        exit 1
    }
    $reqFull = [System.IO.Path]::GetFullPath($RequestPath)
    $respFull = [System.IO.Path]::GetFullPath($ResponsePath)
    if ([System.IO.Path]::GetDirectoryName($reqFull) -ine [System.IO.Path]::GetDirectoryName($respFull)) {
        Write-HelperResponse -Path $ResponsePath -Success $false -ErrorText "Request and response files must be in the same helper folder."
        exit 1
    }
    $reqId = [System.IO.Path]::GetFileName($reqFull).Substring(4, 32)
    $respId = [System.IO.Path]::GetFileName($respFull).Substring(5, 32)
    if ($reqId -ine $respId) {
        Write-HelperResponse -Path $ResponsePath -Success $false -ErrorText "Request and response file ids do not match."
        exit 1
    }
    Invoke-HelperValidatedRequest -RequestPath $RequestPath -ResponsePath $ResponsePath
    exit 0
} catch {
    Write-HelperResponse -Path $ResponsePath -Success $false -ErrorText ("Helper error: " + $_.Exception.Message)
    exit 0
}
