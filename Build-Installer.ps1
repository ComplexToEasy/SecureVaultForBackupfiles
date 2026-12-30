#Requires -Version 5.1
<#
.SYNOPSIS
    Builds a signed SecureVault Backup Tool installer EXE (Start Menu + uninstall entries).
.DESCRIPTION
    ADV-09 release build script. Packages the app, narrow privileged helper, launcher,
    uninstaller and docs into a self-extracting EXE bootstrapper (InstallerStub.cs)
    compiled with the built-in .NET Framework C# compiler. Optionally signs the EXE
    with Authenticode using a PFX or a certificate thumbprint. No WiX/Inno/NSIS needed.
.PARAMETER Version
    Version to stamp. Defaults to $script:AppVersion in SecureVaultBackup.ps1.
.PARAMETER OutputDir
    Output directory (default: .\dist).
.PARAMETER PfxPath
    Optional code-signing PFX file.
.PARAMETER PfxPassword
    Password for the PFX file (plain string or SecureString).
.PARAMETER CertificateThumbprint
    Optional code-signing certificate thumbprint from CurrentUser\My or LocalMachine\My.
.PARAMETER TimestampServer
    Optional RFC 3161 timestamp server URL for Authenticode signing.
.PARAMETER SkipSign
    Build an unsigned installer for local testing.
.PARAMETER RequireSignature
    Fail the build when no signing certificate is supplied.
#>
param(
    [string]$Version = "",
    [string]$OutputDir = "",
    [string]$PfxPath = "",
    $PfxPassword = "",
    [string]$CertificateThumbprint = "",
    [string]$TimestampServer = "",
    [switch]$SkipSign,
    [switch]$RequireSignature
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    if ([string]::IsNullOrWhiteSpace($OutputDir)) { $OutputDir = Join-Path $PSScriptRoot "dist" }
    $mainPath = Join-Path $PSScriptRoot "SecureVaultBackup.ps1"
    if (-not (Test-Path -LiteralPath $mainPath -PathType Leaf)) { throw "SecureVaultBackup.ps1 was not found." }
    if ([string]::IsNullOrWhiteSpace($Version)) {
        $raw = [System.IO.File]::ReadAllText($mainPath, [System.Text.Encoding]::UTF8)
        if ($raw -match '\$script:AppVersion\s*=\s*"([^"]+)"') { $Version = $Matches[1] } else { throw "Could not read AppVersion from SecureVaultBackup.ps1." }
    }
    if ($Version -notmatch '^\d+(\.\d+){0,3}$') { throw "Invalid version: $Version" }
    $fileVersion = $Version
    while (@($fileVersion.Split('.')).Count -lt 4) { $fileVersion += ".0" }

    $required = @("SecureVaultBackup.ps1", "SecureVault.Helper.ps1", "Install-SecureVault.ps1", "Uninstall_SecureVault.ps1", "Launch_SecureVault.bat", "InstallerStub.cs")
    foreach ($f in $required) {
        if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot $f) -PathType Leaf)) { throw "Required build file is missing: $f" }
    }

    $cscCandidates = @(
        (Join-Path $env:SystemRoot "Microsoft.NET\Framework64\v4.0.30319\csc.exe"),
        (Join-Path $env:SystemRoot "Microsoft.NET\Framework\v4.0.30319\csc.exe")
    )
    $csc = $cscCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $csc) { throw "The .NET Framework C# compiler (csc.exe) was not found." }
    $fwDir = Split-Path -Parent $csc

    if (-not (Test-Path -LiteralPath $OutputDir)) { New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null }
    $OutputDir = (Resolve-Path -LiteralPath $OutputDir).Path

    $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("sv_build_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
    $stage = Join-Path $tempRoot "stage"
    New-Item -ItemType Directory -Path $stage -Force | Out-Null

    $payloadFiles = @(
        "SecureVaultBackup.ps1",
        "SecureVault.Helper.ps1",
        "Launch_SecureVault.bat",
        "Install-SecureVault.ps1",
        "Uninstall_SecureVault.ps1",
        "README.md",
        "PROJECT_SUMMARY.md",
        "SecureVault_Documentation.docx"
    )
    foreach ($name in $payloadFiles) {
        $src = Join-Path $PSScriptRoot $name
        if (Test-Path -LiteralPath $src -PathType Leaf) {
            Copy-Item -LiteralPath $src -Destination (Join-Path $stage $name) -Force
        }
    }

    $payloadZip = Join-Path $tempRoot "payload.zip"
    [System.IO.Compression.ZipFile]::CreateFromDirectory($stage, $payloadZip, [System.IO.Compression.CompressionLevel]::Optimal, $false)

    $stubSource = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot "InstallerStub.cs"), [System.Text.Encoding]::UTF8)
    $stubSource = $stubSource.Replace("__APP_VERSION__", $Version).Replace("__FILE_VERSION__", $fileVersion)
    $stubPath = Join-Path $tempRoot "InstallerStub.build.cs"
    [System.IO.File]::WriteAllText($stubPath, $stubSource, (New-Object System.Text.UTF8Encoding($false)))

    $outExe = Join-Path $OutputDir ("SecureVaultBackup-Setup-" + $Version + ".exe")
    $cscArgs = @(
        "/nologo",
        "/target:winexe",
        "/optimize+",
        "/out:$outExe",
        "/r:System.Windows.Forms.dll",
        "/r:System.IO.Compression.dll",
        "/r:System.IO.Compression.FileSystem.dll",
        "/resource:$payloadZip,payload.zip",
        $stubPath
    )
    $compileOutput = @(& $csc @cscArgs 2>&1 | ForEach-Object { [string]$_ })
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $outExe -PathType Leaf)) {
        throw ("Installer compilation failed:`n" + ($compileOutput -join "`n"))
    }

    $signed = $false
    $signerThumbprint = ""
    if (-not $SkipSign) {
        $cert = $null
        if (-not [string]::IsNullOrWhiteSpace($PfxPath)) {
            $pwdText = ""
            if ($PfxPassword -is [System.Security.SecureString]) {
                $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($PfxPassword)
                try { $pwdText = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr) } finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
            } else {
                $pwdText = [string]$PfxPassword
            }
            $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($PfxPath, $pwdText)
        } elseif (-not [string]::IsNullOrWhiteSpace($CertificateThumbprint)) {
            $thumb = $CertificateThumbprint.Trim().ToUpperInvariant()
            foreach ($storePath in @("Cert:\CurrentUser\My\$thumb", "Cert:\LocalMachine\My\$thumb")) {
                if (Test-Path -LiteralPath $storePath) {
                    $cert = Get-Item -LiteralPath $storePath
                    break
                }
            }
            if ($null -eq $cert) { throw "Code-signing certificate with thumbprint $thumb was not found in CurrentUser\My or LocalMachine\My." }
        }

        if ($null -ne $cert) {
            $sigParams = @{
                FilePath      = $outExe
                Certificate   = $cert
                HashAlgorithm = "SHA256"
            }
            if (-not [string]::IsNullOrWhiteSpace($TimestampServer)) { $sigParams["TimestampServer"] = $TimestampServer }
            $sig = Set-AuthenticodeSignature @sigParams
            if ($null -eq $sig -or $null -eq $sig.SignerCertificate) {
                throw "Authenticode signing did not produce a signer certificate."
            }
            if ([string]$sig.Status -eq "Invalid" -or [string]$sig.Status -eq "HashMismatch" -or [string]$sig.Status -eq "NotSigned") {
                throw "Authenticode signing failed: $($sig.Status) $($sig.StatusMessage)"
            }
            $signed = $true
            $signerThumbprint = ([string]$sig.SignerCertificate.Thumbprint).ToUpperInvariant()
            if ([string]$sig.Status -ne "Valid") {
                Write-Warning "Installer is signed with $signerThumbprint but the chain status is '$($sig.Status)'. Trust the publishing certificate on target PCs for a Valid status."
            }
        } elseif ($RequireSignature) {
            throw "A signing certificate is required (-PfxPath or -CertificateThumbprint), or pass -SkipSign for an unsigned test build."
        } else {
            Write-Warning "No signing certificate supplied - installer is UNSIGNED. Use -PfxPath or -CertificateThumbprint for a release."
        }
    }

    $sha = (Get-FileHash -LiteralPath $outExe -Algorithm SHA256).Hash.ToLowerInvariant()
    $size = (Get-Item -LiteralPath $outExe).Length
    $hashSidecar = "$outExe.sha256.txt"
    [System.IO.File]::WriteAllText($hashSidecar, ($sha + "  " + (Split-Path -Leaf $outExe) + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))

    $result = [PSCustomObject]@{
        Success          = $true
        Path             = $outExe
        Version          = $Version
        Size             = $size
        Sha256           = $sha
        Signed           = $signed
        SignerThumbprint = $signerThumbprint
        Sha256File       = $hashSidecar
    }
    $result | Format-List | Out-String | Write-Host
    exit 0
} catch {
    Write-Error $_.Exception.Message
    exit 1
} finally {
    if ($tempRoot -and (Test-Path -LiteralPath $tempRoot)) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
