#Requires -Version 5.1
<#
  Shared Pester test harness for SecureVault Backup Tool (ADV-12).

  Loads the function definitions from SecureVaultBackup.ps1 and
  SecureVault.Helper.ps1 through the PowerShell AST into an isolated dynamic
  module. Top-level GUI code is never executed, so the Pester suite runs on a
  clean Windows machine without diskpart, BitLocker, VSS, CFA or a real vault.

  The harness provides:
    - Assert-* helpers that work with both Pester 3.4 and Pester 5.x
    - Set-SecureVaultTestStub / Reset-SecureVaultTestHost function stubs
    - isolated APPDATA/LOCALAPPDATA env handling and temp directories
#>

function Assert-Equal {
    param($Actual, $Expected, [string]$Message = '')
    if ($Actual -is [array] -or $Expected -is [array]) {
        $a = (@($Actual) | ForEach-Object { [string]$_ }) -join '|'
        $e = (@($Expected) | ForEach-Object { [string]$_ }) -join '|'
        if ($a -cne $e) { throw "Assert-Equal failed: expected <$e> but got <$a>. $Message" }
        return
    }
    if ($Actual -cne $Expected) { throw "Assert-Equal failed: expected <$Expected> but got <$Actual>. $Message" }
}

function Assert-NotEqual {
    param($Actual, $Expected, [string]$Message = '')
    if ($Actual -eq $Expected) { throw "Assert-NotEqual failed: value should not be <$Actual>. $Message" }
}

function Assert-True {
    param($Condition, [string]$Message = '')
    if (-not [bool]$Condition) { throw "Assert-True failed. $Message" }
}

function Assert-False {
    param($Condition, [string]$Message = '')
    if ([bool]$Condition) { throw "Assert-False failed. $Message" }
}

function Assert-Null {
    param($Value, [string]$Message = '')
    if ($null -ne $Value) { throw "Assert-Null failed: got <$Value>. $Message" }
}

function Assert-NotNull {
    param($Value, [string]$Message = '')
    if ($null -eq $Value) { throw "Assert-NotNull failed. $Message" }
}

function Assert-Match {
    param([string]$Value, [string]$Pattern, [string]$Message = '')
    if ($Value -notmatch $Pattern) { throw "Assert-Match failed: <$Value> did not match /$Pattern/. $Message" }
}

function Assert-NotMatch {
    param([string]$Value, [string]$Pattern, [string]$Message = '')
    if ($Value -match $Pattern) { throw "Assert-NotMatch failed: <$Value> matched /$Pattern/. $Message" }
}

function Assert-Contains {
    param($Collection, $Item, [string]$Message = '')
    $found = $false
    foreach ($entry in @($Collection)) { if ($entry -eq $Item) { $found = $true; break } }
    if (-not $found) { throw "Assert-Contains failed: <$Item> was not found in <$(($Collection | ForEach-Object { [string]$_ }) -join ', ')> . $Message" }
}

function Assert-NotContains {
    param($Collection, $Item, [string]$Message = '')
    foreach ($entry in @($Collection)) {
        if ($entry -eq $Item) { throw "Assert-NotContains failed: <$Item> should not be present. $Message" }
    }
}

function Assert-GreaterThan {
    param($Actual, $Expected, [string]$Message = '')
    if (-not ($Actual -gt $Expected)) { throw "Assert-GreaterThan failed: expected <$Actual> > <$Expected>. $Message" }
}

function Assert-LessThan {
    param($Actual, $Expected, [string]$Message = '')
    if (-not ($Actual -lt $Expected)) { throw "Assert-LessThan failed: expected <$Actual> < <$Expected>. $Message" }
}

function Assert-Throws {
    param([scriptblock]$ScriptBlock, [string]$Pattern = '', [string]$Message = '')
    $threw = $false
    $errorText = ''
    try { & $ScriptBlock | Out-Null } catch { $threw = $true; $errorText = [string]$_.Exception.Message }
    if (-not $threw) { throw "Assert-Throws failed: expected an exception. $Message" }
    if ($Pattern -and $errorText -notmatch $Pattern) {
        throw "Assert-Throws failed: exception '$errorText' did not match /$Pattern/. $Message"
    }
    return $errorText
}

function Assert-NoThrow {
    param([scriptblock]$ScriptBlock, [string]$Message = '')
    try { & $ScriptBlock | Out-Null } catch { throw "Assert-NoThrow failed: $($_.Exception.Message). $Message" }
}

function Get-TestCalls {
    param([string]$Name = '')
    $calls = @()
    if ($null -ne $global:SecureVaultTestCalls) {
        if ($global:SecureVaultTestCalls -is [System.Collections.Generic.List[object]]) {
            $calls = $global:SecureVaultTestCalls.ToArray()
        } else {
            $calls = @($global:SecureVaultTestCalls)
        }
    }
    if ([string]::IsNullOrWhiteSpace($Name)) { return ,$calls }
    $matched = @()
    foreach ($c in $calls) { if ($c.Name -eq $Name) { $matched += $c } }
    return ,$matched
}

function Get-TestLogLines {
    $lines = @(Get-SecureVaultTestState -Name 'LogLines')
    if ($lines.Count -eq 0) { return ,@() }
    return ,$lines
}

function New-TestTempDir {
    param([string]$Prefix = 'sv')
    $rt = $global:SecureVaultTestRuntime
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("SecureVaultTests_" + $Prefix + "_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    if ($rt -and $rt.TempDirs) { $rt.TempDirs.Add($path) | Out-Null }
    return $path
}

function Remove-SecureVaultTestTempDirs {
    $rt = $global:SecureVaultTestRuntime
    if (-not $rt -or -not $rt.TempDirs) { return }
    foreach ($dir in $rt.TempDirs.ToArray()) {
        try {
            if (Test-Path -LiteralPath $dir) {
                Get-ChildItem -LiteralPath $dir -Force -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
                    try { $_.Attributes = 'Normal' } catch { }
                }
                Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
            }
        } catch { }
    }
    $rt.TempDirs.Clear()
}

function New-TestAppDataSandbox {
    $root = New-TestTempDir 'appdata'
    $roaming = Join-Path $root 'AppData\Roaming'
    $local = Join-Path $root 'AppData\Local'
    New-Item -ItemType Directory -Path (Join-Path $roaming 'SecureVaultTool') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $local 'SecureVaultTool\helper') -Force | Out-Null
    $env:APPDATA = $roaming
    $env:LOCALAPPDATA = $local
    Reset-SecureVaultTestHost
    return $root
}

function Initialize-SecureVaultTests {
    $root = Split-Path -Parent $PSScriptRoot
    if ($PSVersionTable.PSVersion.Major -lt 6) {
        try { Add-Type -AssemblyName System.Security -ErrorAction Stop } catch { }
    }
    if (-not $global:SecureVaultTestRuntime) {
        $global:SecureVaultTestRuntime = @{
            Root                = $null
            Module              = $null
            OriginalAppData     = $env:APPDATA
            OriginalLocalAppData = $env:LOCALAPPDATA
            TempDirs            = New-Object System.Collections.Generic.List[string]
        }
    }
    $rt = $global:SecureVaultTestRuntime

    if ($null -eq $rt.Module -or $rt.Root -ne $root) {
        $rt.Root = $root

        $mainPath = Join-Path $root 'SecureVaultBackup.ps1'
        $helperPath = Join-Path $root 'SecureVault.Helper.ps1'

        $parseText = {
            param([string]$Path)
            $text = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
            $tokens = $null
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
            return $ast
        }
        $getFunctionText = {
            param($Ast)
            $defs = $Ast.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
            }, $true)
            $ordered = @($defs | Sort-Object { $_.Extent.StartOffset })
            return (($ordered | ForEach-Object { $_.Extent.Text }) -join "`r`n`r`n")
        }

        $mainAst = & $parseText $mainPath
        $helperAst = & $parseText $helperPath
        if ($mainAst -eq $null -or $helperAst -eq $null) { throw 'Could not parse application scripts for the test host.' }

        $mainFunctions = & $getFunctionText $mainAst
        $helperFunctions = & $getFunctionText $helperAst

        # Helper top-level constants (version and 18-operation allowlist) are safe
        # simple assignments; extract them from the AST instead of executing the
        # helper's top-level request-processing code.
        $helperConstants = ''
        foreach ($stmt in @($helperAst.EndBlock.Statements)) {
            if ($stmt -is [System.Management.Automation.Language.AssignmentStatementAst]) {
                $txt = $stmt.Extent.Text
                if ($txt -match '^\$script:Helper(Version|Operations)\s*=') {
                    $helperConstants += $txt + "`r`n"
                }
            }
        }

        $moduleSupport = @'
$script:LogLines = New-Object System.Collections.Generic.List[string]
$script:LogBox = $null
$script:AutoLogFile = $null
$script:SilentMode = $false
$script:form = $null
$script:CurrentProfile = 'Default'
$script:ProfileVaults = @()
$script:SelectedVaultId = 'primary'
$script:SelectedVaultName = 'Main Vault'
$script:LegacyVaultConfig = $false
$script:VaultDriveLetters = @('V','W','X','Y','Z','B','Q')
$script:TaskName = 'SecureVaultAutoBackup'
$script:NotificationTemplates = @{}
$script:ActiveNotificationConfig = $null
$script:MonitorBurstThreshold = 20
$script:MonitorBurstWindowSeconds = 10
$script:SourceExcludeRules = @{}
$script:SuppressSourceRuleEvents = $false
$script:VaultMountLetter = $null
$script:BackupInProgress = $false
$script:LockInProgress = $false
$script:PrivilegeSeparation = $false
$script:PrivilegeHelperPath = ''
$script:PrivilegeHelperSession = $null
$script:AutoLogFile = $null
$script:ConfigPath = Join-Path $env:APPDATA 'SecureVaultTool\config.json'
$script:ProfilesPath = Join-Path $env:APPDATA 'SecureVaultTool\profiles.json'
$script:PwdFile = Join-Path $env:APPDATA 'SecureVaultTool\vaultpwd.dat'
$script:HistoryPath = Join-Path $env:APPDATA 'SecureVaultTool\backup_history.json'
$script:VhdHashPath = Join-Path $env:APPDATA 'SecureVaultTool\vault_hash.dat'
$script:OffsiteStatusPath = Join-Path $env:APPDATA 'SecureVaultTool\offsite_status.json'
$script:AuditLogPath = Join-Path $env:APPDATA 'SecureVaultTool\audit_log.jsonl'
$script:__TestStubBackups = @{}

function Set-SecureVaultTestState {
    param([hashtable]$Values)
    if ($null -eq $Values) { return }
    foreach ($k in @($Values.Keys)) {
        Set-Variable -Name ([string]$k) -Value $Values[$k] -Scope Script -Force
    }
}

function Get-SecureVaultTestState {
    param([string]$Name)
    $v = Get-Variable -Name $Name -Scope Script -ErrorAction SilentlyContinue
    if ($null -eq $v) { return $null }
    return $v.Value
}

function Set-SecureVaultTestStub {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Body
    )
    if (-not $script:__TestStubBackups.ContainsKey($Name)) {
        $cmd = Get-Command -Name $Name -CommandType Function -ErrorAction SilentlyContinue | Select-Object -First 1
        $script:__TestStubBackups[$Name] = if ($cmd) { $cmd.ScriptBlock } else { $null }
    }
    Set-Item -Path ("function:script:" + $Name) -Value $Body -Force
}

function Restore-SecureVaultTestStubs {
    foreach ($name in @($script:__TestStubBackups.Keys)) {
        $orig = $script:__TestStubBackups[$name]
        if ($null -eq $orig) {
            Remove-Item -Path ("function:" + $name) -Force -ErrorAction SilentlyContinue
        } else {
            Set-Item -Path ("function:script:" + $name) -Value $orig -Force
        }
    }
    $script:__TestStubBackups = @{}
}

function Reset-SecureVaultTestHost {
    Restore-SecureVaultTestStubs

    # Default no-op sleep so lifecycle/lock retry paths never slow the suite.
    Set-SecureVaultTestStub -Name 'Start-Sleep' -Body {
        param($Seconds = 0, [int]$Milliseconds = 0)
        [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Start-Sleep'; Args = @{ Seconds = $Seconds; Milliseconds = $Milliseconds } })
    }

    $script:LogLines = New-Object System.Collections.Generic.List[string]
    $script:LogBox = $null
    $script:AutoLogFile = $null
    $script:SilentMode = $false
    $script:form = $null
    $script:CurrentProfile = 'Default'
    $script:ProfileVaults = @()
    $script:SelectedVaultId = 'primary'
    $script:SelectedVaultName = 'Main Vault'
    $script:LegacyVaultConfig = $false
    $script:VaultDriveLetters = @('V','W','X','Y','Z','B','Q')
    $script:TaskName = 'SecureVaultAutoBackup'
    $script:NotificationTemplates = @{}
    $script:ActiveNotificationConfig = $null
    $script:MonitorBurstThreshold = 20
    $script:MonitorBurstWindowSeconds = 10
    $script:SourceExcludeRules = @{}
    $script:SuppressSourceRuleEvents = $false
    $script:VaultMountLetter = $null
    $script:BackupInProgress = $false
    $script:LockInProgress = $false
    $script:PrivilegeSeparation = $false
    $script:PrivilegeHelperPath = ''
    $script:PrivilegeHelperSession = $null
    $script:ConfigPath = Join-Path $env:APPDATA 'SecureVaultTool\config.json'
    $script:ProfilesPath = Join-Path $env:APPDATA 'SecureVaultTool\profiles.json'
    $script:PwdFile = Join-Path $env:APPDATA 'SecureVaultTool\vaultpwd.dat'
    $script:HistoryPath = Join-Path $env:APPDATA 'SecureVaultTool\backup_history.json'
    $script:VhdHashPath = Join-Path $env:APPDATA 'SecureVaultTool\vault_hash.dat'
    $script:OffsiteStatusPath = Join-Path $env:APPDATA 'SecureVaultTool\offsite_status.json'
    $script:AuditLogPath = Join-Path $env:APPDATA 'SecureVaultTool\audit_log.jsonl'
    $script:MonitorAlertCooldown = @{}
    $script:MonitorBackupPaused = $false
    $script:MonitorPauseReason = ''
}
'@

        $moduleCode = $mainFunctions + "`r`n" + $helperFunctions + "`r`n" + $helperConstants + "`r`n" + $moduleSupport
        $module = New-Module -Name 'SecureVaultTestHost' -ScriptBlock ([scriptblock]::Create($moduleCode))
        Import-Module -ModuleInfo $module -Global -Force -WarningAction SilentlyContinue
        $rt.Module = $module
    }

    $env:APPDATA = $rt.OriginalAppData
    $env:LOCALAPPDATA = $rt.OriginalLocalAppData
    Remove-SecureVaultTestTempDirs
    $global:SecureVaultTestCalls = New-Object System.Collections.Generic.List[object]
    Reset-SecureVaultTestHost
}
