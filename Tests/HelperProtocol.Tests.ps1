#Requires -Version 5.1

Describe 'Privileged helper protocol and input validation (ADV-12)' {
    BeforeEach {
        . (Join-Path $PSScriptRoot 'TestHarness.ps1')
        Initialize-SecureVaultTests
    }

    AfterEach {
        Remove-SecureVaultTestTempDirs
    }

    It 'exposes the unchanged 18-operation allowlist and helper version 1.0.0' {
        $expected = @(
            'Ping', 'Diskpart', 'ReadOnly', 'BitLockerStatus', 'BitLockerEnable',
            'BitLockerUnlock', 'BitLockerLock', 'BitLockerRecoveryKey',
            'BitLockerChangePassword', 'BitLockerSmartcardAdd', 'BitLockerSmartcardRemove',
            'ShadowCopy', 'CfaEnable', 'CfaAllowAttrib',
            'WormSet', 'ScheduleRegister', 'ScheduleUnregister', 'ScheduleStart'
        )
        $ops = @(Get-HelperAllowedOperations)
        Assert-Equal 18 $ops.Count
        Assert-Equal ($expected -join ',') ($ops -join ',')
        Assert-Equal 18 @((Get-SecureVaultTestState -Name 'HelperOperations')).Count
        Assert-Equal ($expected -join ',') (@((Get-SecureVaultTestState -Name 'HelperOperations')) -join ',')
        Assert-Equal '1.0.0' (Get-SecureVaultTestState -Name 'HelperVersion')
    }

    It 'validates drive letters and normalizes mount points' {
        Assert-True (Test-HelperDriveLetter -DriveLetter 'V')
        Assert-True (Test-HelperDriveLetter -DriveLetter 'v:')
        Assert-True (Test-HelperDriveLetter -DriveLetter ' W ')
        Assert-False (Test-HelperDriveLetter -DriveLetter '')
        Assert-False (Test-HelperDriveLetter -DriveLetter 'VV')
        Assert-False (Test-HelperDriveLetter -DriveLetter '1')

        Assert-Equal 'V:' (ConvertTo-HelperMountPoint -Value 'v')
        Assert-Equal 'V:' (ConvertTo-HelperMountPoint -Value ' V: ')
        Assert-Equal '' (ConvertTo-HelperMountPoint -Value '')
        Assert-Equal '' (ConvertTo-HelperMountPoint -Value 'VV')
    }

    It 'validates helper file paths and extensions' {
        Assert-True (Test-HelperPath -Path 'C:\Vaults\vault.vhd' -RequiredExtension '.vhd')
        Assert-True (Test-HelperPath -Path '\\server\share\Vaults\vault.VHD' -RequiredExtension '.vhd')
        Assert-False (Test-HelperPath -Path 'vault.vhd' -RequiredExtension '.vhd')
        Assert-False (Test-HelperPath -Path 'C:\Vaults\vault.vhd"' -RequiredExtension '.vhd')
        Assert-False (Test-HelperPath -Path "C:\Vaults\vault.vhd`n" -RequiredExtension '.vhd')
        Assert-False (Test-HelperPath -Path ('C:\' + ('x' * 300) + '.vhd') -RequiredExtension '.vhd')
        Assert-False (Test-HelperPath -Path 'C:\Vaults\vault.txt' -RequiredExtension '.vhd')
        Assert-False (Test-HelperPath -Path '' -RequiredExtension '.vhd')
        Assert-True (Test-HelperPath -Path 'C:\Vaults\file.vhd')
        Assert-False (Test-HelperPath -Path 'C:\bad<name>.vhd' -RequiredExtension '.vhd')
    }

    It 'accepts only helper message paths inside SecureVaultTool\helper' {
        $hex = 'a' * 32
        $sid = 'b' * 32
        $root = 'C:\Users\Test\AppData\Local\SecureVaultTool\helper'
        Assert-True (Test-HelperMessagePath -Path (Join-Path $root "req_$hex.json") -Prefix 'req')
        Assert-True (Test-HelperMessagePath -Path (Join-Path $root "resp_$hex.json") -Prefix 'resp')
        Assert-True (Test-HelperMessagePath -Path (Join-Path $root "req_${sid}_$hex.json") -Prefix 'req' -SessionId $sid)
        Assert-True (Test-HelperMessagePath -Path (Join-Path $root "resp_${sid}_$hex.json") -Prefix 'resp' -SessionId $sid)

        Assert-False (Test-HelperMessagePath -Path (Join-Path $root "req_$hex.json") -Prefix 'other')
        Assert-False (Test-HelperMessagePath -Path (Join-Path $root "req_short.json") -Prefix 'req')
        Assert-False (Test-HelperMessagePath -Path (Join-Path $root "resp_$hex.json") -Prefix 'req')
        Assert-False (Test-HelperMessagePath -Path (Join-Path $root "req_${sid}_$hex.json") -Prefix 'req' -SessionId 'not-a-session')
        Assert-False (Test-HelperMessagePath -Path (Join-Path $root "req_${hex}_$hex.json") -Prefix 'req' -SessionId $sid)
        Assert-False (Test-HelperMessagePath -Path (Join-Path 'C:\Users\Test\AppData\Local\SecureVaultTool\other' "req_$hex.json") -Prefix 'req')
        Assert-True (Test-HelperMessagePath -Path (Join-Path 'C:\Temp\SecureVaultTool\helper' "req_$hex.json") -Prefix 'req')
        Assert-False (Test-HelperMessagePath -Path (Join-Path 'C:\Temp\SecureVaultTool\helper\sub' "req_$hex.json") -Prefix 'req')
        Assert-False (Test-HelperMessagePath -Path (Join-Path $root "req_$hex.json`n") -Prefix 'req')
        Assert-False (Test-HelperMessagePath -Path '' -Prefix 'req')
    }

    It 'Test-HelperDiskpartScript allows only safe create/select/attach/format/assign/expand commands' {
        $valid = @"
create vdisk file="C:\Vaults\new.vhd" maximum=5120 type=fixed
select vdisk file="C:\Vaults\new.vhd"
attach vdisk
create partition primary
format fs=ntfs label="Secure Vault" quick
assign letter=V
exit
"@
        $res = Test-HelperDiskpartScript -ScriptText $valid
        Assert-True $res.Ok
        Assert-Equal 7 @($res.Lines).Count
        Assert-Equal 'assign letter=V' $res.Lines[5]

        $resize = @'
select vdisk file="C:\Vaults\new.vhd"
expand vdisk maximum=10240
attach vdisk
select partition 1
extend
extend filesystem
detach vdisk
exit
'@
        $resizeRes = Test-HelperDiskpartScript -ScriptText $resize
        Assert-True $resizeRes.Ok
        Assert-Equal 8 @($resizeRes.Lines).Count

        Assert-False (Test-HelperDiskpartScript -ScriptText '').Ok
        Assert-False (Test-HelperDiskpartScript -ScriptText ('x' * 8200)).Ok
        $tooMany = (@(1..33 | ForEach-Object { 'exit' }) -join "`n")
        Assert-False (Test-HelperDiskpartScript -ScriptText $tooMany).Ok
        Assert-False (Test-HelperDiskpartScript -ScriptText "select disk 0`nexit").Ok
        Assert-False (Test-HelperDiskpartScript -ScriptText 'clean').Ok
        Assert-False (Test-HelperDiskpartScript -ScriptText 'delete partition override').Ok
        Assert-False (Test-HelperDiskpartScript -ScriptText 'create vdisk file="relative.vhd" maximum=10 type=fixed').Ok
        Assert-False (Test-HelperDiskpartScript -ScriptText 'create vdisk file="C:\v.vhdx" maximum=10 type=fixed').Ok
        Assert-False (Test-HelperDiskpartScript -ScriptText 'create vdisk file="C:\v.vhd" maximum=0 type=fixed').Ok
        Assert-False (Test-HelperDiskpartScript -ScriptText 'create vdisk file="C:\v.vhd" maximum=2097153 type=fixed').Ok
        Assert-False (Test-HelperDiskpartScript -ScriptText 'create vdisk file="C:\v.vhd" maximum=abc type=fixed').Ok
        Assert-True (Test-HelperDiskpartScript -ScriptText 'select vdisk file="C:\v.vhd"').Ok
        Assert-False (Test-HelperDiskpartScript -ScriptText 'select vdisk file="C:\v.txt"').Ok
        Assert-False (Test-HelperDiskpartScript -ScriptText 'expand vdisk maximum=2097153').Ok
        Assert-False (Test-HelperDiskpartScript -ScriptText ('format fs=ntfs label="' + ('L' * 33) + '" quick')).Ok
        Assert-True (Test-HelperDiskpartScript -ScriptText 'assign letter=v').Ok
        Assert-False (Test-HelperDiskpartScript -ScriptText 'assign letter=VV').Ok
    }

    It 'writes compact UTF-8 helper responses atomically and reads JSON cleanly' {
        $dir = New-TestTempDir 'helper-response'
        $target = Join-Path $dir 'resp_test.json'
        Write-HelperResponse -Success $true -Data @{ Echo = 'hello'; Count = 3 } -ErrorText '' -Path $target

        Assert-True (Test-Path -LiteralPath $target)
        $bytes = [System.IO.File]::ReadAllBytes($target)
        Assert-False ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        $parsed = Get-Content -LiteralPath $target -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-True $parsed.Success
        Assert-Equal 'hello' $parsed.Data.Echo
        Assert-Equal 3 $parsed.Data.Count
        Assert-Equal '' $parsed.Error
        Assert-Equal 1 @(Get-ChildItem -LiteralPath $dir -Force).Count

        $fallback = Join-Path $dir 'resp_fallback.json'
        Set-SecureVaultTestState @{ ResponsePath = $fallback }
        Write-HelperResponse -Success $false -ErrorText 'operation failed'
        $parsed2 = Get-Content -LiteralPath $fallback -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-False $parsed2.Success
        Assert-Equal 'operation failed' $parsed2.Error
        Assert-Null $parsed2.Data
    }

    It 'Invoke-HelperValidatedRequest enforces size, format, allowlist and Ping response' {
        $dir = New-TestTempDir 'helper-request'
        $req = Join-Path $dir 'req.json'
        $resp = Join-Path $dir 'resp.json'

        Invoke-HelperValidatedRequest -RequestPath $req -ResponsePath $resp
        $missing = Get-Content -LiteralPath $resp -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-False $missing.Success
        Assert-Match $missing.Error 'was not found'

        $reqObj = [ordered]@{ Format = 'Wrong/1'; Operation = 'Ping'; Arguments = @{} }
        [System.IO.File]::WriteAllText($req, ($reqObj | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
        Invoke-HelperValidatedRequest -RequestPath $req -ResponsePath $resp
        $badFormat = Get-Content -LiteralPath $resp -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-False $badFormat.Success
        Assert-Match $badFormat.Error 'Unsupported helper request format'

        $reqObj = [ordered]@{ Format = 'SecureVaultHelper/1'; Operation = 'DeleteEverything'; Arguments = @{} }
        [System.IO.File]::WriteAllText($req, ($reqObj | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
        Invoke-HelperValidatedRequest -RequestPath $req -ResponsePath $resp
        $badOp = Get-Content -LiteralPath $resp -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-False $badOp.Success
        Assert-Match $badOp.Error 'Operation is not allowed'

        $reqObj = [ordered]@{ Format = 'SecureVaultHelper/1'; Operation = 'Ping'; Arguments = @{} }
        [System.IO.File]::WriteAllText($req, ($reqObj | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
        Invoke-HelperValidatedRequest -RequestPath $req -ResponsePath $resp
        $ping = Get-Content -LiteralPath $resp -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-True $ping.Success
        Assert-Equal '1.0.0' $ping.Data.HelperVersion
        Assert-Equal 18 @($ping.Data.Operations).Count

        $reqObj = [ordered]@{ Format = 'SecureVaultHelper/1'; Operation = 'Ping'; Arguments = @{}; Pad = ('x' * 70000) }
        [System.IO.File]::WriteAllText($req, ($reqObj | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
        Invoke-HelperValidatedRequest -RequestPath $req -ResponsePath $resp
        $tooLarge = Get-Content -LiteralPath $resp -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-False $tooLarge.Success
        Assert-Match $tooLarge.Error 'too large'
    }
}
