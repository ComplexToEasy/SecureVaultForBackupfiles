#Requires -Version 5.1

Describe 'Configuration, profiles and migration (ADV-12)' {
    BeforeEach {
        . (Join-Path $PSScriptRoot 'TestHarness.ps1')
        Initialize-SecureVaultTests
    }

    AfterEach {
        Remove-SecureVaultTestTempDirs
    }

    Context 'Profile paths and storage scoping' {
        It 'Get-ProfileStorageToken returns empty for Default and sanitizes named profiles' {
            Assert-Equal '' (Get-ProfileStorageToken -ProfileName 'Default')
            Assert-Equal '' (Get-ProfileStorageToken -ProfileName '')
            Assert-Equal '' (Get-ProfileStorageToken -ProfileName '   ')
            Assert-Equal '_Work' (Get-ProfileStorageToken -ProfileName 'Work')
            Assert-Equal '_Work_Profile_2' (Get-ProfileStorageToken -ProfileName 'Work Profile-2')
        }

        It 'Get-VaultStoragePaths scopes primary, named-profile, non-primary and legacy files' {
            $null = New-TestAppDataSandbox
            $base = Join-Path $env:APPDATA 'SecureVaultTool'

            $def = Get-VaultStoragePaths -ProfileName 'Default' -VaultId 'primary'
            Assert-Equal (Join-Path $base 'vaultpwd.dat') $def.Pwd
            Assert-Equal (Join-Path $base 'backup_history.json') $def.History
            Assert-Equal (Join-Path $base 'vault_hash.dat') $def.Hash
            Assert-Equal (Join-Path $base 'source_baseline.json') $def.Baseline
            Assert-Equal (Join-Path $base 'offsite_status.json') $def.Offsite
            Assert-Equal (Join-Path $base 'audit_log.jsonl') $def.Audit

            $work = Get-VaultStoragePaths -ProfileName 'Work' -VaultId 'primary'
            Assert-Equal (Join-Path $base 'vaultpwd_Work.dat') $work.Pwd
            Assert-Equal (Join-Path $base 'backup_history_Work.json') $work.History
            Assert-Equal (Join-Path $base 'vault_hash_Work.dat') $work.Hash
            Assert-Equal (Join-Path $base 'source_baseline_Work.json') $work.Baseline
            Assert-Equal (Join-Path $base 'offsite_status_Work.json') $work.Offsite
            Assert-Equal (Join-Path $base 'audit_log_Work.jsonl') $work.Audit

            $vp = Get-VaultStoragePaths -ProfileName 'Work' -VaultId 'v_ABC-1'
            Assert-Equal (Join-Path $base 'vaultpwd_Work_v_ABC_1.dat') $vp.Pwd
            Assert-Equal (Join-Path $base 'backup_history_Work_v_ABC_1.json') $vp.History
            Assert-Equal (Join-Path $base 'audit_log_Work_v_ABC_1.jsonl') $vp.Audit
            Assert-Equal (Join-Path $base 'source_baseline_Work_v_ABC_1.json') $vp.Baseline

            $legacy = Get-VaultStoragePaths -ProfileName 'Work' -VaultId 'v_ABC-1' -Legacy
            Assert-Equal (Join-Path $base 'vaultpwd_Work.dat') $legacy.Pwd
            Assert-Equal (Join-Path $base 'backup_history.json') $legacy.History
            Assert-Equal (Join-Path $base 'vault_hash.dat') $legacy.Hash
            Assert-Equal (Join-Path $base 'audit_log.jsonl') $legacy.Audit
        }

        It 'Update-VaultStoragePaths copies the selected scope into script variables' {
            $null = New-TestAppDataSandbox
            $base = Join-Path $env:APPDATA 'SecureVaultTool'
            Set-SecureVaultTestState @{ CurrentProfile = 'Work'; SelectedVaultId = 'v_2' }
            Update-VaultStoragePaths
            Assert-Equal (Join-Path $base 'vaultpwd_Work_v_2.dat') (Get-SecureVaultTestState -Name 'PwdFile')
            Assert-Equal (Join-Path $base 'backup_history_Work_v_2.json') (Get-SecureVaultTestState -Name 'HistoryPath')
            Assert-Equal (Join-Path $base 'vault_hash_Work_v_2.dat') (Get-SecureVaultTestState -Name 'VhdHashPath')
            Assert-Equal (Join-Path $base 'offsite_status_Work_v_2.json') (Get-SecureVaultTestState -Name 'OffsiteStatusPath')
            Assert-Equal (Join-Path $base 'audit_log_Work_v_2.jsonl') (Get-SecureVaultTestState -Name 'AuditLogPath')

            Update-VaultStoragePaths -Legacy
            Assert-Equal (Join-Path $base 'backup_history.json') (Get-SecureVaultTestState -Name 'HistoryPath')
            Assert-Equal (Join-Path $base 'vault_hash.dat') (Get-SecureVaultTestState -Name 'VhdHashPath')
        }

        It 'ConvertTo-ScopedVaultStorage migrates legacy history/hash/audit files for a named profile' {
            $null = New-TestAppDataSandbox
            $base = Join-Path $env:APPDATA 'SecureVaultTool'
            $legacyHistory = Join-Path $base 'backup_history.json'
            $legacyHash = Join-Path $base 'vault_hash.dat'
            $legacyAudit = Join-Path $base 'audit_log.jsonl'
            $legacyHead = Join-Path $base 'audit_log.head.json'
            Set-Content -LiteralPath $legacyHistory -Value '[{"Status":"OK"}]' -Encoding UTF8
            Set-Content -LiteralPath $legacyHash -Value 'hash' -Encoding UTF8
            Set-Content -LiteralPath $legacyAudit -Value '{"Event":"Lock"}' -Encoding UTF8
            Set-Content -LiteralPath $legacyHead -Value '{"Count":1}' -Encoding UTF8
            Set-SecureVaultTestState @{
                CurrentProfile  = 'Work'
                SelectedVaultId = 'primary'
                LegacyVaultConfig = $true
            }

            ConvertTo-ScopedVaultStorage

            Assert-False ([bool](Get-SecureVaultTestState -Name 'LegacyVaultConfig'))
            Assert-True (Test-Path -LiteralPath (Join-Path $base 'backup_history_Work.json'))
            Assert-True (Test-Path -LiteralPath (Join-Path $base 'vault_hash_Work.dat'))
            Assert-True (Test-Path -LiteralPath (Join-Path $base 'audit_log_Work.jsonl'))
            Assert-True (Test-Path -LiteralPath (Join-Path $base 'audit_log_Work.head.json'))

            Set-SecureVaultTestState @{ LegacyVaultConfig = $false }
            Assert-NoThrow { ConvertTo-ScopedVaultStorage }
            Assert-False ([bool](Get-SecureVaultTestState -Name 'LegacyVaultConfig'))
        }

        It 'Get-ProfileConfigPath and Set-ProfileContext set safe profile-specific paths' {
            $null = New-TestAppDataSandbox
            $base = Join-Path $env:APPDATA 'SecureVaultTool'
            Assert-Equal (Join-Path $base 'config_Work_Profile_1.json') (Get-ProfileConfigPath -ProfileName 'Work Profile/1')
            Assert-Equal (Join-Path $base 'config_Default.json') (Get-ProfileConfigPath -ProfileName 'Default')

            Set-SecureVaultTestState @{ ProfileVaults = @('stale') }
            Set-ProfileContext -NewProfile 'Work Profile'
            Assert-Equal 'Work Profile' (Get-SecureVaultTestState -Name 'CurrentProfile')
            Assert-Equal (Join-Path $base 'config_Work_Profile.json') (Get-SecureVaultTestState -Name 'ConfigPath')
            Assert-Equal 0 @((Get-SecureVaultTestState -Name 'ProfileVaults')).Count
            Assert-Equal 'primary' (Get-SecureVaultTestState -Name 'SelectedVaultId')
            Assert-Equal 'Main Vault' (Get-SecureVaultTestState -Name 'SelectedVaultName')
            Assert-False ([bool](Get-SecureVaultTestState -Name 'LegacyVaultConfig'))
            Assert-Equal (Join-Path $base 'vaultpwd_Work_Profile.dat') (Get-SecureVaultTestState -Name 'PwdFile')

            Set-ProfileContext -NewProfile '   '
            Assert-Equal 'Default' (Get-SecureVaultTestState -Name 'CurrentProfile')
            Assert-Equal (Join-Path $base 'config.json') (Get-SecureVaultTestState -Name 'ConfigPath')
            Assert-Equal (Join-Path $base 'vaultpwd.dat') (Get-SecureVaultTestState -Name 'PwdFile')
        }

        It 'Get-Profiles returns Default, de-duplicates names and tolerates missing or corrupt files' {
            $null = New-TestAppDataSandbox
            Assert-Equal @('Default') @(Get-Profiles)

            $profilesPath = Join-Path $env:APPDATA 'SecureVaultTool\profiles.json'
            Set-Content -LiteralPath $profilesPath -Value (@{ Profiles = @('Work', 'Work', 'Home', '', 'Default') } | ConvertTo-Json) -Encoding UTF8
            $list = @(Get-Profiles)
            Assert-Equal 3 $list.Count
            Assert-Equal 'Default' $list[0]
            Assert-Equal 'Work' $list[1]
            Assert-Equal 'Home' $list[2]

            Set-Content -LiteralPath $profilesPath -Value '{ broken' -Encoding UTF8
            Assert-Equal @('Default') @(Get-Profiles)
        }
    }

    Context 'Vault entry normalization' {
        It 'Get-DefaultVaultSettings exposes the expected current defaults' {
            $d = Get-DefaultVaultSettings
            Assert-Equal '5120' $d.SizeMB
            Assert-Equal 5 $d.KeepBackups
            Assert-Equal $true $d.ChkEncrypt
            Assert-Equal $true $d.ChkReadOnly
            Assert-Equal $true $d.ChkVSS
            Assert-Equal $true $d.ChkCFA
            Assert-Equal '*.tmp  *.log  ~$*  Thumbs.db' $d.ExcludePatterns
            Assert-Equal 7 $d.GfsDaily
            Assert-Equal 4 $d.GfsWeekly
            Assert-Equal 12 $d.GfsMonthly
            Assert-Equal 3 $d.GfsYearly
            Assert-Equal $true $d.CatchUpMissedBackups
            Assert-Equal $false $d.RunOnACPowerOnly
            Assert-Equal $false $d.RequireNetwork
            Assert-Equal 0 $d.BandwidthLimitKBps
            Assert-Equal 'Off' $d.OffsiteProvider
            Assert-Equal 30 $d.OffsiteRetentionDays
            Assert-Equal 5 $d.OffsiteKeepCopies
            Assert-Equal 'COMPLIANCE' $d.OffsiteS3ObjectLockMode
            Assert-Equal 'Info' $d.AlertMinSeverity
            Assert-Equal 587 $d.EmailSmtpPort
            Assert-Equal $true $d.EmailUseSsl
            Assert-Equal 3 $d.DeadManSwitchDays
            Assert-Equal 'HTML' $d.ReportFormat
            Assert-Equal $true $d.ReportIncludeTrendSummary
        }

        It 'Get-VaultEntryField reads hashtables and objects with a default' {
            $ht = @{ Id = 'primary'; Empty = $null }
            Assert-Equal 'primary' (Get-VaultEntryField -Entry $ht -Name 'Id' -Default 'x')
            Assert-Equal 'x' (Get-VaultEntryField -Entry $ht -Name 'Missing' -Default 'x')
            Assert-Equal 'x' (Get-VaultEntryField -Entry $ht -Name 'Empty' -Default 'x')
            $obj = [PSCustomObject]@{ Id = 'v_1'; Name = 'Vault' }
            Assert-Equal 'v_1' (Get-VaultEntryField -Entry $obj -Name 'Id' -Default 'x')
            Assert-Equal 'fallback' (Get-VaultEntryField -Entry $obj -Name 'Nope' -Default 'fallback')
            Assert-Equal 'fallback' (Get-VaultEntryField -Entry $null -Name 'Id' -Default 'fallback')
        }

        It 'ConvertTo-VaultEntryHashtable fills ids, names and mount letters' {
            $h = ConvertTo-VaultEntryHashtable -Entry @{ VhdPath = 'D:\Vaults\Family Backup.vhd' }
            Assert-Equal 'primary' $h.Id
            Assert-Equal 'Family Backup' $h.Name
            Assert-Equal 0 $h.DriveLetterIdx
            Assert-Equal 'V' $h.MountLetter
            Assert-Equal 'D:\Vaults\Family Backup.vhd' $h.VhdPath

            $h2 = ConvertTo-VaultEntryHashtable -Entry ([PSCustomObject]@{ Name = 'Archive'; MountLetter = 'z:'; DriveLetterIdx = 99 })
            Assert-Equal 'primary' $h2.Id
            Assert-Equal 'Archive' $h2.Name
            Assert-Equal 4 $h2.DriveLetterIdx
            Assert-Equal 'Z' $h2.MountLetter

            $h3 = ConvertTo-VaultEntryHashtable -Entry @{ Id = '  v_2  '; Name = '  Work  '; DriveLetterIdx = 2 } -DefaultId 'x' -FallbackName 'FB'
            Assert-Equal 'v_2' $h3.Id
            Assert-Equal 'Work' $h3.Name
            Assert-Equal 'X' $h3.MountLetter

            $h4 = ConvertTo-VaultEntryHashtable -Entry @{ DriveLetterIdx = 'bogus'; MountLetter = 'not-a-letter' } -DefaultId 'px' -FallbackName 'FB'
            Assert-Equal 'px' $h4.Id
            Assert-Equal 'FB' $h4.Name
            Assert-Equal 0 $h4.DriveLetterIdx
            Assert-Equal 'V' $h4.MountLetter

            $h5 = ConvertTo-VaultEntryHashtable -Entry $null -DefaultId 'prim' -FallbackName ''
            Assert-Equal 'prim' $h5.Id
            Assert-Equal 'Main Vault' $h5.Name
        }

        It 'Get-NormalizedVaultList creates a default entry and deduplicates ids and names' {
            $def = @(Get-NormalizedVaultList -RawVaults @())
            Assert-Equal 1 $def.Count
            Assert-Equal 'primary' $def[0].Id
            Assert-Equal 'Main Vault' $def[0].Name
            Assert-Equal 'V' $def[0].MountLetter
            Assert-Equal '5120' $def[0].SizeMB

            $raw = @(
                @{ Id = 'x'; Name = 'Same'; VhdPath = 'D:\a.vhd'; DriveLetterIdx = 0 },
                @{ Id = 'x'; Name = 'Same'; VhdPath = 'D:\b.vhd'; DriveLetterIdx = 99; MountLetter = 'z:' },
                @{ Name = 'Third'; VhdPath = 'D:\c.vhd'; DriveLetterIdx = 2 }
            )
            $list = @(Get-NormalizedVaultList -RawVaults $raw)
            Assert-Equal 3 $list.Count
            Assert-Equal 'x' $list[0].Id
            Assert-Equal 'Same' $list[0].Name
            Assert-Match $list[1].Id '^v_[0-9a-f]{8}$'
            Assert-Equal 'Same (2)' $list[1].Name
            Assert-Equal 4 $list[1].DriveLetterIdx
            Assert-Equal 'Z' $list[1].MountLetter
            Assert-Match $list[2].Id '^v_[0-9a-f]{8}$'
            Assert-Equal 'Third' $list[2].Name
            Assert-Equal 'X' $list[2].MountLetter

            $legacy = @(Get-NormalizedVaultList -RawVaults $null -LegacyConfig @{ VhdPath = 'D:\Old.vhd'; SizeMB = '2048'; GfsEnabled = $true })
            Assert-Equal 1 $legacy.Count
            Assert-Equal 'primary' $legacy[0].Id
            Assert-Equal 'Old' $legacy[0].Name
            Assert-Equal '2048' $legacy[0].SizeMB
            Assert-Equal $true $legacy[0].GfsEnabled
            Assert-Equal 'V' $legacy[0].MountLetter
        }

        It 'Merge-VaultIntoConfig and ConvertTo-VaultConfigObject flatten vault fields' {
            $root = [PSCustomObject]@{ SelectedVaultId = 'v_1'; SelectedVault = 'Work'; Stale = 'root' }
            $entry = @{ Id = 'v_1'; Name = 'Work'; MountLetter = 'W'; VhdPath = 'D:\work.vhd'; SizeMB = '4096' }
            $merged = Merge-VaultIntoConfig -Config $root -Entry $entry
            Assert-Equal 'D:\work.vhd' $merged.VhdPath
            Assert-Equal '4096' $merged.SizeMB
            Assert-Equal 'v_1' $merged.SelectedVaultId
            Assert-Equal 'Work' $merged.SelectedVault
            Assert-Null $merged.MountLetter
            Assert-Null $merged.Id
            Assert-Null $merged.Name

            $obj = ConvertTo-VaultConfigObject -Entry $entry
            Assert-Equal 'v_1' $obj.Id
            Assert-Equal 'Work' $obj.Name
            Assert-Equal 'W' $obj.MountLetter
            Assert-Equal 'D:\work.vhd' $obj.VhdPath
        }

        It 'Find-VaultEntry and Get-SelectedVaultEntry resolve by id/name with fallback' {
            $vaults = @(
                [PSCustomObject]@{ Id = 'primary'; Name = 'Main Vault' },
                [PSCustomObject]@{ Id = 'v_2'; Name = 'Archive' }
            )
            Set-SecureVaultTestState @{ ProfileVaults = $vaults; SelectedVaultId = 'v_2'; SelectedVaultName = 'Archive' }
            Assert-Equal 'Archive' (Find-VaultEntry -Id 'v_2').Name
            Assert-Equal 'Archive' (Find-VaultEntry -Name 'archive').Name
            Assert-Equal 'primary' (Find-VaultEntry -Id 'missing' -Name 'main vault').Id
            Assert-Null (Find-VaultEntry -Id 'missing')
            Assert-Equal 'Archive' (Get-SelectedVaultEntry).Name

            Set-SecureVaultTestState @{ SelectedVaultId = 'gone' }
            Assert-Equal 'Main Vault' (Get-SelectedVaultEntry).Name

            Set-SecureVaultTestState @{ ProfileVaults = @(); SelectedVaultId = 'primary' }
            Assert-Null (Get-SelectedVaultEntry)
        }

        It 'Test-VaultNameValid and Test-VaultNameExists enforce name safety and duplicates' {
            Assert-True (Test-VaultNameValid -Name 'Vault 1 (work)')
            Assert-True (Test-VaultNameValid -Name 'A_B-C.D+E@F#G')
            Assert-False (Test-VaultNameValid -Name '')
            Assert-False (Test-VaultNameValid -Name 'bad|name')
            Assert-False (Test-VaultNameValid -Name 'bad/name')
            Assert-False (Test-VaultNameValid -Name 'quote"name')
            Assert-False (Test-VaultNameValid -Name ('x' * 61))

            $vaults = @(
                [PSCustomObject]@{ Id = 'primary'; Name = 'Main Vault' },
                [PSCustomObject]@{ Id = 'v_2'; Name = 'Archive' }
            )
            Set-SecureVaultTestState @{ ProfileVaults = $vaults; SelectedVaultId = 'v_2'; SelectedVaultName = 'Archive' }
            Assert-True (Test-VaultNameExists -Name 'archive')
            Assert-False (Test-VaultNameExists -Name 'archive' -IgnoreId 'v_2')
            Assert-False (Test-VaultNameExists -Name 'Missing')
            Set-SecureVaultTestState @{ ProfileVaults = @(); SelectedVaultId = 'primary'; SelectedVaultName = 'Main Vault' }
            Assert-True (Test-VaultNameExists -Name 'Main Vault')
            Assert-False (Test-VaultNameExists -Name 'Main Vault' -IgnoreId 'primary')
        }

        It 'New-ProfileVaultRecord picks the first unused drive letter and fills defaults' {
            Set-SecureVaultTestState @{
                ProfileVaults = @(
                    @{ Id = 'primary'; Name = 'Main'; DriveLetterIdx = 0 },
                    @{ Id = 'v_x'; Name = 'Other'; DriveLetterIdx = 2 }
                )
            }
            $rec = New-ProfileVaultRecord -Name '  Extra  '
            Assert-Equal 'Extra' $rec.Name
            Assert-Match $rec.Id '^v_[0-9a-f]{8}$'
            Assert-Equal 1 $rec.DriveLetterIdx
            Assert-Equal 'W' $rec.MountLetter
            Assert-Equal '5120' $rec.SizeMB
            Assert-Equal 5 $rec.KeepBackups
            Assert-Equal 0 @($rec.Sources).Count
        }

        It 'Add-ProfileVaultEntry renames the implicit primary and then adds a numbered vault' {
            $null = New-TestAppDataSandbox
            Set-SecureVaultTestState @{
                CurrentProfile     = 'Default'
                ProfileVaults      = @(Get-NormalizedVaultList -RawVaults @())
                SelectedVaultId    = 'primary'
                SelectedVaultName  = 'Main Vault'
                LegacyVaultConfig  = $false
            }
            Set-SecureVaultTestStub -Name 'Update-VaultSelector' -Body {
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Update-VaultSelector'; Args = @{} })
            }
            Set-SecureVaultTestStub -Name 'Apply-VaultSettingsToUI' -Body {
                param($Config)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Apply-VaultSettingsToUI'; Args = @{ Config = $Config } })
            }
            Set-SecureVaultTestStub -Name 'Sync-CurrentVaultEntry' -Body {
                return @{ SizeMB = '5120' }
            }

            Assert-Throws { Add-ProfileVaultEntry -Name 'bad|name' } -Pattern 'Invalid vault name'
            Assert-Throws { Add-ProfileVaultEntry -Name 'Main Vault' } -Pattern 'already exists'

            $first = Add-ProfileVaultEntry -Name 'Work'
            Assert-Equal 'primary' $first.Id
            Assert-Equal 'Work' $first.Name
            Assert-Equal 1 @((Get-SecureVaultTestState -Name 'ProfileVaults')).Count
            Assert-Equal 'primary' (Get-SecureVaultTestState -Name 'SelectedVaultId')
            Assert-Equal 'Work' (Get-SecureVaultTestState -Name 'SelectedVaultName')
            Assert-Equal 0 (Get-TestCalls 'Apply-VaultSettingsToUI').Count
            Assert-Equal 1 (Get-TestCalls 'Update-VaultSelector').Count

            $second = Add-ProfileVaultEntry -Name 'Archive'
            Assert-Match $second.Id '^v_[0-9a-f]{8}$'
            Assert-Equal 'Archive' $second.Name
            Assert-Equal 1 $second.DriveLetterIdx
            Assert-Equal 'W' $second.MountLetter
            Assert-Equal 2 @((Get-SecureVaultTestState -Name 'ProfileVaults')).Count
            Assert-Equal $second.Id (Get-SecureVaultTestState -Name 'SelectedVaultId')
            Assert-Equal 'Archive' (Get-SecureVaultTestState -Name 'SelectedVaultName')
            Assert-Equal 1 (Get-TestCalls 'Apply-VaultSettingsToUI').Count
            Assert-Equal 2 (Get-TestCalls 'Update-VaultSelector').Count

            Assert-Throws { Add-ProfileVaultEntry -Name 'archive' } -Pattern 'already exists'
        }
    }

    Context 'DPAPI config save/load and migration' {
        It 'Save-Config encrypts the vault list and Load-Config restores settings and selection' {
            $null = New-TestAppDataSandbox
            $cfgPath = Join-Path $env:APPDATA 'SecureVaultTool\config.json'
            $vaults = @(Get-NormalizedVaultList -RawVaults @(
                @{ Id = 'primary'; Name = 'Main'; VhdPath = 'D:\main.vhd'; DriveLetterIdx = 0 },
                @{ Id = 'v_second'; Name = 'Second'; VhdPath = 'D:\second.vhd'; DriveLetterIdx = 1 }
            ))
            Set-SecureVaultTestState @{
                CurrentProfile    = 'Default'
                ProfileVaults     = $vaults
                SelectedVaultId   = 'v_second'
                SelectedVaultName = 'Second'
                LegacyVaultConfig = $false
            }
            $global:TestSyncSettings = @{
                SizeMB             = '8192'
                VhdPath            = 'D:\second.vhd'
                GfsEnabled         = $true
                CatchUpMissedBackups = $false
                AlertMinSeverity   = 'Warning'
                EmailEnabled       = $true
                OffsiteProvider    = 'Folder'
            }
            Set-SecureVaultTestStub -Name 'Sync-CurrentVaultEntry' -Body { return $global:TestSyncSettings }

            Save-Config

            Assert-True (Test-Path -LiteralPath $cfgPath)
            $rawBytes = [System.IO.File]::ReadAllBytes($cfgPath)
            Assert-True ($rawBytes.Length -gt 0)
            $plainText = [System.Text.Encoding]::UTF8.GetString($rawBytes)
            Assert-False ($plainText -match 'GfsEnabled')
            Assert-Throws { $plainText | ConvertFrom-Json } -Pattern '.'

            $decrypted = [System.Text.Encoding]::UTF8.GetString(
                [System.Security.Cryptography.ProtectedData]::Unprotect($rawBytes, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser))
            $obj = $decrypted | ConvertFrom-Json
            Assert-Equal 'Default' $obj.Profile
            Assert-Equal 'Second' $obj.SelectedVault
            Assert-Equal 'v_second' $obj.SelectedVaultId
            Assert-Equal 2 @($obj.Vaults).Count
            Assert-Equal 'v_second' $obj.Vaults[1].Id
            Assert-Equal 'Second' $obj.Vaults[1].Name
            Assert-Equal '8192' $obj.SizeMB
            Assert-Equal $true $obj.GfsEnabled
            Assert-Equal 'Warning' $obj.AlertMinSeverity
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'Settings saved \(DPAPI-encrypted\)' }).Count -gt 0)

            Set-SecureVaultTestState @{
                ProfileVaults     = @()
                SelectedVaultId   = 'primary'
                SelectedVaultName = 'Main Vault'
                LegacyVaultConfig = $false
            }
            $global:TestAppliedConfig = $null
            Set-SecureVaultTestStub -Name 'Apply-VaultSettingsToUI' -Body {
                param($Config)
                $global:TestAppliedConfig = $Config
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Apply-VaultSettingsToUI'; Args = @{ Config = $Config } })
            }
            Set-SecureVaultTestStub -Name 'Update-VaultSelector' -Body {
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Update-VaultSelector'; Args = @{} })
            }

            Load-Config

            Assert-Equal 2 @((Get-SecureVaultTestState -Name 'ProfileVaults')).Count
            Assert-Equal 'v_second' (Get-SecureVaultTestState -Name 'SelectedVaultId')
            Assert-Equal 'Second' (Get-SecureVaultTestState -Name 'SelectedVaultName')
            Assert-False ([bool](Get-SecureVaultTestState -Name 'LegacyVaultConfig'))
            Assert-NotNull $global:TestAppliedConfig
            Assert-Equal 'Warning' $global:TestAppliedConfig.AlertMinSeverity
            Assert-Equal '8192' $global:TestAppliedConfig.SizeMB
            Assert-Equal 'Second' $global:TestAppliedConfig.SelectedVault
            Assert-Equal 1 (Get-TestCalls 'Apply-VaultSettingsToUI').Count
            Assert-Equal 1 (Get-TestCalls 'Update-VaultSelector').Count
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'Last session settings restored' }).Count -gt 0)
        }

        It 'Load-Config migrates plain JSON and normalizes a legacy single-vault config' {
            $null = New-TestAppDataSandbox
            $base = Join-Path $env:APPDATA 'SecureVaultTool'
            $cfgPath = Join-Path $base 'config.json'
            $legacy = [ordered]@{
                Profile      = 'Default'
                VhdPath      = 'D:\Vaults\MyVault.vhd'
                SizeMB       = '2048'
                GfsEnabled   = $true
                ChkReadOnly  = $false
            }
            Set-Content -LiteralPath $cfgPath -Value ($legacy | ConvertTo-Json) -Encoding UTF8
            Set-SecureVaultTestState @{
                CurrentProfile    = 'Default'
                ProfileVaults     = @()
                SelectedVaultId   = 'primary'
                SelectedVaultName = 'Main Vault'
                LegacyVaultConfig = $false
            }
            $global:TestAppliedConfig = $null
            Set-SecureVaultTestStub -Name 'Apply-VaultSettingsToUI' -Body {
                param($Config)
                $global:TestAppliedConfig = $Config
            }
            Set-SecureVaultTestStub -Name 'Update-VaultSelector' -Body { }

            Load-Config

            Assert-True ([bool](Get-SecureVaultTestState -Name 'LegacyVaultConfig'))
            $vaults = @((Get-SecureVaultTestState -Name 'ProfileVaults'))
            Assert-Equal 1 $vaults.Count
            Assert-Equal 'primary' $vaults[0].Id
            Assert-Equal 'MyVault' $vaults[0].Name
            Assert-Equal 'D:\Vaults\MyVault.vhd' $vaults[0].VhdPath
            Assert-Equal '2048' $vaults[0].SizeMB
            Assert-Equal $true $vaults[0].GfsEnabled
            Assert-NotNull $global:TestAppliedConfig
            Assert-Equal $true $global:TestAppliedConfig.GfsEnabled
            Assert-Equal (Join-Path $base 'backup_history.json') (Get-SecureVaultTestState -Name 'HistoryPath')
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'Config migrated to DPAPI-encrypted format' }).Count -gt 0)

            $bytes = [System.IO.File]::ReadAllBytes($cfgPath)
            $notPlain = $false
            try { $null = ([System.Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json) } catch { $notPlain = $true }
            Assert-True $notPlain
            $decrypted = [System.Text.Encoding]::UTF8.GetString(
                [System.Security.Cryptography.ProtectedData]::Unprotect($bytes, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser))
            Assert-Match $decrypted 'MyVault\.vhd'
        }

        It 'Load-Config handles a missing config by resetting the profile fields' {
            $null = New-TestAppDataSandbox
            Set-SecureVaultTestState @{ CurrentProfile = 'Default' }
            Set-SecureVaultTestStub -Name 'Reset-ProfileFields' -Body {
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Reset-ProfileFields'; Args = @{} })
            }
            Set-SecureVaultTestStub -Name 'Update-VaultSelector' -Body {
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Update-VaultSelector'; Args = @{} })
            }

            Assert-NoThrow { Load-Config }
            Assert-Equal 1 (Get-TestCalls 'Reset-ProfileFields').Count
            Assert-Equal 1 (Get-TestCalls 'Update-VaultSelector').Count
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'No saved config yet' }).Count -gt 0)
        }

        It 'Save-Config catches write failures and logs a warning' {
            $null = New-TestAppDataSandbox
            $blocked = Join-Path $env:APPDATA 'blocked'
            Set-Content -LiteralPath $blocked -Value 'not a directory' -Encoding ASCII
            Set-SecureVaultTestState @{
                ConfigPath        = Join-Path $blocked 'config.json'
                CurrentProfile    = 'Default'
                ProfileVaults     = @()
                SelectedVaultId   = 'primary'
                SelectedVaultName = 'Main Vault'
                LegacyVaultConfig = $false
            }
            Set-SecureVaultTestStub -Name 'Sync-CurrentVaultEntry' -Body { return @{ SizeMB = '5120' } }
            Set-SecureVaultTestStub -Name 'Test-Path' -Body {
                [CmdletBinding()]
                param([string]$LiteralPath, [string]$Path, [string]$PathType)
                return (Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath)
            }

            Assert-NoThrow { Save-Config }
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'Could not save config' }).Count -gt 0)
        }
    }
}
