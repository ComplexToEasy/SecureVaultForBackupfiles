#Requires -Version 5.1
<#
  Release smoke test for SecureVault Backup Tool (ADV-12).

  Runs fast, non-destructive checks without mounting a vault, prompting for UAC,
  changing Defender/CFA/WORM state or touching the real vault or user data:
    - required repository files and version/helper constants
    - PowerShell parse checks for all scripts (current host parser)
    - REQUIRED BOM/CRLF conventions for core scripts and documents
    - generated SecureVault_Documentation.docx structure/content checks
    - optional full Pester suite via Tests\Run-Tests.ps1
    - optional unsigned installer build in a temporary folder plus .sha256 check

  Parameters:
    -SkipTests      Skip the Pester test suite.
    -SkipDocBuild   Do not regenerate the .docx before validating it.
    -SkipPackage    Skip the temporary unsigned installer build.
    -PackageOutputDir Keep the unsigned installer in this folder (for CI artifacts)
                    instead of building in and cleaning up a temporary folder.
    -PesterModule   Optional path to a Pester .psd1 for Tests\Run-Tests.ps1.
#>
[CmdletBinding()]
param(
    [switch]$SkipTests,
    [switch]$SkipDocBuild,
    [switch]$SkipPackage,
    [string]$PackageOutputDir = '',
    [string]$PesterModule = ''
)

$ErrorActionPreference = 'Stop'
$script:ChecksPassed = 0
$script:ChecksTotal = 0

function Invoke-SmokeCheck {
    param(
        [string]$Name,
        [scriptblock]$ScriptBlock
    )
    $script:ChecksTotal++
    Write-Host ("[{0}] {1}" -f $script:ChecksTotal, $Name)
    try {
        & $ScriptBlock
        $script:ChecksPassed++
        Write-Host ("      PASS: {0}" -f $Name) -ForegroundColor Green
    } catch {
        Write-Host ("      FAIL: {0} - {1}" -f $Name, $_.Exception.Message) -ForegroundColor Red
        throw
    }
}

function Assert-SmokeTrue {
    param($Condition, [string]$Message)
    if (-not [bool]$Condition) { throw $Message }
}

$root = Split-Path -Parent $PSScriptRoot
$mainPath = Join-Path $root 'SecureVaultBackup.ps1'
$helperPath = Join-Path $root 'SecureVault.Helper.ps1'
$docPath = Join-Path $root 'SecureVault_Documentation.docx'
$buildDocScript = Join-Path $root 'build_doc.ps1'
$runTestsScript = Join-Path $PSScriptRoot 'Run-Tests.ps1'
$buildInstallerScript = Join-Path $root 'Build-Installer.ps1'
$psExe = (Get-Process -Id $PID).Path

try {
    Invoke-SmokeCheck 'Required repository files and release metadata' {
        $required = @(
            'SecureVaultBackup.ps1',
            'SecureVault.Helper.ps1',
            'Launch_SecureVault.bat',
            'Build-Installer.ps1',
            'Install-SecureVault.ps1',
            'Uninstall_SecureVault.ps1',
            'InstallerStub.cs',
            'New-SignedUpdateManifest.ps1',
            'README.md',
            'PROJECT_SUMMARY.md',
            'TODO.md',
            'RELEASE_CHECKLIST.md',
            'build_doc.ps1',
            'SecureVault_Documentation.docx',
            'Tests\TestHarness.ps1',
            'Tests\Run-Tests.ps1',
            'Tests\Invoke-SmokeTest.ps1',
            '.github\workflows\ci.yml'
        )
        foreach ($name in $required) {
            $p = Join-Path $root $name
            Assert-SmokeTrue (Test-Path -LiteralPath $p -PathType Leaf) "Missing required file: $name"
        }

        $mainText = [System.IO.File]::ReadAllText($mainPath, [System.Text.Encoding]::UTF8)
        Assert-SmokeTrue ($mainText -match '\$script:AppVersion\s*=\s*"2\.0\.0"') 'SecureVaultBackup.ps1 AppVersion is not 2.0.0'
        Assert-SmokeTrue ($mainText -match '\$script:AppBuildDate\s*=\s*"2027-01-01"') 'SecureVaultBackup.ps1 AppBuildDate is not 2027-01-01'

        $helperText = [System.IO.File]::ReadAllText($helperPath, [System.Text.Encoding]::UTF8)
        Assert-SmokeTrue ($helperText -match '\$script:HelperVersion\s*=\s*"1\.0\.0"') 'SecureVault.Helper.ps1 HelperVersion is not 1.0.0'
        $allowedMatch = [regex]::Match($helperText, '(?s)\$script:HelperOperations\s*=\s*@\((.*?)\)')
        Assert-SmokeTrue $allowedMatch.Success 'Could not locate $script:HelperOperations in SecureVault.Helper.ps1'
        $operationCount = [regex]::Matches($allowedMatch.Groups[1].Value, '"([^"]+)"').Count
        Assert-SmokeTrue ($operationCount -eq 18) "Expected 18 allowed helper operations, found $operationCount"

        $todoText = [System.IO.File]::ReadAllText((Join-Path $root 'TODO.md'), [System.Text.Encoding]::UTF8)
        Assert-SmokeTrue ($todoText -match '\[x\]\s+ADV-12') 'TODO.md does not mark ADV-12 complete'
    }

    Invoke-SmokeCheck 'PowerShell parse check (current host)' {
        $files = @(Get-ChildItem -LiteralPath $root -Filter '*.ps1' -File -Recurse |
            Where-Object { $_.FullName -notmatch '[\\/]_archive[\\/]' -and $_.FullName -notmatch '[\\/]\.git[\\/]' })
        Assert-SmokeTrue ($files.Count -gt 0) 'No PowerShell files were found to parse'
        $failures = New-Object System.Collections.Generic.List[string]
        foreach ($file in $files) {
            $tokens = $null
            $errors = $null
            [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors) | Out-Null
            if ($errors -and $errors.Count -gt 0) {
                foreach ($e in $errors) {
                    $failures.Add(("{0}:{1}: {2}" -f $file.FullName, $e.Extent.StartLineNumber, $e.Message)) | Out-Null
                }
            }
        }
        Assert-SmokeTrue ($failures.Count -eq 0) ("PowerShell parse errors: " + ($failures -join ' | '))
        Write-Host ("      Parsed {0} PowerShell files with 0 errors." -f $files.Count)
    }

    Invoke-SmokeCheck 'BOM and CRLF conventions' {
        function Test-EncodingRule {
            param([string]$RelativePath, [bool]$ExpectBom)
            $path = Join-Path $root $RelativePath
            $bytes = [System.IO.File]::ReadAllBytes($path)
            $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
            if ($hasBom -ne $ExpectBom) {
                throw ("{0}: expected UTF-8 BOM={1} but found BOM={2}" -f $RelativePath, $ExpectBom, $hasBom)
            }
            $encoding = New-Object System.Text.UTF8Encoding($false, $true)
            $text = $encoding.GetString($bytes)
            if ($text -match '(?<!\r)\n') { throw ("{0}: found LF without CR (expected CRLF line endings)" -f $RelativePath) }
            if ($text -match '\r(?!\n)') { throw ("{0}: found CR without LF (expected CRLF line endings)" -f $RelativePath) }
        }

        Test-EncodingRule 'SecureVaultBackup.ps1' $true
        Test-EncodingRule 'build_doc.ps1' $true
        Test-EncodingRule 'SecureVault.Helper.ps1' $false
        Test-EncodingRule 'README.md' $false
        Test-EncodingRule 'PROJECT_SUMMARY.md' $false
        Test-EncodingRule 'TODO.md' $false
    }

    Invoke-SmokeCheck 'Documentation generation and package structure' {
        if (-not $SkipDocBuild) {
            $docOutput = @(& $psExe -NoProfile -ExecutionPolicy Bypass -File $buildDocScript 2>&1 | ForEach-Object { [string]$_ })
            if ($LASTEXITCODE -ne 0) {
                throw ("build_doc.ps1 failed (exit {0}): {1}" -f $LASTEXITCODE, ($docOutput -join ' | '))
            }
        }
        Assert-SmokeTrue (Test-Path -LiteralPath $docPath -PathType Leaf) 'SecureVault_Documentation.docx was not generated'
        Assert-SmokeTrue ((Get-Item -LiteralPath $docPath).Length -gt 1024) 'SecureVault_Documentation.docx is unexpectedly small'

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::OpenRead($docPath)
        try {
            $entry = $zip.GetEntry('word/document.xml')
            Assert-SmokeTrue ($null -ne $entry) 'word/document.xml is missing from the .docx package'
            $reader = New-Object System.IO.StreamReader($entry.Open(), [System.Text.Encoding]::UTF8)
            try { $docXmlText = $reader.ReadToEnd() } finally { $reader.Dispose() }
        } finally {
            $zip.Dispose()
        }
        $null = [xml]$docXmlText
        foreach ($marker in @('SecureVault Backup Tool', 'ADV-12', 'Automated Test Suite', 'Pester', 'RELEASE_CHECKLIST.md', 'Invoke-SmokeTest.ps1', '13. Changelog')) {
            Assert-SmokeTrue ($docXmlText -like ("*" + $marker + "*")) ("Documentation is missing expected marker: " + $marker)
        }
    }

    if (-not $SkipTests) {
        Invoke-SmokeCheck 'Pester test suite' {
            Assert-SmokeTrue (Test-Path -LiteralPath $runTestsScript -PathType Leaf) 'Tests\Run-Tests.ps1 was not found'
            $argsList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $runTestsScript)
            if (-not [string]::IsNullOrWhiteSpace($PesterModule)) {
                $argsList += @('-PesterModule', $PesterModule)
            }
            & $psExe @argsList
            if ($LASTEXITCODE -ne 0) { throw ("Tests\Run-Tests.ps1 failed with exit code {0}" -f $LASTEXITCODE) }
        }
    }

    if (-not $SkipPackage) {
        Invoke-SmokeCheck 'Unsigned installer package build' {
            $keepOutput = -not [string]::IsNullOrWhiteSpace($PackageOutputDir)
            if ($keepOutput) {
                $outDir = if ([System.IO.Path]::IsPathRooted($PackageOutputDir)) { $PackageOutputDir } else { Join-Path $root $PackageOutputDir }
            } else {
                $outDir = Join-Path ([System.IO.Path]::GetTempPath()) ('sv_smoke_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
            }
            try {
                if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
                $buildOutput = @(& $psExe -NoProfile -ExecutionPolicy Bypass -File $buildInstallerScript -SkipSign -OutputDir $outDir 2>&1 | ForEach-Object { [string]$_ })
                if ($LASTEXITCODE -ne 0) {
                    throw ("Build-Installer.ps1 -SkipSign failed (exit {0}): {1}" -f $LASTEXITCODE, ($buildOutput -join ' | '))
                }
                $exe = Get-ChildItem -LiteralPath $outDir -Filter 'SecureVaultBackup-Setup-*.exe' -File | Select-Object -First 1
                Assert-SmokeTrue ($null -ne $exe) 'The unsigned installer EXE was not produced'
                Assert-SmokeTrue ($exe.Length -gt 1024) 'The unsigned installer EXE is unexpectedly small'
                $sidecar = "$($exe.FullName).sha256.txt"
                Assert-SmokeTrue (Test-Path -LiteralPath $sidecar -PathType Leaf) 'The installer .sha256.txt sidecar is missing'
                $expectedHash = ([System.IO.File]::ReadAllText($sidecar)).Trim().Split(' ')[0].ToLowerInvariant()
                $actualHash = (Get-FileHash -LiteralPath $exe.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
                Assert-SmokeTrue ($expectedHash -eq $actualHash) 'The installer SHA-256 sidecar does not match the built EXE'
                if ($keepOutput) {
                    Write-Host ("      Built {0} ({1:N0} bytes) in {2}." -f $exe.Name, $exe.Length, $outDir)
                } else {
                    Write-Host ("      Built {0} ({1:N0} bytes) in a temporary folder." -f $exe.Name, $exe.Length)
                }
            } finally {
                if (-not $keepOutput -and (Test-Path -LiteralPath $outDir)) {
                    Remove-Item -LiteralPath $outDir -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    Write-Host ("Smoke test passed: {0}/{1} checks on PowerShell {2}." -f $script:ChecksPassed, $script:ChecksTotal, $PSVersionTable.PSVersion)
    exit 0
} catch {
    Write-Host ("Smoke test FAILED after {0}/{1} checks: {2}" -f $script:ChecksPassed, $script:ChecksTotal, $_.Exception.Message) -ForegroundColor Red
    exit 1
}
