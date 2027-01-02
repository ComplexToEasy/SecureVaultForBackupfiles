Describe 'Harness probe' {
    BeforeEach {
        . (Join-Path $PSScriptRoot 'TestHarness.ps1')
        Initialize-SecureVaultTests
    }
    AfterEach { Remove-SecureVaultTestTempDirs }
    It 'loads functions and runs assertions' {
        Assert-Equal 'A' 'A'
        $p = New-TestTempDir 'probe'
        Assert-True (Test-Path -LiteralPath $p)
        Assert-Throws { New-VaultVHD -VhdPath (Join-Path $p 'x.vhd') -SizeMB 10 -DriveLetter '' -VaultLabel 'X' } -Pattern 'No drive letter'
    }
    It 'can stub dependencies' {
        Set-SecureVaultTestStub -Name 'Test-DriveLetterInUse' -Body { param([string]$DriveLetter) return $false }
        Set-SecureVaultTestStub -Name 'Invoke-DiskpartScript' -Body {
            param([string]$ScriptText)
            [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-DiskpartScript'; Args = $ScriptText })
            return [PSCustomObject]@{ ExitCode = 0; Output = '' }
        }
        $p = New-TestTempDir 'probe'
        Assert-Throws { New-VaultVHD -VhdPath (Join-Path $p 'x.vhd') -SizeMB 10 -DriveLetter 'V' -VaultLabel 'X' } -Pattern 'did not appear'
        Assert-Equal 1 (Get-TestCalls 'Invoke-DiskpartScript').Count
    }
}
