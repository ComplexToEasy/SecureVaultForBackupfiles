#Requires -Version 5.1
<#
  Runs the SecureVault Pester suite on Windows PowerShell 5.1 (Pester 3.4+)
  or PowerShell 7 (Pester 5.x).

  Parameters:
    -Path            Directory or test file(s) to run. Defaults to this Tests folder.
    -PesterModule    Optional path to a Pester .psd1 when a non-default version is needed.
    -Verbosity       Pester 5 output verbosity. Defaults to Detailed.
#>
[CmdletBinding()]
param(
    [string[]]$Path = @(),
    [string]$PesterModule = '',
    [string]$Verbosity = 'Detailed'
)

$ErrorActionPreference = 'Stop'

if (-not $Path -or $Path.Count -eq 0 -or [string]::IsNullOrWhiteSpace($Path[0])) {
    $Path = @($PSScriptRoot)
}

if ($PesterModule) {
    Import-Module $PesterModule -Force
} else {
    Import-Module Pester -MinimumVersion 3.4.0 -Force
}

$pesterVersion = (Get-Module Pester | Sort-Object Version -Descending | Select-Object -First 1).Version
Write-Host ("Running SecureVault tests with Pester {0} on PowerShell {1}" -f $pesterVersion, $PSVersionTable.PSVersion)

$result = $null
if ($pesterVersion.Major -ge 5) {
    $cfg = New-PesterConfiguration
    $cfg.Run.Path = $Path
    $cfg.Run.PassThru = $true
    $cfg.Output.Verbosity = $Verbosity
    $result = Invoke-Pester -Configuration $cfg
} else {
    $scripts = @()
    foreach ($entry in $Path) {
        if (Test-Path -LiteralPath $entry -PathType Container) {
            $scripts += @(Get-ChildItem -LiteralPath $entry -Filter '*.Tests.ps1' -File | Sort-Object Name | ForEach-Object { $_.FullName })
        } else {
            $scripts += $entry
        }
    }
    $result = Invoke-Pester -Script $scripts -PassThru
}

$passed = [int]$result.PassedCount
$failed = [int]$result.FailedCount
$total = [int]$result.TotalCount
Write-Host ("RESULT: passed={0} failed={1} total={2}" -f $passed, $failed, $total)

if ($failed -gt 0 -or $total -eq 0) {
    exit 1
}
exit 0
