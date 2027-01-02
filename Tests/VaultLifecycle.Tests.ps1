#Requires -Version 5.1

Describe 'Vault lifecycle (ADV-12)' {
    BeforeEach {
        . (Join-Path $PSScriptRoot 'TestHarness.ps1')
        Initialize-SecureVaultTests
    }

    AfterEach {
        Remove-SecureVaultTestTempDirs
    }

    Context 'New-VaultVHD validation and creation' {
        It 'rejects missing or invalid drive letters and paths before touching disk' {
            $dir = New-TestTempDir 'newvhd'
            $existing = Join-Path $dir 'existing.vhd'
            Set-Content -LiteralPath $existing -Value 'x' -Encoding ASCII
            $badPath = Join-Path $dir 'bad"name.vhd'

            Assert-Throws { New-VaultVHD -VhdPath (Join-Path $dir 'a.vhd') -SizeMB 10 -DriveLetter '' -VaultLabel 'X' } -Pattern 'No drive letter'
            Assert-Throws { New-VaultVHD -VhdPath (Join-Path $dir 'a.vhd') -SizeMB 10 -DriveLetter '1V' -VaultLabel 'X' } -Pattern 'Invalid drive letter'
            Assert-Throws { New-VaultVHD -VhdPath '' -SizeMB 10 -DriveLetter 'V' -VaultLabel 'X' } -Pattern 'No vault file path'
            Assert-Throws { New-VaultVHD -VhdPath $badPath -SizeMB 10 -DriveLetter 'V' -VaultLabel 'X' } -Pattern 'not allowed'
            Assert-Throws { New-VaultVHD -VhdPath $existing -SizeMB 10 -DriveLetter 'V' -VaultLabel 'X' } -Pattern 'already exists'

            Set-SecureVaultTestStub -Name 'Test-DriveLetterInUse' -Body { param([string]$DriveLetter) return $true }
            Assert-Throws { New-VaultVHD -VhdPath (Join-Path $dir 'b.vhd') -SizeMB 10 -DriveLetter 'V' -VaultLabel 'X' } -Pattern 'already in use'
            Assert-Equal 0 (Get-TestCalls 'Invoke-DiskpartScript').Count
        }

        It 'creates a vault, sanitizes/truncates the label and verifies the assigned volume' {
            $dir = New-TestTempDir 'newvhd'
            $vhd = Join-Path $dir 'new.vhd'
            Set-SecureVaultTestStub -Name 'Test-DriveLetterInUse' -Body { param([string]$DriveLetter) return $false }
            Set-SecureVaultTestStub -Name 'Test-Path' -Body {
                [CmdletBinding()]
                param([string]$LiteralPath, [string]$Path, [string]$PathType)
                if ($LiteralPath -eq 'V:\') { return $true }
                if ($LiteralPath) { return (Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath) }
                return (Microsoft.PowerShell.Management\Test-Path -Path $Path)
            }
            Set-SecureVaultTestStub -Name 'Invoke-DiskpartScript' -Body {
                param([string]$ScriptText)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-DiskpartScript'; Args = @{ ScriptText = $ScriptText } })
                return [PSCustomObject]@{ ExitCode = 0; Output = 'successfully created the virtual disk file' }
            }
            Set-SecureVaultTestStub -Name 'Get-Volume' -Body {
                [CmdletBinding()]
                param([string]$DriveLetter)
                return [PSCustomObject]@{ FileSystemLabel = ('My Vault' + ('x' * 24)) }
            }

            Assert-NoThrow { New-VaultVHD -VhdPath $vhd -SizeMB 64 -DriveLetter 'v:' -VaultLabel ('My "Vault"' + ('x' * 40)) }

            $calls = Get-TestCalls 'Invoke-DiskpartScript'
            Assert-Equal 1 $calls.Count
            $scriptText = $calls[0].Args.ScriptText
            Assert-Match $scriptText 'create vdisk file="[^"]*new\.vhd" maximum=64 type=fixed'
            Assert-Match $scriptText 'assign letter=V'
            $labelMatch = [regex]::Match($scriptText, 'label="([^"]+)"')
            Assert-True $labelMatch.Success
            Assert-Equal 32 $labelMatch.Groups[1].Value.Length
            Assert-Match $labelMatch.Groups[1].Value '^My Vault'
            Assert-True ((Get-TestLogLines) -match 'VHD created and mounted as drive V:').Count -gt 0
        }

        It 'cleans up partial diskpart artifacts and reports the failure reason' {
            $dir = New-TestTempDir 'newvhd'
            $vhd = Join-Path $dir 'partial.vhd'
            $global:TestPartialVhd = $vhd
            Set-SecureVaultTestStub -Name 'Test-DriveLetterInUse' -Body { param([string]$DriveLetter) return $false }
            Set-SecureVaultTestStub -Name 'Test-Path' -Body {
                [CmdletBinding()]
                param([string]$LiteralPath, [string]$Path, [string]$PathType)
                if ($LiteralPath -eq 'V:\') { return $false }
                if ($LiteralPath) { return (Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath) }
                return (Microsoft.PowerShell.Management\Test-Path -Path $Path)
            }
            Set-SecureVaultTestStub -Name 'Set-VaultReadOnly' -Body {
                param([string]$VhdPath, [bool]$ReadOnly)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Set-VaultReadOnly'; Args = @{ VhdPath = $VhdPath; ReadOnly = $ReadOnly } })
                if ([System.IO.File]::Exists($VhdPath)) {
                    [System.IO.File]::SetAttributes($VhdPath, [System.IO.FileAttributes]::Normal)
                }
                return $true
            }
            Set-SecureVaultTestStub -Name 'Invoke-DiskpartScript' -Body {
                param([string]$ScriptText)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-DiskpartScript'; Args = @{ ScriptText = $ScriptText } })
                if ($ScriptText -match 'detach vdisk') {
                    return [PSCustomObject]@{ ExitCode = 0; Output = 'detached' }
                }
                if ($ScriptText -match 'create vdisk') {
                    [System.IO.File]::WriteAllText($global:TestPartialVhd, 'partial')
                    [System.IO.File]::SetAttributes($global:TestPartialVhd, [System.IO.FileAttributes]::ReadOnly)
                }
                return [PSCustomObject]@{
                    ExitCode = 1
                    Output   = "successfully created the virtual disk file`nsuccessfully attached the virtual disk file`nVirtual Disk Service error: drive letter not free to be assigned"
                }
            }

            $err = Assert-Throws { New-VaultVHD -VhdPath $vhd -SizeMB 16 -DriveLetter 'V' -VaultLabel 'Partial' }
            Assert-Match $err 'Vault creation failed'
            $calls = Get-TestCalls 'Invoke-DiskpartScript'
            Assert-Equal 2 $calls.Count
            Assert-Match $calls[1].Args.ScriptText 'detach vdisk'
            Assert-False (Test-Path -LiteralPath $vhd)
            $roCalls = Get-TestCalls 'Set-VaultReadOnly'
            Assert-Equal 1 $roCalls.Count
            Assert-False $roCalls[0].Args.ReadOnly
        }
    }

    Context 'Mount-VaultVHD' {
        It 'throws when the vault is already attached on a different drive letter' {
            $dir = New-TestTempDir 'mount'
            $vhd = Join-Path $dir 'vault.vhd'
            Set-Content -LiteralPath $vhd -Value 'vhd' -Encoding ASCII
            $global:TestVhdLocation = $vhd
            Set-SecureVaultTestStub -Name 'Get-Disk' -Body {
                [CmdletBinding()]
                param([int]$Number)
                return [PSCustomObject]@{ Number = 3; Location = $global:TestVhdLocation }
            }
            Set-SecureVaultTestStub -Name 'Get-Partition' -Body {
                [CmdletBinding()]
                param([int]$DiskNumber)
                return [PSCustomObject]@{ DriveLetter = 'X' }
            }
            Set-SecureVaultTestStub -Name 'Invoke-DiskpartScript' -Body {
                param([string]$ScriptText)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-DiskpartScript'; Args = @{ ScriptText = $ScriptText } })
                return [PSCustomObject]@{ ExitCode = 0; Output = '' }
            }

            Assert-Throws { Mount-VaultVHD -VhdPath $vhd -DriveLetter 'V' } -Pattern 'already attached as drive X'
            Assert-Equal 0 (Get-TestCalls 'Invoke-DiskpartScript').Count
        }

        It 'skips attach and assign when the disk and letter are already correct' {
            $dir = New-TestTempDir 'mount'
            $vhd = Join-Path $dir 'vault.vhd'
            Set-Content -LiteralPath $vhd -Value 'vhd' -Encoding ASCII
            $global:TestVhdLocation = $vhd
            Set-SecureVaultTestStub -Name 'Get-Disk' -Body {
                [CmdletBinding()]
                param([int]$Number)
                return [PSCustomObject]@{ Number = 4; Location = $global:TestVhdLocation }
            }
            Set-SecureVaultTestStub -Name 'Get-Partition' -Body {
                [CmdletBinding()]
                param([int]$DiskNumber)
                return [PSCustomObject]@{ DriveLetter = 'V' }
            }
            Set-SecureVaultTestStub -Name 'Test-VaultVolumeAssigned' -Body {
                param([string]$DriveLetter, [string]$VhdPath)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Test-VaultVolumeAssigned'; Args = @{ DriveLetter = $DriveLetter; VhdPath = $VhdPath } })
                return $true
            }
            Set-SecureVaultTestStub -Name 'Invoke-DiskpartScript' -Body {
                param([string]$ScriptText)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-DiskpartScript'; Args = @{ ScriptText = $ScriptText } })
                return [PSCustomObject]@{ ExitCode = 0; Output = '' }
            }

            Assert-NoThrow { Mount-VaultVHD -VhdPath $vhd -DriveLetter 'V' }
            Assert-Equal 0 (Get-TestCalls 'Invoke-DiskpartScript').Count
            Assert-Equal 1 (Get-TestCalls 'Test-VaultVolumeAssigned').Count
            $logs = Get-TestLogLines
            Assert-True (@($logs | Where-Object { $_ -match 'skipping attach' }).Count -gt 0)
            Assert-True (@($logs | Where-Object { $_ -match 'skipping assign' }).Count -gt 0)
        }

        It 'throws when diskpart attach fails' {
            $dir = New-TestTempDir 'mount'
            $vhd = Join-Path $dir 'vault.vhd'
            Set-Content -LiteralPath $vhd -Value 'vhd' -Encoding ASCII
            Set-SecureVaultTestStub -Name 'Get-Disk' -Body { [CmdletBinding()] param([int]$Number) return @() }
            Set-SecureVaultTestStub -Name 'Invoke-DiskpartScript' -Body {
                param([string]$ScriptText)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-DiskpartScript'; Args = @{ ScriptText = $ScriptText } })
                return [PSCustomObject]@{ ExitCode = 5; Output = 'Virtual Disk Service error: access denied' }
            }

            Assert-Throws { Mount-VaultVHD -VhdPath $vhd -DriveLetter 'V' } -Pattern 'diskpart mount failed'
            Assert-Equal 1 (Get-TestCalls 'Invoke-DiskpartScript').Count
        }

        It 'tolerates already-attached output and still assigns the drive letter' {
            $dir = New-TestTempDir 'mount'
            $vhd = Join-Path $dir 'vault.vhd'
            Set-Content -LiteralPath $vhd -Value 'vhd' -Encoding ASCII
            Set-SecureVaultTestStub -Name 'Get-Disk' -Body { [CmdletBinding()] param([int]$Number) return @() }
            Set-SecureVaultTestStub -Name 'Test-VaultVolumeAssigned' -Body { param([string]$DriveLetter, [string]$VhdPath) return $true }
            $global:MountCalls = 0
            Set-SecureVaultTestStub -Name 'Invoke-DiskpartScript' -Body {
                param([string]$ScriptText)
                $global:MountCalls++
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-DiskpartScript'; Args = @{ ScriptText = $ScriptText; Call = $global:MountCalls } })
                if ($global:MountCalls -eq 1) {
                    return [PSCustomObject]@{ ExitCode = 1; Output = 'The virtual disk is already attached.' }
                }
                return [PSCustomObject]@{ ExitCode = 0; Output = 'DiskPart successfully assigned the drive letter.' }
            }

            Assert-NoThrow { Mount-VaultVHD -VhdPath $vhd -DriveLetter 'V' }
            $calls = Get-TestCalls 'Invoke-DiskpartScript'
            Assert-Equal 2 $calls.Count
            Assert-Match $calls[0].Args.ScriptText 'attach vdisk'
            Assert-Match $calls[1].Args.ScriptText 'assign letter=V'
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'already attached' }).Count -gt 0)
        }

        It 'rejects a drive letter that another volume has taken' {
            $dir = New-TestTempDir 'mount'
            $vhd = Join-Path $dir 'vault.vhd'
            Set-Content -LiteralPath $vhd -Value 'vhd' -Encoding ASCII
            Set-SecureVaultTestStub -Name 'Get-Disk' -Body { [CmdletBinding()] param([int]$Number) return @() }
            $global:AssignCalls = 0
            Set-SecureVaultTestStub -Name 'Invoke-DiskpartScript' -Body {
                param([string]$ScriptText)
                $global:AssignCalls++
                if ($global:AssignCalls -eq 1) {
                    return [PSCustomObject]@{ ExitCode = 0; Output = 'attached' }
                }
                return [PSCustomObject]@{ ExitCode = 0; Output = 'Virtual Disk Service error: The specified drive letter is not free to be assigned' }
            }

            Assert-Throws { Mount-VaultVHD -VhdPath $vhd -DriveLetter 'V' } -Pattern 'already in use by another volume'
        }

        It 'throws when the volume never becomes assigned' {
            $dir = New-TestTempDir 'mount'
            $vhd = Join-Path $dir 'vault.vhd'
            Set-Content -LiteralPath $vhd -Value 'vhd' -Encoding ASCII
            Set-SecureVaultTestStub -Name 'Get-Disk' -Body { [CmdletBinding()] param([int]$Number) return @() }
            Set-SecureVaultTestStub -Name 'Invoke-DiskpartScript' -Body { param([string]$ScriptText) return [PSCustomObject]@{ ExitCode = 0; Output = 'ok' } }
            Set-SecureVaultTestStub -Name 'Test-VaultVolumeAssigned' -Body { param([string]$DriveLetter, [string]$VhdPath) return $false }

            Assert-Throws { Mount-VaultVHD -VhdPath $vhd -DriveLetter 'V' } -Pattern 'did not appear'
        }
    }

    Context 'Dismount-VaultVHD' {
        It 'returns quietly when the vault is already offline' {
            Set-SecureVaultTestStub -Name 'Test-VaultDiskAttached' -Body { param([string]$VhdPath) return $false }
            Set-SecureVaultTestStub -Name 'Invoke-DiskpartScript' -Body {
                param([string]$ScriptText)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-DiskpartScript'; Args = @{ ScriptText = $ScriptText } })
                return [PSCustomObject]@{ ExitCode = 0; Output = '' }
            }

            Assert-NoThrow { Dismount-VaultVHD -VhdPath 'C:\vault.vhd' -DriveLetter '' }
            Assert-Equal 0 (Get-TestCalls 'Invoke-DiskpartScript').Count
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'already offline' }).Count -gt 0)
        }

        It 'locks BitLocker through the helper, detaches and updates the VHD hash' {
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $true }
            Set-SecureVaultTestStub -Name 'Invoke-PrivilegedHelper' -Body {
                param([string]$Operation, $Arguments)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-PrivilegedHelper'; Args = @{ Operation = $Operation; Arguments = $Arguments } })
                return [PSCustomObject]@{ Success = $true; Data = @{ Action = 'Locked'; Message = 'BitLocker lock completed.' }; Error = '' }
            }
            $global:TestDetached = $false
            Set-SecureVaultTestStub -Name 'Test-VaultDiskAttached' -Body {
                param([string]$VhdPath)
                return (-not [bool]$global:TestDetached)
            }
            Set-SecureVaultTestStub -Name 'Invoke-DiskpartScript' -Body {
                param([string]$ScriptText)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-DiskpartScript'; Args = @{ ScriptText = $ScriptText } })
                $global:TestDetached = $true
                return [PSCustomObject]@{ ExitCode = 0; Output = 'detached' }
            }
            Set-SecureVaultTestStub -Name 'Save-VhdHash' -Body {
                param([string]$VhdPath)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Save-VhdHash'; Args = @{ VhdPath = $VhdPath } })
            }

            Assert-NoThrow { Dismount-VaultVHD -VhdPath 'C:\vault.vhd' -DriveLetter 'V' }
            $lockCalls = Get-TestCalls 'Invoke-PrivilegedHelper'
            Assert-Equal 1 $lockCalls.Count
            Assert-Equal 'BitLockerLock' $lockCalls[0].Args.Operation
            Assert-Equal 'V' $lockCalls[0].Args.Arguments.DriveLetter
            $detach = Get-TestCalls 'Invoke-DiskpartScript'
            Assert-Equal 1 $detach.Count
            Assert-Match $detach[0].Args.ScriptText 'detach vdisk'
            Assert-Equal 1 (Get-TestCalls 'Save-VhdHash').Count
            $logs = Get-TestLogLines
            Assert-True (@($logs | Where-Object { $_ -match 'BitLocker lock completed' }).Count -gt 0)
            Assert-True (@($logs | Where-Object { $_ -match 'Vault dismounted' }).Count -gt 0)
        }

        It 'still detaches when BitLocker lock fails' {
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $true }
            Set-SecureVaultTestStub -Name 'Invoke-PrivilegedHelper' -Body {
                param([string]$Operation, $Arguments)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-PrivilegedHelper'; Args = @{ Operation = $Operation; Arguments = $Arguments } })
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = 'lock failed' }
            }
            $global:TestDetached = $false
            Set-SecureVaultTestStub -Name 'Test-VaultDiskAttached' -Body { param([string]$VhdPath) return (-not [bool]$global:TestDetached) }
            Set-SecureVaultTestStub -Name 'Invoke-DiskpartScript' -Body {
                param([string]$ScriptText)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-DiskpartScript'; Args = @{ ScriptText = $ScriptText } })
                $global:TestDetached = $true
                return [PSCustomObject]@{ ExitCode = 0; Output = 'detached' }
            }
            Set-SecureVaultTestStub -Name 'Save-VhdHash' -Body { param([string]$VhdPath) }

            Assert-NoThrow { Dismount-VaultVHD -VhdPath 'C:\vault.vhd' -DriveLetter 'V' -SkipHashUpdate }
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'still detach' }).Count -gt 0)
            Assert-Equal 1 (Get-TestCalls 'Invoke-DiskpartScript').Count
        }

        It 'retries detach three times and throws when the disk remains attached' {
            Set-SecureVaultTestStub -Name 'Test-VaultDiskAttached' -Body { param([string]$VhdPath) return $true }
            Set-SecureVaultTestStub -Name 'Invoke-DiskpartScript' -Body {
                param([string]$ScriptText)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-DiskpartScript'; Args = @{ ScriptText = $ScriptText } })
                return [PSCustomObject]@{ ExitCode = 1; Output = 'disk in use' }
            }
            Set-SecureVaultTestStub -Name 'Save-VhdHash' -Body {
                param([string]$VhdPath)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Save-VhdHash'; Args = @{ VhdPath = $VhdPath } })
            }

            Assert-Throws { Dismount-VaultVHD -VhdPath 'C:\vault.vhd' -DriveLetter '' } -Pattern 'Could not dismount'
            Assert-Equal 3 (Get-TestCalls 'Invoke-DiskpartScript').Count
            Assert-Equal 0 (Get-TestCalls 'Save-VhdHash').Count
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'Dismount failed' }).Count -gt 0)
        }
    }

    Context 'Lock-VaultVHD' {
        It 'runs WORM before dismount and collects layer warnings with offsite result' {
            $dir = New-TestTempDir 'lock'
            $vhd = Join-Path $dir 'vault.vhd'
            Set-Content -LiteralPath $vhd -Value 'vhd' -Encoding ASCII
            $status = Join-Path $dir 'offsite_status.json'
            Set-SecureVaultTestState @{ VaultMountLetter = 'V' }

            Set-SecureVaultTestStub -Name 'Set-VaultWormProtection' -Body {
                param([string]$DriveLetter, [bool]$Enable)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Set-VaultWormProtection'; Args = @{ DriveLetter = $DriveLetter; Enable = $Enable } })
                return $false
            }
            Set-SecureVaultTestStub -Name 'Dismount-VaultVHD' -Body {
                param([string]$VhdPath, [string]$DriveLetter, [switch]$SkipHashUpdate)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Dismount-VaultVHD'; Args = @{ VhdPath = $VhdPath; DriveLetter = $DriveLetter } })
            }
            Set-SecureVaultTestStub -Name 'Stop-AutoLockTimer' -Body {
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Stop-AutoLockTimer'; Args = @{} })
            }
            Set-SecureVaultTestStub -Name 'Set-VaultReadOnly' -Body {
                param([string]$VhdPath, [bool]$ReadOnly)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Set-VaultReadOnly'; Args = @{ VhdPath = $VhdPath; ReadOnly = $ReadOnly } })
                return $false
            }
            Set-SecureVaultTestStub -Name 'Enable-ShadowCopy' -Body {
                param([string]$VhdPath)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Enable-ShadowCopy'; Args = @{ VhdPath = $VhdPath } })
                return $false
            }
            Set-SecureVaultTestStub -Name 'Copy-VaultToSecondary' -Body {
                param([string]$VhdPath, [string]$Destination, [int]$LimitKBps)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Copy-VaultToSecondary'; Args = @{ VhdPath = $VhdPath; Destination = $Destination; LimitKBps = $LimitKBps } })
                return $false
            }
            Set-SecureVaultTestStub -Name 'Invoke-OffsiteCopy' -Body {
                param([string]$VhdPath, $Options, [string]$StatusPath, [int]$LimitKBps)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-OffsiteCopy'; Args = @{ VhdPath = $VhdPath; Options = $Options; StatusPath = $StatusPath; LimitKBps = $LimitKBps } })
                return [PSCustomObject]@{ Success = $false; Created = $false; Skipped = $false; Message = 'offsite boom' }
            }
            Set-SecureVaultTestStub -Name 'Write-AuditEvent' -Body {
                param([string]$Event, [string]$Result, [string]$Details)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Write-AuditEvent'; Args = @{ Event = $Event; Result = $Result; Details = $Details } })
                return $true
            }

            $result = Lock-VaultVHD -VhdPath $vhd -DriveLetter 'V' -ApplyReadOnly $true -ApplyVSS $true -SecondaryPath 'D:\secondary' -ApplyWorm $true -OffsiteOptions @{ Provider = 'Folder' } -OffsiteStatusPath $status -BandwidthLimitKBps 512

            Assert-NotNull $result
            Assert-Equal 5 @($result.Warnings).Count
            $allWarnings = @($result.Warnings) -join ' | '
            Assert-Match $allWarnings 'WORM deny-delete could not be applied'
            Assert-Match $allWarnings 'read-only attribute could not be set'
            Assert-Match $allWarnings 'Shadow Copy \(VSS\)'
            Assert-Match $allWarnings 'Secondary vault copy failed'
            Assert-Match $allWarnings 'Offsite copy failed: offsite boom'
            Assert-NotNull $result.OffsiteResult
            Assert-False $result.OffsiteResult.Success

            $order = @(Get-TestCalls | ForEach-Object { $_.Name })
            $wormIndex = [Array]::IndexOf($order, 'Set-VaultWormProtection')
            $dismountIndex = [Array]::IndexOf($order, 'Dismount-VaultVHD')
            Assert-True ($wormIndex -ge 0 -and $dismountIndex -gt $wormIndex)
            $audit = Get-TestCalls 'Write-AuditEvent'
            Assert-Equal 1 $audit.Count
            Assert-Equal 'Lock' $audit[0].Args.Event
            Assert-Equal 'WARN' $audit[0].Args.Result
            Assert-Match $audit[0].Args.Details 'warnings:'
            Assert-Match $audit[0].Args.Details 'offsite boom'
            Assert-Equal 1 (Get-TestCalls 'Stop-AutoLockTimer').Count
            Assert-Equal 1 (Get-TestCalls 'Copy-VaultToSecondary').Count
            Assert-Equal 512 (Get-TestCalls 'Copy-VaultToSecondary')[0].Args.LimitKBps
            Assert-Null (Get-SecureVaultTestState -Name 'VaultMountLetter')
        }

        It 'returns no warnings and an OK audit event when all layers succeed' {
            $dir = New-TestTempDir 'lock'
            $vhd = Join-Path $dir 'vault.vhd'
            Set-Content -LiteralPath $vhd -Value 'vhd' -Encoding ASCII
            Set-SecureVaultTestState @{ VaultMountLetter = $null }

            Set-SecureVaultTestStub -Name 'Dismount-VaultVHD' -Body {
                param([string]$VhdPath, [string]$DriveLetter, [switch]$SkipHashUpdate)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Dismount-VaultVHD'; Args = @{ VhdPath = $VhdPath; DriveLetter = $DriveLetter } })
            }
            Set-SecureVaultTestStub -Name 'Set-VaultReadOnly' -Body { param([string]$VhdPath, [bool]$ReadOnly) return $true }
            Set-SecureVaultTestStub -Name 'Enable-ShadowCopy' -Body { param([string]$VhdPath) return $true }
            Set-SecureVaultTestStub -Name 'Copy-VaultToSecondary' -Body { param([string]$VhdPath, [string]$Destination, [int]$LimitKBps) return $true }
            Set-SecureVaultTestStub -Name 'Invoke-OffsiteCopy' -Body {
                param([string]$VhdPath, $Options, [string]$StatusPath, [int]$LimitKBps)
                return [PSCustomObject]@{ Success = $true; Created = $true; Skipped = $false; CopyNumber = 2; Message = 'copy #2 written' }
            }
            Set-SecureVaultTestStub -Name 'Write-AuditEvent' -Body {
                param([string]$Event, [string]$Result, [string]$Details)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Write-AuditEvent'; Args = @{ Event = $Event; Result = $Result; Details = $Details } })
                return $true
            }

            $result = Lock-VaultVHD -VhdPath $vhd -DriveLetter 'V' -ApplyReadOnly $true -ApplyVSS $true -SecondaryPath 'D:\secondary' -OffsiteOptions @{ Provider = 'Folder' } -OffsiteStatusPath 'D:\status.json'

            Assert-Equal 0 @($result.Warnings).Count
            Assert-NotNull $result.OffsiteResult
            Assert-True $result.OffsiteResult.Success
            $audit = Get-TestCalls 'Write-AuditEvent'
            Assert-Equal 'OK' $audit[0].Args.Result
            Assert-Match $audit[0].Args.Details 'copy #2 written'
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'Offsite copy #2 complete' }).Count -gt 0)
        }

        It 'does not continue to later layers when dismount throws' {
            $dir = New-TestTempDir 'lock'
            $vhd = Join-Path $dir 'vault.vhd'
            Set-Content -LiteralPath $vhd -Value 'vhd' -Encoding ASCII
            Set-SecureVaultTestStub -Name 'Dismount-VaultVHD' -Body {
                param([string]$VhdPath, [string]$DriveLetter, [switch]$SkipHashUpdate)
                throw 'Could not dismount the vault'
            }
            Set-SecureVaultTestStub -Name 'Set-VaultReadOnly' -Body {
                param([string]$VhdPath, [bool]$ReadOnly)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Set-VaultReadOnly'; Args = @{ VhdPath = $VhdPath; ReadOnly = $ReadOnly } })
                return $true
            }

            Assert-Throws { Lock-VaultVHD -VhdPath $vhd -DriveLetter '' -ApplyReadOnly $true } -Pattern 'Could not dismount'
            Assert-Equal 0 (Get-TestCalls 'Set-VaultReadOnly').Count
        }
    }
}
