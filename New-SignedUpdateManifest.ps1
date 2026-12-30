#Requires -Version 5.1
<#
.SYNOPSIS
    Creates an RSA-signed SecureVault update manifest for the signed update flow.
.DESCRIPTION
    ADV-09 release tool. Hashes the installer EXE (SHA-256), builds the canonical
    manifest fields used by SecureVaultBackup.ps1, signs them with an RSA private
    key (PKCS#1 v1.5 SHA-256) and writes the JSON manifest with a Signature value.
    The matching public key is pinned in $script:UpdatePublicKeyXml in the app.
.PARAMETER Version
    Update version (must be greater than the installed version).
.PARAMETER PackagePath
    Installer EXE to publish.
.PARAMETER Url
    Download URL for the installer (HTTPS; HTTP only for localhost testing).
.PARAMETER OutputPath
    Output manifest JSON path.
.PARAMETER PrivateKeyXmlPath
    Optional path to an RSA private key XML (RSACryptoServiceProvider ToXmlString(true)).
.PARAMETER PublicKeyXmlOut
    Optional path to write the matching public key XML (for pinning in the app).
.PARAMETER PfxPath
    Optional PFX containing the RSA signing key (alternative to PrivateKeyXmlPath).
.PARAMETER PfxPassword
    Optional PFX password.
.PARAMETER CertificateThumbprint
    Optional certificate thumbprint from CurrentUser\My (with RSA private key).
.PARAMETER Notes
    Release notes text included in the manifest.
#>
param(
    [Parameter(Mandatory = $true)][string]$Version,
    [Parameter(Mandatory = $true)][string]$PackagePath,
    [Parameter(Mandatory = $true)][string]$Url,
    [string]$OutputPath = "",
    [string]$PrivateKeyXmlPath = "",
    [string]$PublicKeyXmlOut = "",
    [string]$PfxPath = "",
    $PfxPassword = "",
    [string]$CertificateThumbprint = "",
    [string]$Channel = "stable",
    [string]$Published = "",
    [string]$Notes = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Get-CanonicalManifestText {
    param($Manifest)
    $fields = @("Version", "Channel", "Url", "Sha256", "Size", "Published", "Notes")
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $fields.Count; $i++) {
        $name = $fields[$i]
        $raw = $null
        if ($Manifest -is [System.Collections.IDictionary]) {
            if ($Manifest.Contains($name)) { $raw = $Manifest[$name] }
        } else {
            $p = $Manifest.PSObject.Properties[$name]
            if ($null -ne $p) { $raw = $p.Value }
        }
        $val = if ($null -eq $raw) { "" } else { [string]$raw }
        if ($i -gt 0) { [void]$sb.Append("`n") }
        [void]$sb.Append($name + "=" + $val)
    }
    return $sb.ToString()
}

try {
    if ($Version -notmatch '^\d+(\.\d+){0,3}$') { throw "Invalid version: $Version" }
    if (-not (Test-Path -LiteralPath $PackagePath -PathType Leaf)) { throw "Package not found: $PackagePath" }
    if ($Url -notmatch '^https://' -and $Url -notmatch '^http://(localhost|127\.0\.0\.1|\[::1\])(:\d+)?/') {
        throw "Download URL must be HTTPS (HTTP only allowed for localhost testing)."
    }
    if ($Channel -notmatch '^[A-Za-z0-9_-]{1,32}$') { throw "Invalid channel: $Channel" }
    if ([string]::IsNullOrWhiteSpace($Published)) { $Published = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd") }

    $pkg = Get-Item -LiteralPath $PackagePath
    $sha = (Get-FileHash -LiteralPath $pkg.FullName -Algorithm SHA256).Hash.ToLowerInvariant()

    $manifest = [ordered]@{
        Version   = $Version
        Channel   = $Channel
        Url       = $Url
        Sha256    = $sha
        Size      = [int64]$pkg.Length
        Published = $Published
        Notes     = $Notes
    }

    $rsa = $null
    $cert = $null
    try {
        if (-not [string]::IsNullOrWhiteSpace($PrivateKeyXmlPath)) {
            $xml = [System.IO.File]::ReadAllText($PrivateKeyXmlPath)
            $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
            try { $rsa.PersistKeyInCsp = $false } catch { }
            $rsa.FromXmlString($xml)
        } elseif (-not [string]::IsNullOrWhiteSpace($PfxPath)) {
            $pwdText = ""
            if ($PfxPassword -is [System.Security.SecureString]) {
                $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($PfxPassword)
                try { $pwdText = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr) } finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
            } else { $pwdText = [string]$PfxPassword }
            $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($PfxPath, $pwdText)
            $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert)
        } elseif (-not [string]::IsNullOrWhiteSpace($CertificateThumbprint)) {
            $thumb = $CertificateThumbprint.Trim().ToUpperInvariant()
            $cert = Get-Item -LiteralPath "Cert:\CurrentUser\My\$thumb" -ErrorAction Stop
            $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert)
        } else {
            throw "Provide -PrivateKeyXmlPath, -PfxPath or -CertificateThumbprint to sign the manifest."
        }
        if ($null -eq $rsa) { throw "The selected key/certificate does not contain an RSA private key." }

        $canonical = Get-CanonicalManifestText -Manifest $manifest
        $sha256 = [System.Security.Cryptography.SHA256]::Create()
        try {
            $hash = $sha256.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($canonical))
        } finally {
            $sha256.Dispose()
        }
        $oid = [System.Security.Cryptography.CryptoConfig]::MapNameToOID("SHA256")
        $sigBytes = $rsa.SignHash($hash, $oid)
        $manifest["Signature"] = [System.Convert]::ToBase64String($sigBytes)

        if (-not [string]::IsNullOrWhiteSpace($PublicKeyXmlOut)) {
            $pubXml = $rsa.ToXmlString($false)
            [System.IO.File]::WriteAllText($PublicKeyXmlOut, $pubXml, (New-Object System.Text.UTF8Encoding($false)))
        }
    } finally {
        if ($rsa -and ($rsa -is [System.Security.Cryptography.RSACryptoServiceProvider])) { try { $rsa.Dispose() } catch { } }
        if ($cert) { try { $cert.Dispose() } catch { } }
    }

    if ([string]::IsNullOrWhiteSpace($OutputPath)) {
        $OutputPath = Join-Path (Split-Path -Parent $pkg.FullName) "latest.json"
    }
    $outDir = Split-Path -Parent $OutputPath
    if ($outDir -and -not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
    $json = ([PSCustomObject]$manifest) | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($OutputPath, $json, (New-Object System.Text.UTF8Encoding($false)))

    [PSCustomObject]@{
        Success   = $true
        Manifest  = $OutputPath
        Version   = $Version
        Sha256    = $sha
        Size      = [int64]$pkg.Length
        Signature = $manifest["Signature"]
    } | Format-List | Out-String | Write-Host
    exit 0
} catch {
    Write-Error $_.Exception.Message
    exit 1
}
