#Requires -Version 5.1

Describe 'CFA, read-only, WORM and restore paths (ADV-12)' {
    BeforeEach {
        . (Join-Path $PSScriptRoot 'TestHarness.ps1')
        Initialize-SecureVaultTests
    }

    AfterEach {
        Remove-SecureVaultTestTempDirs
    }

    Context 'Controlled Folder Access and read-only attribute' {
        It 'Grant-CFAHostAccess uses the helper and reports whether attrib.exe was newly allowed' {
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $true }
            Set-SecureVaultTestStub -Name 'Invoke-PrivilegedHelper' -Body {
                param([string]$Operation, $Arguments)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-PrivilegedHelper'; Args = @{ Operation = $Operation; Arguments = $Arguments } })
                if ($global:TestCfaChanged) {
                    return [PSCustomObject]@{ Success = $true; Data = @{ Changed = $true; Message = 'CFA allowed attrib.exe' }; Error = '' }
                }
                return [PSCustomObject]@{ Success = $true; Data = @{ Changed = $false; Message = 'already allowed' }; Error = '' }
            }

            $global:TestCfaChanged = $true
            Assert-True (Grant-CFAHostAccess -ExePath 'C:\Windows\System32\attrib.exe')
            $calls = Get-TestCalls 'Invoke-PrivilegedHelper'
            Assert-Equal 1 $calls.Count
            Assert-Equal 'CfaAllowAttrib' $calls[0].Args.Operation
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'CFA allowed attrib.exe' }).Count -gt 0)

            $global:TestCfaChanged = $false
            Assert-False (Grant-CFAHostAccess -ExePath 'C:\Windows\System32\attrib.exe')
            Assert-Equal 2 (Get-TestCalls 'Invoke-PrivilegedHelper').Count
        }

        It 'Grant-CFAHostAccess handles helper errors without throwing' {
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $true }
            Set-SecureVaultTestStub -Name 'Invoke-PrivilegedHelper' -Body {
                param([string]$Operation, $Arguments)
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = 'helper unavailable' }
            }
            Assert-False (Grant-CFAHostAccess)
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'could not allow attrib.exe' }).Count -gt 0)
        }

        It 'Grant-CFAHostAccess checks Defender CFA locally and adds only when missing' {
            $dir = New-TestTempDir 'cfa'
            $exe = Join-Path $dir 'attrib.exe'
            Set-Content -LiteralPath $exe -Value 'stub' -Encoding ASCII
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $false }
            Set-SecureVaultTestStub -Name 'Get-MpPreference' -Body {
                [CmdletBinding()]
                param()
                return [PSCustomObject]@{
                    EnableControlledFolderAccess            = $global:TestCfaEnabled
                    ControlledFolderAccessAllowedApplications = @($global:TestCfaAllowed)
                }
            }
            Set-SecureVaultTestStub -Name 'Add-MpPreference' -Body {
                [CmdletBinding()]
                param([string[]]$ControlledFolderAccessAllowedApplications)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Add-MpPreference'; Args = @{ Applications = $ControlledFolderAccessAllowedApplications } })
            }

            $global:TestCfaEnabled = 0
            $global:TestCfaAllowed = @()
            Assert-False (Grant-CFAHostAccess -ExePath $exe)
            Assert-Equal 0 (Get-TestCalls 'Add-MpPreference').Count

            $global:TestCfaEnabled = 1
            Assert-True (Grant-CFAHostAccess -ExePath $exe)
            $adds = Get-TestCalls 'Add-MpPreference'
            Assert-Equal 1 $adds.Count
            Assert-Contains $adds[0].Args.Applications $exe

            $global:TestCfaAllowed = @($exe)
            Assert-False (Grant-CFAHostAccess -ExePath $exe)
            Assert-Equal 1 (Get-TestCalls 'Add-MpPreference').Count

            Assert-False (Grant-CFAHostAccess -ExePath (Join-Path $dir 'missing.exe'))
        }

        It 'Set-VaultReadOnly toggles the real read-only attribute and is idempotent' {
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $false }
            $dir = New-TestTempDir 'ro'
            $vhd = Join-Path $dir 'vault.vhd'
            Set-Content -LiteralPath $vhd -Value 'vhd' -Encoding ASCII

            Assert-True (Set-VaultReadOnly -VhdPath $vhd -ReadOnly $true)
            Assert-True ([bool](Get-Item -LiteralPath $vhd -Force).IsReadOnly)
            Assert-True (Set-VaultReadOnly -VhdPath $vhd -ReadOnly $true)
            Assert-True (Set-VaultReadOnly -VhdPath $vhd -ReadOnly $false)
            Assert-False ([bool](Get-Item -LiteralPath $vhd -Force).IsReadOnly)
        }

        It 'Set-VaultReadOnly routes through the helper when privilege separation is active' {
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $true }
            Set-SecureVaultTestStub -Name 'Invoke-PrivilegedHelper' -Body {
                param([string]$Operation, $Arguments)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-PrivilegedHelper'; Args = @{ Operation = $Operation; Arguments = $Arguments } })
                if ($global:TestReadOnlySuccess) {
                    return [PSCustomObject]@{ Success = $true; Data = @{ Message = 'attribute updated' }; Error = '' }
                }
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = 'cfa blocked' }
            }

            $global:TestReadOnlySuccess = $true
            Assert-True (Set-VaultReadOnly -VhdPath 'C:\vault.vhd' -ReadOnly $true)
            $calls = Get-TestCalls 'Invoke-PrivilegedHelper'
            Assert-Equal 'ReadOnly' $calls[0].Args.Operation
            Assert-Equal $true $calls[0].Args.Arguments.ReadOnly

            $global:TestReadOnlySuccess = $false
            Assert-False (Set-VaultReadOnly -VhdPath 'C:\vault.vhd' -ReadOnly $true)
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'Could not set vault file attribute' }).Count -gt 0)
        }

        It 'Set-VaultReadOnly retries five times and reports failure when the attribute never changes' {
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $false }
            $dir = New-TestTempDir 'ro-fail'
            $vhd = Join-Path $dir 'vault.vhd'
            Set-Content -LiteralPath $vhd -Value 'vhd' -Encoding ASCII
            Set-SecureVaultTestStub -Name 'Get-Item' -Body {
                [CmdletBinding()]
                param([string]$LiteralPath, [string]$Path, [switch]$Force)
                return [PSCustomObject]@{ IsReadOnly = $false; Length = 3 }
            }
            Set-SecureVaultTestStub -Name 'Set-ItemProperty' -Body {
                [CmdletBinding()]
                param([string]$LiteralPath, [string]$Name, $Value)
                throw 'access denied by CFA'
            }
            Set-SecureVaultTestStub -Name 'Grant-CFAHostAccess' -Body { param([string]$ExePath = '') return $false }

            Assert-False (Set-VaultReadOnly -VhdPath $vhd -ReadOnly $true)
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'after 5 attempts' }).Count -gt 0)
            Assert-True (@(Get-TestCalls 'Start-Sleep').Count -gt 0)
        }

        It 'Enable-CFA uses the helper when available and logs failures' {
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $true }
            Set-SecureVaultTestStub -Name 'Invoke-PrivilegedHelper' -Body {
                param([string]$Operation, $Arguments)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-PrivilegedHelper'; Args = @{ Operation = $Operation; Arguments = $Arguments } })
                if ($global:TestCfaEnableSuccess) {
                    return [PSCustomObject]@{ Success = $true; Data = @{ Message = 'CFA ON via helper'; AllowAttribMessage = 'attrib allowed' }; Error = '' }
                }
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = 'CFA enable failed' }
            }
            $global:TestCfaEnableSuccess = $true
            Assert-NoThrow { Enable-CFA -VaultFolder 'D:\Vaults' }
            $calls = Get-TestCalls 'Invoke-PrivilegedHelper'
            Assert-Equal 'CfaEnable' $calls[0].Args.Operation
            Assert-Equal 'D:\Vaults' $calls[0].Args.Arguments.VaultFolder
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'CFA ON via helper' }).Count -gt 0)
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'attrib allowed' }).Count -gt 0)

            $global:TestCfaEnableSuccess = $false
            Assert-NoThrow { Enable-CFA -VaultFolder 'D:\Vaults' }
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'CFA: CFA enable failed' }).Count -gt 0)
        }

        It 'Enable-CFA configures Defender locally and logs exceptions' {
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $false }
            Set-SecureVaultTestStub -Name 'Set-MpPreference' -Body {
                [CmdletBinding()]
                param($EnableControlledFolderAccess)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Set-MpPreference'; Args = @{ Value = $EnableControlledFolderAccess } })
                if ($global:TestMpThrow) { throw 'Defender unavailable' }
            }
            Set-SecureVaultTestStub -Name 'Add-MpPreference' -Body {
                [CmdletBinding()]
                param([string[]]$ControlledFolderAccessProtectedFolders)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Add-MpPreference'; Args = @{ Folders = $ControlledFolderAccessProtectedFolders } })
            }
            Set-SecureVaultTestStub -Name 'Grant-CFAHostAccess' -Body {
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Grant-CFAHostAccess'; Args = @{} })
                return $true
            }

            $global:TestMpThrow = $false
            Assert-NoThrow { Enable-CFA -VaultFolder 'D:\Vaults' }
            Assert-True (@(Get-TestCalls 'Set-MpPreference').Count -eq 1)
            Assert-True (@(Get-TestCalls 'Add-MpPreference').Count -eq 1)
            Assert-True (@(Get-TestCalls 'Grant-CFAHostAccess').Count -eq 1)
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'Windows Defender now blocks' }).Count -gt 0)

            $global:TestMpThrow = $true
            Assert-NoThrow { Enable-CFA -VaultFolder 'D:\Vaults' }
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'Defender unavailable' }).Count -gt 0)
        }
    }

    Context 'WORM deny-delete ACLs' {
        It 'Test-WormDenyAce matches only deny-delete rules for the supplied SID' {
            $everyone = New-Object System.Security.Principal.SecurityIdentifier('S-1-1-0')
            $denyDelete = New-Object System.Security.AccessControl.FileSystemAccessRule(
                $everyone,
                [System.Security.AccessControl.FileSystemRights]'Delete, DeleteSubdirectoriesAndFiles',
                [System.Security.AccessControl.AccessControlType]::Deny)
            $allowDelete = New-Object System.Security.AccessControl.FileSystemAccessRule(
                $everyone,
                [System.Security.AccessControl.FileSystemRights]::Delete,
                [System.Security.AccessControl.AccessControlType]::Allow)
            $denyRead = New-Object System.Security.AccessControl.FileSystemAccessRule(
                $everyone,
                [System.Security.AccessControl.FileSystemRights]::ReadAndExecute,
                [System.Security.AccessControl.AccessControlType]::Deny)

            Assert-True (Test-WormDenyAce -Rule $denyDelete -SidValue 'S-1-1-0')
            Assert-False (Test-WormDenyAce -Rule $allowDelete -SidValue 'S-1-1-0')
            Assert-False (Test-WormDenyAce -Rule $denyRead -SidValue 'S-1-1-0')
            Assert-False (Test-WormDenyAce -Rule $denyDelete -SidValue 'S-1-5-32-544')
            Assert-False (Test-WormDenyAce -Rule $null -SidValue 'S-1-1-0')
        }

        It 'Set-WormMode adds and removes the deny-delete ACE on a real folder' {
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $false }
            $dir = New-TestTempDir 'worm'
            $folder = Join-Path $dir 'Backup_Current'
            New-Item -ItemType Directory -Path $folder -Force | Out-Null

            Assert-True (Set-WormMode -FolderPath $folder -Enable $true)
            $acl = Get-Acl -LiteralPath $folder
            $deny = @($acl.Access | Where-Object { Test-WormDenyAce -Rule $_ -SidValue 'S-1-1-0' })
            Assert-Equal 1 $deny.Count
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'WORM mode ON' }).Count -gt 0)

            Assert-True (Set-WormMode -FolderPath $folder -Enable $true)
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'WORM mode already ON' }).Count -gt 0)

            Assert-True (Set-WormMode -FolderPath $folder -Enable $false)
            $acl = Get-Acl -LiteralPath $folder
            $deny = @($acl.Access | Where-Object { Test-WormDenyAce -Rule $_ -SidValue 'S-1-1-0' })
            Assert-Equal 0 $deny.Count
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'WORM mode OFF' }).Count -gt 0)
        }

        It 'Set-WormMode uses the helper and reports helper failure' {
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $true }
            Set-SecureVaultTestStub -Name 'Invoke-PrivilegedHelper' -Body {
                param([string]$Operation, $Arguments)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-PrivilegedHelper'; Args = @{ Operation = $Operation; Arguments = $Arguments } })
                if ($global:TestWormSuccess) {
                    return [PSCustomObject]@{ Success = $true; Data = @{ Message = 'WORM mode updated.' }; Error = '' }
                }
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = 'acl denied' }
            }

            $global:TestWormSuccess = $true
            Assert-True (Set-WormMode -FolderPath 'V:\Backup_Current' -Enable $true)
            $calls = Get-TestCalls 'Invoke-PrivilegedHelper'
            Assert-Equal 'WormSet' $calls[0].Args.Operation
            Assert-Equal 'V:\Backup_Current' $calls[0].Args.Arguments.FolderPath
            Assert-Equal $true $calls[0].Args.Arguments.Enable

            $global:TestWormSuccess = $false
            Assert-False (Set-WormMode -FolderPath 'V:\Backup_Current' -Enable $false)
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'WORM mode error: acl denied' }).Count -gt 0)
        }

        It 'Set-VaultWormProtection handles missing drives, no backup folders and folder loops' {
            Set-SecureVaultTestStub -Name 'Test-Path' -Body {
                [CmdletBinding()]
                param([string]$LiteralPath, [string]$Path, [string]$PathType)
                if ($LiteralPath -eq 'V:\') { return [bool]$global:TestWormDriveExists }
                return (Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath)
            }
            Set-SecureVaultTestStub -Name 'Get-ChildItem' -Body {
                [CmdletBinding()]
                param([string]$LiteralPath, [switch]$Directory)
                if ($LiteralPath -eq 'V:\') { return @($global:TestWormFolders) }
                return @()
            }
            Set-SecureVaultTestStub -Name 'Set-WormMode' -Body {
                param([string]$FolderPath, [bool]$Enable)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Set-WormMode'; Args = @{ FolderPath = $FolderPath; Enable = $Enable } })
                return ([string]$FolderPath -notmatch 'Fail')
            }

            $global:TestWormDriveExists = $false
            $global:TestWormFolders = @()
            Assert-False (Set-VaultWormProtection -DriveLetter 'V' -Enable $true)
            Assert-False (Set-VaultWormProtection -DriveLetter '' -Enable $true)

            $global:TestWormDriveExists = $true
            Assert-True (Set-VaultWormProtection -DriveLetter 'V' -Enable $true)
            Assert-Equal 0 (Get-TestCalls 'Set-WormMode').Count

            $global:TestWormFolders = @(
                [PSCustomObject]@{ Name = 'Backup_Current'; FullName = 'V:\Backup_Current' },
                [PSCustomObject]@{ Name = 'Backup_Versions'; FullName = 'V:\Backup_Versions' }
            )
            Assert-True (Set-VaultWormProtection -DriveLetter 'V' -Enable $true)
            $calls = Get-TestCalls 'Set-WormMode'
            Assert-Equal 2 $calls.Count
            Assert-Equal 'V:\Backup_Current' $calls[0].Args.FolderPath
            Assert-Equal $true $calls[0].Args.Enable

            $global:TestWormFolders = @(
                [PSCustomObject]@{ Name = 'Backup_Current'; FullName = 'V:\Fail_Current' }
            )
            Assert-False (Set-VaultWormProtection -DriveLetter 'V' -Enable $false)
        }
    }

    Context 'Restore path resolution and comparison' {
        It 'Resolve-OriginalRestorePath maps relative paths safely and blocks traversal' {
            $map = @{ SourceA = 'C:\Data\SourceA'; SourceB = 'D:\Work' }
            Assert-Equal 'C:\Data\SourceA\docs\file.txt' (Resolve-OriginalRestorePath -RelativePath 'SourceA\docs\file.txt' -SourceMap $map)
            Assert-Equal 'C:\Data\SourceA\docs\file.txt' (Resolve-OriginalRestorePath -RelativePath 'SourceA/docs/file.txt' -SourceMap $map)
            Assert-Equal 'C:\Data\SourceA' (Resolve-OriginalRestorePath -RelativePath 'SourceA' -SourceMap $map)
            Assert-Null (Resolve-OriginalRestorePath -RelativePath '..\evil.txt' -SourceMap $map)
            Assert-Null (Resolve-OriginalRestorePath -RelativePath 'SourceA\..\evil.txt' -SourceMap $map)
            Assert-Null (Resolve-OriginalRestorePath -RelativePath 'Unknown\file.txt' -SourceMap $map)
            Assert-Null (Resolve-OriginalRestorePath -RelativePath '' -SourceMap $map)
            Assert-Null (Resolve-OriginalRestorePath -RelativePath 'SourceA\file.txt' -SourceMap $null)
            $badMap = @{ SourceA = 'relative\path' }
            Assert-Null (Resolve-OriginalRestorePath -RelativePath 'SourceA\file.txt' -SourceMap $badMap)
        }

        It 'Get-NonConflictingPath produces restored and numbered candidates' {
            $dir = New-TestTempDir 'restore-path'
            $original = Join-Path $dir 'report.txt'
            Set-Content -LiteralPath $original -Value 'original' -Encoding ASCII

            $first = Get-NonConflictingPath -Path $original
            Assert-Equal (Join-Path $dir 'report (restored).txt') $first
            Set-Content -LiteralPath $first -Value 'one' -Encoding ASCII

            $second = Get-NonConflictingPath -Path $original
            Assert-Equal (Join-Path $dir 'report (restored 2).txt') $second
            Set-Content -LiteralPath $second -Value 'two' -Encoding ASCII

            $third = Get-NonConflictingPath -Path $original
            Assert-Equal (Join-Path $dir 'report (restored 3).txt') $third
        }

        It 'Test-RestoredFile compares existence, size and SHA-256' {
            $dir = New-TestTempDir 'restored-file'
            $a = Join-Path $dir 'a.txt'
            $b = Join-Path $dir 'b.txt'
            $c = Join-Path $dir 'c.txt'
            Set-Content -LiteralPath $a -Value 'same content' -Encoding ASCII
            Set-Content -LiteralPath $b -Value 'same content' -Encoding ASCII
            Set-Content -LiteralPath $c -Value 'diff content' -Encoding ASCII

            Assert-True (Test-RestoredFile -SourcePath $a -DestinationPath $b)
            Assert-False (Test-RestoredFile -SourcePath $a -DestinationPath $c)
            Assert-False (Test-RestoredFile -SourcePath $a -DestinationPath (Join-Path $dir 'missing.txt'))
        }

        It 'Get-BackupPointManifest reads direct, before and after manifests' {
            $point = New-TestTempDir 'point-direct'
            $direct = [ordered]@{ 'a.txt' = 'AAAA'; 'sub\b.txt' = 'BBBB' }
            Set-Content -LiteralPath (Join-Path $point '_backup_manifest_sha256.json') -Value ($direct | ConvertTo-Json) -Encoding UTF8
            $map = Get-BackupPointManifest -PointPath $point
            Assert-Equal 2 $map.Count
            Assert-Equal 'AAAA' $map['a.txt']
            Assert-Equal 'BBBB' $map['sub\b.txt']

            $point2 = New-TestTempDir 'point-before'
            Set-Content -LiteralPath (Join-Path $point2 '_manifest_before.json') -Value (@{ 'x.txt' = 'XXXX' } | ConvertTo-Json) -Encoding UTF8
            $map2 = Get-BackupPointManifest -PointPath $point2
            Assert-Equal 'XXXX' $map2['x.txt']

            $point3 = New-TestTempDir 'point-after'
            New-Item -ItemType Directory -Path (Join-Path $point3 'sub') -Force | Out-Null
            $file = Join-Path $point3 'sub\a.txt'
            Set-Content -LiteralPath $file -Value 'actual bytes' -Encoding ASCII
            $actualHash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
            $after = [ordered]@{ 'sub\a.txt' = 'OLDHASH'; 'deleted.txt' = 'GONEHASH' }
            Set-Content -LiteralPath (Join-Path $point3 '_manifest_after.json') -Value ($after | ConvertTo-Json) -Encoding UTF8
            $map3 = Get-BackupPointManifest -PointPath $point3
            Assert-Equal $actualHash $map3['sub\a.txt']
            Assert-Equal 'GONEHASH' $map3['deleted.txt']
            Assert-Equal 0 (Get-BackupPointManifest -PointPath (Join-Path $point3 'missing')).Count
        }

        It 'Compare-BackupPoints reports Added, Changed, Removed and Unchanged with sizes' {
            $pointA = New-TestTempDir 'cmp-a'
            $pointB = New-TestTempDir 'cmp-b'
            $mapA = [ordered]@{
                'same.txt'    = 'HASH_SAME'
                'changed.txt' = 'HASH_OLD'
                'removed.txt' = 'HASH_REMOVED'
            }
            $mapB = [ordered]@{
                'same.txt'    = 'HASH_SAME'
                'changed.txt' = 'HASH_NEW'
                'added.txt'   = 'HASH_ADDED'
            }
            Set-Content -LiteralPath (Join-Path $pointA '_backup_manifest_sha256.json') -Value ($mapA | ConvertTo-Json) -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $pointB '_backup_manifest_sha256.json') -Value ($mapB | ConvertTo-Json) -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $pointA 'changed.txt') -Value 'old' -Encoding ASCII
            Set-Content -LiteralPath (Join-Path $pointB 'changed.txt') -Value 'new-value' -Encoding ASCII
            Set-Content -LiteralPath (Join-Path $pointB 'added.txt') -Value 'added!' -Encoding ASCII

            $diff = Compare-BackupPoints -PathA $pointA -PathB $pointB
            Assert-Equal 4 @($diff).Count
            $byPath = @{}
            foreach ($d in @($diff)) { $byPath[$d.Path] = $d }
            Assert-Equal 'Unchanged' $byPath['same.txt'].Status
            Assert-Equal 'Changed' $byPath['changed.txt'].Status
            Assert-Equal 'HASH_OLD' $byPath['changed.txt'].HashA
            Assert-Equal 'HASH_NEW' $byPath['changed.txt'].HashB
            Assert-Equal 5 $byPath['changed.txt'].SizeA
            Assert-Equal 11 $byPath['changed.txt'].SizeB
            Assert-Equal 'Removed' $byPath['removed.txt'].Status
            Assert-Equal 'Added' $byPath['added.txt'].Status
            Assert-Equal 8 $byPath['added.txt'].SizeB
        }
    }

    Context 'Restore drill and vault repair' {
        It 'Invoke-RestoreDrillFiles copies and verifies all files when sampling is off' {
            $root = New-TestTempDir 'drill-root'
            $work = Join-Path (New-TestTempDir 'drill-work') 'restore'
            New-Item -ItemType Directory -Path (Join-Path $root 'sub') -Force | Out-Null
            $a = Join-Path $root 'a.txt'
            $b = Join-Path $root 'sub\b.txt'
            Set-Content -LiteralPath $a -Value 'alpha' -Encoding ASCII
            Set-Content -LiteralPath $b -Value 'bravo' -Encoding ASCII
            $manifest = @{
                'a.txt'     = (Get-FileHash -LiteralPath $a -Algorithm SHA256).Hash
                'sub\b.txt' = (Get-FileHash -LiteralPath $b -Algorithm SHA256).Hash
            }

            $result = Invoke-RestoreDrillFiles -RootPath $root -Manifest $manifest -WorkDir $work -SampleCount 0
            Assert-Equal 2 $result.Checked
            Assert-Equal 2 $result.Verified
            Assert-Equal 0 $result.Failed
            Assert-True (Test-RestoredFile -SourcePath $a -DestinationPath (Join-Path $work 'a.txt'))
            Assert-True (Test-RestoredFile -SourcePath $b -DestinationPath (Join-Path $work 'sub\b.txt'))
        }

        It 'Invoke-RestoreDrillFiles detects hash mismatches, missing files and sampling' {
            $root = New-TestTempDir 'drill-root'
            $work = Join-Path (New-TestTempDir 'drill-work') 'restore'
            $a = Join-Path $root 'a.txt'
            Set-Content -LiteralPath $a -Value 'alpha' -Encoding ASCII
            $manifest = @{
                'a.txt'       = '0000000000000000000000000000000000000000000000000000000000000000'
                'missing.txt' = '1111111111111111111111111111111111111111111111111111111111111111'
            }

            $bad = Invoke-RestoreDrillFiles -RootPath $root -Manifest $manifest -WorkDir $work -SampleCount 0
            Assert-Equal 2 $bad.Checked
            Assert-Equal 0 $bad.Verified
            Assert-Equal 2 $bad.Failed
            $failureText = @($bad.Failures) -join ' | '
            Assert-Match $failureText 'a\.txt \(hash mismatch\)'
            Assert-Match $failureText 'missing\.txt \(missing in vault\)'

            $sample = Invoke-RestoreDrillFiles -RootPath $root -Manifest @{ 'a.txt' = (Get-FileHash -LiteralPath $a -Algorithm SHA256).Hash; 'b.txt' = 'X' } -WorkDir (Join-Path $work 'sample') -SampleCount 1
            Assert-Equal 1 $sample.Checked
            Assert-Equal 1 $sample.Verified
            Assert-Equal 0 $sample.Failed
        }

        It 'Start-RestoreDrill reports a missing manifest and records failure history/audit' {
            Set-SecureVaultTestStub -Name 'Join-Path' -Body {
                [CmdletBinding()]
                param([string]$Path, [string]$ChildPath)
                if ($Path -match '^X:\\') { return ($Path.TrimEnd('\') + '\' + $ChildPath) }
                return (Microsoft.PowerShell.Management\Join-Path -Path $Path -ChildPath $ChildPath)
            }
            Set-SecureVaultTestStub -Name 'Test-Path' -Body {
                [CmdletBinding()]
                param([string]$LiteralPath, [string]$Path, [string]$PathType)
                if ($LiteralPath -eq 'X:\Backup_Current\_backup_manifest_sha256.json') { return $false }
                return (Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath)
            }
            Set-SecureVaultTestStub -Name 'Add-BackupHistory' -Body {
                param([string]$Status, [string]$Dest, [int]$FileCount, [string]$Duration, [string]$Details)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Add-BackupHistory'; Args = @{ Status = $Status; Dest = $Dest; FileCount = $FileCount; Duration = $Duration; Details = $Details } })
            }
            Set-SecureVaultTestStub -Name 'Write-AuditEvent' -Body {
                param([string]$Event, [string]$Result, [string]$Details)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Write-AuditEvent'; Args = @{ Event = $Event; Result = $Result; Details = $Details } })
                return $true
            }

            $result = Start-RestoreDrill -VaultDrive 'X'
            Assert-False $result.Passed
            Assert-Match $result.Details 'No backup manifest found'
            Assert-Equal 0 $result.Checked
            $hist = Get-TestCalls 'Add-BackupHistory'
            Assert-Equal 1 $hist.Count
            Assert-Equal 'DRILL-FAIL' $hist[0].Args.Status
            $audit = Get-TestCalls 'Write-AuditEvent'
            Assert-Equal 'Verify' $audit[0].Args.Event
            Assert-Equal 'FAIL' $audit[0].Args.Result
        }

        It 'Start-RestoreDrill records successful drill results and sample label' {
            $global:TestManifestExists = $true
            Set-SecureVaultTestStub -Name 'Join-Path' -Body {
                [CmdletBinding()]
                param([string]$Path, [string]$ChildPath)
                if ($Path -match '^X:\\') { return ($Path.TrimEnd('\') + '\' + $ChildPath) }
                return (Microsoft.PowerShell.Management\Join-Path -Path $Path -ChildPath $ChildPath)
            }
            Set-SecureVaultTestStub -Name 'Test-Path' -Body {
                [CmdletBinding()]
                param([string]$LiteralPath, [string]$Path, [string]$PathType)
                if ($LiteralPath -eq 'X:\Backup_Current\_backup_manifest_sha256.json') { return [bool]$global:TestManifestExists }
                return (Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath)
            }
            Set-SecureVaultTestStub -Name 'Get-BackupPointManifest' -Body {
                param([string]$PointPath)
                return @{ 'a.txt' = 'HASH' }
            }
            Set-SecureVaultTestStub -Name 'Invoke-RestoreDrillFiles' -Body {
                param([string]$RootPath, [hashtable]$Manifest, [string]$WorkDir, [int]$SampleCount)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-RestoreDrillFiles'; Args = @{ RootPath = $RootPath; Manifest = $Manifest; WorkDir = $WorkDir; SampleCount = $SampleCount } })
                return [PSCustomObject]@{ Checked = 1; Verified = 1; Failed = 0; Failures = @() }
            }
            Set-SecureVaultTestStub -Name 'Add-BackupHistory' -Body {
                param([string]$Status, [string]$Dest, [int]$FileCount, [string]$Duration, [string]$Details)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Add-BackupHistory'; Args = @{ Status = $Status; Dest = $Dest; FileCount = $FileCount; Duration = $Duration; Details = $Details } })
            }
            Set-SecureVaultTestStub -Name 'Write-AuditEvent' -Body {
                param([string]$Event, [string]$Result, [string]$Details)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Write-AuditEvent'; Args = @{ Event = $Event; Result = $Result; Details = $Details } })
                return $true
            }

            $result = Start-RestoreDrill -VaultDrive 'X' -SampleCount 3
            Assert-True $result.Passed
            Assert-Equal 1 $result.Checked
            Assert-Equal 1 $result.VerifiedCount
            Assert-Equal 0 $result.FailedCount
            Assert-Match $result.Details '1/1 files verified'
            $hist = Get-TestCalls 'Add-BackupHistory'
            Assert-Equal 'DRILL' $hist[0].Args.Status
            Assert-Match $hist[0].Args.Dest '3-sample'
            $audit = Get-TestCalls 'Write-AuditEvent'
            Assert-Equal 'OK' $audit[0].Args.Result
            Assert-Equal 3 (Get-TestCalls 'Invoke-RestoreDrillFiles')[0].Args.SampleCount
        }

        It 'Restore-VaultFromCandidate validates and restores a VHD while preserving the damaged copy' {
            $dir = New-TestTempDir 'repair'
            $vhd = Join-Path $dir 'vault.vhd'
            $candidate = Join-Path $dir 'candidate.vhd'
            Set-Content -LiteralPath $vhd -Value 'damaged vault bytes' -Encoding ASCII
            $bytes = New-Object byte[] 1024
            $sig = [System.Text.Encoding]::ASCII.GetBytes('conectix')
            [Array]::Copy($sig, 0, $bytes, 512, 8)
            [System.IO.File]::WriteAllBytes($candidate, $bytes)
            Set-SecureVaultTestStub -Name 'Test-VaultDiskAttached' -Body { param([string]$VhdPath) return $false }
            Set-SecureVaultTestStub -Name 'Write-AuditEvent' -Body {
                param([string]$Event, [string]$Result, [string]$Details)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Write-AuditEvent'; Args = @{ Event = $Event; Result = $Result; Details = $Details } })
                return $true
            }

            $result = Restore-VaultFromCandidate -VhdPath $vhd -CandidatePath $candidate
            Assert-True $result.Success
            Assert-Equal 1024 $result.Size
            Assert-True (-not [string]::IsNullOrWhiteSpace($result.ForensicPath))
            Assert-True (Test-Path -LiteralPath $result.ForensicPath)
            Assert-Equal 'damaged vault bytes' (Get-Content -LiteralPath $result.ForensicPath -Raw).Trim()
            Assert-Equal 1024 (Get-Item -LiteralPath $vhd -Force).Length
            Assert-True ([bool](Get-Item -LiteralPath $vhd -Force).IsReadOnly)
            $audit = Get-TestCalls 'Write-AuditEvent'
            Assert-Equal 'Restore' $audit[0].Args.Event
            Assert-Equal 'OK' $audit[0].Args.Result
        }

        It 'Restore-VaultFromCandidate rejects missing, invalid and still-attached targets' {
            $dir = New-TestTempDir 'repair'
            $vhd = Join-Path $dir 'vault.vhd'
            $badCandidate = Join-Path $dir 'bad.vhd'
            Set-Content -LiteralPath $badCandidate -Value 'not a vhd' -Encoding ASCII

            $missing = Restore-VaultFromCandidate -VhdPath $vhd -CandidatePath (Join-Path $dir 'missing.vhd')
            Assert-False $missing.Success
            Assert-Match $missing.Message 'not found'

            $invalid = Restore-VaultFromCandidate -VhdPath $vhd -CandidatePath $badCandidate
            Assert-False $invalid.Success
            Assert-Match $invalid.Message 'not a valid VHD'

            Set-SecureVaultTestStub -Name 'Test-VaultDiskAttached' -Body { param([string]$VhdPath) return $true }
            $attached = Restore-VaultFromCandidate -VhdPath $vhd -CandidatePath $badCandidate
            Assert-False $attached.Success
            Assert-Match $attached.Message 'still attached'

            $noPath = Restore-VaultFromCandidate -VhdPath '' -CandidatePath $badCandidate
            Assert-False $noPath.Success
            Assert-Match $noPath.Message 'No vault path'
        }

        It 'Get-VaultRepairCandidates lists the secondary copy and skips VSS when none exists' {
            $dir = New-TestTempDir 'repair-scan'
            $vhd = Join-Path $dir 'vault.vhd'
            $secondary = Join-Path $dir 'secondary'
            New-Item -ItemType Directory -Path $secondary -Force | Out-Null
            $secFile = Join-Path $secondary 'vault.vhd'
            Set-Content -LiteralPath $vhd -Value 'current' -Encoding ASCII
            Set-Content -LiteralPath $secFile -Value 'secondary-copy' -Encoding ASCII
            Set-SecureVaultTestStub -Name 'mountvol' -Body { param([string]$Root, [string]$Option) return @() }
            Set-SecureVaultTestStub -Name 'Get-CimInstance' -Body {
                [CmdletBinding()]
                param([string]$ClassName)
                return @()
            }

            $candidates = @(Get-VaultRepairCandidates -VhdPath $vhd -SecondaryPath $secondary)
            Assert-Equal 1 $candidates.Count
            Assert-Equal 'Secondary copy' $candidates[0].SourceType
            Assert-Equal $secFile $candidates[0].Path
            Assert-Equal (Get-Item -LiteralPath $secFile -Force).Length $candidates[0].Size

            Assert-Equal 0 @(Get-VaultRepairCandidates -VhdPath $vhd -SecondaryPath '').Count
            Assert-Equal 0 @(Get-VaultRepairCandidates -VhdPath '' -SecondaryPath $secondary).Count
        }
    }
}
