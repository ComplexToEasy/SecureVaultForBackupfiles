# SecureVault Backup Tool - Release Checklist

**Brand:** Complex To Easy  
**Developer:** Aarif Rashid  
**Applies to:** SecureVault Backup Tool 2.0.0 and later releases

Use this checklist before publishing an installer or update manifest. Automated
checks and the smoke test never mount a vault, change Defender/CFA/WORM state,
prompt for UAC or touch a real vault, recovery key or user profile data.

---

## 1. Source and version checks

- [ ] All planned roadmap items for the release are complete in `TODO.md` and
      the **Current Position** section matches the code.
- [ ] `$script:AppVersion` in `SecureVaultBackup.ps1` is the intended release
      version (currently `2.0.0`).
- [ ] `$script:AppBuildDate` in `SecureVaultBackup.ps1` is the intended release
      date.
- [ ] `$script:HelperVersion` and the 18-operation allowlist in
      `SecureVault.Helper.ps1` are unchanged unless the release explicitly
      documents a helper protocol change.
- [ ] `README.md`, `PROJECT_SUMMARY.md`, `build_doc.ps1` and the regenerated
      `SecureVault_Documentation.docx` describe the same behavior.
- [ ] No real vault paths, recovery keys, saved passwords, SMTP passwords,
      webhook URLs, S3/Azure keys or certificates are committed.
- [ ] `git status --short` contains only intended files; review the diff before
      committing or tagging.

## 2. Automated verification (clean checkout)

Run from the repository root.

### Parse checks (PowerShell 5.1 and PowerShell 7)

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "& { $e=@(); Get-ChildItem -Recurse -Filter *.ps1 -File | Where-Object { $_.FullName -notmatch '\\_archive\\' } | ForEach-Object { $t=$null; $p=$null; [System.Management.Automation.Language.Parser]::ParseFile($_.FullName,[ref]$t,[ref]$p) | Out-Null; if ($p) { $e += $p } }; if ($e.Count) { $e | Format-List; exit 1 } }"
pwsh -NoProfile -Command "& { $e=@(); Get-ChildItem -Recurse -Filter *.ps1 -File | Where-Object { $_.FullName -notmatch '\\_archive\\' } | ForEach-Object { $t=$null; $p=$null; [System.Management.Automation.Language.Parser]::ParseFile($_.FullName,[ref]$t,[ref]$p) | Out-Null; if ($p) { $e += $p } }; if ($e.Count) { $e | Format-List; exit 1 } }"
```

- [ ] PowerShell 5.1 parse: 0 errors.
- [ ] PowerShell 7 (`pwsh`) parse: 0 errors.

### Pester suite

```powershell
# Windows PowerShell 5.1 (Pester 3.4.0 or newer)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File Tests\Run-Tests.ps1

# PowerShell 7 with Pester 5.x (install once if needed)
pwsh -NoProfile -ExecutionPolicy Bypass -File Tests\Run-Tests.ps1
```

- [ ] PowerShell 5.1 suite passes (exit 0, expected total, no skipped tests).
- [ ] PowerShell 7 suite passes (exit 0, expected total, no skipped tests).
- [ ] Test output shows vault lifecycle, CFA/read-only/WORM/restore, config and
      profile migration, scheduling, helper protocol and harness checks.

### Encoding and whitespace

```powershell
git -c core.whitespace=cr-at-eol diff --check
```

- [ ] `SecureVaultBackup.ps1` and `build_doc.ps1` are UTF-8 with BOM and CRLF.
- [ ] `SecureVault.Helper.ps1`, `README.md`, `PROJECT_SUMMARY.md` and `TODO.md`
      are UTF-8 without BOM and CRLF.
- [ ] `git -c core.whitespace=cr-at-eol diff --check` reports no errors.

### Documentation and smoke test

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File build_doc.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File Tests\Invoke-SmokeTest.ps1
```

- [ ] `build_doc.ps1` completes and regenerates
      `SecureVault_Documentation.docx`.
- [ ] Smoke test passes all checked sections (metadata, parse, encoding,
      documentation package, Pester suite, temporary unsigned installer build
      and SHA-256 sidecar verification).
- [ ] Documentation includes the current release section and changelog entry.
- [ ] Smoke test leaves no temporary installer, vault, recovery key or sandbox
      files behind.

### Continuous integration

- [ ] GitHub Actions `CI` workflow (`.github/workflows/ci.yml`) is green on the
      release commit.
- [ ] CI ran parse checks under PowerShell 5.1 and PowerShell 7.
- [ ] CI ran Pester tests under PowerShell 5.1 and PowerShell 7.
- [ ] CI regenerated and validated `SecureVault_Documentation.docx`.

## 3. Build the release installer

Use a trusted code-signing certificate stored in the certificate store or a
protected PFX. Do not distribute `-SkipSign` builds.

```powershell
# Example with a certificate from CurrentUser\My / LocalMachine\My
powershell.exe -NoProfile -ExecutionPolicy Bypass -File Build-Installer.ps1 `
  -CertificateThumbprint "<THUMBPRINT>" `
  -TimestampServer "http://timestamp.digicert.com" `
  -RequireSignature

# Or with a PFX
powershell.exe -NoProfile -ExecutionPolicy Bypass -File Build-Installer.ps1 `
  -PfxPath "<path-to-pfx>" -PfxPassword "<password>" `
  -TimestampServer "http://timestamp.digicert.com" -RequireSignature
```

- [ ] Release version matches `$script:AppVersion`.
- [ ] `SecureVaultBackup-Setup-<version>.exe` is produced in `dist/`.
- [ ] `SecureVaultBackup-Setup-<version>.exe.sha256.txt` is produced and matches
      `Get-FileHash -Algorithm SHA256`.
- [ ] `Get-AuthenticodeSignature` reports `Status = Valid` for the EXE.
- [ ] Signer thumbprint and timestamp are recorded in release notes/artifacts.
- [ ] Installer file size is reasonable for the embedded app, helper, docs and
      stub (not an empty or partial build).

## 4. Signed update manifest (if publishing an update feed)

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File New-SignedUpdateManifest.ps1 `
  -Version "<version>" -Url "https://<release-host>/SecureVaultBackup-Setup-<version>.exe" `
  -PackagePath "dist\SecureVaultBackup-Setup-<version>.exe" `
  -PfxPath "<signing-pfx>" -PfxPassword "<password>" `
  -OutFile "dist\latest.json" -PublicKeyOut "dist\update-public-key.xml"
```

- [ ] `latest.json` points to the HTTPS release URL and matches the installer
      SHA-256 and exact byte size.
- [ ] Manifest signature verifies with the public key pinned in
      `$script:UpdatePublicKeyXml`.
- [ ] `$script:UpdateFeedUrl` no longer uses the placeholder host for a live
      release.
- [ ] Update check/download flow is tested against a staging feed over HTTPS.

## 5. Manual validation on a clean Windows test profile/VM

Perform signed-build and install checks on a disposable test profile or VM, not
on a machine holding the real production vault. Never point destructive tests at
the real `AarifVault.vhd` or desktop recovery-key exports.

- [ ] Silent per-user install to a disposable folder succeeds:

  ```powershell
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File Install-SecureVault.ps1 `
    -PayloadDir "dist\staged-payload" -InstallDir "$env:TEMP\SecureVaultInstallTest" `
    -Silent -NoDesktopShortcut
  ```

  (Or run the built setup EXE with `/silent` and `/dir=<temp-folder>` if
  supported by the bootstrapper.)
- [ ] Start Menu shortcuts, uninstall registry entry and `install-manifest.json`
      are present with expected version/paths.
- [ ] Installed app launches with `-PrivilegeSeparation` through
      `Launch_SecureVault.bat`; the header/about dialog shows version 2.0.0 and
      helper status.
- [ ] Uninstall preserves `%APPDATA%\SecureVaultTool` and
      `%LOCALAPPDATA%\SecureVaultTool` by default and removes program files,
      shortcuts and uninstall entry.
- [ ] `-AllUsers` install/uninstall works when elevated (if shipping that path).
- [ ] On a disposable vault under a temp path (not the real vault), verify:
  - [ ] Create vault, set password, add a small temp source folder.
  - [ ] Run Open + Backup; confirm manifest/history/audit entries.
  - [ ] Lock vault; confirm BitLocker lock, detach, READ-ONLY attribute, WORM,
        VSS and optional secondary/offsite behavior.
  - [ ] Open + Restore a file, Verify Vault, Restore Drill and Export Report.
  - [ ] Simulate or inspect lock-layer failures and confirm warnings are shown
        without claiming clean success.
- [ ] Confirm protected-folder/CFA/WORM/read-only changes were restored or
      cleaned up after the disposable vault test.
- [ ] Delete the disposable vault, recovery key export and temp install folder.

## 6. Environment-dependent checks (record manual result)

These require external credentials, endpoints or hardware and are not expected
to run in CI:

- [ ] Live SMTP email delivery using the target mail server.
- [ ] Live Slack/Teams/Discord/generic webhook delivery.
- [ ] Live S3-compatible Object Lock upload and Azure immutable blob upload.
- [ ] Live BitLocker unlock/lock and recovery-key verification on target OS
      editions (Pro/Enterprise/Education; Home fallback without encryption).
- [ ] Live elevated diskpart vault create/resize on a disposable test vault.
- [ ] Smartcard/YubiKey protector add/remove and Windows Hello gate (if used).

## 7. Publish and archive

- [ ] Tag the release commit; confirm the tag matches the commit CI verified.
- [ ] Publish installer, `.sha256.txt`, signed `latest.json` (if applicable),
      `README.md`, `SecureVault_Documentation.docx` and `RELEASE_CHECKLIST.md`
      status summary.
- [ ] Keep a copy of the release notes, signer thumbprint, hashes and CI run
      link with the release artifacts.
- [ ] Update `TODO.md` Current Position and release notes for the next cycle.
- [ ] Confirm no secret-bearing files, temp vaults or recovery keys are left in
      the workspace or attached to the release.
